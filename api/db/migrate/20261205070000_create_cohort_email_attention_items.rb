class CreateCohortEmailAttentionItems < ActiveRecord::Migration[8.1]
  def up
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"

    create_table :cohort_email_attention_items do |t|
      t.bigint :school_id, null: false
      t.bigint :cohort_id, null: false
      t.string :dedupe_key, limit: 160, null: false
      t.string :reason_code, limit: 64, null: false
      t.bigint :schedule_revision_id
      t.bigint :occurrence_id
      t.bigint :recipient_delivery_id
      t.datetime :initial_notified_at
      t.datetime :pre_cutoff_notified_at
      t.datetime :at_cutoff_notified_at
      t.datetime :resolved_at
      t.bigint :resolved_by_id
      t.string :resolution_code, limit: 64
      t.timestamps

      t.index [ :school_id, :cohort_id, :dedupe_key ], unique: true, where: "resolved_at IS NULL",
        name: "idx_cohort_email_attention_open_dedupe"
      t.index [ :school_id, :cohort_id, :created_at ], where: "resolved_at IS NULL",
        name: "idx_cohort_email_attention_school_open"
      t.index [ :school_id, :id ],
        where: "resolved_at IS NULL AND (initial_notified_at IS NULL OR pre_cutoff_notified_at IS NULL OR at_cutoff_notified_at IS NULL)",
        name: "idx_cohort_email_attention_pending_notify"
      t.index :recipient_delivery_id, where: "recipient_delivery_id IS NOT NULL",
        name: "idx_cohort_email_attention_recipient_delivery"
      t.index :resolved_by_id, where: "resolved_by_id IS NOT NULL", name: "idx_cohort_email_attention_resolved_by"
    end

    add_foreign_key :cohort_email_attention_items, :schools, name: "fk_cohort_email_attention_school"
    add_foreign_key :cohort_email_attention_items, :cohorts, column: [ :school_id, :cohort_id ],
      primary_key: [ :school_id, :id ], on_delete: :cascade, name: "fk_cohort_email_attention_cohort_school"
    add_foreign_key :cohort_email_attention_items, :cohort_email_schedule_revisions, column: [ :school_id, :schedule_revision_id ],
      primary_key: [ :school_id, :id ], on_delete: :restrict, name: "fk_cohort_email_attention_revision_school"
    add_foreign_key :cohort_email_attention_items, :cohort_email_occurrences, column: [ :school_id, :occurrence_id ],
      primary_key: [ :school_id, :id ], on_delete: :restrict, name: "fk_cohort_email_attention_occurrence_school"
    add_foreign_key :cohort_email_attention_items, :cohort_email_recipient_deliveries, column: [ :school_id, :recipient_delivery_id ],
      primary_key: [ :school_id, :id ], on_delete: :restrict, name: "fk_cohort_email_attention_delivery_school"
    add_foreign_key :cohort_email_attention_items, :users, column: :resolved_by_id,
      on_delete: :restrict, name: "fk_cohort_email_attention_resolved_by"
  end

  def down
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"

    drop_table :cohort_email_attention_items
  end
end
