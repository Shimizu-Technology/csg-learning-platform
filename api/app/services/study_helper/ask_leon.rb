module StudyHelper
  # Still stuck? Ask Leon, for cohorts with the Support queue (spec "Hand-off:
  # Still stuck? Ask Leon", design note section 12). The learner sends a short
  # message from the panel. With no open or acknowledged request on the
  # exercise it creates one, with the exercise as its context; with one, it
  # adds the learner's follow-up to it instead. Either way the conversation
  # the learner was in is linked to the request (once per request and
  # conversation) and the conversation gets its Ask Leon flag (once per
  # conversation and request). Staff are notified as for any request or
  # follow-up, after commit.
  #
  # Only the conversation's own learner links it: the thread is found in
  # ConversationAccess.owner_scope, on the same cohort and exercise as the
  # request, and the request is always the learner's own. Everything else
  # about the request (guided help, the exercise, the help requests switch) is
  # HelpRequestContext's and the cohort's rule, as for the page's Ask for help.
  #
  # One send per learner and cohort runs at a time: the enrollment row is
  # locked after the cohort's share lock (the order help requests take), so
  # two taps can't both create a request. The partial unique index on active
  # requests backs it up: a create that loses to another path's request
  # becomes a follow-up to it. A retried send (the same client_request_id)
  # returns what the first one saved and notifies nobody again.
  module AskLeon
    CREATED = "created".freeze
    FOLLOWED_UP = "followed_up".freeze

    # reply: the learner's follow-up a FOLLOWED_UP send added (nil when it
    # created the request).
    Result = Data.define(:help_request, :outcome, :reply, :replayed)

    # The thread isn't one of the learner's conversations on this exercise.
    class ThreadNotFound < StandardError; end
    # The course doesn't take help requests from this learner now.
    class Refused < StandardError
      attr_reader :code

      def initialize(message, code:)
        super(message)
        @code = code
      end
    end

    module_function

    def call(user:, context:, cohort_id:, block_id:, thread_id:, message:, client_request_id:, now: Time.current)
      result = HelpRequest.transaction do
        context.cohorts.where(id: cohort_id).lock("FOR SHARE").pick(:id)
        resolved = resolve_context(user, context, cohort_id, block_id)
        features = FeatureSwitches.for(cohort: resolved.cohort, school: FeatureSwitches.for_school_id(context.school_id))
        raise Refused.new("Instructor help isn't available for this course right now.", code: "feature_disabled") unless features["help_requests"]

        context.enrollments_for(user).where(cohort_id: resolved.cohort.id).lock("FOR NO KEY UPDATE").pick(:id)
        thread = thread_id && ConversationAccess.owner_scope(user, context)
          .where(cohort_id: resolved.cohort.id, content_block_id: resolved.context_id).find_by(id: thread_id)
        raise ThreadNotFound if thread_id && !thread

        replay(user, resolved, thread, client_request_id) ||
          ask!(user: user, resolved: resolved, thread: thread, message: message, client_request_id: client_request_id, now: now)
      end
      notify(result) unless result.replayed
      result
    end

    def resolve_context(user, context, cohort_id, block_id)
      HelpRequestContext.resolve!(student: user, cohort_id: cohort_id, context_type: "exercise", context_id: block_id, context: context)
    rescue HelpRequestContext::InvalidContext => error
      raise Refused.new(error.message, code: "support_unavailable")
    end

    # What an earlier send with this client_request_id saved: the link it
    # wrote, or the follow-up it added. Nil when it saved nothing.
    def replay(user, resolved, thread, client_request_id)
      link = thread && StudyHelperHelpRequestLink.find_by(thread_id: thread.id, client_request_id: client_request_id)
      return Result.new(help_request: link.help_request, outcome: link.help_request_reply_id ? FOLLOWED_UP : CREATED, reply: link.help_request_reply, replayed: true) if link

      reply = HelpRequestReply.joins(:help_request).find_by(
        author_id: user.id, client_request_id: client_request_id,
        help_requests: { student_id: user.id, cohort_id: resolved.cohort.id, context_type: "exercise", context_source: "primary", context_id: resolved.context_id }
      )
      reply && Result.new(help_request: reply.help_request, outcome: FOLLOWED_UP, reply: reply, replayed: true)
    end

    # Tries to create the request a few times: a create that loses to
    # another path's request (the page's own Ask for help) follows that one up
    # instead, and if that request was closed before this send could find it,
    # the create runs again.
    CREATE_ATTEMPTS = 3

    def ask!(user:, resolved:, thread:, message:, client_request_id:, now:)
      CREATE_ATTEMPTS.times do
        request = active_request(user, resolved)
        return follow_up!(request, user: user, thread: thread, message: message, client_request_id: client_request_id, now: now) if request

        request = create_request(user, resolved, message)
        next unless request

        link!(request, thread, reply: nil, client_request_id: client_request_id, now: now) if thread
        return Result.new(help_request: request, outcome: CREATED, reply: nil, replayed: false)
      end
      raise Refused.new("Your help request couldn't be saved. Try again.", code: "request_conflict")
    end

    # The new request, or nil when an active one for this exercise appeared
    # since the lookup (the partial unique index refused it).
    def create_request(user, resolved, message)
      HelpRequest.transaction(requires_new: true) do
        user.help_requests.create!(
          cohort: resolved.cohort, context_type: resolved.context_type, context_source: resolved.context_source,
          context_id: resolved.context_id, context_label: resolved.label, context_path: resolved.path,
          category: "concept", urgency: "normal", message: message
        )
      end
    rescue ActiveRecord::RecordNotUnique
      nil
    end

    def active_request(user, resolved)
      user.help_requests.active_queue.lock.find_by(
        school_id: resolved.cohort.school_id, cohort_id: resolved.cohort.id,
        context_type: "exercise", context_source: "primary", context_id: resolved.context_id
      )
    end

    # A later Ask Leon on the same exercise: the learner's follow-up, and a
    # link for this conversation unless the request already has one.
    def follow_up!(request, user:, thread:, message:, client_request_id:, now:)
      reply = request.follow_up!(user, body: message, client_request_id: client_request_id)
      raise Refused.new("Resolved or canceled help requests cannot be changed", code: "request_closed") unless reply

      if thread && !StudyHelperHelpRequestLink.exists?(help_request_id: request.id, thread_id: thread.id)
        link!(request, thread, reply: reply, client_request_id: client_request_id, now: now)
      end
      Result.new(help_request: request, outcome: FOLLOWED_UP, reply: reply, replayed: reply.replayed == true)
    end

    def link!(request, thread, reply:, client_request_id:, now:)
      StudyHelperHelpRequestLink.create!(
        school_id: request.school_id, help_request: request, thread: thread, help_request_reply: reply,
        client_request_id: client_request_id, created_at: now
      )
      StudyHelperFlag.insert_all(
        [ { school_id: thread.school_id, thread_id: thread.id, kind: "ask_leon", help_request_id: request.id,
            created_at: now, metadata_expires_at: now + StudyHelperFlag::METADATA_RETENTION } ],
        unique_by: :idx_study_helper_flags_ask_leon_help_request
      )
    end

    def notify(result)
      if result.outcome == CREATED
        NotificationDeliveryService.help_request_created(result.help_request)
      else
        NotificationDeliveryService.help_request_followed_up(result.help_request, reply: result.reply)
      end
    end
  end
end
