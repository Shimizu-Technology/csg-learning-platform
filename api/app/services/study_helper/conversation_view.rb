module StudyHelper
  # What staff see of hint helper conversations (spec "Staff visibility"):
  # the per-cohort list, one conversation with every turn, and Copy
  # transcript. Who may see them is ConversationAccess's to decide; this only
  # shapes what an allowed reader gets.
  #
  # Staff see every message, blocked replies included, each staff-only model
  # reply marked with StudyHelperMessage::NEVER_SHOWN_LABEL. The transcript is
  # the learner's view only (ConversationAccess.learner_messages): what the
  # student saw, never a staff-only message. Neither ever carries
  # check_outcome, error digests or redaction positions. Content past its
  # expiry is left out and marked.
  module ConversationView
    # Flag kinds in the order the filters and badges list them.
    FLAG_KINDS = %w[blocked_reply reached_step_4 repeated_answer_requests many_new_threads worrying ask_leon].freeze
    TRANSCRIPT_TITLE = "Hint helper conversation".freeze
    HELPER_NAME = "Hint helper".freeze
    EXPIRED_TEXT = "(This message has expired.)".freeze
    NO_MESSAGES_TEXT = "(The learner saw no messages in this conversation.)".freeze

    module_function

    # One page of the list. threads: the page's threads with user and
    # content_block: :lesson preloaded. Flags and message counts come in one
    # query each, so the page costs the same whatever its length.
    def list_rows(threads)
      ids = threads.map(&:id)
      kinds = StudyHelperFlag.live.where(thread_id: ids).distinct.pluck(:thread_id, :kind).group_by(&:first)
      counts = StudyHelperMessage.where(thread_id: ids).group(:thread_id).count
      threads.map do |thread|
        found = kinds.fetch(thread.id, []).map(&:last)
        {
          id: thread.id,
          learner: learner_json(thread),
          exercise: exercise_json(thread),
          started_at: thread.created_at.iso8601,
          last_message_at: thread.last_message_at.iso8601,
          message_count: counts.fetch(thread.id, 0),
          highest_step: thread.highest_step,
          flags: FLAG_KINDS & found
        }
      end
    end

    # The staff view of one thread: every turn in order, staff-only replies
    # marked, the code card as sent, steps, error turns and the version set
    # each message ran under, with the thread's flags and, on a worrying
    # flag, where Leon's alert is.
    def staff_json(thread, now: Time.current)
      messages = thread.messages.includes(:turn).to_a
      flags = thread.flags.live(now).order(:id).to_a
      {
        id: thread.id,
        cohort: { id: thread.cohort_id, name: thread.cohort.name },
        learner: learner_json(thread),
        exercise: exercise_json(thread),
        started_at: thread.created_at.iso8601,
        last_message_at: thread.last_message_at.iso8601,
        learner_visible: thread.learner_visible,
        ladder_step: thread.ladder_step,
        highest_step: thread.highest_step,
        answer_request_count: thread.answer_request_count,
        flags: flags.map { |flag| flag_json(flag) },
        messages: messages.map { |message| staff_message_json(message, now) }
      }
    end

    def staff_message_json(message, now)
      expired = message.content_expired?(now)
      {
        id: message.id,
        role: message.role,
        kind: message.kind,
        visibility: message.visibility,
        staff_label: message.staff_label,
        created_at: message.created_at.iso8601,
        body: expired ? nil : message.body,
        expired: expired,
        ladder_step: message.ladder_step,
        error_turn: message.error_turn,
        turn_status: message.turn&.status,
        redacted: ConversationAccess.redacted(message),
        code_card: expired ? nil : code_card_json(message.code_card),
        version_set: VersionSet::KEYS.index_with { |key| message[key].to_s }
      }
    end

    # The student's code as it was sent: after the screen, without its
    # digest or redaction positions.
    def code_card_json(card)
      return nil unless card.is_a?(Hash)

      run = card["run"]
      {
        source: card["source"].to_s,
        files: Array(card["files"]).map { |file| { path: file["path"].to_s, content: file["content"].to_s } },
        run: run.is_a?(Hash) ? { at: run["at"], status: run["status"].to_s, output: run["output"].to_s } : nil
      }
    end

    def flag_json(flag)
      {
        id: flag.id,
        kind: flag.kind,
        message_id: flag.message_id,
        created_at: flag.created_at.iso8601,
        alert: flag.worrying? ? { state: flag.alert_state, attempts: flag.alert_attempts, last_error: flag.alert_last_error } : nil
      }
    end

    def learner_json(thread)
      { id: thread.user_id, full_name: thread.user.full_name }
    end

    def exercise_json(thread)
      block = thread.content_block
      { content_block_id: block.id, title: block.title.presence || "Exercise", lesson_id: block.lesson_id, lesson_title: block.lesson&.title.to_s }
    end

    # Plain text of what the student saw, for staff to paste into an email
    # to a family that asked: a heading, then each message the learner sees
    # with who sent it and when, in the school's time zone. Blocked,
    # malformed, discarded and suppressed replies, and any other staff-only
    # message, are never in it.
    def transcript(thread, time_zone:, now: Time.current)
      learner = thread.user.full_name
      exercise = exercise_json(thread)
      heading = [
        TRANSCRIPT_TITLE,
        "Learner: #{learner}",
        "Exercise: #{exercise[:title]}#{" (#{exercise[:lesson_title]})" if exercise[:lesson_title].present?}",
        "Started: #{transcript_time(thread.created_at, time_zone)}"
      ]
      messages = thread.learner_visible ? ConversationAccess.learner_messages(thread, now: now) : []
      entries = messages.map do |message|
        sender = message[:role] == "student" ? learner : HELPER_NAME
        "#{sender}, #{transcript_time(Time.iso8601(message[:created_at]), time_zone)}:\n#{message[:expired] ? EXPIRED_TEXT : message[:body]}"
      end
      entries = [ NO_MESSAGES_TEXT ] if entries.empty?
      "#{[ heading.join("\n"), *entries ].join("\n\n")}\n"
    end

    def transcript_time(time, time_zone)
      time.in_time_zone(time_zone).strftime("%b %-d, %Y, %-I:%M %p %Z")
    end
  end
end
