# Shared AI foundation tables for grading and study_helper (PR 1 / p1.01a).
# Additive DDL only: eight new school- and feature-scoped tables with short
# lock_timeout guards. No existing tables are rewritten.
class CreateAiFoundationTables < ActiveRecord::Migration[8.1]
  FEATURE_KEYS = %w[grading study_helper].freeze
  APPROVAL_STATUSES = %w[active revoked].freeze
  CLAIM_STATUSES = %w[reserved dispatched settled released_unsent ambiguous_hold reconciled].freeze
  THROTTLE_SCOPE_TYPES = %w[actor_minute actor_day school_minute attempt_dispatch actor_daily_quota].freeze
  THROTTLE_HOLD_STATUSES = %w[held committed released].freeze
  AUDIT_EVENT_TYPES = %w[
    approval_recorded
    approval_revoked
    budget_updated
    budget_warning_emitted
    reconciliation_applied
    stale_claim_swept
    unbilled_dispatch_released
    cost_overrun
    exclusion_set
    exclusion_cleared
    operator_purge
    config_updated
    readiness_set
    readiness_cleared
    ladder_reset
    conversation_read
    review_marked
    worrying_alert_sent
    test_cohort_set
  ].freeze

  def up
    set_timeouts

    feature_check = "feature_key IN (#{sql_list(FEATURE_KEYS)})"

    create_table :ai_feature_approvals do |t|
      t.bigint :school_id, null: false
      t.string :feature_key, limit: 32, null: false
      t.string :status, limit: 16, null: false, default: "active"
      t.string :approval_reference, limit: 160, null: false
      t.text :permitted_use, null: false
      t.string :policy_version, limit: 64, null: false
      t.date :effective_on, null: false
      t.datetime :provider_terms_verified_at
      t.text :disclosure_summary, null: false
      t.bigint :approved_by_user_id
      t.bigint :revoked_by_user_id
      t.datetime :revoked_at
      t.timestamps

      t.check_constraint feature_check, name: "chk_ai_feature_approvals_feature_key"
      t.check_constraint "status IN (#{sql_list(APPROVAL_STATUSES)})", name: "chk_ai_feature_approvals_status"
      t.check_constraint "(status = 'active' AND revoked_at IS NULL) OR (status = 'revoked' AND revoked_at IS NOT NULL)",
        name: "chk_ai_feature_approvals_revoked_at"

      t.index [ :school_id, :feature_key ], unique: true, where: "status = 'active'",
        name: "idx_ai_feature_approvals_one_active"
      t.index [ :school_id, :feature_key, :created_at ], name: "idx_ai_feature_approvals_history"
      t.index :approved_by_user_id, where: "approved_by_user_id IS NOT NULL",
        name: "idx_ai_feature_approvals_approved_by"
      t.index :revoked_by_user_id, where: "revoked_by_user_id IS NOT NULL",
        name: "idx_ai_feature_approvals_revoked_by"
    end
    add_foreign_key :ai_feature_approvals, :schools, name: "fk_ai_feature_approvals_school"
    add_foreign_key :ai_feature_approvals, :users, column: :approved_by_user_id, on_delete: :nullify,
      name: "fk_ai_feature_approvals_approved_by"
    add_foreign_key :ai_feature_approvals, :users, column: :revoked_by_user_id, on_delete: :nullify,
      name: "fk_ai_feature_approvals_revoked_by"

    create_table :ai_feature_budgets do |t|
      t.bigint :school_id, null: false
      t.string :feature_key, limit: 32, null: false
      t.bigint :monthly_limit_microdollars, null: false
      t.integer :warning_threshold_bps, null: false, default: 8000
      t.boolean :dispatch_paused, null: false, default: false
      t.datetime :dispatch_paused_at
      t.string :dispatch_pause_reason
      t.bigint :updated_by_user_id
      t.timestamps

      t.check_constraint feature_check, name: "chk_ai_feature_budgets_feature_key"
      t.check_constraint "monthly_limit_microdollars >= 0", name: "chk_ai_feature_budgets_monthly_limit_non_negative"
      t.check_constraint "warning_threshold_bps >= 0 AND warning_threshold_bps <= 10000",
        name: "chk_ai_feature_budgets_warning_threshold_bps"

      t.index [ :school_id, :feature_key ], unique: true, name: "idx_ai_feature_budgets_school_feature"
      t.index :updated_by_user_id, where: "updated_by_user_id IS NOT NULL",
        name: "idx_ai_feature_budgets_updated_by"
    end
    add_foreign_key :ai_feature_budgets, :schools, name: "fk_ai_feature_budgets_school"
    add_foreign_key :ai_feature_budgets, :users, column: :updated_by_user_id, on_delete: :nullify,
      name: "fk_ai_feature_budgets_updated_by"

    create_table :ai_spend_ledgers do |t|
      t.bigint :school_id, null: false
      t.string :feature_key, limit: 32, null: false
      t.string :billing_month, limit: 7, null: false
      t.bigint :settled_microdollars, null: false, default: 0
      t.bigint :held_microdollars, null: false, default: 0
      t.datetime :warning_emitted_at
      t.timestamps

      t.check_constraint feature_check, name: "chk_ai_spend_ledgers_feature_key"
      t.check_constraint "billing_month ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'", name: "chk_ai_spend_ledgers_billing_month"
      t.check_constraint "settled_microdollars >= 0", name: "chk_ai_spend_ledgers_settled_non_negative"
      t.check_constraint "held_microdollars >= 0", name: "chk_ai_spend_ledgers_held_non_negative"

      t.index [ :school_id, :feature_key, :billing_month ], unique: true,
        name: "idx_ai_spend_ledgers_school_feature_month"
    end
    add_foreign_key :ai_spend_ledgers, :schools, name: "fk_ai_spend_ledgers_school"

    create_table :ai_dispatch_claims do |t|
      t.bigint :school_id, null: false
      t.string :feature_key, limit: 32, null: false
      t.uuid :turn_envelope_id, null: false
      t.integer :allocation_index, limit: 2, null: false, default: 1
      t.uuid :claim_token, null: false
      t.string :billing_month, limit: 7, null: false
      t.string :status, limit: 24, null: false, default: "reserved"
      t.bigint :requester_user_id
      t.bigint :subject_user_id
      t.bigint :cohort_id
      t.string :dedupe_key, limit: 255
      t.datetime :dedupe_expires_at
      t.string :fingerprint, limit: 128
      t.string :model_id, limit: 80, null: false
      t.string :prompt_version, limit: 64, null: false
      t.string :teaching_guide_version, limit: 64
      t.string :price_schedule_version, limit: 64, null: false
      t.bigint :reserved_microdollars, null: false
      t.bigint :settled_microdollars
      t.integer :input_tokens
      t.integer :cache_write_tokens
      t.integer :cache_read_tokens
      t.integer :output_tokens
      t.string :provider_request_id, limit: 128
      t.datetime :transmitted_at
      t.datetime :settled_at
      t.bigint :reconciled_by_user_id
      t.datetime :reconciled_at
      t.text :reconciliation_note
      t.datetime :metadata_expires_at, null: false
      t.timestamps

      t.check_constraint feature_check, name: "chk_ai_dispatch_claims_feature_key"
      t.check_constraint "allocation_index IN (1, 2)", name: "chk_ai_dispatch_claims_allocation_index"
      t.check_constraint "billing_month ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'", name: "chk_ai_dispatch_claims_billing_month"
      t.check_constraint "status IN (#{sql_list(CLAIM_STATUSES)})", name: "chk_ai_dispatch_claims_status"
      t.check_constraint "reserved_microdollars >= 0", name: "chk_ai_dispatch_claims_reserved_non_negative"
      t.check_constraint "settled_microdollars IS NULL OR settled_microdollars >= 0",
        name: "chk_ai_dispatch_claims_settled_non_negative"
      t.check_constraint "input_tokens IS NULL OR input_tokens >= 0", name: "chk_ai_dispatch_claims_input_tokens"
      t.check_constraint "cache_write_tokens IS NULL OR cache_write_tokens >= 0",
        name: "chk_ai_dispatch_claims_cache_write_tokens"
      t.check_constraint "cache_read_tokens IS NULL OR cache_read_tokens >= 0",
        name: "chk_ai_dispatch_claims_cache_read_tokens"
      t.check_constraint "output_tokens IS NULL OR output_tokens >= 0", name: "chk_ai_dispatch_claims_output_tokens"

      t.index :claim_token, unique: true, name: "idx_ai_dispatch_claims_claim_token"
      t.index [ :turn_envelope_id, :allocation_index ], unique: true,
        name: "idx_ai_dispatch_claims_envelope_allocation"
      t.index [ :school_id, :feature_key, :dedupe_key ], unique: true,
        where: "status IN ('reserved', 'dispatched') AND dedupe_key IS NOT NULL",
        name: "idx_ai_dispatch_claims_active_dedupe"
      t.index [ :school_id, :feature_key, :billing_month, :status ],
        name: "idx_ai_dispatch_claims_school_feature_month_status"
      t.index :dedupe_expires_at,
        where: "status IN ('reserved', 'dispatched') AND dedupe_expires_at IS NOT NULL",
        name: "idx_ai_dispatch_claims_stale_sweep"
      t.index :metadata_expires_at, name: "idx_ai_dispatch_claims_metadata_expiry"
      t.index :requester_user_id, where: "requester_user_id IS NOT NULL",
        name: "idx_ai_dispatch_claims_requester"
      t.index :subject_user_id, where: "subject_user_id IS NOT NULL",
        name: "idx_ai_dispatch_claims_subject"
      t.index :cohort_id, where: "cohort_id IS NOT NULL",
        name: "idx_ai_dispatch_claims_cohort"
      t.index :reconciled_by_user_id, where: "reconciled_by_user_id IS NOT NULL",
        name: "idx_ai_dispatch_claims_reconciled_by"
    end
    add_foreign_key :ai_dispatch_claims, :schools, name: "fk_ai_dispatch_claims_school"
    add_foreign_key :ai_dispatch_claims, :users, column: :requester_user_id, on_delete: :nullify,
      name: "fk_ai_dispatch_claims_requester"
    add_foreign_key :ai_dispatch_claims, :users, column: :subject_user_id, on_delete: :nullify,
      name: "fk_ai_dispatch_claims_subject"
    add_foreign_key :ai_dispatch_claims, :cohorts, column: :cohort_id, on_delete: :nullify,
      name: "fk_ai_dispatch_claims_cohort"
    add_foreign_key :ai_dispatch_claims, :users, column: :reconciled_by_user_id, on_delete: :nullify,
      name: "fk_ai_dispatch_claims_reconciled_by"

    create_table :ai_throttle_buckets do |t|
      t.bigint :school_id, null: false
      t.string :feature_key, limit: 32, null: false
      t.string :scope_type, limit: 32, null: false
      t.string :scope_key, limit: 160, null: false
      t.string :window_key, limit: 64, null: false
      t.integer :committed_count, null: false, default: 0
      t.integer :held_count, null: false, default: 0
      t.datetime :expires_at, null: false
      t.timestamps

      t.check_constraint feature_check, name: "chk_ai_throttle_buckets_feature_key"
      t.check_constraint "scope_type IN (#{sql_list(THROTTLE_SCOPE_TYPES)})",
        name: "chk_ai_throttle_buckets_scope_type"
      t.check_constraint "committed_count >= 0", name: "chk_ai_throttle_buckets_committed_non_negative"
      t.check_constraint "held_count >= 0", name: "chk_ai_throttle_buckets_held_non_negative"

      t.index [ :school_id, :feature_key, :scope_type, :scope_key, :window_key ], unique: true,
        name: "idx_ai_throttle_buckets_identity"
      t.index :expires_at, name: "idx_ai_throttle_buckets_expires_at"
    end
    add_foreign_key :ai_throttle_buckets, :schools, name: "fk_ai_throttle_buckets_school"

    create_table :ai_throttle_holds do |t|
      t.bigint :school_id, null: false
      t.string :feature_key, limit: 32, null: false
      t.bigint :bucket_id, null: false
      t.uuid :hold_token, null: false
      t.string :status, limit: 16, null: false, default: "held"
      t.datetime :expires_at, null: false
      t.timestamps

      t.check_constraint feature_check, name: "chk_ai_throttle_holds_feature_key"
      t.check_constraint "status IN (#{sql_list(THROTTLE_HOLD_STATUSES)})",
        name: "chk_ai_throttle_holds_status"

      t.index :hold_token, unique: true, name: "idx_ai_throttle_holds_hold_token"
      t.index [ :bucket_id, :status, :expires_at ], name: "idx_ai_throttle_holds_bucket_status_expiry"
      t.index :expires_at, where: "status = 'held'", name: "idx_ai_throttle_holds_active_expiry"
    end
    add_foreign_key :ai_throttle_holds, :schools, name: "fk_ai_throttle_holds_school"
    add_foreign_key :ai_throttle_holds, :ai_throttle_buckets, column: :bucket_id, on_delete: :cascade,
      name: "fk_ai_throttle_holds_bucket"

    create_table :ai_learner_exclusions do |t|
      t.bigint :school_id, null: false
      t.string :feature_key, limit: 32, null: false
      t.bigint :user_id, null: false
      t.boolean :active, null: false, default: true
      t.bigint :set_by_user_id
      t.bigint :cleared_by_user_id
      t.datetime :set_at, null: false
      t.datetime :cleared_at
      t.timestamps

      t.check_constraint feature_check, name: "chk_ai_learner_exclusions_feature_key"

      t.index [ :school_id, :feature_key, :user_id ], unique: true,
        name: "idx_ai_learner_exclusions_school_feature_user"
      t.index :user_id, name: "idx_ai_learner_exclusions_user_id"
      t.index :set_by_user_id, where: "set_by_user_id IS NOT NULL",
        name: "idx_ai_learner_exclusions_set_by"
      t.index :cleared_by_user_id, where: "cleared_by_user_id IS NOT NULL",
        name: "idx_ai_learner_exclusions_cleared_by"
    end
    add_foreign_key :ai_learner_exclusions, :schools, name: "fk_ai_learner_exclusions_school"
    add_foreign_key :ai_learner_exclusions, :users, column: :user_id, on_delete: :cascade,
      name: "fk_ai_learner_exclusions_user"
    add_foreign_key :ai_learner_exclusions, :users, column: :set_by_user_id, on_delete: :nullify,
      name: "fk_ai_learner_exclusions_set_by"
    add_foreign_key :ai_learner_exclusions, :users, column: :cleared_by_user_id, on_delete: :nullify,
      name: "fk_ai_learner_exclusions_cleared_by"

    create_table :ai_audit_events do |t|
      t.bigint :school_id, null: false
      t.string :feature_key, limit: 32, null: false
      t.string :event_type, limit: 48, null: false
      t.bigint :actor_user_id
      t.bigint :subject_user_id
      t.bigint :cohort_id
      t.jsonb :payload_meta, null: false, default: {}
      t.datetime :expires_at, null: false
      t.datetime :created_at, null: false

      t.check_constraint feature_check, name: "chk_ai_audit_events_feature_key"
      t.check_constraint "event_type IN (#{sql_list(AUDIT_EVENT_TYPES)})",
        name: "chk_ai_audit_events_event_type"

      t.index [ :school_id, :feature_key, :created_at, :id ], name: "idx_ai_audit_events_school_feature_created"
      t.index [ :school_id, :feature_key, :event_type, :created_at ],
        name: "idx_ai_audit_events_school_feature_type"
      t.index :expires_at, name: "idx_ai_audit_events_expires_at"
      t.index :actor_user_id, where: "actor_user_id IS NOT NULL", name: "idx_ai_audit_events_actor"
      t.index :subject_user_id, where: "subject_user_id IS NOT NULL", name: "idx_ai_audit_events_subject"
      t.index :cohort_id, where: "cohort_id IS NOT NULL", name: "idx_ai_audit_events_cohort"
    end
    add_foreign_key :ai_audit_events, :schools, name: "fk_ai_audit_events_school"
    add_foreign_key :ai_audit_events, :users, column: :actor_user_id, on_delete: :nullify,
      name: "fk_ai_audit_events_actor"
    add_foreign_key :ai_audit_events, :users, column: :subject_user_id, on_delete: :nullify,
      name: "fk_ai_audit_events_subject"
    add_foreign_key :ai_audit_events, :cohorts, column: :cohort_id, on_delete: :nullify,
      name: "fk_ai_audit_events_cohort"
  end

  def down
    set_timeouts

    drop_table :ai_audit_events
    drop_table :ai_learner_exclusions
    drop_table :ai_throttle_holds
    drop_table :ai_throttle_buckets
    drop_table :ai_dispatch_claims
    drop_table :ai_spend_ledgers
    drop_table :ai_feature_budgets
    drop_table :ai_feature_approvals
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '5s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end

  def sql_list(values)
    values.map { |value| "'#{value}'" }.join(", ")
  end
end
