class CreateCohortEmailOccurrences < ActiveRecord::Migration[8.1]
  def up
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"

    create_table :cohort_email_occurrences do |t|
      t.bigint :school_id, null: false
      t.bigint :cohort_id, null: false
      t.bigint :schedule_revision_id
      t.bigint :template_version_id
      t.string :template_key, limit: 80, null: false
      t.string :sequence_entry_key, limit: 80
      t.string :occurrence_key, limit: 160, null: false
      t.string :source_kind, limit: 32, null: false
      t.string :source_key, limit: 160, null: false
      t.integer :activation_version, null: false
      t.bigint :created_by_id
      t.date :anchor_date
      t.datetime :scheduled_at
      t.datetime :expires_at
      t.bigint :initial_fanout_last_enrollment_id, null: false, default: 0
      t.datetime :initial_fanout_completed_at
      t.datetime :staff_fanout_completed_at
      t.jsonb :message_snapshot, null: false, default: {}
      t.string :state, limit: 32, null: false
      t.timestamps

      t.check_constraint "source_kind IN ('fixed_schedule', 'event_trigger', 'manual', 'announcement')",
        name: "chk_cohort_email_occurrences_source_kind"
      t.check_constraint "state IN ('planned', 'active', 'review_required', 'completed', 'expired', 'cancelled')",
        name: "chk_cohort_email_occurrences_state"

      t.index [ :school_id, :id ], unique: true, name: "idx_cohort_email_occurrences_school_id_id"
      t.index [ :school_id, :cohort_id, :template_key, :occurrence_key ], unique: true, name: "idx_cohort_email_occurrences_identity"
      t.index [ :school_id, :state, :scheduled_at, :id ], where: "state IN ('planned', 'active', 'review_required')",
        name: "idx_cohort_email_occurrences_active_scan"
      t.index :created_by_id, where: "created_by_id IS NOT NULL", name: "idx_cohort_email_occurrences_created_by"
    end

    add_foreign_key :cohort_email_occurrences, :schools, name: "fk_cohort_email_occurrences_school"
    add_foreign_key :cohort_email_occurrences, :cohorts, column: [ :school_id, :cohort_id ],
      primary_key: [ :school_id, :id ], on_delete: :restrict, name: "fk_cohort_email_occurrences_cohort_school"
    add_foreign_key :cohort_email_occurrences, :cohort_email_schedule_revisions, column: [ :school_id, :schedule_revision_id ],
      primary_key: [ :school_id, :id ], on_delete: :restrict, name: "fk_cohort_email_occurrences_revision_school"
    add_foreign_key :cohort_email_occurrences, :cohort_email_template_versions, column: [ :school_id, :template_version_id ],
      primary_key: [ :school_id, :id ], on_delete: :restrict, name: "fk_cohort_email_occurrences_template_school"
    add_foreign_key :cohort_email_occurrences, :users, column: :created_by_id,
      on_delete: :restrict, name: "fk_cohort_email_occurrences_created_by"
  end

  def down
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"

    drop_table :cohort_email_occurrences
  end
end
