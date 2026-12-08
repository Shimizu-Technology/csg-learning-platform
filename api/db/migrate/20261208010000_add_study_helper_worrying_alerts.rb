# Worrying-message alerts for the study helper (p1.20, design note G5 and
# section 12).
#
# study_helper_flags gets the alert's delivery state, on the worrying flag
# itself, so one sender (StudyHelper::AlertDelivery) owns it: alert_state
# ('none' for every other kind; 'in_app_only', 'pending', 'delivered' or
# 'failed' for a worrying flag), the attempt count and times, a last error
# code (never text), the push outbox (the notification ids each push provider
# has been attempted for, jsonb like announcements and learner nudges) and
# when the email was accepted and the alert settled. The new columns have
# constant defaults, so PostgreSQL adds them without rewriting the table.
#
# Both CHECKs are added NOT VALID, so no scan runs under the ACCESS EXCLUSIVE
# lock; the next migration validates them under SHARE UPDATE EXCLUSIVE. Every
# existing row is kind other than 'worrying' (nothing wrote one before this)
# with alert_state 'none', so both already hold.
#
# The indexes are built in this transaction. The table is small (the helper
# is staff-only before launch), so the SHARE lock lasts a moment, and
# lock_timeout stops the migration rather than queue writes behind it.
# CREATE INDEX CONCURRENTLY would need a session-level lock_timeout, which the
# transaction-mode pooler doesn't keep.
#
# study_helper_alert_windows: the 12-hour alert limit, one row per learner and
# school, claimed by a conditional upsert. Delivery state lives on the flag,
# not here. A new, empty table, so its keys are created valid.
class AddStudyHelperWorryingAlerts < ActiveRecord::Migration[8.1]
  ALERT_STATES = %w[none in_app_only pending delivered failed].freeze

  def up
    set_timeouts

    change_table :study_helper_flags, bulk: true do |t|
      t.string :alert_state, limit: 16, null: false, default: "none"
      t.integer :alert_attempts, null: false, default: 0
      t.datetime :alert_first_attempted_at
      t.datetime :alert_next_attempt_at
      t.string :alert_last_error, limit: 64
      t.jsonb :web_push_attempted_notification_ids, null: false, default: []
      t.jsonb :expo_push_attempted_notification_ids, null: false, default: []
      t.datetime :alert_email_sent_at
      t.datetime :alert_settled_at
    end

    add_check_constraint :study_helper_flags, "alert_state IN (#{quoted(ALERT_STATES)})",
      name: "chk_study_helper_flags_alert_state", validate: false
    add_check_constraint :study_helper_flags, "(kind = 'worrying') = (alert_state <> 'none')",
      name: "chk_study_helper_flags_worrying_alert", validate: false

    # The tick's due alerts, oldest first.
    add_index :study_helper_flags, %i[alert_next_attempt_at id], where: "alert_state = 'pending'",
      name: "idx_study_helper_flags_alert_due"
    # One worrying flag per turn, and one reply flag per kept reply.
    add_index :study_helper_flags, %i[thread_id turn_id], unique: true, where: "kind = 'worrying'",
      name: "idx_study_helper_flags_worrying_turn"
    add_index :study_helper_flags, %i[thread_id kind message_id], unique: true, where: "kind = 'blocked_reply'",
      name: "idx_study_helper_flags_reply_message"

    create_table :study_helper_alert_windows do |t|
      t.bigint :school_id, null: false
      t.bigint :user_id, null: false
      t.datetime :last_claimed_at, null: false
      t.bigint :last_flag_id

      t.index %i[school_id user_id], unique: true, name: "idx_study_helper_alert_windows_learner"
      t.index :user_id, name: "idx_study_helper_alert_windows_user"
      t.index :last_claimed_at, name: "idx_study_helper_alert_windows_claimed"
      t.index :last_flag_id, where: "last_flag_id IS NOT NULL", name: "idx_study_helper_alert_windows_last_flag"
    end

    add_foreign_key :study_helper_alert_windows, :schools, name: "fk_study_helper_alert_windows_school"
    add_foreign_key :study_helper_alert_windows, :users, column: :user_id, on_delete: :cascade,
      name: "fk_study_helper_alert_windows_user"
    add_foreign_key :study_helper_alert_windows, :study_helper_flags, column: :last_flag_id, on_delete: :nullify,
      name: "fk_study_helper_alert_windows_last_flag"
  end

  def down
    set_timeouts

    drop_table :study_helper_alert_windows
    remove_index :study_helper_flags, name: "idx_study_helper_flags_reply_message"
    remove_index :study_helper_flags, name: "idx_study_helper_flags_worrying_turn"
    remove_index :study_helper_flags, name: "idx_study_helper_flags_alert_due"
    remove_check_constraint :study_helper_flags, name: "chk_study_helper_flags_worrying_alert"
    remove_check_constraint :study_helper_flags, name: "chk_study_helper_flags_alert_state"
    change_table :study_helper_flags, bulk: true do |t|
      t.remove :alert_state, :alert_attempts, :alert_first_attempted_at, :alert_next_attempt_at, :alert_last_error,
        :web_push_attempted_notification_ids, :expo_push_attempted_notification_ids, :alert_email_sent_at, :alert_settled_at
    end
  end

  private

  def quoted(values)
    values.map { |value| "'#{value}'" }.join(", ")
  end

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
