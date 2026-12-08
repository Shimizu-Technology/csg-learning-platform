module StudyHelper
  # A worrying message reaching Leon (spec "Worrying messages", design note
  # G5). Both sources come here: the phrase list (WorryingCheck) before
  # anything is screened, counted or spent, and the model's worrying flag on
  # a reply, before the reply check. Either way the turn this request owns
  # ends worrying, the learner sees the fixed text (WorryingText), and
  # nothing is counted.
  #
  # Every match gives Leon a flag and an in-app notification in the same
  # transaction that saves the fixed text, so none is ever dropped. The first
  # match from a learner at a school claims the 12-hour window and also owes
  # him a push and an email (the flag starts pending, and AlertDelivery sends
  # them); a repeat inside the window is in the app only. The window is per
  # learner and school, so another learner's first match always sends.
  #
  # Leon's notification is unscoped (school_id nil), like the owner's other
  # alerts: he gets it whatever school the learner is in. It stores no
  # learner name, course or message text: the in-app list, the push and the
  # email add the learner's name and course from the live flag when they are
  # read or sent (copy), and once the flag is gone the stored text names no
  # one. Logs carry ids and error classes only.
  module WorryingAlert
    WINDOW = 12.hours
    TITLE = "Hint helper: worrying message".freeze
    STORED_BODY = "Open the conversation to see who sent it.".freeze
    # Push shows on a lock screen, so it names no learner, course or kind of
    # alert; the in-app view and the email carry the detail.
    PUSH_BODY = "A hint helper conversation needs your attention.".freeze

    Copy = Data.define(:title, :body, :path, :learner_name, :course_name)

    module_function

    # Records the match on the turn (TurnRecorder.record_worrying!) and
    # returns its flag, or nil when the turn is gone. model_reply: the reply
    # the model flagged (nil for a phrase-list match), kept staff-only; the
    # flag points at it, which is how the audit event tells the sources apart.
    # With no platform owner configured there is no one to tell in the app
    # or by push, so the ops list is told, with ids only, once the match is
    # saved; AlertDelivery keeps a pending alert open until an owner exists.
    def record!(turn:, subject:, thread_id:, outcome:, model_reply: nil)
      flag = TurnRecorder.record_worrying!(
        turn: turn, subject: subject, thread_id: thread_id, student_message: outcome.student_message,
        redactions: outcome.redactions, code_card: outcome.code_card, kept: outcome.kept, model_reply: model_reply,
        ladder_step: outcome.ladder&.step || Ladder::ASK
      )
      ops_alert!("worrying message alert has no recipient", flag_id: flag.id, school_id: flag.school_id) if flag && PlatformOwner.user.nil?
      flag
    end

    # An ids-only alert to the platform ops list (OpsAlerts) for a match Leon
    # may not have been told about. Never raises.
    def ops_alert!(subject, **ids)
      OpsAlerts.deliver(subject: "Hint helper: #{subject}", text: ids.map { |key, value| "#{key}=#{value}" }.join(" "))
    end

    # Inside the recorder's transaction: the window claim, which decides
    # whether this match owes push and email, then Leon's notification.
    def alert!(flag, school:, cohort:, user_id:, now:)
      flag.update_columns(alert_state: "pending", alert_next_attempt_at: now) if claim_window!(school_id: school.id, user_id: user_id, flag_id: flag.id, now: now)

      owner = PlatformOwner.user
      unless owner
        Rails.logger.warn("study_helper.worrying_alert_no_owner flag_id=#{flag.id}")
        return
      end
      notify!(flag, owner: owner, path: path(school: school, cohort_id: cohort.id, user_id: user_id))
    end

    # Leon's unscoped notification for the flag, inside the recorder's
    # transaction (path given) or on its own (notify_missing!).
    def notify!(flag, owner:, path:)
      Notification.create!(
        user_id: owner.id, school_id: nil, actor_id: nil, notifiable: flag, notification_type: :study_helper_alert,
        title: TITLE, body: STORED_BODY, path: path
      )
    end

    # Leon's notice for a worrying flag recorded while no owner was
    # configured, made once there is one: for a repeat in the app only as
    # much as for a flag owed push and email. It takes the school row FOR
    # SHARE first, the lock the operator purge holds FOR NO KEY UPDATE, then
    # the flag FOR UPDATE, reread under it, so a purge that committed first
    # leaves nothing to notify, one that comes later deletes the notice with
    # the flag, and two callers at once make one notice. A flag that already
    # has a notice, for any owner, gets no other; an insert another caller
    # won anyway (the unique source index) reads as that notice. Its own
    # savepoint, so a failure never aborts a caller's transaction. Returns
    # Leon's notice, or nil when there is no owner or no flag.
    def notify_missing!(flag_id, school_id:)
      owner = PlatformOwner.user
      return nil unless owner

      StudyHelperFlag.transaction(requires_new: true) do
        School.lock("FOR SHARE").find(school_id)
        flag = StudyHelperFlag.lock.find_by(id: flag_id, kind: "worrying")
        next nil unless flag

        existing = Notification.where(notifiable: flag, notification_type: :study_helper_alert)
        next existing.find_by(user_id: owner.id, school_id: nil) if existing.exists?

        thread = flag.thread
        notify!(flag, owner: owner, path: path(school: thread.school, cohort_id: thread.cohort_id, user_id: thread.user_id))
      end
    rescue ActiveRecord::RecordNotUnique
      Notification.find_by(notifiable_type: "StudyHelperFlag", notifiable_id: flag_id, notification_type: :study_helper_alert,
        user_id: owner.id, school_id: nil)
    end

    # One atomic statement, safe under concurrency: a row is returned only
    # when the learner had no window at this school or its last claim is at
    # least WINDOW old. A second match waiting on the first's row lock
    # re-reads the claim it committed and returns nothing.
    def claim_window!(school_id:, user_id:, flag_id:, now:)
      sql = ActiveRecord::Base.sanitize_sql_array([ <<~SQL.squish, school_id, user_id, now, flag_id, now - WINDOW ])
        INSERT INTO study_helper_alert_windows (school_id, user_id, last_claimed_at, last_flag_id)
        VALUES (?, ?, ?, ?)
        ON CONFLICT (school_id, user_id) DO UPDATE
          SET last_claimed_at = EXCLUDED.last_claimed_at, last_flag_id = EXCLUDED.last_flag_id
          WHERE study_helper_alert_windows.last_claimed_at <= ?
        RETURNING id
      SQL
      StudyHelperAlertWindow.connection.exec_query(sql, "StudyHelperAlertWindow Claim").rows.any?
    end

    # The learner's support tab in their cohort, at their school. Ids only.
    def path(school:, cohort_id:, user_id:)
      "/admin/cohorts/#{cohort_id}/students/#{user_id}/support?#{{ school_slug: school.slug }.to_query}"
    end

    # The copy Leon sees, built from the live flag: the learner's name and
    # course, never what they wrote. Nil once the flag's thread is gone.
    def copy(flag)
      thread = flag&.thread
      return nil unless thread

      learner = thread.user.full_name.presence || "A learner"
      course = thread.cohort.curriculum&.name.presence || thread.cohort.name
      Copy.new(
        title: TITLE, body: "#{learner} in #{course}. Open the conversation.",
        path: path(school: thread.school, cohort_id: thread.cohort_id, user_id: thread.user_id),
        learner_name: learner, course_name: course
      )
    end

    # What a push says: the product's name and a line that names no one. The
    # path still opens the conversation's Support view.
    def push_copy(flag)
      thread = flag&.thread
      return nil unless thread

      Copy.new(
        title: SchoolBrand.current.product_name, body: PUSH_BODY,
        path: path(school: thread.school, cohort_id: thread.cohort_id, user_id: thread.user_id), learner_name: nil, course_name: nil
      )
    end

    # Sends the alert now, if this match owes one. The learner's answer never
    # waits on the outcome: a failure is logged with ids only and leaves the
    # flag pending for the scheduled tick.
    def deliver(flag)
      return unless flag&.alert_state == "pending"

      AlertDelivery.run(flag.id)
    rescue StandardError => e
      Rails.logger.warn("study_helper.worrying_alert_delivery_failed flag_id=#{flag.id} error=#{e.class.name}")
    end
  end
end
