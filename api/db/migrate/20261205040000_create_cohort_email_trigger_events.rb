class CreateCohortEmailTriggerEvents < ActiveRecord::Migration[8.1]
  ONE_TIME_KINDS = "kind IN ('first_enrollment', 'purchase_fulfilled', 'first_course_open')"

  def up
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"

    create_table :cohort_email_trigger_events do |t|
      t.bigint :school_id, null: false
      t.bigint :cohort_id, null: false
      t.bigint :recipient_user_id
      t.string :recipient_key, limit: 80, null: false
      t.string :kind, limit: 40, null: false
      t.string :source_key, limit: 128, null: false
      t.datetime :occurred_at
      t.bigint :capture_seq
      t.boolean :planned, null: false, default: false
      t.integer :planned_revision
      t.string :planned_through_entry_key, limit: 80
      t.boolean :scrubbed, null: false, default: false
      t.datetime :created_at

      t.check_constraint "kind IN ('first_enrollment', 'purchase_fulfilled', 'first_course_open', 'certificate_issued')",
        name: "chk_cohort_email_triggers_kind"
      t.check_constraint "scrubbed OR (occurred_at IS NOT NULL AND capture_seq IS NOT NULL AND capture_seq > 0 AND created_at IS NOT NULL)",
        name: "chk_cohort_email_triggers_active_fields"
      t.check_constraint "NOT scrubbed OR (recipient_user_id IS NULL AND occurred_at IS NULL AND capture_seq IS NULL AND created_at IS NULL AND planned = true AND planned_revision IS NULL AND planned_through_entry_key IS NULL)",
        name: "chk_cohort_email_triggers_scrubbed_clean"

      t.index [ :school_id, :cohort_id, :recipient_key, :kind ], unique: true, where: ONE_TIME_KINDS,
        name: "idx_cohort_email_triggers_one_time"
      t.index [ :school_id, :cohort_id, :recipient_user_id, :kind ], unique: true,
        where: "recipient_user_id IS NOT NULL AND #{ONE_TIME_KINDS}", name: "idx_cohort_email_triggers_one_time_user"
      t.index [ :school_id, :cohort_id, :recipient_key, :kind, :source_key ], unique: true,
        where: "kind = 'certificate_issued'", name: "idx_cohort_email_triggers_certificate"
      t.index [ :school_id, :capture_seq, :id ], where: "planned = false AND scrubbed = false", name: "idx_cohort_email_triggers_pending"
      t.index :recipient_user_id, where: "recipient_user_id IS NOT NULL", name: "idx_cohort_email_triggers_recipient_user"
    end

    add_foreign_key :cohort_email_trigger_events, :schools, name: "fk_cohort_email_triggers_school"
    add_foreign_key :cohort_email_trigger_events, :cohorts, column: [ :school_id, :cohort_id ],
      primary_key: [ :school_id, :id ], on_delete: :restrict, name: "fk_cohort_email_triggers_cohort_school"
    add_foreign_key :cohort_email_trigger_events, :users, column: :recipient_user_id,
      on_delete: :restrict, name: "fk_cohort_email_triggers_recipient_user"
  end

  def down
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"

    drop_table :cohort_email_trigger_events
  end
end
