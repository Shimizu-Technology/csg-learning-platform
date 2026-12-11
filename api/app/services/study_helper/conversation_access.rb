module StudyHelper
  # Who may read a study helper conversation (design note G6), in one place:
  # - the learner who owns a thread reads it at the thread's school, once it
  #   holds a message they see, and sees only the messages meant for them;
  # - staff read every conversation in the cohorts they may teach at the
  #   context's school (school admins: every cohort there; instructors: the
  #   cohorts they're assigned to), blocked replies included;
  # - the platform owner reads the conversation behind a worrying flag they were
  #   alerted to, at any school, read-only (owner_alert_thread). That path
  #   takes a flag id, not a thread id, and widens no one else's access;
  # - the platform owner reads a conversation sampled into their weekly review,
  #   at any school, read-only (owner_review_mark). That path takes a review
  #   mark's id, not a thread id, and serves no one else either.
  # A help request's linked conversation (Ask Leon) opens through
  # help_request_link: the same staff rule, on a link whose request the viewer
  # can see; anyone who can see the request but not the conversation gets
  # nothing from it. A DM source card opens through dm_card_thread: the same
  # staff rule on a visible direct message whose source is the thread.
  # An observer never reads one, even their own learner's. A thread past its
  # metadata expiry reads as gone to everyone, before the purge deletes it.
  # Every staff or owner read is logged (log_read!); a learner rereading
  # their own isn't.
  module ConversationAccess
    # How a read reached the conversation, kept in the audit event.
    ACCESS_PATHS = %w[thread transcript_copy alert_link weekly_review help_request_link dm_card].freeze

    module_function

    def owner_scope(viewer, context)
      return StudyHelperThread.none unless viewer && context&.for_user?(viewer) && !context.observer?

      StudyHelperThread.live.learner_visible.where(school_id: context.school_id, user_id: viewer.id)
    end

    # The conversations staff may read: the same rule as can_teach_cohort?,
    # as a query. None for learners, observers and anyone outside the school.
    def staff_scope(viewer, context, now: Time.current)
      return StudyHelperThread.none unless viewer && context&.for_user?(viewer) && context.staff?

      StudyHelperThread.live(now).where(school_id: context.school_id, cohort_id: context.accessible_cohorts(viewer).select(:id))
    end

    # The thread of a worrying flag, for the platform owner only. Nil for
    # anyone else, and for a flag that isn't worrying, or a flag or thread
    # that is gone or past its metadata expiry.
    def owner_alert_thread(viewer, flag_id)
      return nil unless flag_id && PlatformOwner.granted_to?(viewer)

      flag = StudyHelperFlag.live.where(kind: "worrying").find_by(id: flag_id)
      flag && StudyHelperThread.live.find_by(id: flag.thread_id)
    end

    # A mark in the weekly review, with its thread, for the platform owner
    # only. Nil for anyone else, and for a mark or thread that is gone or past
    # its metadata expiry.
    def owner_review_mark(viewer, mark_id, now: Time.current)
      return nil unless mark_id && PlatformOwner.granted_to?(viewer)

      StudyHelperReviewMark.live(now).where(thread_id: StudyHelperThread.live(now).select(:id)).find_by(id: mark_id)
    end

    # The conversation a help-request link points to, for staff who may read
    # it (staff_scope) and see the request (help_requests, the request's own
    # visibility rule). Nil when either is missing, the link is another
    # school's, or the conversation has expired or been purged.
    def help_request_link_thread(viewer, context, link_id, help_requests)
      return nil unless link_id

      link = StudyHelperHelpRequestLink.where(school_id: context.school_id, help_request_id: help_requests.select(:id)).find_by(id: link_id)
      link&.thread_id && staff_scope(viewer, context).find_by(id: link.thread_id)
    end

    # The conversation a direct-message source card points to, for staff who
    # may read both the DM (DirectConversation.visible_for) and the
    # conversation (staff_scope). Nil when either is missing, the message is
    # deleted or from a blocked author, belongs to another school, carries a
    # different source type, or the conversation has expired or been purged.
    def dm_card_thread(viewer, context, message_id)
      return nil unless message_id && viewer && context&.for_user?(viewer) && context.staff?

      visible_dms = DirectConversation.visible_for(viewer, context: context)
      message = Message.visible.where(
        school_id: context.school_id,
        direct_conversation_id: visible_dms.select(:id),
        source_type: "StudyHelperThread"
      ).find_by(id: message_id)
      return nil unless message&.source_id
      return nil if message.author_id != viewer.id && viewer.blocked_relationship_with?(message.author)

      staff_scope(viewer, context).find_by(id: message.source_id)
    end

    # How a help request's links read to staff, oldest first: available when
    # the viewer may open the conversation, expired once it is gone or past
    # its metadata expiry. Nothing for anyone who can't read conversations in
    # the request's cohort at its school (learners, observers, other cohorts'
    # instructors), whoever called it. A conversation the viewer can't read is
    # left out too, so nothing about it shows.
    def help_request_links(viewer, context, help_request, now: Time.current)
      return [] unless viewer && context&.for_user?(viewer) && context.staff? && help_request.school_id == context.school_id &&
        viewer.can_teach_cohort?(help_request.cohort, context: context)

      links = StudyHelperHelpRequestLink.where(school_id: help_request.school_id, help_request_id: help_request.id).order(:created_at, :id).to_a
      return [] if links.empty?

      thread_ids = links.filter_map(&:thread_id)
      live = StudyHelperThread.live(now).where(id: thread_ids).pluck(:id).to_set
      readable = staff_scope(viewer, context, now: now).where(id: thread_ids).pluck(:id).to_set
      links.filter_map do |link|
        state = if !live.include?(link.thread_id) then "expired"
        elsif readable.include?(link.thread_id) then "available"
        end
        state && { id: link.id, linked_at: link.created_at.iso8601, from_follow_up: !link.help_request_reply_id.nil?, state: state }
      end
    end

    # One conversation_read audit event for one read, at the thread's school:
    # the reader, the learner and the cohort in the row, ids and the access
    # path in payload_meta, never message text. A read is served only after
    # its event is written.
    def log_read!(viewer:, thread:, access_path:, now: Time.current)
      raise ArgumentError, "unknown access path" unless ACCESS_PATHS.include?(access_path)

      AiAuditEvent.create!(
        school_id: thread.school_id, feature_key: TurnEnvelope::FEATURE_KEY, event_type: "conversation_read",
        actor_user_id: viewer.id, subject_user_id: thread.user_id, cohort_id: thread.cohort_id,
        payload_meta: {
          "conversation_id" => thread.id, "lesson_id" => thread.content_block&.lesson_id,
          "content_block_id" => thread.content_block_id, "access_path" => access_path
        },
        expires_at: now + AiAuditEvent::DEFAULT_RETENTION, created_at: now
      )
    end

    # What the screen removed, in the order the panel names them.
    REDACTION_CATEGORIES = %w[secret url email raw_id handle full_name].freeze

    # The learner's view of a thread's messages. Content past its expiry is
    # left out and marked, never served. A learner's own message carries the
    # kinds of thing the screen removed from it and its code before sending
    # (categories only, never the text), so the panel can say so.
    def learner_messages(thread, now: Time.current)
      thread.messages.learner_visible.map do |message|
        expired = message.content_expired?(now)
        {
          id: message.id, role: message.role, kind: message.kind, created_at: message.created_at.iso8601,
          body: expired ? nil : message.body, expired: expired, redacted: redacted(message)
        }
      end
    end

    def redacted(message)
      return [] unless message.role == "student"

      found = (Array(message.redactions) + Array(message.code_card&.fetch("redactions", nil))).filter_map { |entry| entry["category"]&.to_s }
      REDACTION_CATEGORIES & found
    end
  end
end
