class CreateCohortEmailRecipientDeliveries < ActiveRecord::Migration[8.1]
  TERMINAL_STATES = "'accepted', 'skipped', 'failed', 'uncertain', 'cancelled', 'expired'"
  CLAIMABLE_STATES = "'planned', 'held', 'retryable_uncertain'"
  SCRUBBED_CLEAN = <<~SQL.squish
    NOT scrubbed OR (
      recipient_user_id IS NULL AND variant_key IS NULL AND reason_code IS NULL AND provider_id IS NULL
      AND school_mail_delivery_id IS NULL AND replay_body IS NULL AND dispatch_timing = '{}'::jsonb
      AND next_eligible_at IS NULL AND resolved_cutoff_at IS NULL AND queue_lease_token IS NULL
      AND queue_lease_expires_at IS NULL AND attempt_token IS NULL AND attempt_lease_expires_at IS NULL
      AND attempt_number = 0 AND NOT ever_ambiguous AND first_attempted_at IS NULL
      AND replay_deadline_at IS NULL AND settled_at IS NULL AND created_at IS NULL AND updated_at IS NULL
      AND state IN (#{TERMINAL_STATES})
    )
  SQL

  def up
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"

    create_table :cohort_email_recipient_deliveries do |t|
      t.bigint :school_id, null: false
      t.bigint :occurrence_id, null: false
      t.bigint :recipient_user_id
      t.string :recipient_key, limit: 80, null: false
      t.string :variant_key, limit: 64
      t.string :state, limit: 32, null: false
      t.string :reason_code, limit: 64
      t.datetime :next_eligible_at
      t.datetime :resolved_cutoff_at
      t.string :queue_lease_token, limit: 36
      t.datetime :queue_lease_expires_at
      t.string :attempt_token, limit: 36
      t.integer :attempt_number, null: false, default: 0
      t.datetime :attempt_lease_expires_at
      t.datetime :first_attempted_at
      t.datetime :replay_deadline_at
      t.boolean :ever_ambiguous, null: false, default: false
      t.datetime :settled_at
      t.boolean :scrubbed, null: false, default: false
      t.jsonb :dispatch_timing, null: false, default: {}
      t.string :provider_id, limit: 128
      t.bigint :school_mail_delivery_id
      t.text :replay_body
      t.timestamps null: true

      t.check_constraint "state IN (#{CLAIMABLE_STATES}, 'review_required', 'authorized', #{TERMINAL_STATES})",
        name: "chk_cohort_email_deliveries_state"
      t.check_constraint "attempt_number >= 0", name: "chk_cohort_email_deliveries_attempt_number"
      t.check_constraint "first_attempted_at IS NULL OR replay_deadline_at IS NOT NULL",
        name: "chk_cohort_email_deliveries_first_attempt_deadline"
      t.check_constraint "replay_body IS NULL OR replay_deadline_at IS NOT NULL",
        name: "chk_cohort_email_deliveries_replay_has_deadline"
      t.check_constraint "state NOT IN (#{TERMINAL_STATES}) OR replay_body IS NULL",
        name: "chk_cohort_email_deliveries_terminal_no_replay"
      t.check_constraint "scrubbed OR (created_at IS NOT NULL AND updated_at IS NOT NULL)",
        name: "chk_cohort_email_deliveries_non_scrubbed_timestamps"
      t.check_constraint SCRUBBED_CLEAN, name: "chk_cohort_email_deliveries_scrubbed_clean"

      t.index [ :school_id, :id ], unique: true, name: "idx_cohort_email_deliveries_school_id_id"
      t.index [ :school_id, :occurrence_id, :recipient_key ], unique: true, name: "idx_cohort_email_deliveries_occ_recipient"
      t.index [ :school_id, :occurrence_id, :recipient_user_id ], unique: true,
        where: "recipient_user_id IS NOT NULL", name: "idx_cohort_email_deliveries_occ_user"
      t.index [ :school_id, :resolved_cutoff_at, :next_eligible_at, :id ],
        order: { next_eligible_at: "ASC NULLS FIRST" }, where: "state IN (#{CLAIMABLE_STATES})",
        name: "idx_cohort_email_deliveries_claimable"
      t.index [ :school_id, :attempt_lease_expires_at, :id ], where: "state = 'authorized'",
        name: "idx_cohort_email_deliveries_expired_auth"
      t.index [ :school_id, :replay_deadline_at, :id ], where: "replay_body IS NOT NULL",
        name: "idx_cohort_email_deliveries_replay_deadline"
      t.index [ :school_id, :resolved_cutoff_at, :id ],
        where: "state IN (#{CLAIMABLE_STATES}, 'review_required') AND resolved_cutoff_at IS NOT NULL",
        name: "idx_cohort_email_deliveries_cutoff_expiry"
      t.index :provider_id, where: "provider_id IS NOT NULL", name: "idx_cohort_email_deliveries_provider_id"
      t.index :recipient_user_id, where: "recipient_user_id IS NOT NULL", name: "idx_cohort_email_deliveries_recipient_user"
    end

    add_foreign_key :cohort_email_recipient_deliveries, :schools, name: "fk_cohort_email_deliveries_school"
    add_foreign_key :cohort_email_recipient_deliveries, :cohort_email_occurrences, column: [ :school_id, :occurrence_id ],
      primary_key: [ :school_id, :id ], on_delete: :restrict, name: "fk_cohort_email_deliveries_occurrence_school"
    add_foreign_key :cohort_email_recipient_deliveries, :users, column: :recipient_user_id,
      on_delete: :restrict, name: "fk_cohort_email_deliveries_recipient_user"
    add_foreign_key :cohort_email_recipient_deliveries, :school_mail_deliveries,
      on_delete: :nullify, name: "fk_cohort_email_deliveries_school_mail_delivery"
  end

  def down
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"

    drop_table :cohort_email_recipient_deliveries
  end
end
