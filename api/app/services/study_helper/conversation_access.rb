module StudyHelper
  # Who may read a study helper conversation (design note G6). This first
  # version has the owner's read only: the learner who owns a thread reads it
  # at the thread's school, once it holds a message they see, and sees only
  # the messages meant for them. An observer never reads one, even their own
  # learner's. Staff reads come with the conversations view.
  module ConversationAccess
    module_function

    def owner_scope(viewer, context)
      return StudyHelperThread.none unless viewer && context&.for_user?(viewer) && !context.observer?

      StudyHelperThread.learner_visible.where(school_id: context.school_id, user_id: viewer.id)
    end

    # The learner's view of a thread's messages. Content past its expiry is
    # left out and marked, never served.
    def learner_messages(thread, now: Time.current)
      thread.messages.learner_visible.map do |message|
        expired = message.content_expired?(now)
        {
          id: message.id, role: message.role, kind: message.kind, created_at: message.created_at.iso8601,
          body: expired ? nil : message.body, expired: expired
        }
      end
    end
  end
end
