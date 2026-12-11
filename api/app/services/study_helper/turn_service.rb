require "digest"

module StudyHelper
  # One learner send, from the request to the reply the learner sees (design
  # note 5.2). This version runs: availability, the disclosure, the turn row,
  # the worrying-message detector (WorryingCheck), the payload screen (authored
  # content, then the student's message and code), the fit check, the burst
  # limits, one turn at a time and the reply's ladder step, the daily hold,
  # the process slot, the spend envelope, the provider call and the reply
  # check, then commits through TurnRecorder, which uses the day's message.
  # A reply the check blocks gets one corrective call on the envelope's
  # second allocation, and when that reply is blocked too the learner gets
  # the fixed fallback (Fallback). Every path after the turn row leaves
  # through TurnFinisher, which ends the turn and releases what it holds, the
  # daily hold included, so a busy, budget or provider failure never uses a
  # message. The payload and the reply check read one copy of the exercise
  # and learner (BlockSnapshot), whose digest the turn keeps;
  # dispatch and serve refuse once a fresh read differs from it.
  #
  # A worrying message stops the turn (WorryingAlert): on a phrase-list match
  # before anything is screened, counted or spent, so it never reaches the
  # provider, and on a reply the model flags worrying before the reply check
  # and any corrective call, so its text is never shown. Either way the
  # learner gets the fixed text (WorryingText), the turn ends worrying and
  # uses no message, and Leon's alert is sent once the turn has released
  # what it held. The learner's answer never waits on whether it arrived.
  #
  # No model text reaches the learner without the reply check: the first
  # reply and the corrective reply are each checked, and the learner is
  # shown only the checked text (ReplyCheck::Result#display_text). The check
  # holds each one against this exercise's protected text and every other
  # protected block's in the course (ProtectedText), which is never sent to
  # the model, and against the code this learner was already shown on the
  # exercise, in every thread (the counter's shown-code totals). The commit
  # refuses a reply once either protected text changed since it was checked.
  # The fallback is fixed server text (Fallback) and is served as it is.
  #
  # Nothing here logs the student's message or code, the payload or the
  # provider's reply: logs carry ids, statuses and codes only.
  class TurnService
    MESSAGE_MAX = 1_500
    # A worrying match the turn couldn't keep (worrying_not_recorded).
    NOT_RECORDED = "not_recorded".freeze
    FEATURE_KEY = TurnEnvelope::FEATURE_KEY

    # What the screen found, named for the learner without quoting it.
    SCREEN_FOUND = {
      "unredactable_secret_structure" => "a private key or secret",
      "binary_or_control_payload" => "hidden control characters",
      "invalid_utf8_encoding" => "characters that couldn't be read",
      "unparseable_payload" => "something that couldn't be read"
    }.freeze

    # error: a refusal before a turn exists (code, HTTP status). turn: the
    # turn the request made or found. screen_found: labels for a screen block.
    # observed_at: the time the turn was read, which its status is judged at.
    Result = Data.define(:error, :http_status, :turn, :screen_found, :observed_at)

    class << self
      attr_writer :client_factory

      # The provider client. Tests and local QA replace it with a scripted
      # client; production always uses the shared client.
      def client_factory
        @client_factory ||= -> { Ai::AnthropicClient.new }
      end

      def call(**) = new(**).call

      # Every kind the screen found, from the reasons stored on the turn.
      def screen_found(turn)
        return [] unless turn.status == "screen_blocked"

        turn.error_code.to_s.split(",").map { |reason| SCREEN_FOUND.fetch(reason, SCREEN_FOUND.fetch("unparseable_payload")) }.uniq
      end
    end

    # code: the request's code field as sent (StudentCode), or nil.
    # client and spend: the provider client and the claim side. The app never
    # passes them, so a turn always uses client_factory and the school's
    # ledger (SpendClaims); only the evaluation runner, which lives outside
    # the app, builds turns with its own (design note G9).
    def initialize(user:, context:, cohort:, block:, client_request_id:, message:, code: nil, thread_id: nil, now: Time.current,
                   client: nil, spend: SpendClaims)
      @user = user
      @context = context
      @cohort = cohort
      @block = block
      @client_request_id = client_request_id.to_s
      @message = message.to_s
      @raw_code = code
      @thread_id = thread_id
      @now = now
      SpendClaims.refuse_in_production!(spend: spend, client: client)
      @client = client
      @spend = spend
      @subject = Availability::Subject.new(user: user, context: context, cohort: cohort, block: block)
    end

    # Raised inside admission when the acceptance the send checked is gone (an
    # operator purge deleted it while the send waited for the school lock).
    class DisclosureGone < StandardError; end

    def call
      return refuse("invalid_request", :unprocessable_entity) unless valid_request?
      return refuse("message_too_long", :unprocessable_entity) if @message.length > MESSAGE_MAX

      @code, code_refusal = StudentCode.parse(@raw_code)
      return refuse(code_refusal, :unprocessable_entity) if code_refusal

      @subject.require!(point: :request)
      return refuse("disclosure_required", :conflict) unless disclosed?
      return refuse("thread_not_found", :not_found) if @thread_id.present? && !own_thread?

      turn, created = admit_turn
      return turn_gone unless turn
      return refuse("turn_not_found", :not_found) if !created && turn.metadata_expires_at <= @now
      return refuse("turn_conflict", :conflict) if turn.request_digest != request_digest
      return finished(turn) unless created

      run(turn)
    rescue Availability::Unavailable
      refuse("unavailable", :forbidden)
    rescue DisclosureGone
      refuse("disclosure_required", :conflict)
    end

    private

    def valid_request?
      @client_request_id.match?(/\A[A-Za-z0-9_-]{1,#{StudyHelperTurn::CLIENT_REQUEST_ID_MAX}}\z/) && @message.strip.present?
    end

    # Keeps the id of the acceptance it found, for admission to recheck.
    def disclosed?
      @ack_id = StudyHelperDisclosureAck.acknowledgement_id(school_id: @context.school_id, user_id: @user.id)
      @ack_id.present?
    end

    # A thread the learner can see, on this cohort and block.
    def own_thread?
      ConversationAccess.owner_scope(@user, @context).exists?(id: @thread_id, cohort_id: @cohort.id, content_block_id: @block.id)
    end

    def refuse(code, http_status) = Result.new(error: code, http_status: http_status, turn: nil, screen_found: [], observed_at: nil)

    # An operator purge deleted the turn after admission: the same answer as a
    # purge while the turn ran, never a bare 404.
    def turn_gone = refuse("unavailable", :forbidden)

    # A resent request for a screen-blocked turn names the same kinds as the
    # first answer did. The turn is read as a readback reads it
    # (TurnsController#show): its status is judged at a time taken before the
    # read, and a turn past its deadline waits for a commit still saving it.
    def finished(turn)
      now = Time.current
      turn = turn.reload.settled_for_read(now)
      return turn_gone unless turn

      Result.new(error: nil, http_status: :ok, turn: turn, screen_found: self.class.screen_found(turn), observed_at: now)
    rescue ActiveRecord::RecordNotFound
      turn_gone
    end

    # The one admission point. A learner's turns stuck past their deadline
    # (a crashed request) end first, so they never lock the learner out; a
    # resent request finds its own turn instead of making a second one.
    def admit_turn
      expired_ids = []
      turn_id = nil
      StudyHelperTurn.transaction do
        # Conflicts with the operator purge's FOR NO KEY UPDATE on the school
        # (Purger), so a send is admitted either before the purge selects the
        # learner's turns, and is deleted with them, or after it commits.
        School.lock("FOR SHARE").find(@context.school_id)
        # The acceptance this send checked must still be there. A purge that
        # committed while the send waited deleted it, and a new acceptance
        # made since is not the one this send was allowed on.
        raise DisclosureGone unless StudyHelperDisclosureAck.exists?(id: @ack_id, school_id: @context.school_id, user_id: @user.id)

        expired_ids = StudyHelperTurn.where(school_id: @context.school_id, user_id: @user.id, status: StudyHelperTurn::ACTIVE_STATUSES)
          .where(deadline_at: ..@now).order(:id).lock.pluck(:id, :envelope_id, :quota_hold_token)
        StudyHelperTurn.where(id: expired_ids.map(&:first)).update_all(status: "interrupted", completed_at: @now, updated_at: @now) if expired_ids.any?
        # Their daily holds go with them (lock order turn, bucket, hold), so a
        # crashed message never holds the learner's last one past its deadline.
        expired_ids.each { |_id, _envelope_id, token| Ai::Throttles.release_quota!(hold_token: token, now: @now) if token }
        inserted = StudyHelperTurn.insert_all(
          [ {
            envelope_id: SecureRandom.uuid, school_id: @context.school_id, user_id: @user.id, cohort_id: @cohort.id,
            client_request_id: @client_request_id, request_digest: request_digest, block_fingerprint: snapshot.digest,
            status: "received",
            deadline_at: @now + TurnEnvelope.turn_seconds, metadata_expires_at: @now + StudyHelperTurn::METADATA_RETENTION,
            created_at: @now, updated_at: @now
          } ],
          unique_by: :idx_study_helper_turns_request, returning: [ :id ]
        )
        turn_id = inserted.rows.first&.first
      end
      expired_ids.each { |_id, envelope_id, _token| release_expired_claims(envelope_id) }
      return [ StudyHelperTurn.find_by(id: turn_id), true ] if turn_id

      [ StudyHelperTurn.find_by(school_id: @context.school_id, user_id: @user.id, client_request_id: @client_request_id), false ]
    end

    # A failed release must not stop the admitted turn from running. The
    # claims it leaves reserved are released unsent by the ledger's stale sweep
    # once they pass their expiry (RetentionPurger step 1), so nothing is lost.
    # Logs the envelope id and the error class only, never message text.
    def release_expired_claims(envelope_id)
      @spend.release_reserved!(envelope_id)
    rescue StandardError => e
      Rails.logger.warn("study_helper.release_expired_claims_failed envelope_id=#{envelope_id} error=#{e.class.name}")
    end

    # Read once, when the turn row is made.
    def snapshot
      @snapshot ||= BlockSnapshot.read(@block, learner: @subject)
    end

    # A code-less request keeps the digest it had before code was sent, so a
    # turn saved then still matches its resend.
    def request_digest
      @request_digest ||= Digest::SHA256.hexdigest(
        JSON.generate([ @cohort.id, @block.id, @thread_id.presence || "new_thread", @message, *@code&.request_digest ])
      )
    end

    def run(turn)
      outcome = TurnOutcome.new
      begin
        drive(turn, outcome)
      ensure
        TurnFinisher.finish!(turn, outcome: outcome, subject: @subject, thread_id: @thread_id, spend: @spend)
      end
      WorryingAlert.deliver(@worrying_flag)
      result = worrying_read(turn, outcome)
      # A worrying outcome is answered with the fixed text whatever became
      # of the row: the cohort's deletion took it, or it was already
      # interrupted by a later send when the match couldn't be recorded.
      return worrying_answer(result.turn || turn) if outcome.status == "worrying" && result.turn&.status != "worrying"

      result
    rescue ActiveRecord::RecordNotFound
      # An operator purge deleted the turn while it ran. Nothing was saved.
      raise if StudyHelperTurn.exists?(id: turn.id)

      turn_gone
    end

    # The turn read back as the answer (finished). For a worrying outcome a
    # database error reading the row falls back to the fixed text
    # (worrying_answer), logged with ids and the error class only.
    def worrying_read(turn, outcome)
      finished(turn)
    rescue ActiveRecord::ActiveRecordError => e
      raise unless outcome.status == "worrying"

      Rails.logger.warn("study_helper.worrying_read_failed turn_id=#{turn.id} error=#{e.class.name}")
      worrying_answer(turn)
    end

    # A worrying turn's answer from the turn as this request last read it,
    # when the row is gone or ended another way.
    def worrying_answer(turn)
      turn.status = "worrying"
      Result.new(error: nil, http_status: :ok, turn: turn, screen_found: [], observed_at: Time.current)
    end

    def drive(turn, outcome)
      # First, before either screen and anything that counts a message or
      # spends, so a worrying message is still caught at every limit, on text
      # the screen would block, and when an authored-content edit or a
      # screener error would end the turn.
      return worrying!(turn, outcome) if WorryingCheck.match?(message: @message, code: @code)

      # Authored content the screen can't send closes the panel on the block
      # (Availability checks it on the request); this catches an edit since.
      screened, authored = AuthoredScreen.screen_fields(authored_fields, identifier_context: identifier_context)
      return outcome.end_as("unavailable", error_code: Availability::AUTHORED_CONTENT_BLOCKED) if screened.blocked?

      screen = screen_student
      # Every reason is kept on the turn, comma-separated. There are four
      # reasons in all, well inside the column.
      return outcome.end_as("screen_blocked", error_code: screen.block_reasons.uniq.join(",")) if screen.blocked?

      keep_screened(screen, outcome)
      # The fit check: a turn that can't fit, even without its history and run
      # output, makes no call and isn't counted.
      @built = build_payload(turn, outcome, authored, step: Ladder::ASK)
      return outcome.end_as("too_long", error_code: "input_bound_exceeded") unless @built.fits?

      # Counted at admission, once per turn row: a later busy or budget stop
      # still counts against the minute.
      burst = Limits.check_burst!(school: school, user: @user)
      return outcome.end_as("burst_limited", error_code: burst.scope_type || burst.status) unless burst.ok?
      return outcome.end_as("another_in_flight") unless start_in_flight!(turn)

      # One turn at a time, so the thread and counter read now are the ones
      # this reply follows. The step is one character in the payload either
      # way, so the request still fits.
      outcome.ladder = decide_ladder(outcome)
      @built = build_payload(turn, outcome, authored, step: outcome.ladder.step)
      return outcome.end_as("too_long", error_code: "input_bound_exceeded") unless @built.fits?
      return unless hold_message!(turn, outcome)

      slot = Ai::ProcessSlot.with_slot(feature_key: FEATURE_KEY) { respond(turn, outcome) }
      outcome.end_as("busy") if slot.busy?
    end

    # The screened message and code card, with what was removed from each.
    def keep_screened(screen, outcome)
      redacted = screen.segments.to_h { |segment| [ segment[:id], segment[:redacted_text] ] }
      message_redactions, code_redactions = screen.redactions.partition { |entry| entry[:segment_id] == "student_message" }
      outcome.student_message = redacted.fetch("student_message")
      outcome.redactions = message_redactions.map { |entry| entry.slice(:category, :start, :end).transform_keys(&:to_s) }
      outcome.code_card = @code&.card(redacted, code_redactions.map { |entry| entry.slice(:segment_id, :category, :start, :end).transform_keys(&:to_s) })
    end

    # Ends the turn worrying (WorryingAlert.record!): the student's message,
    # the fixed text, the flag and Leon's notification. A phrase-list match
    # comes before the screen, so the message is screened here for the
    # record only, as every stored message is; one the screen would block,
    # or a screen that fails, keeps no text. model_reply: the reply the model
    # flagged, kept for staff. The alert is sent after the turn finishes
    # (run).
    #
    # When the match can't be recorded (the block or cohort left the course
    # while the turn ran, so there is no thread to keep it on, or a purge
    # deleted the turn), the learner still gets the fixed text, which needs
    # no block (fixed_text in the answer), the turn still ends worrying
    # (not_recorded), nothing reaches the provider, and the ops list is told
    # with ids only.
    def worrying!(turn, outcome, model_reply: nil)
      screen_for_record(outcome) unless model_reply
      @worrying_flag = WorryingAlert.record!(turn: turn, subject: @subject, thread_id: @thread_id, outcome: outcome, model_reply: model_reply)
      return outcome.end_as("worrying") if @worrying_flag

      worrying_not_recorded(turn, outcome, nil)
    rescue ActiveRecord::ActiveRecordError => e
      # The recording transaction rolled back (a missing block or cohort, a
      # failed notification write, a lock timeout): nothing of it was kept.
      worrying_not_recorded(turn, outcome, e)
    end

    # The outcome is worrying first, so the learner always gets the fixed
    # text. The row, when it is still there, then ends worrying too, from any
    # status a match can end it from, so a readback answers the same; that
    # update is best effort, and a failure is logged and reported with ids
    # and the error class only.
    def worrying_not_recorded(turn, outcome, error)
      outcome.end_as("worrying", error_code: NOT_RECORDED)
      update_error = mark_not_recorded(turn)
      Rails.logger.warn("study_helper.worrying_not_recorded turn_id=#{turn.id} error=#{error&.class&.name} update_error=#{update_error}")
      ids = { turn_id: turn.id, school_id: @context.school_id, user_id: @user.id, cohort_id: @cohort.id }
      ids[:turn_update_error] = update_error if update_error
      WorryingAlert.ops_alert!("worrying message not recorded", **ids)
    end

    # nil, or the class of the error that stopped the update.
    def mark_not_recorded(turn)
      now = Time.current
      StudyHelperTurn.where(id: turn.id, status: TurnRecorder::WORRYING_FROM)
        .update_all(status: "worrying", error_code: NOT_RECORDED, completed_at: now, updated_at: now)
      nil
    rescue ActiveRecord::ActiveRecordError => e
      e.class.name
    end

    def screen_for_record(outcome)
      screen = screen_student
      keep_screened(screen, outcome) unless screen.blocked?
    rescue StandardError => e
      Rails.logger.warn("study_helper.worrying_screen_failed error=#{e.class.name}")
    end

    def screen_student
      Ai::PayloadScreener.screen(
        segments: [ { id: "student_message", label: "Student message", text: @message }, *@code&.segments ],
        identifier_context: identifier_context
      )
    end

    # What the payload sends of the snapshot, all authored text.
    def authored_fields
      snapshot.to_h.slice(:title, :visible_text, :protected_text, :solution, :lesson_title, :lesson_goals, :course_name, :course_lessons)
    end

    # Keeps the code it sends (@sent_code), the card the reply check reads
    # as the student's code.
    def build_payload(turn, outcome, authored, step:)
      history = thread_history
      earlier_card = earlier_code_card
      card = outcome.code_card
      code = if card
        { card: card, attached: true, changed: earlier_card.nil? || earlier_card["digest"] != card["digest"] }
      elsif earlier_card
        { card: earlier_card, attached: false, changed: false }
      end
      @sent_code = code&.fetch(:card)
      Payload.build(
        authored: authored, learner_state: snapshot.learner_state, reference: turn.envelope_id,
        message: outcome.student_message, history: history, code: code, step: step
      )
    end

    # The reply's step, from the thread the request names and the learner's
    # counter on its exercise, as read now. The model is told the step; its
    # reply can't move it.
    def decide_ladder(outcome)
      now = Time.current
      thread = @thread_id.present? ? StudyHelperThread.live(now).find_by(id: @thread_id, school_id: @context.school_id, user_id: @user.id) : nil
      counter = StudyHelperExerciseCounter.unexpired(now).find_by(
        school_id: @context.school_id, cohort_id: @cohort.id, user_id: @user.id, content_block_id: thread&.content_block_id || @block.id
      )
      # The code shown so far on this exercise, across every thread. Read
      # once: only this turn can add to it before it commits.
      @shown_before = { raw: counter&.shown_raw_digests.to_a, structural: counter&.shown_structural_digests.to_a }
      Ladder.decide(thread: thread, counter: counter, card: outcome.code_card)
    end

    # The named thread's latest turns the learner saw, oldest first, as
    # [student message, helper reply]: only the turns the payload can send.
    # Content past its expiry is left out.
    def thread_history
      return [] if @thread_id.blank?

      turn_ids = thread_content.where.not(body: nil).group(:turn_id)
        .having("COUNT(*) FILTER (WHERE role = 'student') > 0 AND COUNT(*) FILTER (WHERE role = 'assistant') > 0")
        .order(Arel.sql("MIN(id) DESC")).limit(Payload::HISTORY_TURNS).pluck(:turn_id)
      messages = thread_content.where(turn_id: turn_ids).where.not(body: nil).order(:id).to_a
      messages.group_by(&:turn_id).values.filter_map do |turn_messages|
        student = turn_messages.find { |message| message.role == "student" }
        helper = turn_messages.find { |message| message.role == "assistant" }
        [ student.body, helper.body ] if student && helper
      end
    end

    # The latest code the learner sent in the named thread, however many
    # turns ago, or nil.
    def earlier_code_card
      return nil if @thread_id.blank?

      thread_content.where(role: "student").where.not(code_card: nil).order(id: :desc).pick(:code_card)
    end

    def thread_content
      StudyHelperMessage.learner_visible.where(school_id: @context.school_id, thread_id: @thread_id).where("content_expires_at > ?", Time.current)
    end

    def identifier_context
      {
        full_names: [ [ @user.first_name, @user.last_name ].compact.join(" ") ].reject(&:blank?),
        emails: [ @user.email ].compact.map(&:to_s).reject(&:blank?),
        handles: [ @user.try(:handle), @user.try(:github_username), @user.try(:github_verified_login) ].compact.map(&:to_s).reject(&:blank?).uniq,
        raw_ids: ([ @user.clerk_id ] + @user.clerk_identities.pluck(:clerk_user_id)).compact.map(&:to_s).reject(&:blank?).uniq
      }
    end

    # The partial unique index lets one turn per learner be in progress.
    def start_in_flight!(turn)
      StudyHelperTurn.transaction(requires_new: true) do
        StudyHelperTurn.where(id: turn.id, status: "received").update_all(status: "in_progress", updated_at: Time.current) == 1
      end
    rescue ActiveRecord::RecordNotUnique
      false
    end

    # One of today's messages held for this turn, in the transaction that
    # locks the turn and saves the hold's token on it, so the exit path and a
    # later send's admission can always find and release it. Lock order:
    # school, turn, then the bucket and hold, as admission takes them. A turn
    # past its deadline, or gone, takes nothing. The hold expires a little
    # after the turn's deadline, so a crash can't keep it longer than that.
    def hold_message!(turn, outcome)
      held = StudyHelperTurn.transaction do
        School.lock("FOR SHARE").find(@context.school_id)
        locked = StudyHelperTurn.lock.find_by(id: turn.id)
        now = Time.current
        next unless locked&.live?(now)

        result = Limits.hold_daily!(school: school, user: @user, cohort: @cohort, hold_ttl: locked.deadline_at + Limits::HOLD_GRACE - now, now: now)
        locked.update_columns(quota_hold_token: result.hold_token, updated_at: now) if result.ok?
        result
      end
      if held.nil? then outcome.end_as("interrupted")
      elsif !held.ok? then outcome.end_as(held.status == :quota_exceeded ? "limit_reached" : "unavailable", error_code: held.status)
      end
      held&.ok? || false
    end

    def respond(turn, outcome)
      reservation = reserve(turn)
      return outcome.end_as("interrupted") unless reservation
      unless reservation.ok?
        return outcome.end_as(reservation.status == :budget_exceeded ? "budget_stop" : "unavailable", error_code: reservation.status)
      end

      @claims = reservation.claims
      parsed, result = checked_reply(turn, provider_call(turn, @claims.first, @built.request), outcome)
      return unless result

      outcome.reply_flags = parsed.flags
      if result.allowed?
        commit(turn, outcome, result, kind: "reply", flags: parsed.flags)
      else
        outcome.keep_staff_only("blocked", result.display_text, check_outcome: check_outcome(result, parsed.flags))
        correct(turn, outcome)
      end
    end

    def provider_call(turn, claim, request)
      ProviderCall.run(
        claim: claim, school: school, request: request,
        availability: @subject, freshness_check: -> { fresh_for_dispatch?(turn) }, school_context: @context,
        client: @client || self.class.client_factory.call, spend: @spend
      )
    end

    # The turn is rechecked and its envelope reserved under the school row
    # FOR SHARE, the lock the operator purge holds FOR NO KEY UPDATE for its
    # whole transaction. A purge that committed first deleted the turn, so
    # nothing is reserved; one that comes later waits for the claims and
    # scrubs them. Nil when the turn is gone or no longer live. Lock order:
    # school, turn, then the ledger.
    def reserve(turn)
      StudyHelperTurn.transaction do
        School.lock("FOR SHARE").find(@context.school_id)
        live = StudyHelperTurn.lock("FOR SHARE").find_by(id: turn.id)&.live?
        next unless live

        @spend.reserve!(
          turn_id: turn.envelope_id, school: school, learner: @user, cohort: @cohort,
          prompt_version: VersionSet::PROMPT_VERSION, teaching_guide_version: VersionSet::TEACHING_GUIDE_VERSION,
          school_context: @context
        )
      end
    end

    # The dispatch freshness check: the turn is live and the block still has
    # the snapshot's digest.
    def fresh_for_dispatch?(turn)
      return false unless turn.reload.live?

      @block_changed = !BlockSnapshot.matches?(@block.id, turn.block_fingerprint, learner: @subject)
      !@block_changed
    end

    # A settled call's reply, parsed and checked, as [parsed, result]; nil
    # when the call ended the turn. A reply the model flags worrying is read
    # first: it is never checked or shown, gets no corrective call, and ends
    # the turn worrying with the fixed text (worrying!), with any reply the
    # check blocked before it kept for staff. A reply without its structure
    # (ReplyFormat), or one that canonicalizes to nothing, is malformed:
    # kept for staff as it came (Canonical.readable: only its control
    # characters go), never shown, and the turn fails uncounted with no
    # corrective call. A call that didn't settle (refused, an
    # ambiguous or unbilled failure) ends the turn without a reply.
    def checked_reply(turn, call, outcome)
      return end_call(call, outcome) unless call.status == :settled

      text = call.response.content_text
      parsed = ReplyFormat.parse(text)
      if parsed&.worrying
        worrying!(turn, outcome, model_reply: ReplyCheck::Canonical.readable(parsed.reply))
        return nil
      end

      result = parsed && reply_check(parsed.reply, outcome)
      return [ parsed, result ] if result && !result.canonical_text.strip.empty?

      outcome.keep_staff_only("malformed", ReplyCheck::Canonical.readable(text), check_outcome: result ? check_outcome(result, parsed.flags) : {})
      outcome.end_as("provider_failed", error_code: "malformed_reply")
      nil
    end

    def end_call(call, outcome)
      case call.status
      when :preflight_refused
        outcome.end_as(call.error_code == :input_bound_exceeded ? "too_long" : "unavailable", error_code: call.error_code)
      when :authorization_refused
        return outcome.end_as("unavailable", error_code: Availability::BLOCK_CHANGED) if @block_changed

        outcome.end_as(call.error_code == :rollover_budget_exceeded ? "budget_stop" : "unavailable", error_code: call.error_code)
      else
        outcome.end_as("provider_failed", error_code: call.error_code || call.status)
      end
      nil
    end

    # The one corrective call, after the reply check blocked the first reply.
    # It runs only on a first call that settled (an ambiguous or failed one
    # never got here, and ProviderCall checks the ledger again), and only
    # while the helper is still open for the learner and the course still
    # passes the cohort opt-in gate, both read fresh. It sends the first
    # call's payload with the corrective instructions (Prompt::CORRECTIVE),
    # never the blocked reply. A corrective reply the check blocks too is
    # kept for staff, and the learner gets the fallback for the step. A turn
    # past its deadline, or expired by a later send, makes no second call
    # and keeps the blocked reply as a late one.
    def correct(turn, outcome)
      return outcome.end_as("discarded_late", error_code: "reply_blocked") unless turn.reload.live?

      closed = corrective_closed_reason
      return outcome.end_as("unavailable", error_code: closed) if closed

      request = @built.request.merge(system: Prompt.corrective_system(@built.request.fetch(:system)))
      parsed, result = checked_reply(turn, provider_call(turn, @claims.second, request), outcome)
      return unless result

      if result.allowed?
        commit(turn, outcome, result, kind: "corrective", flags: parsed.flags)
      else
        outcome.keep_staff_only("blocked", result.display_text, check_outcome: check_outcome(result, parsed.flags))
        fallback(turn, outcome)
      end
    end

    # Availability (Switches.fresh_read, inside Availability) and the cohort
    # opt-in gate, both read past every cache. nil when both are open,
    # otherwise the reason that closed them.
    def corrective_closed_reason
      availability = @subject.check
      return availability.reason if availability.unavailable?

      gate_open = Switches.fresh_read do
        cohort = Cohort.find_by(id: @cohort.id)
        cohort && Ai::CohortOptInGate.validate!(feature_key: FEATURE_KEY, cohort: cohort, school_id: @context.school_id)
      end
      gate_open ? nil : Availability::OTHER_SCHOOL
    rescue Ai::CohortOptInGate::RejectedError => e
      Array(e.reasons).first.presence || CourseReadiness::NO_GATE_RECORD
    end

    # The fixed text for the step. It is server text, never model or learner
    # text, so it isn't run through the reply check, where an incidental
    # match with course text ("Run your code") could take away the one reply
    # the learner was promised. It shows no code and adds none to the
    # totals.
    def fallback(turn, outcome)
      commit_reply(turn, outcome, reply: Fallback.text(outcome.ladder.step), kind: "fallback", check_outcome: {})
    end

    # Against this exercise's protected text and every other protected
    # block's in the course, and the code the learner was shown before.
    def reply_check(text, outcome)
      ReplyCheck.call(
        reply: text, step: outcome.ladder.step, examples_left: outcome.ladder.examples_left,
        protected_blocks: [ protected_block, *other_protection.blocks ], shown_lines: @shown_before,
        starter_code: snapshot.starter_code, visible_text: snapshot.visible_text, taught_names: snapshot.taught_names,
        **sent_code_for_check
      )
    end

    # Rule codes and the reply's flags, never its text.
    def check_outcome(result, flags)
      {
        "allowed" => result.allowed?, "version" => result.version,
        "reasons" => result.reasons.map { |reason| { "rule" => reason[:rule], "code" => reason[:code].to_s } }.uniq,
        "flags" => flags
      }
    end

    # The screened code the payload sent, this message's or an earlier one's,
    # as the reply check's student code and error output: the reply may
    # quote it and name what it defines (Prompt::RULES).
    def sent_code_for_check
      return {} unless @sent_code

      { student_code: @sent_code.fetch("files").map { |file| file.fetch("content") }.join("\n"),
        error_output: @sent_code.dig("run", "output").to_s }
    end

    # Saves a checked model reply (kind reply or corrective) the learner
    # sees, with the code it shows added to the learner's totals. The commit
    # refuses it if the other blocks' protected text changed since the check
    # read it.
    def commit(turn, outcome, result, kind:, flags:)
      commit_reply(
        turn, outcome, reply: result.display_text, kind: kind, check_outcome: check_outcome(result, flags),
        example_used: result.example_used, shown_lines: result.shown_lines, other_protection: other_protection.digest
      )
    end

    # Saves the reply the learner sees, its turn's blocked replies beside it
    # for staff. A turn past its deadline, or one whose helper closed or
    # protected text changed while the provider answered, keeps a model
    # reply for staff instead; the fallback is server text and isn't kept.
    def commit_reply(turn, outcome, reply:, kind:, check_outcome:, example_used: false, shown_lines: {}, other_protection: nil)
      committed = TurnRecorder.commit!(
        turn: turn, subject: @subject, thread_id: @thread_id, student_message: outcome.student_message,
        redactions: outcome.redactions, code_card: outcome.code_card, reply: reply, kind: kind,
        check_outcome: check_outcome, ladder: outcome.ladder, example_used: example_used,
        answer_request: outcome.reply_flags.fetch("answer_request") || AnswerRequestCheck.match?(outcome.student_message), kept: outcome.kept, shown_lines: shown_lines,
        other_protection: other_protection
      )
      model = kind != "fallback"
      case committed.status
      when :completed then outcome.complete!
      when :late
        outcome.keep_staff_only("discarded_late", reply, check_outcome: check_outcome) if model
        outcome.end_as("discarded_late")
      when :purged
        # The purge deleted the turn: there is nothing to keep the reply on.
        outcome.end_as("unavailable", error_code: committed.reason)
      else
        outcome.keep_staff_only("suppressed", reply, check_outcome: check_outcome) if model
        outcome.end_as("unavailable", error_code: committed.reason)
      end
    end

    # This exercise's protected text, from the turn's snapshot. Its
    # stuck_boxes are everything from the first <details> box on, as one
    # text (ExerciseText).
    def protected_block
      { key: "block_#{snapshot.id}", solution: snapshot.solution, stuck_boxes: snapshot.protected_text }
    end

    # Read once per turn, for the check only, with the digest the commit
    # compares.
    def other_protection
      @other_protection ||= ProtectedText.read(@cohort.curriculum, except_id: snapshot.id)
    end

    def school
      @school ||= School.find(@context.school_id)
    end
  end
end
