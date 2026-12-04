class CreateCohortEmailScheduleRevisions < ActiveRecord::Migration[8.1]
  def up
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"

    create_table :cohort_email_order_sequences, id: :bigint

    create_table :cohort_email_schedule_revisions do |t|
      t.bigint :school_id, null: false
      t.bigint :cohort_id, null: false
      t.integer :revision, null: false
      t.string :draft_fingerprint, limit: 64, null: false
      t.jsonb :schedule_snapshot, null: false, default: {}
      t.integer :activation_version, null: false
      t.bigint :approved_by_id
      t.datetime :approved_at, null: false
      t.bigint :approval_seq, null: false
      t.bigint :epoch_first_approval_seq, null: false
      t.datetime :superseded_at
      t.timestamps

      t.check_constraint "revision > 0", name: "chk_cohort_email_sched_rev_revision"
      t.check_constraint "approval_seq > 0", name: "chk_cohort_email_sched_rev_approval_seq"
      t.check_constraint "epoch_first_approval_seq > 0", name: "chk_cohort_email_sched_rev_epoch_first_approval_seq"

      t.index [ :school_id, :id ], unique: true, name: "idx_cohort_email_sched_rev_school_id_id"
      t.index [ :school_id, :cohort_id, :revision ], unique: true, name: "idx_cohort_email_sched_rev_cohort_rev"
      t.index [ :school_id, :cohort_id ], unique: true, where: "superseded_at IS NULL",
        name: "idx_cohort_email_sched_rev_one_active"
      t.index :approved_by_id, where: "approved_by_id IS NOT NULL", name: "idx_cohort_email_sched_rev_approved_by"
    end

    add_foreign_key :cohort_email_schedule_revisions, :schools, name: "fk_cohort_email_sched_rev_school"
    add_foreign_key :cohort_email_schedule_revisions, :cohorts, column: [ :school_id, :cohort_id ],
      primary_key: [ :school_id, :id ], on_delete: :restrict, name: "fk_cohort_email_sched_rev_cohort_school"
    add_foreign_key :cohort_email_schedule_revisions, :users, column: :approved_by_id,
      on_delete: :restrict, name: "fk_cohort_email_sched_rev_approved_by"
  end

  def down
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"

    drop_table :cohort_email_schedule_revisions
    drop_table :cohort_email_order_sequences
  end
end
