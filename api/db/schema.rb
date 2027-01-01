# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2027_01_01_010000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "btree_gist"
  enable_extension "pg_catalog.plpgsql"

  create_table "activity_events", force: :cascade do |t|
    t.bigint "actor_id", null: false
    t.bigint "agent_posting_token_id"
    t.bigint "cohort_id"
    t.datetime "created_at", null: false
    t.string "event_type", limit: 48, null: false
    t.string "evidence", limit: 32, default: "server_record", null: false
    t.bigint "record_id"
    t.string "record_type", limit: 32
    t.bigint "subject_user_id", null: false
    t.index ["actor_id", "created_at", "id"], name: "index_activity_events_on_actor_and_time"
    t.index ["actor_id"], name: "index_activity_events_on_actor_id"
    t.index ["agent_posting_token_id"], name: "idx_activity_events_on_agent_posting_token", where: "(agent_posting_token_id IS NOT NULL)"
    t.index ["cohort_id", "created_at", "id"], name: "index_activity_events_on_cohort_and_time"
    t.index ["cohort_id"], name: "index_activity_events_on_cohort_id"
    t.index ["subject_user_id", "cohort_id", "created_at"], name: "index_activity_events_on_learner_activity", where: "((actor_id = subject_user_id) AND ((event_type)::text <> ALL (ARRAY[('account_signed_in'::character varying)::text, ('submission_graded'::character varying)::text])))"
    t.index ["subject_user_id", "created_at", "id"], name: "index_activity_events_on_subject_and_time", order: { created_at: :desc, id: :desc }
    t.index ["subject_user_id"], name: "index_activity_events_on_subject_user_id"
  end

  create_table "agent_posting_tokens", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "name", limit: 60, null: false
    t.string "token_digest", null: false
    t.string "scope", limit: 40, default: "messages:write", null: false
    t.datetime "expires_at"
    t.datetime "last_used_at"
    t.datetime "revoked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.string "scopes", default: ["messages:write"], null: false, array: true
    t.index ["school_id", "id", "user_id"], name: "idx_agent_posting_tokens_school_id_id_user_id", unique: true
    t.index ["school_id", "user_id"], name: "idx_agent_posting_tokens_school_id_user_id"
    t.index ["token_digest"], name: "index_agent_posting_tokens_on_token_digest", unique: true
    t.index ["user_id"], name: "index_agent_posting_tokens_on_user_id"
    t.check_constraint "cardinality(scopes) >= 1 AND scopes <@ ARRAY['read'::character varying, 'messages:write'::character varying, 'grading:write'::character varying]", name: "agent_posting_tokens_scopes_valid"
    t.check_constraint "scope::text = ANY (ARRAY['read'::character varying, 'messages:write'::character varying, 'grading:write'::character varying, 'read messages:write'::character varying, 'read grading:write'::character varying, 'messages:write grading:write'::character varying, 'read messages:write grading:write'::character varying]::text[])", name: "agent_posting_tokens_scope_valid"
  end

  create_table "ai_audit_events", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.string "feature_key", limit: 32, null: false
    t.string "event_type", limit: 48, null: false
    t.bigint "actor_user_id"
    t.bigint "subject_user_id"
    t.bigint "cohort_id"
    t.jsonb "payload_meta", default: {}, null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.index ["actor_user_id"], name: "idx_ai_audit_events_actor", where: "(actor_user_id IS NOT NULL)"
    t.index ["cohort_id"], name: "idx_ai_audit_events_cohort", where: "(cohort_id IS NOT NULL)"
    t.index ["expires_at"], name: "idx_ai_audit_events_expires_at"
    t.index ["school_id", "feature_key", "created_at", "id"], name: "idx_ai_audit_events_school_feature_created"
    t.index ["school_id", "feature_key", "event_type", "created_at"], name: "idx_ai_audit_events_school_feature_type"
    t.index ["subject_user_id"], name: "idx_ai_audit_events_subject", where: "(subject_user_id IS NOT NULL)"
    t.check_constraint "event_type::text = ANY (ARRAY['approval_recorded'::character varying, 'approval_revoked'::character varying, 'budget_updated'::character varying, 'budget_warning_emitted'::character varying, 'reconciliation_applied'::character varying, 'stale_claim_swept'::character varying, 'unbilled_dispatch_released'::character varying, 'cost_overrun'::character varying, 'exclusion_set'::character varying, 'exclusion_cleared'::character varying, 'operator_purge'::character varying, 'config_updated'::character varying, 'readiness_set'::character varying, 'readiness_cleared'::character varying, 'ladder_reset'::character varying, 'conversation_read'::character varying, 'review_marked'::character varying, 'worrying_alert_sent'::character varying, 'test_cohort_set'::character varying]::text[])", name: "chk_ai_audit_events_event_type"
    t.check_constraint "feature_key::text = ANY (ARRAY['grading'::character varying, 'study_helper'::character varying]::text[])", name: "chk_ai_audit_events_feature_key"
  end

  create_table "ai_dispatch_claims", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.string "feature_key", limit: 32, null: false
    t.uuid "turn_envelope_id", null: false
    t.integer "allocation_index", limit: 2, default: 1, null: false
    t.uuid "claim_token", null: false
    t.string "billing_month", limit: 7, null: false
    t.string "status", limit: 24, default: "reserved", null: false
    t.bigint "requester_user_id"
    t.bigint "subject_user_id"
    t.bigint "cohort_id"
    t.string "dedupe_key", limit: 255
    t.datetime "dedupe_expires_at"
    t.string "fingerprint", limit: 128
    t.string "model_id", limit: 80, null: false
    t.string "prompt_version", limit: 64, null: false
    t.string "teaching_guide_version", limit: 64
    t.string "price_schedule_version", limit: 64, null: false
    t.bigint "reserved_microdollars", null: false
    t.bigint "settled_microdollars"
    t.integer "input_tokens"
    t.integer "cache_write_tokens"
    t.integer "cache_read_tokens"
    t.integer "output_tokens"
    t.string "provider_request_id", limit: 128
    t.datetime "transmitted_at"
    t.datetime "settled_at"
    t.bigint "reconciled_by_user_id"
    t.datetime "reconciled_at"
    t.text "reconciliation_note"
    t.datetime "metadata_expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["claim_token"], name: "idx_ai_dispatch_claims_claim_token", unique: true
    t.index ["cohort_id"], name: "idx_ai_dispatch_claims_cohort", where: "(cohort_id IS NOT NULL)"
    t.index ["dedupe_expires_at"], name: "idx_ai_dispatch_claims_stale_sweep", where: "(((status)::text = ANY ((ARRAY['reserved'::character varying, 'dispatched'::character varying])::text[])) AND (dedupe_expires_at IS NOT NULL))"
    t.index ["metadata_expires_at"], name: "idx_ai_dispatch_claims_metadata_expiry"
    t.index ["reconciled_by_user_id"], name: "idx_ai_dispatch_claims_reconciled_by", where: "(reconciled_by_user_id IS NOT NULL)"
    t.index ["requester_user_id"], name: "idx_ai_dispatch_claims_requester", where: "(requester_user_id IS NOT NULL)"
    t.index ["school_id", "feature_key", "billing_month", "status"], name: "idx_ai_dispatch_claims_school_feature_month_status"
    t.index ["school_id", "feature_key", "dedupe_key"], name: "idx_ai_dispatch_claims_active_dedupe", unique: true, where: "(((status)::text = ANY ((ARRAY['reserved'::character varying, 'dispatched'::character varying])::text[])) AND (dedupe_key IS NOT NULL))"
    t.index ["subject_user_id"], name: "idx_ai_dispatch_claims_subject", where: "(subject_user_id IS NOT NULL)"
    t.index ["turn_envelope_id", "allocation_index"], name: "idx_ai_dispatch_claims_envelope_allocation", unique: true
    t.check_constraint "allocation_index = ANY (ARRAY[1, 2])", name: "chk_ai_dispatch_claims_allocation_index"
    t.check_constraint "billing_month::text ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'::text", name: "chk_ai_dispatch_claims_billing_month"
    t.check_constraint "cache_read_tokens IS NULL OR cache_read_tokens >= 0", name: "chk_ai_dispatch_claims_cache_read_tokens"
    t.check_constraint "cache_write_tokens IS NULL OR cache_write_tokens >= 0", name: "chk_ai_dispatch_claims_cache_write_tokens"
    t.check_constraint "feature_key::text = ANY (ARRAY['grading'::character varying, 'study_helper'::character varying]::text[])", name: "chk_ai_dispatch_claims_feature_key"
    t.check_constraint "input_tokens IS NULL OR input_tokens >= 0", name: "chk_ai_dispatch_claims_input_tokens"
    t.check_constraint "output_tokens IS NULL OR output_tokens >= 0", name: "chk_ai_dispatch_claims_output_tokens"
    t.check_constraint "reserved_microdollars >= 0", name: "chk_ai_dispatch_claims_reserved_non_negative"
    t.check_constraint "settled_microdollars IS NULL OR settled_microdollars >= 0", name: "chk_ai_dispatch_claims_settled_non_negative"
    t.check_constraint "status::text = ANY (ARRAY['reserved'::character varying, 'dispatched'::character varying, 'settled'::character varying, 'released_unsent'::character varying, 'ambiguous_hold'::character varying, 'reconciled'::character varying]::text[])", name: "chk_ai_dispatch_claims_status"
  end

  create_table "ai_feature_approvals", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.string "feature_key", limit: 32, null: false
    t.string "status", limit: 16, default: "active", null: false
    t.string "approval_reference", limit: 160, null: false
    t.text "permitted_use", null: false
    t.string "policy_version", limit: 64, null: false
    t.date "effective_on", null: false
    t.datetime "provider_terms_verified_at"
    t.text "disclosure_summary", null: false
    t.bigint "approved_by_user_id"
    t.bigint "revoked_by_user_id"
    t.datetime "revoked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["approved_by_user_id"], name: "idx_ai_feature_approvals_approved_by", where: "(approved_by_user_id IS NOT NULL)"
    t.index ["revoked_by_user_id"], name: "idx_ai_feature_approvals_revoked_by", where: "(revoked_by_user_id IS NOT NULL)"
    t.index ["school_id", "feature_key", "created_at"], name: "idx_ai_feature_approvals_history"
    t.index ["school_id", "feature_key"], name: "idx_ai_feature_approvals_one_active", unique: true, where: "((status)::text = 'active'::text)"
    t.check_constraint "feature_key::text = ANY (ARRAY['grading'::character varying, 'study_helper'::character varying]::text[])", name: "chk_ai_feature_approvals_feature_key"
    t.check_constraint "status::text = 'active'::text AND revoked_at IS NULL OR status::text = 'revoked'::text AND revoked_at IS NOT NULL", name: "chk_ai_feature_approvals_revoked_at"
    t.check_constraint "status::text = ANY (ARRAY['active'::character varying, 'revoked'::character varying]::text[])", name: "chk_ai_feature_approvals_status"
  end

  create_table "ai_feature_budgets", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.string "feature_key", limit: 32, null: false
    t.bigint "monthly_limit_microdollars", null: false
    t.integer "warning_threshold_bps", default: 8000, null: false
    t.boolean "dispatch_paused", default: false, null: false
    t.datetime "dispatch_paused_at"
    t.string "dispatch_pause_reason"
    t.bigint "updated_by_user_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["school_id", "feature_key"], name: "idx_ai_feature_budgets_school_feature", unique: true
    t.index ["updated_by_user_id"], name: "idx_ai_feature_budgets_updated_by", where: "(updated_by_user_id IS NOT NULL)"
    t.check_constraint "feature_key::text = ANY (ARRAY['grading'::character varying, 'study_helper'::character varying]::text[])", name: "chk_ai_feature_budgets_feature_key"
    t.check_constraint "monthly_limit_microdollars >= 0", name: "chk_ai_feature_budgets_monthly_limit_non_negative"
    t.check_constraint "warning_threshold_bps >= 0 AND warning_threshold_bps <= 10000", name: "chk_ai_feature_budgets_warning_threshold_bps"
  end

  create_table "ai_grading_decision_events", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "cohort_id"
    t.bigint "submission_id"
    t.bigint "learner_user_id"
    t.bigint "actor_user_id"
    t.bigint "ai_grading_suggestion_id"
    t.integer "attempt_number", null: false
    t.string "grade_disposition", limit: 24, null: false
    t.string "feedback_disposition", limit: 24, null: false
    t.jsonb "metadata", default: {}, null: false
    t.datetime "metadata_expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_user_id"], name: "idx_ai_grading_decision_events_actor", where: "(actor_user_id IS NOT NULL)"
    t.index ["ai_grading_suggestion_id"], name: "idx_ai_grading_decision_events_suggestion", where: "(ai_grading_suggestion_id IS NOT NULL)"
    t.index ["cohort_id"], name: "idx_ai_grading_decision_events_cohort", where: "(cohort_id IS NOT NULL)"
    t.index ["metadata_expires_at"], name: "idx_ai_grading_decision_events_metadata_expires_at"
    t.index ["school_id", "learner_user_id"], name: "idx_ai_grading_decision_events_school_learner"
    t.index ["school_id", "submission_id"], name: "idx_ai_grading_decision_events_school_submission"
    t.check_constraint "attempt_number >= 1", name: "chk_ai_grading_decision_events_attempt_number"
    t.check_constraint "feedback_disposition::text = ANY (ARRAY['adopted'::character varying, 'edited'::character varying, 'overridden'::character varying, 'dismissed'::character varying, 'unused'::character varying]::text[])", name: "chk_ai_grading_decision_events_feedback_disposition"
    t.check_constraint "grade_disposition::text = ANY (ARRAY['adopted'::character varying, 'edited'::character varying, 'overridden'::character varying, 'dismissed'::character varying, 'unused'::character varying]::text[])", name: "chk_ai_grading_decision_events_grade_disposition"
    t.check_constraint "jsonb_typeof(metadata) = 'object'::text", name: "chk_ai_grading_decision_events_metadata_object"
  end

  create_table "ai_grading_exercise_configs", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "pilot_cohort_id"
    t.jsonb "approved_exercise_ids", default: [], null: false
    t.jsonb "criterion_overrides", default: {}, null: false
    t.integer "config_version", default: 1, null: false
    t.string "gate_decision_ref", limit: 160
    t.bigint "updated_by_user_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["pilot_cohort_id"], name: "idx_ai_grading_exercise_configs_pilot_cohort", where: "(pilot_cohort_id IS NOT NULL)"
    t.index ["school_id"], name: "idx_ai_grading_exercise_configs_school", unique: true
    t.index ["updated_by_user_id"], name: "idx_ai_grading_exercise_configs_updated_by", where: "(updated_by_user_id IS NOT NULL)"
    t.check_constraint "config_version >= 1", name: "chk_ai_grading_exercise_configs_version"
    t.check_constraint "jsonb_typeof(approved_exercise_ids) = 'array'::text", name: "chk_ai_grading_exercise_configs_approved_ids_array"
    t.check_constraint "jsonb_typeof(criterion_overrides) = 'object'::text", name: "chk_ai_grading_exercise_configs_overrides_object"
  end

  create_table "ai_grading_suggestions", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "cohort_id"
    t.bigint "submission_id"
    t.bigint "learner_user_id"
    t.bigint "requested_by_user_id"
    t.bigint "ai_dispatch_claim_id"
    t.integer "attempt_number", default: 1, null: false
    t.string "status", limit: 32, null: false
    t.string "safe_reason", limit: 120
    t.string "input_fingerprint", limit: 128, null: false
    t.integer "exercise_config_version", default: 1, null: false
    t.string "model", limit: 80
    t.string "prompt_version", limit: 64
    t.string "teaching_guide_version", limit: 64
    t.string "price_schedule_version", limit: 64
    t.string "provider_request_id", limit: 128
    t.jsonb "evidence_segments", default: [], null: false
    t.text "attested_excerpt"
    t.datetime "attested_excerpt_confirmed_at"
    t.jsonb "validated_claims", default: [], null: false
    t.jsonb "criterion_ratings", default: [], null: false
    t.string "recommended_grade", limit: 16
    t.text "draft_feedback"
    t.jsonb "validation_outcome", default: {}, null: false
    t.datetime "content_expires_at", null: false
    t.datetime "content_purged_at"
    t.datetime "metadata_expires_at", null: false
    t.datetime "suppressed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ai_dispatch_claim_id"], name: "idx_ai_grading_suggestions_dispatch_claim"
    t.index ["content_expires_at"], name: "idx_ai_grading_suggestions_content_expires_at"
    t.index ["metadata_expires_at"], name: "idx_ai_grading_suggestions_metadata_expires_at"
    t.index ["requested_by_user_id"], name: "idx_ai_grading_suggestions_requested_by", where: "(requested_by_user_id IS NOT NULL)"
    t.index ["school_id", "cohort_id"], name: "idx_ai_grading_suggestions_school_cohort"
    t.index ["school_id", "learner_user_id"], name: "idx_ai_grading_suggestions_school_learner"
    t.index ["school_id", "submission_id", "attempt_number"], name: "idx_ai_grading_suggestions_school_submission_attempt"
    t.index ["submission_id"], name: "idx_ai_grading_suggestions_submission", where: "(submission_id IS NOT NULL)"
    t.check_constraint "attempt_number >= 1", name: "chk_ai_grading_suggestions_attempt_number"
    t.check_constraint "char_length(status::text) > 0", name: "chk_ai_grading_suggestions_status_present"
    t.check_constraint "exercise_config_version >= 1", name: "chk_ai_grading_suggestions_config_version"
    t.check_constraint "jsonb_typeof(criterion_ratings) = 'array'::text", name: "chk_ai_grading_suggestions_criterion_ratings_array"
    t.check_constraint "jsonb_typeof(evidence_segments) = 'array'::text", name: "chk_ai_grading_suggestions_evidence_segments_array"
    t.check_constraint "jsonb_typeof(validated_claims) = 'array'::text", name: "chk_ai_grading_suggestions_validated_claims_array"
    t.check_constraint "jsonb_typeof(validation_outcome) = 'object'::text", name: "chk_ai_grading_suggestions_validation_outcome_object"
  end

  create_table "ai_learner_exclusions", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.string "feature_key", limit: 32, null: false
    t.bigint "user_id", null: false
    t.boolean "active", default: true, null: false
    t.bigint "set_by_user_id"
    t.bigint "cleared_by_user_id"
    t.datetime "set_at", null: false
    t.datetime "cleared_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cleared_by_user_id"], name: "idx_ai_learner_exclusions_cleared_by", where: "(cleared_by_user_id IS NOT NULL)"
    t.index ["school_id", "feature_key", "user_id"], name: "idx_ai_learner_exclusions_school_feature_user", unique: true
    t.index ["set_by_user_id"], name: "idx_ai_learner_exclusions_set_by", where: "(set_by_user_id IS NOT NULL)"
    t.index ["user_id"], name: "idx_ai_learner_exclusions_user_id"
    t.check_constraint "feature_key::text = ANY (ARRAY['grading'::character varying, 'study_helper'::character varying]::text[])", name: "chk_ai_learner_exclusions_feature_key"
  end

  create_table "ai_spend_ledgers", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.string "feature_key", limit: 32, null: false
    t.string "billing_month", limit: 7, null: false
    t.bigint "settled_microdollars", default: 0, null: false
    t.bigint "held_microdollars", default: 0, null: false
    t.datetime "warning_emitted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["school_id", "feature_key", "billing_month"], name: "idx_ai_spend_ledgers_school_feature_month", unique: true
    t.check_constraint "billing_month::text ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'::text", name: "chk_ai_spend_ledgers_billing_month"
    t.check_constraint "feature_key::text = ANY (ARRAY['grading'::character varying, 'study_helper'::character varying]::text[])", name: "chk_ai_spend_ledgers_feature_key"
    t.check_constraint "held_microdollars >= 0", name: "chk_ai_spend_ledgers_held_non_negative"
    t.check_constraint "settled_microdollars >= 0", name: "chk_ai_spend_ledgers_settled_non_negative"
  end

  create_table "ai_throttle_buckets", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.string "feature_key", limit: 32, null: false
    t.string "scope_type", limit: 32, null: false
    t.string "scope_key", limit: 160, null: false
    t.string "window_key", limit: 64, null: false
    t.integer "committed_count", default: 0, null: false
    t.integer "held_count", default: 0, null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["expires_at"], name: "idx_ai_throttle_buckets_expires_at"
    t.index ["school_id", "feature_key", "scope_type", "scope_key", "window_key"], name: "idx_ai_throttle_buckets_identity", unique: true
    t.check_constraint "committed_count >= 0", name: "chk_ai_throttle_buckets_committed_non_negative"
    t.check_constraint "feature_key::text = ANY (ARRAY['grading'::character varying, 'study_helper'::character varying]::text[])", name: "chk_ai_throttle_buckets_feature_key"
    t.check_constraint "held_count >= 0", name: "chk_ai_throttle_buckets_held_non_negative"
    t.check_constraint "scope_type::text = ANY (ARRAY['actor_minute'::character varying, 'actor_day'::character varying, 'school_minute'::character varying, 'attempt_dispatch'::character varying, 'actor_daily_quota'::character varying]::text[])", name: "chk_ai_throttle_buckets_scope_type"
  end

  create_table "ai_throttle_holds", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.string "feature_key", limit: 32, null: false
    t.bigint "bucket_id", null: false
    t.uuid "hold_token", null: false
    t.string "status", limit: 16, default: "held", null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["bucket_id", "status", "expires_at"], name: "idx_ai_throttle_holds_bucket_status_expiry"
    t.index ["expires_at"], name: "idx_ai_throttle_holds_active_expiry", where: "((status)::text = 'held'::text)"
    t.index ["hold_token"], name: "idx_ai_throttle_holds_hold_token", unique: true
    t.check_constraint "feature_key::text = ANY (ARRAY['grading'::character varying, 'study_helper'::character varying]::text[])", name: "chk_ai_throttle_holds_feature_key"
    t.check_constraint "status::text = ANY (ARRAY['held'::character varying, 'committed'::character varying, 'released'::character varying]::text[])", name: "chk_ai_throttle_holds_status"
  end

  create_table "announcements", force: :cascade do |t|
    t.datetime "archived_at"
    t.integer "audience", default: 0, null: false
    t.bigint "author_id", null: false
    t.text "body", null: false
    t.string "client_request_id", limit: 64
    t.bigint "cohort_id"
    t.datetime "created_at", null: false
    t.datetime "edited_at"
    t.bigint "edited_by_id"
    t.jsonb "expo_push_attempted_notification_ids", default: [], null: false
    t.boolean "pinned", default: false, null: false
    t.datetime "published_at"
    t.datetime "push_requested_at"
    t.datetime "push_settled_at"
    t.bigint "scheduled_by_id"
    t.datetime "scheduled_for"
    t.boolean "scheduled_send_push", default: false, null: false
    t.integer "status", default: 1, null: false
    t.string "title", null: false
    t.datetime "updated_at", null: false
    t.jsonb "web_push_attempted_notification_ids", default: [], null: false
    t.string "schedule_failure"
    t.datetime "fanout_requested_at"
    t.datetime "fanout_settled_at"
    t.jsonb "fanout_recipient_ids", default: [], null: false
    t.bigint "fanout_cursor", default: 0, null: false
    t.bigint "school_id"
    t.jsonb "cohort_email_options", default: {}, null: false
    t.index "to_tsvector('simple'::regconfig, (((COALESCE(title, ''::character varying))::text || ' '::text) || COALESCE(body, ''::text)))", name: "index_announcements_search_document", using: :gin
    t.index ["audience", "cohort_id"], name: "index_announcements_on_audience_and_cohort_id"
    t.index ["author_id", "client_request_id"], name: "idx_announcements_legacy_author_client_request", unique: true, where: "((school_id IS NULL) AND (client_request_id IS NOT NULL))"
    t.index ["author_id"], name: "index_announcements_on_author_id"
    t.index ["cohort_email_options"], name: "idx_announcements_cohort_email_options", opclass: :jsonb_path_ops, where: "(cohort_email_options <> '{}'::jsonb)", using: :gin
    t.index ["cohort_id"], name: "index_announcements_on_cohort_id"
    t.index ["fanout_requested_at"], name: "index_announcements_on_fanout_pending", where: "((fanout_requested_at IS NOT NULL) AND (fanout_settled_at IS NULL))"
    t.index ["push_requested_at"], name: "index_announcements_on_push_pending", where: "((push_requested_at IS NOT NULL) AND (push_settled_at IS NULL))"
    t.index ["scheduled_for"], name: "index_announcements_on_scheduled_for_due", where: "((status = 0) AND (scheduled_for IS NOT NULL))"
    t.index ["school_id", "author_id", "client_request_id"], name: "idx_announcements_school_id_author_client_request", unique: true, where: "((school_id IS NOT NULL) AND (client_request_id IS NOT NULL))"
    t.index ["school_id", "id"], name: "idx_announcements_school_id_id", unique: true
    t.index ["school_id", "status", "published_at"], name: "idx_announcements_school_id_status_published_at"
    t.index ["status", "published_at"], name: "index_announcements_on_status_and_published_at"
    t.check_constraint "jsonb_typeof(cohort_email_options) = 'object'::text", name: "chk_announcements_cohort_email_options_object"
  end

  add_check_constraint "announcements", "audience = 0 AND cohort_id IS NOT NULL OR (audience = ANY (ARRAY[1, 2])) AND cohort_id IS NULL", name: "announcements_audience_shape", validate: false

  create_table "attendance_records", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "cohort_id", null: false
    t.bigint "office_hour_id", null: false
    t.bigint "enrollment_id", null: false
    t.bigint "user_id", null: false
    t.datetime "occurrence_starts_at", null: false
    t.integer "status", null: false
    t.string "note", limit: 280
    t.bigint "marked_by_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["office_hour_id", "occurrence_starts_at", "enrollment_id"], name: "idx_attendance_occurrence_enrollment", unique: true
    t.index ["school_id", "cohort_id", "enrollment_id", "status"], name: "idx_attendance_school_cohort_enrollment_status"
    t.check_constraint "status >= 0 AND status <= 3", name: "attendance_records_status"
  end

  create_table "auth_sessions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "session_digest", limit: 64, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["user_id", "session_digest"], name: "index_auth_sessions_on_user_id_and_session_digest", unique: true
    t.index ["user_id"], name: "index_auth_sessions_on_user_id"
  end

  create_table "authoring_clones", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "client_request_id", null: false
    t.string "fingerprint", null: false
    t.string "record_type", null: false
    t.bigint "record_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "definition_map", default: {}, null: false
    t.bigint "school_id"
    t.index ["school_id", "user_id", "client_request_id"], name: "idx_authoring_clones_school_id_user_id_client_request_id", unique: true, where: "(school_id IS NOT NULL)"
    t.index ["user_id", "client_request_id"], name: "idx_authoring_clones_legacy_user_request", unique: true, where: "(school_id IS NULL)"
  end

  create_table "cable_token_nonces", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "expires_at", null: false
    t.string "nonce", null: false
    t.datetime "updated_at", null: false
    t.datetime "used_at"
    t.bigint "user_id", null: false
    t.bigint "school_id"
    t.index ["expires_at"], name: "index_cable_token_nonces_on_expires_at"
    t.index ["nonce"], name: "index_cable_token_nonces_on_nonce", unique: true
    t.index ["school_id", "user_id"], name: "idx_cable_token_nonces_school_id_user_id"
    t.index ["user_id"], name: "index_cable_token_nonces_on_user_id"
  end

  create_table "calendar_subscriptions", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "user_id", null: false
    t.bigint "cohort_id"
    t.string "token_digest", limit: 64, null: false
    t.datetime "revoked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["school_id", "cohort_id"], name: "idx_calendar_subscriptions_school_cohort"
    t.index ["school_id", "user_id", "cohort_id"], name: "idx_calendar_subscriptions_active_staff", unique: true, where: "((revoked_at IS NULL) AND (cohort_id IS NOT NULL))"
    t.index ["school_id", "user_id"], name: "idx_calendar_subscriptions_active_learner", unique: true, where: "((revoked_at IS NULL) AND (cohort_id IS NULL))"
    t.index ["token_digest"], name: "index_calendar_subscriptions_on_token_digest", unique: true
    t.index ["user_id"], name: "index_calendar_subscriptions_on_user_id"
    t.check_constraint "token_digest::text ~ '^[0-9a-f]{64}$'::text", name: "calendar_subscriptions_sha256_digest"
  end

  create_table "certificates", force: :cascade do |t|
    t.bigint "enrollment_id", null: false
    t.string "code", null: false
    t.string "holder_name", null: false
    t.string "course_title", null: false
    t.string "issuer_name", null: false
    t.integer "wording_version", default: 1, null: false
    t.datetime "issued_at", null: false
    t.bigint "issued_by_id"
    t.text "issuance_reason"
    t.datetime "revoked_at"
    t.bigint "revoked_by_id"
    t.text "revocation_reason"
    t.index ["code"], name: "index_certificates_on_code", unique: true
    t.index ["enrollment_id"], name: "index_certificates_on_active_enrollment_id", unique: true, where: "(revoked_at IS NULL)"
    t.index ["enrollment_id"], name: "index_certificates_on_enrollment_id"
  end

  create_table "channel_read_states", force: :cascade do |t|
    t.bigint "channel_id", null: false
    t.datetime "created_at", null: false
    t.datetime "last_read_at"
    t.bigint "last_read_message_id"
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.bigint "school_id"
    t.index ["channel_id"], name: "index_channel_read_states_on_channel_id"
    t.index ["last_read_message_id"], name: "index_channel_read_states_on_last_read_message_id"
    t.index ["school_id", "channel_id"], name: "idx_channel_read_states_school_id_channel_id"
    t.index ["user_id", "channel_id"], name: "index_channel_read_states_on_user_id_and_channel_id", unique: true
    t.index ["user_id"], name: "index_channel_read_states_on_user_id"
  end

  create_table "channels", force: :cascade do |t|
    t.bigint "cohort_id"
    t.datetime "created_at", null: false
    t.text "description"
    t.string "name", null: false
    t.integer "position", default: 0, null: false
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.integer "visibility", default: 0, null: false
    t.bigint "workspace_id", null: false
    t.bigint "school_id"
    t.virtual "legacy_workspace_key", type: :boolean, as: "\nCASE\n    WHEN (school_id IS NULL) THEN true\n    ELSE NULL::boolean\nEND", stored: true
    t.index "to_tsvector('simple'::regconfig, (((COALESCE(name, ''::character varying))::text || ' '::text) || COALESCE(description, ''::text)))", name: "index_channels_search_document", using: :gin
    t.index ["cohort_id"], name: "index_channels_on_cohort_id"
    t.index ["school_id", "id"], name: "idx_channels_school_id_id", unique: true
    t.index ["school_id", "workspace_id"], name: "idx_channels_school_id_workspace_id"
    t.index ["workspace_id", "name"], name: "index_channels_on_workspace_id_and_name", unique: true
    t.index ["workspace_id", "status", "position"], name: "index_channels_on_workspace_id_and_status_and_position"
    t.index ["workspace_id"], name: "index_channels_on_workspace_id"
  end

  create_table "checkout_guideline_receipts", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "version", limit: 32, null: false
    t.datetime "accepted_at", null: false
    t.index ["user_id", "version"], name: "index_checkout_guideline_receipts_on_user_id_and_version", unique: true
  end

  create_table "class_templates", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "curriculum_id", null: false
    t.bigint "created_by_id", null: false
    t.string "template_key", limit: 36, null: false
    t.string "name", limit: 120, null: false
    t.integer "version", null: false
    t.jsonb "defaults", null: false
    t.datetime "archived_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_id"], name: "index_class_templates_on_created_by_id"
    t.index ["curriculum_id"], name: "index_class_templates_on_curriculum_id"
    t.index ["school_id", "id"], name: "index_class_templates_on_school_id_and_id", unique: true
    t.index ["school_id", "template_key", "version"], name: "idx_on_school_id_template_key_version_377f3e038c", unique: true
    t.check_constraint "jsonb_typeof(defaults) = 'object'::text", name: "class_template_defaults_object"
    t.check_constraint "version > 0", name: "class_template_version_positive"
  end

  create_table "clerk_identities", force: :cascade do |t|
    t.string "clerk_user_id", null: false
    t.datetime "created_at", null: false
    t.string "issuer", null: false
    t.datetime "last_seen_at"
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["issuer", "clerk_user_id"], name: "index_clerk_identities_on_issuer_and_clerk_user_id", unique: true
    t.index ["user_id", "issuer"], name: "index_clerk_identities_on_user_id_and_issuer", unique: true
    t.index ["user_id"], name: "index_clerk_identities_on_user_id"
  end

  create_table "cohort_doc_revisions", force: :cascade do |t|
    t.bigint "cohort_file_id", null: false
    t.integer "revision_number", null: false
    t.string "title", limit: 160, null: false
    t.text "content", null: false
    t.bigint "edited_by_id"
    t.string "summary", limit: 200
    t.datetime "created_at", null: false
    t.bigint "school_id"
    t.index ["cohort_file_id", "revision_number"], name: "index_cohort_doc_revisions_one_number_per_doc", unique: true
    t.index ["cohort_file_id"], name: "index_cohort_doc_revisions_on_cohort_file_id"
    t.index ["edited_by_id"], name: "index_cohort_doc_revisions_on_edited_by_id"
  end

  create_table "cohort_email_attention_items", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "cohort_id", null: false
    t.string "dedupe_key", limit: 160, null: false
    t.string "reason_code", limit: 64, null: false
    t.bigint "schedule_revision_id"
    t.bigint "occurrence_id"
    t.bigint "recipient_delivery_id"
    t.datetime "initial_notified_at"
    t.datetime "pre_cutoff_notified_at"
    t.datetime "at_cutoff_notified_at"
    t.datetime "resolved_at"
    t.bigint "resolved_by_id"
    t.string "resolution_code", limit: 64
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["recipient_delivery_id"], name: "idx_cohort_email_attention_recipient_delivery", where: "(recipient_delivery_id IS NOT NULL)"
    t.index ["resolved_by_id"], name: "idx_cohort_email_attention_resolved_by", where: "(resolved_by_id IS NOT NULL)"
    t.index ["school_id", "cohort_id", "created_at"], name: "idx_cohort_email_attention_school_open", where: "(resolved_at IS NULL)"
    t.index ["school_id", "cohort_id", "dedupe_key"], name: "idx_cohort_email_attention_open_dedupe", unique: true, where: "(resolved_at IS NULL)"
    t.index ["school_id", "id"], name: "idx_cohort_email_attention_pending_notify", where: "((resolved_at IS NULL) AND ((initial_notified_at IS NULL) OR (pre_cutoff_notified_at IS NULL) OR (at_cutoff_notified_at IS NULL)))"
  end

  create_table "cohort_email_configurations", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "cohort_id", null: false
    t.jsonb "phase_bindings", default: {}, null: false
    t.text "class_schedule_override"
    t.jsonb "approved_resource_links", default: [], null: false
    t.jsonb "field_alias_bindings", default: {}, null: false
    t.jsonb "sequence_overrides", default: {}, null: false
    t.jsonb "send_window_override", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["school_id", "cohort_id"], name: "idx_cohort_email_configurations_school_cohort", unique: true
  end

  create_table "cohort_email_dispatch_controls", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "cohort_id", null: false
    t.datetime "paused_at"
    t.bigint "paused_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["paused_by_id"], name: "idx_cohort_email_dispatch_controls_paused_by", where: "(paused_by_id IS NOT NULL)"
    t.index ["school_id", "cohort_id"], name: "idx_cohort_email_dispatch_controls_school_cohort", unique: true
  end

  create_table "cohort_email_occurrences", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "cohort_id", null: false
    t.bigint "schedule_revision_id"
    t.bigint "template_version_id"
    t.string "template_key", limit: 80, null: false
    t.string "sequence_entry_key", limit: 80
    t.string "occurrence_key", limit: 160, null: false
    t.string "source_kind", limit: 32, null: false
    t.string "source_key", limit: 160, null: false
    t.integer "activation_version", null: false
    t.bigint "created_by_id"
    t.date "anchor_date"
    t.datetime "scheduled_at"
    t.datetime "expires_at"
    t.bigint "initial_fanout_last_enrollment_id", default: 0, null: false
    t.datetime "initial_fanout_completed_at"
    t.datetime "staff_fanout_completed_at"
    t.jsonb "message_snapshot", default: {}, null: false
    t.string "state", limit: 32, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_id"], name: "idx_cohort_email_occurrences_created_by", where: "(created_by_id IS NOT NULL)"
    t.index ["school_id", "cohort_id", "template_key", "occurrence_key"], name: "idx_cohort_email_occurrences_identity", unique: true
    t.index ["school_id", "id"], name: "idx_cohort_email_occurrences_school_id_id", unique: true
    t.index ["school_id", "state", "scheduled_at", "id"], name: "idx_cohort_email_occurrences_active_scan", where: "((state)::text = ANY ((ARRAY['planned'::character varying, 'active'::character varying, 'review_required'::character varying])::text[]))"
    t.check_constraint "source_kind::text = ANY (ARRAY['fixed_schedule'::character varying, 'event_trigger'::character varying, 'manual'::character varying, 'announcement'::character varying]::text[])", name: "chk_cohort_email_occurrences_source_kind"
    t.check_constraint "state::text = ANY (ARRAY['planned'::character varying, 'active'::character varying, 'review_required'::character varying, 'completed'::character varying, 'expired'::character varying, 'cancelled'::character varying]::text[])", name: "chk_cohort_email_occurrences_state"
  end

  create_table "cohort_email_order_sequences", force: :cascade do |t|
  end

  create_table "cohort_email_recipient_deliveries", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "occurrence_id", null: false
    t.bigint "recipient_user_id"
    t.string "recipient_key", limit: 80, null: false
    t.string "variant_key", limit: 64
    t.string "state", limit: 32, null: false
    t.string "reason_code", limit: 64
    t.datetime "next_eligible_at"
    t.datetime "resolved_cutoff_at"
    t.string "queue_lease_token", limit: 36
    t.datetime "queue_lease_expires_at"
    t.string "attempt_token", limit: 36
    t.integer "attempt_number", default: 0, null: false
    t.datetime "attempt_lease_expires_at"
    t.datetime "first_attempted_at"
    t.datetime "replay_deadline_at"
    t.boolean "ever_ambiguous", default: false, null: false
    t.datetime "settled_at"
    t.boolean "scrubbed", default: false, null: false
    t.jsonb "dispatch_timing", default: {}, null: false
    t.string "provider_id", limit: 128
    t.bigint "school_mail_delivery_id"
    t.text "replay_body"
    t.datetime "created_at"
    t.datetime "updated_at"
    t.string "attempt_approval_digest", limit: 64
    t.boolean "attempt_required_logistics"
    t.index ["provider_id"], name: "idx_cohort_email_deliveries_provider_id", where: "(provider_id IS NOT NULL)"
    t.index ["recipient_user_id"], name: "idx_cohort_email_deliveries_recipient_user", where: "(recipient_user_id IS NOT NULL)"
    t.index ["school_id", "attempt_lease_expires_at", "id"], name: "idx_cohort_email_deliveries_expired_auth", where: "((state)::text = 'authorized'::text)"
    t.index ["school_id", "id"], name: "idx_cohort_email_deliveries_school_id_id", unique: true
    t.index ["school_id", "occurrence_id", "recipient_key"], name: "idx_cohort_email_deliveries_occ_recipient", unique: true
    t.index ["school_id", "occurrence_id", "recipient_user_id"], name: "idx_cohort_email_deliveries_occ_user", unique: true, where: "(recipient_user_id IS NOT NULL)"
    t.index ["school_id", "replay_deadline_at", "id"], name: "idx_cohort_email_deliveries_replay_deadline", where: "(replay_body IS NOT NULL)"
    t.index ["school_id", "resolved_cutoff_at", "id"], name: "idx_cohort_email_deliveries_cutoff_expiry", where: "(((state)::text = ANY ((ARRAY['planned'::character varying, 'held'::character varying, 'retryable_uncertain'::character varying, 'review_required'::character varying])::text[])) AND (resolved_cutoff_at IS NOT NULL))"
    t.index ["school_id", "resolved_cutoff_at", "id"], name: "idx_cohort_email_deliveries_pending_signer_recheck", where: "((scrubbed = false) AND ((state)::text = 'review_required'::text) AND ((reason_code)::text = 'signer_needs_reassignment'::text) AND (recipient_user_id IS NOT NULL) AND (resolved_cutoff_at IS NOT NULL) AND ((dispatch_timing ->> 'signer_review_recheck'::text) = 'true'::text))"
    t.index ["school_id", "resolved_cutoff_at", "next_eligible_at", "id"], name: "idx_cohort_email_deliveries_claimable", order: { next_eligible_at: "NULLS FIRST" }, where: "((state)::text = ANY ((ARRAY['planned'::character varying, 'held'::character varying, 'retryable_uncertain'::character varying])::text[]))"
    t.check_constraint "(state::text <> ALL (ARRAY['accepted'::character varying, 'skipped'::character varying, 'failed'::character varying, 'uncertain'::character varying, 'cancelled'::character varying, 'expired'::character varying]::text[])) OR replay_body IS NULL", name: "chk_cohort_email_deliveries_terminal_no_replay"
    t.check_constraint "NOT scrubbed OR attempt_approval_digest IS NULL AND attempt_required_logistics IS NULL", name: "chk_cohort_email_deliveries_scrubbed_attempt_binding"
    t.check_constraint "NOT scrubbed OR recipient_user_id IS NULL AND variant_key IS NULL AND reason_code IS NULL AND provider_id IS NULL AND school_mail_delivery_id IS NULL AND replay_body IS NULL AND dispatch_timing = '{}'::jsonb AND next_eligible_at IS NULL AND resolved_cutoff_at IS NULL AND queue_lease_token IS NULL AND queue_lease_expires_at IS NULL AND attempt_token IS NULL AND attempt_lease_expires_at IS NULL AND attempt_number = 0 AND NOT ever_ambiguous AND first_attempted_at IS NULL AND replay_deadline_at IS NULL AND settled_at IS NULL AND created_at IS NULL AND updated_at IS NULL AND (state::text = ANY (ARRAY['accepted'::character varying, 'skipped'::character varying, 'failed'::character varying, 'uncertain'::character varying, 'cancelled'::character varying, 'expired'::character varying]::text[]))", name: "chk_cohort_email_deliveries_scrubbed_clean"
    t.check_constraint "attempt_number >= 0", name: "chk_cohort_email_deliveries_attempt_number"
    t.check_constraint "first_attempted_at IS NULL OR replay_deadline_at IS NOT NULL", name: "chk_cohort_email_deliveries_first_attempt_deadline"
    t.check_constraint "replay_body IS NULL OR replay_deadline_at IS NOT NULL", name: "chk_cohort_email_deliveries_replay_has_deadline"
    t.check_constraint "scrubbed OR created_at IS NOT NULL AND updated_at IS NOT NULL", name: "chk_cohort_email_deliveries_non_scrubbed_timestamps"
    t.check_constraint "state::text = ANY (ARRAY['planned'::character varying, 'held'::character varying, 'retryable_uncertain'::character varying, 'review_required'::character varying, 'authorized'::character varying, 'accepted'::character varying, 'skipped'::character varying, 'failed'::character varying, 'uncertain'::character varying, 'cancelled'::character varying, 'expired'::character varying]::text[])", name: "chk_cohort_email_deliveries_state"
  end

  create_table "cohort_email_role_assignments", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "cohort_id", null: false
    t.string "role_key", limit: 80, null: false
    t.bigint "staff_user_id", null: false
    t.string "title_override", limit: 120
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["school_id", "cohort_id", "role_key"], name: "idx_cohort_email_role_assignments_cohort_role", unique: true
    t.index ["school_id", "staff_user_id"], name: "idx_cohort_email_role_assignments_school_staff"
    t.index ["staff_user_id"], name: "idx_cohort_email_role_assignments_staff_user"
    t.check_constraint "btrim(role_key::text) <> ''::text AND role_key::text <> 'school'::text", name: "chk_cohort_email_role_assignments_person_role"
  end

  create_table "cohort_email_schedule_revisions", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "cohort_id", null: false
    t.integer "revision", null: false
    t.string "draft_fingerprint", limit: 64, null: false
    t.jsonb "schedule_snapshot", default: {}, null: false
    t.integer "activation_version", null: false
    t.bigint "approved_by_id"
    t.datetime "approved_at", null: false
    t.bigint "approval_seq", null: false
    t.bigint "epoch_first_approval_seq", null: false
    t.datetime "superseded_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["approved_by_id"], name: "idx_cohort_email_sched_rev_approved_by", where: "(approved_by_id IS NOT NULL)"
    t.index ["school_id", "cohort_id", "revision"], name: "idx_cohort_email_sched_rev_cohort_rev", unique: true
    t.index ["school_id", "cohort_id"], name: "idx_cohort_email_sched_rev_one_active", unique: true, where: "(superseded_at IS NULL)"
    t.index ["school_id", "id"], name: "idx_cohort_email_sched_rev_school_id_id", unique: true
    t.check_constraint "approval_seq > 0", name: "chk_cohort_email_sched_rev_approval_seq"
    t.check_constraint "epoch_first_approval_seq > 0", name: "chk_cohort_email_sched_rev_epoch_first_approval_seq"
    t.check_constraint "revision > 0", name: "chk_cohort_email_sched_rev_revision"
  end

  create_table "cohort_email_template_versions", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "cohort_id"
    t.string "template_key", limit: 80, null: false
    t.integer "version", null: false
    t.string "name", limit: 120, null: false
    t.string "subject", limit: 300, null: false
    t.text "body", null: false
    t.jsonb "rules", default: {}, null: false
    t.bigint "created_by_id"
    t.datetime "archived_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_id"], name: "idx_cohort_email_tmpl_created_by", where: "(created_by_id IS NOT NULL)"
    t.index ["school_id", "cohort_id", "template_key", "version"], name: "idx_cohort_email_tmpl_cohort_version", unique: true, where: "(cohort_id IS NOT NULL)"
    t.index ["school_id", "cohort_id", "template_key"], name: "idx_cohort_email_tmpl_school_cohort_active", where: "(archived_at IS NULL)"
    t.index ["school_id", "id"], name: "idx_cohort_email_tmpl_school_id_id", unique: true
    t.index ["school_id", "template_key", "version"], name: "idx_cohort_email_tmpl_library_version", unique: true, where: "(cohort_id IS NULL)"
    t.check_constraint "btrim(body) <> ''::text", name: "chk_cohort_email_tmpl_body"
    t.check_constraint "btrim(name::text) <> ''::text", name: "chk_cohort_email_tmpl_name"
    t.check_constraint "btrim(subject::text) <> ''::text", name: "chk_cohort_email_tmpl_subject"
    t.check_constraint "jsonb_typeof(rules) = 'object'::text", name: "chk_cohort_email_tmpl_rules"
    t.check_constraint "template_key::text ~ '^[a-z0-9][a-z0-9_-]{0,79}$'::text", name: "chk_cohort_email_tmpl_key"
    t.check_constraint "version > 0", name: "chk_cohort_email_tmpl_version"
  end

  create_table "cohort_email_trigger_events", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "cohort_id", null: false
    t.bigint "recipient_user_id"
    t.string "recipient_key", limit: 80, null: false
    t.string "kind", limit: 40, null: false
    t.string "source_key", limit: 128, null: false
    t.datetime "occurred_at"
    t.bigint "capture_seq"
    t.boolean "planned", default: false, null: false
    t.integer "planned_revision"
    t.string "planned_through_entry_key", limit: 80
    t.boolean "scrubbed", default: false, null: false
    t.datetime "created_at"
    t.index ["recipient_user_id"], name: "idx_cohort_email_triggers_recipient_user", where: "(recipient_user_id IS NOT NULL)"
    t.index ["school_id", "capture_seq", "id"], name: "idx_cohort_email_triggers_pending", where: "((planned = false) AND (scrubbed = false))"
    t.index ["school_id", "cohort_id", "recipient_key", "kind", "source_key"], name: "idx_cohort_email_triggers_certificate", unique: true, where: "((kind)::text = 'certificate_issued'::text)"
    t.index ["school_id", "cohort_id", "recipient_key", "kind"], name: "idx_cohort_email_triggers_one_time", unique: true, where: "((kind)::text = ANY ((ARRAY['first_enrollment'::character varying, 'purchase_fulfilled'::character varying, 'first_course_open'::character varying])::text[]))"
    t.index ["school_id", "cohort_id", "recipient_user_id", "kind"], name: "idx_cohort_email_triggers_one_time_user", unique: true, where: "((recipient_user_id IS NOT NULL) AND ((kind)::text = ANY ((ARRAY['first_enrollment'::character varying, 'purchase_fulfilled'::character varying, 'first_course_open'::character varying])::text[])))"
    t.check_constraint "NOT scrubbed OR recipient_user_id IS NULL AND occurred_at IS NULL AND capture_seq IS NULL AND created_at IS NULL AND planned = true AND planned_revision IS NULL AND planned_through_entry_key IS NULL", name: "chk_cohort_email_triggers_scrubbed_clean"
    t.check_constraint "kind::text = ANY (ARRAY['first_enrollment'::character varying, 'purchase_fulfilled'::character varying, 'first_course_open'::character varying, 'certificate_issued'::character varying]::text[])", name: "chk_cohort_email_triggers_kind"
    t.check_constraint "scrubbed OR occurred_at IS NOT NULL AND capture_seq IS NOT NULL AND capture_seq > 0 AND created_at IS NOT NULL", name: "chk_cohort_email_triggers_active_fields"
  end

  create_table "cohort_file_comments", force: :cascade do |t|
    t.bigint "cohort_file_id", null: false
    t.bigint "user_id", null: false
    t.text "body", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.index ["cohort_file_id", "created_at"], name: "index_cohort_file_comments_on_cohort_file_id_and_created_at"
    t.index ["cohort_file_id"], name: "index_cohort_file_comments_on_cohort_file_id"
    t.index ["user_id"], name: "index_cohort_file_comments_on_user_id"
  end

  create_table "cohort_file_versions", force: :cascade do |t|
    t.bigint "cohort_file_id", null: false
    t.integer "version_number", null: false
    t.string "s3_key", null: false
    t.string "upload_key", null: false
    t.datetime "upload_expires_at", null: false
    t.string "filename", limit: 180, null: false
    t.string "content_type", limit: 160, null: false
    t.bigint "file_size", null: false
    t.bigint "uploaded_by_id"
    t.string "note", limit: 300
    t.boolean "ready", default: false, null: false
    t.datetime "ready_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.index ["cohort_file_id", "version_number"], name: "index_cohort_file_versions_one_number_per_file", unique: true
    t.index ["cohort_file_id"], name: "index_cohort_file_versions_on_cohort_file_id"
    t.index ["ready", "upload_expires_at"], name: "index_cohort_file_versions_on_ready_and_upload_expires_at"
    t.index ["uploaded_by_id"], name: "index_cohort_file_versions_on_uploaded_by_id"
  end

  create_table "cohort_files", force: :cascade do |t|
    t.bigint "cohort_id", null: false
    t.bigint "student_id"
    t.bigint "uploaded_by_id"
    t.bigint "source_file_id"
    t.string "folder", limit: 80, default: "General", null: false
    t.string "visibility", limit: 20, default: "students", null: false
    t.string "title", limit: 160, null: false
    t.text "description"
    t.string "filename", limit: 180
    t.string "content_type", limit: 160
    t.bigint "file_size"
    t.string "s3_key"
    t.string "upload_key"
    t.datetime "upload_expires_at"
    t.boolean "ready", default: false, null: false
    t.datetime "ready_at"
    t.datetime "shared_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "kind", limit: 20, default: "file", null: false
    t.text "external_url"
    t.string "link_provider", limit: 40
    t.integer "version_number", default: 1, null: false
    t.text "doc_content"
    t.integer "doc_version", default: 1, null: false
    t.datetime "doc_updated_at"
    t.bigint "doc_updated_by_id"
    t.string "review_status", limit: 20, default: "none", null: false
    t.bigint "reviewed_by_id"
    t.datetime "reviewed_at"
    t.boolean "auto_copy_to_students", default: false, null: false
    t.bigint "source_curriculum_file_id"
    t.bigint "source_cohort_file_id"
    t.bigint "school_id"
    t.bigint "curriculum_id"
    t.index "to_tsvector('simple'::regconfig, (((((COALESCE(title, ''::character varying))::text || ' '::text) || (COALESCE(filename, ''::character varying))::text) || ' '::text) || (COALESCE(folder, ''::character varying))::text))", name: "index_cohort_files_search_document", using: :gin
    t.index ["cohort_id", "folder"], name: "index_cohort_files_on_cohort_id_and_folder"
    t.index ["cohort_id", "kind"], name: "index_cohort_files_on_cohort_id_and_kind"
    t.index ["cohort_id", "review_status"], name: "index_cohort_files_on_cohort_id_and_review_status"
    t.index ["cohort_id", "source_cohort_file_id"], name: "index_cohort_files_one_copy_per_cohort_item", unique: true, where: "((student_id IS NULL) AND (source_cohort_file_id IS NOT NULL))"
    t.index ["cohort_id", "source_curriculum_file_id"], name: "index_cohort_files_one_import_per_template", unique: true, where: "((student_id IS NULL) AND (source_curriculum_file_id IS NOT NULL))"
    t.index ["cohort_id", "student_id", "ready"], name: "index_cohort_files_on_cohort_id_and_student_id_and_ready"
    t.index ["cohort_id", "student_id", "source_file_id"], name: "index_cohort_files_one_copy_per_student", unique: true, where: "((source_file_id IS NOT NULL) AND (student_id IS NOT NULL))"
    t.index ["cohort_id"], name: "index_cohort_files_auto_copy", where: "((auto_copy_to_students = true) AND (student_id IS NULL))"
    t.index ["doc_updated_by_id"], name: "index_cohort_files_on_doc_updated_by_id"
    t.index ["reviewed_by_id"], name: "index_cohort_files_on_reviewed_by_id"
    t.index ["s3_key"], name: "index_cohort_files_on_s3_key", unique: true
    t.index ["school_id", "cohort_id", "id"], name: "idx_cohort_files_school_id_cohort_id_id", unique: true
    t.index ["school_id", "id"], name: "idx_cohort_files_school_id_id", unique: true
    t.index ["source_cohort_file_id"], name: "index_cohort_files_on_source_cohort_file_id"
    t.index ["source_curriculum_file_id"], name: "index_cohort_files_on_source_curriculum_file_id"
    t.index ["source_file_id"], name: "index_cohort_files_on_source_file_id"
    t.index ["student_id"], name: "index_cohort_files_on_student_id"
    t.index ["upload_key"], name: "index_cohort_files_on_upload_key", unique: true
    t.index ["uploaded_by_id"], name: "index_cohort_files_on_uploaded_by_id"
    t.check_constraint "NOT (student_id IS NOT NULL AND auto_copy_to_students = true)", name: "cohort_files_auto_copy_class_only"
    t.check_constraint "NOT (visibility::text = 'staff_only'::text AND auto_copy_to_students = true)", name: "cohort_files_auto_copy_shared"
  end

  add_check_constraint "cohort_files", "(curriculum_id IS NULL OR school_id IS NOT NULL) AND (school_id IS NULL OR source_curriculum_file_id IS NULL OR curriculum_id IS NOT NULL)", name: "chk_cohort_files_source_curriculum_key", validate: false

  create_table "cohort_instructor_assignments", force: :cascade do |t|
    t.bigint "cohort_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.boolean "can_edit_lessons", default: false, null: false
    t.bigint "edit_granted_by_id"
    t.datetime "edit_granted_at"
    t.bigint "school_id"
    t.index ["cohort_id", "user_id"], name: "idx_cohort_instructors_unique", unique: true
    t.index ["cohort_id"], name: "index_cohort_instructor_assignments_on_cohort_id"
    t.index ["user_id"], name: "index_cohort_instructor_assignments_on_user_id"
  end

  create_table "cohort_learning_date_adjustments", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "cohort_id", null: false
    t.string "schedule_item_key", limit: 128, null: false
    t.string "nominal_value", limit: 64, null: false
    t.string "effective_value", limit: 64, null: false
    t.jsonb "causes", default: [], null: false
    t.datetime "frozen_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["causes"], name: "idx_cohort_learning_date_adjustments_causes", using: :gin
    t.index ["cohort_id", "schedule_item_key"], name: "idx_cohort_learning_date_adjustments_cohort_item", unique: true
    t.index ["school_id", "cohort_id"], name: "idx_cohort_learning_date_adjustments_school_cohort"
    t.check_constraint "effective_value::text <> ''::text", name: "chk_learning_date_adjustments_effective_nonempty"
    t.check_constraint "jsonb_typeof(causes) = 'array'::text", name: "chk_learning_date_adjustments_causes_array"
    t.check_constraint "nominal_value::text <> ''::text", name: "chk_learning_date_adjustments_nominal_nonempty"
    t.check_constraint "schedule_item_key::text <> ''::text", name: "chk_learning_date_adjustments_key_nonempty"
  end

  create_table "cohort_module_schedules", force: :cascade do |t|
    t.bigint "cohort_id", null: false
    t.datetime "created_at", null: false
    t.bigint "module_id", null: false
    t.date "start_date", null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.bigint "curriculum_id"
    t.index ["cohort_id", "module_id"], name: "index_cohort_module_schedules_on_cohort_id_and_module_id", unique: true
    t.index ["cohort_id"], name: "index_cohort_module_schedules_on_cohort_id"
  end

  add_check_constraint "cohort_module_schedules", "(school_id IS NULL) = (curriculum_id IS NULL)", name: "chk_cohort_module_schedules_ownership_keys", validate: false

  create_table "cohort_module_submission_windows", force: :cascade do |t|
    t.bigint "cohort_id", null: false
    t.datetime "created_at", null: false
    t.bigint "created_by_id"
    t.bigint "module_id", null: false
    t.datetime "submissions_close_at"
    t.datetime "updated_at", null: false
    t.bigint "updated_by_id"
    t.integer "week_number", null: false
    t.bigint "school_id"
    t.bigint "curriculum_id"
    t.index ["cohort_id", "module_id", "submissions_close_at"], name: "idx_submission_windows_on_cohort_module_close"
    t.index ["cohort_id", "module_id", "week_number"], name: "idx_submission_windows_on_cohort_module_week", unique: true
    t.index ["cohort_id"], name: "index_cohort_module_submission_windows_on_cohort_id"
    t.index ["created_by_id"], name: "index_cohort_module_submission_windows_on_created_by_id"
    t.index ["updated_by_id"], name: "index_cohort_module_submission_windows_on_updated_by_id"
    t.check_constraint "week_number > 0", name: "submission_windows_week_number_positive"
  end

  add_check_constraint "cohort_module_submission_windows", "(school_id IS NULL) = (curriculum_id IS NULL)", name: "chk_cohort_module_submission_windows_ownership_keys", validate: false

  create_table "cohort_setup_session_drafts", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "cohort_id", null: false
    t.bigint "created_by_id", null: false
    t.bigint "activated_event_id"
    t.string "event_kind", null: false
    t.string "title", limit: 120, null: false
    t.text "description"
    t.datetime "starts_at"
    t.datetime "ends_at"
    t.string "recurrence", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["activated_event_id"], name: "index_cohort_setup_session_drafts_on_activated_event_id", unique: true
    t.index ["cohort_id"], name: "index_cohort_setup_session_drafts_on_cohort_id"
    t.index ["created_by_id"], name: "index_cohort_setup_session_drafts_on_created_by_id"
    t.check_constraint "event_kind::text = ANY (ARRAY['live_class'::character varying::text, 'office_hours'::character varying::text])", name: "cohort_setup_session_kind"
    t.check_constraint "recurrence::text = ANY (ARRAY['once'::character varying::text, 'weekly'::character varying::text])", name: "cohort_setup_session_recurrence"
    t.check_constraint "starts_at IS NULL AND ends_at IS NULL OR starts_at IS NOT NULL AND ends_at IS NOT NULL AND ends_at > starts_at", name: "cohort_setup_session_times"
  end

  create_table "cohorts", force: :cascade do |t|
    t.integer "cohort_type", default: 0, null: false
    t.jsonb "content_defaults"
    t.string "course_delivery", default: "program", null: false
    t.datetime "created_at", null: false
    t.bigint "curriculum_id", null: false
    t.date "end_date"
    t.string "github_organization_name"
    t.date "guided_access_ends_on"
    t.date "guided_support_ends_on"
    t.string "name", null: false
    t.boolean "public_checkout_enabled", default: false, null: false
    t.integer "public_price_cents"
    t.string "repository_name", default: "prework-exercises"
    t.boolean "requires_github", default: false, null: false
    t.integer "self_paced_access_months", default: 12, null: false
    t.integer "self_paced_support_weeks", default: 6, null: false
    t.jsonb "settings", default: {}, null: false
    t.date "start_date", null: false
    t.integer "status", default: 0, null: false
    t.string "stripe_price_id"
    t.bigint "support_instructor_id"
    t.datetime "updated_at", null: false
    t.string "public_title"
    t.text "public_description"
    t.string "public_image_url"
    t.string "public_slug"
    t.text "public_outcomes"
    t.string "public_duration"
    t.text "public_prerequisites"
    t.text "public_preview"
    t.string "review_response_time"
    t.integer "learner_pace_weeks", array: true
    t.integer "guided_access_months"
    t.integer "guided_support_weeks"
    t.integer "review_sla_business_days"
    t.integer "seat_limit"
    t.boolean "unlisted", default: false, null: false
    t.bigint "school_id"
    t.bigint "class_template_id"
    t.jsonb "class_setup_snapshot"
    t.text "purchase_terms_text"
    t.string "purchase_terms_version"
    t.string "review_offer"
    t.bigint "checkout_test_student_id"
    t.index "to_tsvector('simple'::regconfig, (COALESCE(name, ''::character varying))::text)", name: "index_cohorts_search_document", using: :gin
    t.index ["checkout_test_student_id"], name: "index_cohorts_on_checkout_test_student_id", where: "(checkout_test_student_id IS NOT NULL)"
    t.index ["class_template_id"], name: "index_cohorts_on_class_template_id"
    t.index ["curriculum_id"], name: "index_cohorts_on_curriculum_id"
    t.index ["public_slug"], name: "index_cohorts_on_public_slug", unique: true
    t.index ["school_id", "curriculum_id", "id"], name: "idx_cohorts_school_id_curriculum_id_id", unique: true
    t.index ["school_id", "id"], name: "idx_cohorts_school_id_id", unique: true
    t.index ["status"], name: "index_cohorts_on_status"
    t.index ["support_instructor_id"], name: "index_cohorts_on_support_instructor_id"
    t.check_constraint "checkout_test_student_id IS NULL OR course_delivery::text = 'self_paced'::text AND cohort_type <> 2", name: "cohorts_test_student_self_paced"
    t.check_constraint "class_template_id IS NULL OR school_id IS NOT NULL", name: "class_template_cohort_school_required"
    t.check_constraint "course_delivery::text = ANY (ARRAY['program'::character varying::text, 'guided'::character varying::text, 'self_paced'::character varying::text])", name: "cohort_course_delivery_valid"
    t.check_constraint "guided_access_months IS NULL OR guided_access_months > 0", name: "cohorts_guided_access_months_positive"
    t.check_constraint "guided_support_weeks IS NULL OR guided_support_weeks > 0", name: "cohorts_guided_support_weeks_positive"
    t.check_constraint "public_price_cents IS NULL OR public_price_cents > 0", name: "cohort_public_price_positive"
    t.check_constraint "review_offer::text = ANY (ARRAY['project'::character varying, 'check_card'::character varying, 'none'::character varying]::text[])", name: "cohorts_review_offer_allowed"
    t.check_constraint "review_sla_business_days IS NULL OR review_sla_business_days > 0", name: "cohorts_review_sla_business_days_positive"
    t.check_constraint "seat_limit IS NULL OR seat_limit > 0", name: "cohorts_seat_limit_positive"
    t.check_constraint "self_paced_access_months > 0 AND self_paced_support_weeks > 0", name: "cohort_self_paced_terms_positive"
  end

  create_table "community_policy_acceptances", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "user_id", null: false
    t.string "version", limit: 32, null: false
    t.datetime "accepted_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["school_id", "user_id", "version"], name: "idx_community_policy_acceptances_school_user_version", unique: true
    t.index ["school_id", "user_id"], name: "idx_community_policy_acceptances_school_user"
    t.check_constraint "btrim(version::text) <> ''::text", name: "chk_community_policy_acceptances_version_present"
  end

  create_table "content_blocks", force: :cascade do |t|
    t.integer "block_type", default: 0, null: false
    t.text "body"
    t.datetime "created_at", null: false
    t.string "filename"
    t.bigint "lesson_id", null: false
    t.jsonb "metadata", default: {}, null: false
    t.integer "position", default: 0, null: false
    t.bigint "rubric_id"
    t.string "s3_video_content_type"
    t.integer "s3_video_duration_seconds"
    t.string "s3_video_key"
    t.bigint "s3_video_size"
    t.datetime "s3_video_uploaded_at"
    t.bigint "s3_video_uploaded_by_id"
    t.text "solution"
    t.jsonb "submission_config", default: {}, null: false
    t.integer "submission_type"
    t.string "title"
    t.datetime "updated_at", null: false
    t.string "video_url"
    t.bigint "school_id"
    t.bigint "curriculum_id"
    t.integer "study_helper_setting", limit: 2, default: 0, null: false
    t.boolean "study_helper_final_project", default: false, null: false
    t.boolean "course_review_work", default: false, null: false
    t.index ["block_type"], name: "index_content_blocks_on_block_type"
    t.index ["curriculum_id"], name: "idx_content_blocks_one_course_review_work_per_curriculum", unique: true, where: "((course_review_work = true) AND (curriculum_id IS NOT NULL))"
    t.index ["lesson_id", "position"], name: "index_content_blocks_on_lesson_id_and_position"
    t.index ["lesson_id"], name: "index_content_blocks_on_lesson_id"
    t.index ["rubric_id"], name: "index_content_blocks_on_rubric_id"
    t.index ["s3_video_uploaded_by_id"], name: "index_content_blocks_on_s3_video_uploaded_by_id"
    t.index ["school_id", "curriculum_id", "id"], name: "idx_content_blocks_school_id_curriculum_id_id", unique: true
    t.index ["school_id", "id"], name: "idx_content_blocks_school_id_id", unique: true
    t.index ["submission_type"], name: "index_content_blocks_on_submission_type"
    t.check_constraint "study_helper_setting = 0 OR (block_type = ANY (ARRAY[2, 3]))", name: "chk_content_blocks_study_helper_setting_exercise_only"
    t.check_constraint "study_helper_setting = ANY (ARRAY[0, 1, 2])", name: "chk_content_blocks_study_helper_setting_valid"
  end

  add_check_constraint "content_blocks", "(school_id IS NULL) = (curriculum_id IS NULL)", name: "chk_content_blocks_ownership_keys", validate: false

  create_table "content_redirects", force: :cascade do |t|
    t.bigint "curriculum_copy_id", null: false
    t.bigint "cohort_id", null: false
    t.string "record_type", limit: 32, null: false
    t.bigint "old_id", null: false
    t.bigint "new_id", null: false
    t.datetime "created_at", null: false
    t.bigint "school_id"
    t.bigint "destination_curriculum_id"
    t.bigint "new_module_id"
    t.bigint "new_lesson_id"
    t.bigint "new_content_block_id"
    t.bigint "new_knowledge_check_id"
    t.index ["cohort_id", "record_type", "old_id"], name: "index_content_redirects_on_cohort_type_old", unique: true
    t.index ["curriculum_copy_id"], name: "index_content_redirects_on_curriculum_copy_id"
    t.index ["new_content_block_id"], name: "idx_content_redirects_new_content_block_id", where: "(new_content_block_id IS NOT NULL)"
    t.index ["new_knowledge_check_id"], name: "idx_content_redirects_new_knowledge_check_id", where: "(new_knowledge_check_id IS NOT NULL)"
    t.index ["new_lesson_id"], name: "idx_content_redirects_new_lesson_id", where: "(new_lesson_id IS NOT NULL)"
    t.index ["new_module_id"], name: "idx_content_redirects_new_module_id", where: "(new_module_id IS NOT NULL)"
    t.index ["school_id", "cohort_id", "record_type", "old_id"], name: "idx_content_redirects_school_cohort_type_old", where: "(school_id IS NOT NULL)"
    t.check_constraint "record_type::text = ANY (ARRAY['CurriculumModule'::character varying::text, 'Lesson'::character varying::text, 'ContentBlock'::character varying::text, 'KnowledgeCheck'::character varying::text])", name: "content_redirects_record_type_valid"
  end

  add_check_constraint "content_redirects", "(school_id IS NULL) = (destination_curriculum_id IS NULL)", name: "chk_content_redirects_ownership_keys", validate: false
  add_check_constraint "content_redirects", "school_id IS NULL AND new_module_id IS NULL AND new_lesson_id IS NULL AND new_content_block_id IS NULL AND new_knowledge_check_id IS NULL OR school_id IS NOT NULL AND num_nonnulls(new_module_id, new_lesson_id, new_content_block_id, new_knowledge_check_id) <= 1 AND (new_module_id IS NULL OR record_type::text = 'CurriculumModule'::text AND new_module_id = new_id) AND (new_lesson_id IS NULL OR record_type::text = 'Lesson'::text AND new_lesson_id = new_id) AND (new_content_block_id IS NULL OR record_type::text = 'ContentBlock'::text AND new_content_block_id = new_id) AND (new_knowledge_check_id IS NULL OR record_type::text = 'KnowledgeCheck'::text AND new_knowledge_check_id = new_id)", name: "chk_content_redirects_typed_target", validate: false

  create_table "content_reports", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.text "details"
    t.bigint "message_id"
    t.integer "reason", default: 0, null: false
    t.bigint "reported_user_id", null: false
    t.bigint "reporter_id", null: false
    t.datetime "resolved_at"
    t.bigint "reviewed_by_id"
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.text "resolution_note"
    t.bigint "school_id"
    t.index ["message_id"], name: "index_content_reports_on_message_id"
    t.index ["reported_user_id"], name: "index_content_reports_on_reported_user_id"
    t.index ["reporter_id", "message_id"], name: "index_unique_message_reports", unique: true, where: "(message_id IS NOT NULL)"
    t.index ["reporter_id", "reported_user_id"], name: "index_one_open_user_report", unique: true, where: "((message_id IS NULL) AND (status = ANY (ARRAY[0, 1])))"
    t.index ["reporter_id"], name: "index_content_reports_on_reporter_id"
    t.index ["reviewed_by_id"], name: "index_content_reports_on_reviewed_by_id"
    t.index ["school_id", "status", "created_at"], name: "idx_content_reports_school_id_status_created_at"
    t.index ["status", "created_at"], name: "index_content_reports_on_status_and_created_at"
  end

  create_table "course_payment_attempts", force: :cascade do |t|
    t.bigint "school_id"
    t.bigint "course_purchase_id", null: false
    t.string "reference", null: false
    t.jsonb "request"
    t.jsonb "purchase_terms_acceptance"
    t.jsonb "terms_snapshot", null: false
    t.string "stripe_price_id", null: false
    t.integer "price_cents"
    t.datetime "expires_at"
    t.string "stripe_session_id"
    t.string "stripe_payment_intent_id"
    t.string "outcome", null: false
    t.integer "sends", default: 0, null: false
    t.boolean "expire_required", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["course_purchase_id"], name: "index_course_payment_attempts_on_course_purchase_id"
    t.index ["reference"], name: "index_course_payment_attempts_on_reference", unique: true
    t.index ["school_id"], name: "index_course_payment_attempts_on_school_id"
    t.index ["stripe_payment_intent_id"], name: "index_course_payment_attempts_on_stripe_payment_intent_id", unique: true
    t.index ["stripe_session_id"], name: "index_course_payment_attempts_on_stripe_session_id", unique: true
    t.check_constraint "outcome::text = ANY (ARRAY['pending'::character varying, 'processing'::character varying, 'failed'::character varying, 'expired'::character varying, 'paid'::character varying, 'refunded'::character varying, 'disputed'::character varying]::text[])", name: "payment_attempt_outcome"
    t.check_constraint "price_cents > 0 AND sends >= 0", name: "payment_attempt_values"
  end

  create_table "course_payment_events", force: :cascade do |t|
    t.bigint "school_id"
    t.bigint "course_purchase_id"
    t.string "event_key", null: false
    t.string "message", null: false
    t.string "stripe_session_id"
    t.string "stripe_payment_intent_id"
    t.datetime "resolved_at"
    t.bigint "resolved_by_id"
    t.text "resolution_note"
    t.jsonb "stripe_states"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["course_purchase_id"], name: "index_course_payment_events_on_course_purchase_id"
    t.index ["event_key"], name: "index_course_payment_events_on_event_key", unique: true
    t.index ["resolved_by_id"], name: "index_course_payment_events_on_resolved_by_id"
    t.index ["school_id"], name: "index_course_payment_events_on_school_id"
    t.check_constraint "resolved_at IS NULL OR NULLIF(btrim(resolution_note), ''::text) IS NOT NULL AND stripe_states IS NOT NULL", name: "payment_event_resolution"
  end

  create_table "course_purchases", force: :cascade do |t|
    t.integer "access_months"
    t.jsonb "checkout_attempt"
    t.datetime "checkout_expires_at"
    t.text "checkout_url"
    t.bigint "cohort_id", null: false
    t.datetime "created_at", null: false
    t.string "integration_identifier"
    t.integer "price_cents"
    t.string "status", default: "pending", null: false
    t.string "stripe_payment_intent_id"
    t.string "stripe_price_id", null: false
    t.string "stripe_session_id"
    t.integer "support_weeks"
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.boolean "over_capacity", default: false, null: false
    t.jsonb "terms_snapshot", default: {}
    t.bigint "school_id"
    t.jsonb "purchase_terms_acceptance"
    t.index ["cohort_id"], name: "index_course_purchases_on_cohort_id"
    t.index ["school_id", "id"], name: "idx_course_purchases_school_id_id", unique: true
    t.index ["school_id"], name: "index_course_purchases_on_school_id"
    t.index ["stripe_payment_intent_id"], name: "index_course_purchases_on_stripe_payment_intent_id", unique: true
    t.index ["stripe_session_id"], name: "index_course_purchases_on_stripe_session_id", unique: true
    t.index ["user_id", "cohort_id"], name: "index_course_purchases_on_user_id_and_cohort_id_lookup"
    t.index ["user_id", "cohort_id"], name: "index_course_purchases_one_open_attempt_per_user_cohort", unique: true, where: "((status)::text = ANY (ARRAY[('pending'::character varying)::text, ('failed'::character varying)::text, ('expired'::character varying)::text]))"
    t.index ["user_id"], name: "index_course_purchases_on_user_id"
    t.check_constraint "price_cents IS NULL OR price_cents > 0", name: "course_purchase_price_positive"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying::text, 'paid'::character varying::text, 'expired'::character varying::text, 'failed'::character varying::text, 'refunded'::character varying::text, 'disputed'::character varying::text])", name: "course_purchase_status_valid"
  end

  add_check_constraint "course_purchases", "access_months > 0 AND support_weeks > 0", name: "course_purchase_terms_positive", validate: false

  create_table "curricula", force: :cascade do |t|
    t.string "course_package_content_snapshot"
    t.string "course_package_digest"
    t.string "course_package_key"
    t.string "course_package_revision"
    t.datetime "created_at", null: false
    t.text "description"
    t.string "name", null: false
    t.integer "status", default: 0, null: false
    t.integer "total_weeks"
    t.datetime "updated_at", null: false
    t.string "grading_scale", default: "letter_abc_redo", null: false
    t.bigint "school_id"
    t.index "to_tsvector('simple'::regconfig, (((COALESCE(name, ''::character varying))::text || ' '::text) || COALESCE(description, ''::text)))", name: "index_curricula_search_document", using: :gin
    t.index ["course_package_key"], name: "idx_curricula_legacy_course_package_key", unique: true, where: "((school_id IS NULL) AND (course_package_key IS NOT NULL))"
    t.index ["school_id", "course_package_key"], name: "idx_curricula_school_id_course_package_key", unique: true, where: "((school_id IS NOT NULL) AND (course_package_key IS NOT NULL))"
    t.index ["school_id", "id"], name: "idx_curricula_school_id_id", unique: true
    t.check_constraint "grading_scale::text = ANY (ARRAY['letter_abc_redo'::character varying::text, 'pass_redo'::character varying::text])", name: "curricula_grading_scale_valid"
  end

  create_table "curriculum_copies", force: :cascade do |t|
    t.bigint "cohort_id", null: false
    t.bigint "source_curriculum_id"
    t.bigint "copy_curriculum_id", null: false
    t.bigint "created_by_id"
    t.jsonb "counts", default: {}, null: false
    t.datetime "created_at", null: false
    t.bigint "school_id"
    t.index ["cohort_id", "source_curriculum_id"], name: "index_curriculum_copies_once_per_cohort_source", unique: true
    t.index ["copy_curriculum_id"], name: "index_curriculum_copies_on_copy_curriculum_id", unique: true
    t.index ["created_by_id"], name: "index_curriculum_copies_on_created_by_id"
    t.index ["school_id", "copy_curriculum_id", "id"], name: "idx_curriculum_copies_school_id_copy_curriculum_id_id", unique: true
    t.index ["school_id", "id"], name: "idx_curriculum_copies_school_id_id", unique: true
    t.index ["source_curriculum_id"], name: "index_curriculum_copies_on_source_curriculum_id"
  end

  create_table "curriculum_files", force: :cascade do |t|
    t.bigint "curriculum_id", null: false
    t.string "kind", limit: 20, default: "file", null: false
    t.string "title", limit: 160, null: false
    t.string "folder", limit: 80, default: "General", null: false
    t.text "description"
    t.string "visibility", limit: 20, default: "students", null: false
    t.boolean "auto_copy_to_students", default: false, null: false
    t.string "filename", limit: 180
    t.string "content_type", limit: 160
    t.bigint "file_size"
    t.string "s3_key"
    t.string "upload_key"
    t.datetime "upload_expires_at"
    t.text "external_url"
    t.string "link_provider", limit: 40
    t.text "doc_content"
    t.integer "doc_version", default: 1, null: false
    t.datetime "doc_updated_at"
    t.bigint "doc_updated_by_id"
    t.boolean "ready", default: false, null: false
    t.datetime "ready_at"
    t.bigint "uploaded_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.index ["curriculum_id", "folder"], name: "index_curriculum_files_on_curriculum_id_and_folder"
    t.index ["curriculum_id"], name: "index_curriculum_files_on_curriculum_id"
    t.index ["doc_updated_by_id"], name: "index_curriculum_files_on_doc_updated_by_id"
    t.index ["ready", "upload_expires_at"], name: "index_curriculum_files_on_ready_and_upload_expires_at"
    t.index ["s3_key"], name: "index_curriculum_files_on_s3_key"
    t.index ["school_id", "curriculum_id", "id"], name: "idx_curriculum_files_school_id_curriculum_id_id", unique: true
    t.index ["school_id", "id"], name: "idx_curriculum_files_school_id_id", unique: true
    t.index ["upload_key"], name: "index_curriculum_files_on_upload_key", unique: true
    t.index ["uploaded_by_id"], name: "index_curriculum_files_on_uploaded_by_id"
    t.check_constraint "NOT (visibility::text = 'staff_only'::text AND auto_copy_to_students = true)", name: "curriculum_files_auto_copy_shared"
    t.check_constraint "kind::text = ANY (ARRAY['file'::character varying::text, 'link'::character varying::text, 'doc'::character varying::text])", name: "curriculum_files_kind_valid"
    t.check_constraint "visibility::text = ANY (ARRAY['students'::character varying::text, 'staff_only'::character varying::text])", name: "curriculum_files_visibility_valid"
  end

  create_table "curriculum_resources", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "curriculum_id", null: false
    t.bigint "file_size", null: false
    t.string "filename", null: false
    t.boolean "ready", default: false, null: false
    t.string "s3_key", null: false
    t.string "title", null: false
    t.datetime "updated_at", null: false
    t.datetime "upload_expires_at", null: false
    t.string "upload_key", null: false
    t.datetime "ready_at"
    t.bigint "school_id"
    t.index "to_tsvector('simple'::regconfig, (((COALESCE(title, ''::character varying))::text || ' '::text) || (COALESCE(filename, ''::character varying))::text))", name: "index_curriculum_resources_search_document", using: :gin
    t.index ["curriculum_id"], name: "index_curriculum_resources_on_curriculum_id"
    t.index ["s3_key"], name: "index_curriculum_resources_on_shared_s3_key"
    t.index ["school_id", "id"], name: "idx_curriculum_resources_school_id_id", unique: true
    t.index ["upload_key"], name: "index_curriculum_resources_on_upload_key", unique: true
  end

  create_table "data_deletion_requests", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "resolved_at"
    t.bigint "resolved_by_id"
    t.text "retention_note"
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["resolved_by_id"], name: "index_data_deletion_requests_on_resolved_by_id"
    t.index ["user_id"], name: "index_data_deletion_requests_on_user_id"
    t.index ["user_id"], name: "index_one_open_deletion_request_per_user", unique: true, where: "(status = ANY (ARRAY[0, 1]))"
  end

  create_table "delivery_counters", force: :cascade do |t|
    t.string "key", limit: 160, null: false
    t.datetime "window_start", null: false
    t.bigint "count", default: 0, null: false
    t.datetime "updated_at", null: false
    t.index ["key", "window_start"], name: "index_delivery_counters_on_key_and_window_start", unique: true
    t.index ["window_start"], name: "index_delivery_counters_on_window_start"
  end

  create_table "direct_conversation_members", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "direct_conversation_id", null: false
    t.datetime "last_read_at"
    t.bigint "last_read_message_id"
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.bigint "school_id"
    t.index ["direct_conversation_id", "user_id"], name: "idx_direct_members_unique", unique: true
    t.index ["direct_conversation_id"], name: "index_direct_conversation_members_on_direct_conversation_id"
    t.index ["last_read_message_id"], name: "index_direct_conversation_members_on_last_read_message_id"
    t.index ["school_id", "direct_conversation_id"], name: "idx_dm_members_school_id_conversation_id"
    t.index ["user_id", "direct_conversation_id"], name: "idx_direct_members_user_conversation"
    t.index ["user_id"], name: "index_direct_conversation_members_on_user_id"
  end

  create_table "direct_conversations", force: :cascade do |t|
    t.bigint "cohort_id"
    t.datetime "created_at", null: false
    t.string "member_key", null: false
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.bigint "workspace_id", null: false
    t.bigint "school_id"
    t.index ["cohort_id"], name: "index_direct_conversations_on_cohort_id"
    t.index ["school_id", "id"], name: "idx_direct_conversations_school_id_id", unique: true
    t.index ["school_id", "workspace_id"], name: "idx_direct_conversations_school_id_workspace_id"
    t.index ["workspace_id", "member_key"], name: "index_direct_conversations_on_workspace_id_and_member_key", unique: true
    t.index ["workspace_id"], name: "index_direct_conversations_on_workspace_id"
  end

  create_table "enrollment_restarts", force: :cascade do |t|
    t.bigint "cohort_id", null: false
    t.datetime "created_at", null: false
    t.bigint "enrollment_id"
    t.bigint "performed_by_id", null: false
    t.text "reason"
    t.jsonb "records_removed", default: {}, null: false
    t.jsonb "snapshot", default: {}, null: false
    t.bigint "student_id", null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.index ["cohort_id"], name: "index_enrollment_restarts_on_cohort_id"
    t.index ["enrollment_id"], name: "index_enrollment_restarts_on_enrollment_id"
    t.index ["performed_by_id"], name: "index_enrollment_restarts_on_performed_by_id"
    t.index ["school_id", "enrollment_id", "id"], name: "idx_enrollment_restarts_school_enrollment_id", unique: true
    t.index ["student_id", "cohort_id", "created_at"], name: "index_enrollment_restarts_on_student_cohort_created"
    t.index ["student_id"], name: "index_enrollment_restarts_on_student_id"
  end

  create_table "enrollments", force: :cascade do |t|
    t.datetime "access_expires_at"
    t.bigint "cohort_id", null: false
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.datetime "enrolled_at"
    t.datetime "first_opened_at"
    t.datetime "invited_at"
    t.datetime "joined_at"
    t.datetime "learning_state_reset_at"
    t.integer "self_paced_support_weeks"
    t.integer "status", default: 0, null: false
    t.datetime "support_expires_at"
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.datetime "paused_at"
    t.datetime "read_cutoff_at"
    t.datetime "content_moved_at"
    t.datetime "start_here_dismissed_at"
    t.bigint "paused_lesson_ids", array: true
    t.datetime "paused_library_cutoff_at"
    t.date "starts_on"
    t.bigint "school_id"
    t.bigint "curriculum_id"
    t.index ["access_expires_at"], name: "index_enrollments_on_access_expires_at"
    t.index ["cohort_id"], name: "index_enrollments_on_cohort_id"
    t.index ["school_id", "cohort_id", "id", "user_id"], name: "idx_enrollments_school_cohort_id_user", unique: true
    t.index ["school_id", "curriculum_id", "id", "user_id"], name: "idx_enrollments_school_id_curriculum_id_id_user_id", unique: true
    t.index ["school_id", "curriculum_id", "id"], name: "idx_enrollments_school_id_curriculum_id_id", unique: true
    t.index ["school_id", "id", "user_id"], name: "idx_enrollments_school_id_id_user_id", unique: true
    t.index ["school_id", "id"], name: "idx_enrollments_school_id_id", unique: true
    t.index ["user_id", "cohort_id"], name: "index_enrollments_on_user_id_and_cohort_id", unique: true
    t.index ["user_id"], name: "index_enrollments_on_user_id"
  end

  add_check_constraint "enrollments", "(school_id IS NULL) = (curriculum_id IS NULL)", name: "chk_enrollments_ownership_keys", validate: false
  add_check_constraint "enrollments", "self_paced_support_weeks > 0", name: "enrollment_support_weeks_positive", validate: false

  create_table "exercise_check_policies", force: :cascade do |t|
    t.bigint "content_block_id", null: false
    t.integer "version", null: false
    t.boolean "active", default: true, null: false
    t.jsonb "required_checks", null: false
    t.jsonb "allowed_app_slugs", default: ["github-actions"], null: false
    t.string "allowed_branch"
    t.string "expected_workflow_path"
    t.string "expected_workflow_sha"
    t.bigint "created_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.bigint "curriculum_id"
    t.index ["content_block_id", "version"], name: "index_exercise_check_policies_on_block_and_version", unique: true
    t.index ["content_block_id"], name: "index_exercise_check_policies_active_per_block", unique: true, where: "(active = true)"
    t.index ["content_block_id"], name: "index_exercise_check_policies_on_content_block_id"
    t.index ["created_by_id"], name: "index_exercise_check_policies_on_created_by_id"
    t.index ["school_id", "curriculum_id", "id"], name: "idx_exercise_check_policies_school_id_curriculum_id_id", unique: true
    t.check_constraint "jsonb_typeof(allowed_app_slugs) = 'array'::text AND jsonb_array_length(allowed_app_slugs) > 0", name: "exercise_check_policies_allowed_app_slugs_array"
    t.check_constraint "jsonb_typeof(required_checks) = 'array'::text AND jsonb_array_length(required_checks) > 0", name: "exercise_check_policies_required_checks_array"
    t.check_constraint "version > 0", name: "exercise_check_policies_version_positive"
  end

  add_check_constraint "exercise_check_policies", "(school_id IS NULL) = (curriculum_id IS NULL)", name: "chk_exercise_check_policies_ownership_keys", validate: false

  create_table "expo_push_receipts", force: :cascade do |t|
    t.datetime "available_at", null: false
    t.datetime "created_at", null: false
    t.integer "lookup_count", default: 0, null: false
    t.bigint "mobile_push_token_id", null: false
    t.datetime "processing_at"
    t.string "processing_token"
    t.string "receipt_id", null: false
    t.datetime "updated_at", null: false
    t.index ["available_at"], name: "index_expo_push_receipts_on_available_at"
    t.index ["mobile_push_token_id"], name: "index_expo_push_receipts_on_mobile_push_token_id"
    t.index ["receipt_id"], name: "index_expo_push_receipts_on_receipt_id", unique: true
  end

  create_table "feature_switch_changes", force: :cascade do |t|
    t.bigint "actor_id"
    t.bigint "cohort_id"
    t.jsonb "before", null: false
    t.jsonb "after", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.index ["actor_id"], name: "index_feature_switch_changes_on_actor_id"
    t.index ["cohort_id"], name: "index_feature_switch_changes_on_cohort_id"
    t.index ["school_id", "created_at", "id"], name: "idx_feature_switch_changes_school_history", where: "(school_id IS NOT NULL)"
  end

  create_table "feedback_snippets", force: :cascade do |t|
    t.boolean "active", default: true, null: false
    t.text "body", null: false
    t.datetime "created_at", null: false
    t.bigint "created_by_id", null: false
    t.string "title", null: false
    t.datetime "updated_at", null: false
    t.integer "usage_count", default: 0, null: false
    t.bigint "school_id"
    t.index ["active", "usage_count"], name: "index_feedback_snippets_on_active_and_usage_count"
    t.index ["created_by_id"], name: "index_feedback_snippets_on_created_by_id"
    t.index ["school_id", "active", "usage_count"], name: "idx_feedback_snippets_school_active_usage", where: "(school_id IS NOT NULL)"
    t.check_constraint "usage_count >= 0", name: "feedback_snippets_usage_count_nonnegative"
  end

  create_table "github_app_installations", force: :cascade do |t|
    t.bigint "cohort_id", null: false
    t.bigint "app_id", null: false
    t.bigint "installation_id", null: false
    t.bigint "account_id", null: false
    t.string "account_login", null: false
    t.string "account_type", null: false
    t.string "repository_selection", null: false
    t.jsonb "permissions", default: {}, null: false
    t.string "connection_state", default: "connected", null: false
    t.string "failure_reason"
    t.datetime "connected_at", null: false
    t.datetime "checked_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "connection_generation"
    t.index ["cohort_id", "installation_id"], name: "index_github_installations_on_cohort_and_external_id", unique: true
    t.index ["cohort_id"], name: "index_github_app_installations_on_cohort_id"
  end

  create_table "github_check_runs", force: :cascade do |t|
    t.string "app_slug"
    t.bigint "check_suite_id"
    t.datetime "completed_at"
    t.string "conclusion"
    t.datetime "created_at", null: false
    t.string "details_url"
    t.bigint "external_id", null: false
    t.datetime "fetched_at", null: false
    t.string "head_sha", null: false
    t.string "name", null: false
    t.datetime "started_at"
    t.string "status", null: false
    t.bigint "submission_id", null: false
    t.datetime "updated_at", null: false
    t.string "workflow_name"
    t.string "workflow_path"
    t.index ["submission_id", "external_id"], name: "index_github_check_runs_on_submission_id_and_external_id", unique: true
    t.index ["submission_id", "head_sha"], name: "index_github_check_runs_on_submission_id_and_head_sha"
    t.index ["submission_id"], name: "index_github_check_runs_on_submission_id"
  end

  create_table "github_issue_deliveries", force: :cascade do |t|
    t.bigint "submission_id", null: false
    t.bigint "enrollment_id", null: false
    t.bigint "content_block_id", null: false
    t.bigint "github_repository_binding_id"
    t.bigint "repository_id"
    t.string "repository_full_name"
    t.string "action", null: false
    t.string "grade", null: false
    t.text "feedback_body"
    t.string "dedupe_token", null: false
    t.string "status", default: "pending", null: false
    t.integer "issue_number"
    t.string "issue_url"
    t.integer "attempts", default: 0, null: false
    t.text "last_error"
    t.datetime "next_retry_at"
    t.string "claim_token"
    t.datetime "claimed_until"
    t.datetime "delivered_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["content_block_id"], name: "index_github_issue_deliveries_on_content_block_id"
    t.index ["dedupe_token"], name: "index_github_issue_deliveries_on_dedupe_token", unique: true
    t.index ["enrollment_id", "content_block_id", "claimed_until"], name: "index_github_issue_deliveries_on_scope_and_claim"
    t.index ["enrollment_id", "content_block_id", "repository_id"], name: "index_github_issue_deliveries_on_scope"
    t.index ["github_repository_binding_id"], name: "index_github_issue_deliveries_on_github_repository_binding_id"
    t.index ["status", "next_retry_at"], name: "index_github_issue_deliveries_on_status_and_retry"
    t.index ["submission_id"], name: "index_github_issue_deliveries_on_submission_id"
    t.check_constraint "action::text = ANY (ARRAY['open_or_comment'::character varying::text, 'close'::character varying::text])", name: "github_issue_deliveries_action_valid"
    t.check_constraint "attempts >= 0", name: "github_issue_deliveries_attempts_nonnegative"
    t.check_constraint "grade::text = ANY (ARRAY['A'::character varying::text, 'B'::character varying::text, 'C'::character varying::text, 'R'::character varying::text, 'P'::character varying::text])", name: "github_issue_deliveries_grade_valid"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying::text, 'delivered'::character varying::text, 'failed'::character varying::text, 'obsolete'::character varying::text])", name: "github_issue_deliveries_status_valid"
  end

  create_table "github_reconciliation_states", force: :cascade do |t|
    t.bigint "github_repository_binding_id", null: false
    t.datetime "activated_at", null: false
    t.string "last_head_sha"
    t.datetime "last_reconciled_at"
    t.datetime "next_reconcile_at"
    t.integer "consecutive_failures", default: 0, null: false
    t.text "last_error"
    t.string "claim_token"
    t.datetime "claimed_until"
    t.string "last_status", default: "idle", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["github_repository_binding_id"], name: "idx_on_github_repository_binding_id_4e6fbb4072", unique: true
    t.index ["next_reconcile_at"], name: "index_github_reconciliation_states_on_next_reconcile_at"
    t.check_constraint "(claim_token IS NULL) = (claimed_until IS NULL)", name: "github_reconciliation_states_claim_lease_consistent"
    t.check_constraint "consecutive_failures >= 0", name: "github_reconciliation_states_consecutive_failures_nonnegative"
    t.check_constraint "last_status::text = ANY (ARRAY['idle'::character varying::text, 'ok'::character varying::text, 'backoff'::character varying::text, 'failed'::character varying::text])", name: "github_reconciliation_states_last_status_valid"
  end

  create_table "github_repository_bindings", force: :cascade do |t|
    t.bigint "enrollment_id", null: false
    t.bigint "curriculum_module_id"
    t.bigint "github_app_installation_id", null: false
    t.bigint "repository_id"
    t.string "full_name", null: false
    t.string "github_username"
    t.string "verification_state", default: "pending", null: false
    t.string "failure_reason"
    t.datetime "verified_at"
    t.datetime "checked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "github_user_id"
    t.index ["curriculum_module_id"], name: "index_github_repository_bindings_on_curriculum_module_id"
    t.index ["enrollment_id", "curriculum_module_id"], name: "index_github_bindings_on_enrollment_and_module", unique: true, where: "(curriculum_module_id IS NOT NULL)"
    t.index ["enrollment_id"], name: "index_github_bindings_on_enrollment_default", unique: true, where: "(curriculum_module_id IS NULL)"
    t.index ["enrollment_id"], name: "index_github_repository_bindings_on_enrollment_id"
    t.index ["github_app_installation_id"], name: "index_github_repository_bindings_on_github_app_installation_id"
  end

  create_table "github_webhook_deliveries", force: :cascade do |t|
    t.string "delivery_id", null: false
    t.string "event", null: false
    t.string "action"
    t.bigint "installation_id"
    t.bigint "repository_id"
    t.string "head_sha"
    t.jsonb "payload", default: {}, null: false
    t.string "processing_state", default: "pending", null: false
    t.integer "attempts", default: 0, null: false
    t.text "last_error"
    t.datetime "received_at", null: false
    t.datetime "processed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["delivery_id"], name: "index_github_webhook_deliveries_on_delivery_id", unique: true
    t.index ["processing_state", "received_at"], name: "index_github_webhook_deliveries_on_state_and_received_at"
    t.index ["repository_id", "head_sha"], name: "index_github_webhook_deliveries_on_repo_and_head_sha"
    t.check_constraint "attempts >= 0", name: "github_webhook_deliveries_attempts_nonnegative"
    t.check_constraint "processing_state::text = ANY (ARRAY['pending'::character varying::text, 'processed'::character varying::text, 'staged'::character varying::text, 'ignored'::character varying::text, 'failed'::character varying::text])", name: "github_webhook_deliveries_processing_state_valid"
  end

  create_table "help_request_replies", force: :cascade do |t|
    t.bigint "author_id", null: false
    t.text "body", null: false
    t.string "client_request_id", limit: 64
    t.datetime "created_at", null: false
    t.bigint "help_request_id", null: false
    t.boolean "resolved_request", default: false, null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.index ["author_id"], name: "index_help_request_replies_on_author_id"
    t.index ["help_request_id", "author_id", "client_request_id"], name: "index_help_request_replies_on_client_request", unique: true, where: "(client_request_id IS NOT NULL)"
    t.index ["help_request_id", "created_at"], name: "index_help_request_replies_thread"
  end

  create_table "help_requests", force: :cascade do |t|
    t.datetime "acknowledged_at"
    t.datetime "canceled_at"
    t.integer "category", null: false
    t.bigint "cohort_id", null: false
    t.bigint "context_id", null: false
    t.string "context_label", null: false
    t.string "context_path", null: false
    t.integer "context_source", default: 0, null: false
    t.integer "context_type", null: false
    t.datetime "created_at", null: false
    t.text "message", null: false
    t.bigint "owner_id"
    t.datetime "resolved_at"
    t.text "staff_response"
    t.integer "status", default: 0, null: false
    t.bigint "student_id", null: false
    t.datetime "updated_at", null: false
    t.integer "urgency", default: 0, null: false
    t.bigint "school_id"
    t.index "to_tsvector('simple'::regconfig, (((COALESCE(context_label, ''::character varying))::text || ' '::text) || COALESCE(message, ''::text)))", name: "index_help_requests_search_document", using: :gin
    t.index ["cohort_id", "status", "urgency", "created_at"], name: "index_help_requests_queue"
    t.index ["cohort_id"], name: "index_help_requests_on_cohort_id"
    t.index ["owner_id"], name: "index_help_requests_on_owner_id"
    t.index ["school_id", "id"], name: "idx_help_requests_school_id_id", unique: true
    t.index ["school_id", "status", "created_at"], name: "idx_help_requests_school_status_created", where: "(school_id IS NOT NULL)"
    t.index ["student_id", "cohort_id", "context_type", "context_source", "context_id"], name: "index_help_requests_one_active_context", unique: true, where: "(status = ANY (ARRAY[0, 1]))"
    t.index ["student_id", "status", "created_at"], name: "index_help_requests_student_state"
    t.index ["student_id"], name: "index_help_requests_on_student_id"
  end

  create_table "home_base_tokens", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "last_used_at"
    t.datetime "revoked_at"
    t.string "token_digest", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["token_digest"], name: "index_home_base_tokens_on_token_digest", unique: true
    t.index ["user_id"], name: "index_home_base_tokens_on_user_id"
  end

  create_table "intervention_notes", force: :cascade do |t|
    t.bigint "author_id", null: false
    t.text "body", null: false
    t.datetime "created_at", null: false
    t.bigint "intervention_id", null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.index ["author_id"], name: "index_intervention_notes_on_author_id"
    t.index ["intervention_id", "created_at"], name: "index_intervention_notes_history"
    t.index ["intervention_id"], name: "index_intervention_notes_on_intervention_id"
  end

  create_table "interventions", force: :cascade do |t|
    t.text "action_summary"
    t.datetime "created_at", null: false
    t.bigint "created_by_id", null: false
    t.bigint "enrollment_id", null: false
    t.jsonb "evidence_snapshot", default: {}, null: false
    t.datetime "follow_up_notified_at"
    t.bigint "help_request_id"
    t.datetime "next_follow_up_at"
    t.integer "outcome"
    t.bigint "owner_id", null: false
    t.text "resolution_summary"
    t.datetime "resolved_at"
    t.integer "severity", default: 0, null: false
    t.integer "status", default: 0, null: false
    t.integer "trigger_type", null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.index "to_tsvector('simple'::regconfig, COALESCE(action_summary, ''::text))", name: "index_interventions_search_document", using: :gin
    t.index ["created_by_id"], name: "index_interventions_on_created_by_id"
    t.index ["enrollment_id", "created_at"], name: "index_interventions_enrollment_history"
    t.index ["enrollment_id", "trigger_type"], name: "index_interventions_one_active_trigger", unique: true, where: "(status = ANY (ARRAY[0, 1, 2, 3]))"
    t.index ["enrollment_id"], name: "index_interventions_on_enrollment_id"
    t.index ["help_request_id"], name: "index_interventions_on_help_request_id"
    t.index ["owner_id"], name: "index_interventions_on_owner_id"
    t.index ["school_id", "enrollment_id", "id"], name: "idx_interventions_school_enrollment_id", unique: true
    t.index ["school_id", "id"], name: "idx_interventions_school_id_id", unique: true
    t.index ["school_id", "status", "created_at"], name: "idx_interventions_school_status_created", where: "(school_id IS NOT NULL)"
    t.index ["status", "next_follow_up_at"], name: "index_interventions_due_follow_up"
  end

  create_table "knowledge_check_attempts", force: :cascade do |t|
    t.boolean "correct", null: false
    t.datetime "created_at", null: false
    t.bigint "enrollment_id"
    t.bigint "knowledge_check_id", null: false
    t.integer "selected_option", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.bigint "school_id"
    t.bigint "curriculum_id"
    t.index ["enrollment_id"], name: "index_knowledge_check_attempts_on_enrollment_id"
    t.index ["knowledge_check_id"], name: "index_knowledge_check_attempts_on_knowledge_check_id"
    t.index ["user_id", "knowledge_check_id", "created_at"], name: "idx_knowledge_check_attempts_user_check_time"
    t.index ["user_id"], name: "index_knowledge_check_attempts_on_user_id"
    t.check_constraint "selected_option >= 0", name: "knowledge_check_attempts_selected_option_nonnegative"
  end

  add_check_constraint "knowledge_check_attempts", "(school_id IS NULL) = (curriculum_id IS NULL)", name: "chk_knowledge_check_attempts_ownership_keys", validate: false

  create_table "knowledge_checks", force: :cascade do |t|
    t.bigint "content_block_id", null: false
    t.integer "correct_option", null: false
    t.datetime "created_at", null: false
    t.text "explanation", null: false
    t.bigint "learning_objective_id"
    t.jsonb "options", default: [], null: false
    t.text "prompt", null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.bigint "curriculum_id"
    t.index ["content_block_id"], name: "index_knowledge_checks_on_content_block_id", unique: true
    t.index ["learning_objective_id"], name: "index_knowledge_checks_on_learning_objective_id"
    t.index ["school_id", "curriculum_id", "id"], name: "idx_knowledge_checks_school_id_curriculum_id_id", unique: true
    t.index ["school_id", "id"], name: "idx_knowledge_checks_school_id_id", unique: true
    t.check_constraint "correct_option >= 0", name: "knowledge_checks_correct_option_nonnegative"
  end

  add_check_constraint "knowledge_checks", "(school_id IS NULL) = (curriculum_id IS NULL)", name: "chk_knowledge_checks_ownership_keys", validate: false

  create_table "learner_extensions", force: :cascade do |t|
    t.bigint "enrollment_id", null: false
    t.string "scope", null: false
    t.bigint "lesson_id"
    t.bigint "module_id"
    t.integer "week_number"
    t.datetime "submissions_close_at", null: false
    t.text "reason", null: false
    t.bigint "granted_by_id", null: false
    t.datetime "granted_at", null: false
    t.datetime "removed_at"
    t.jsonb "revisions", default: [], null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.bigint "curriculum_id"
    t.index ["enrollment_id"], name: "index_learner_extensions_on_enrollment_id"
    t.index ["granted_by_id"], name: "index_learner_extensions_on_granted_by_id"
    t.index ["lesson_id"], name: "index_learner_extensions_on_lesson_id"
    t.check_constraint "length(TRIM(BOTH FROM reason)) > 0", name: "learner_extensions_reason_required"
    t.check_constraint "scope::text = 'final'::text AND lesson_id IS NULL AND module_id IS NULL AND week_number IS NULL OR scope::text = 'lesson'::text AND module_id IS NULL AND week_number IS NULL OR scope::text = 'module'::text AND lesson_id IS NULL AND module_id IS NOT NULL AND week_number IS NOT NULL AND week_number > 0", name: "learner_extensions_scope_valid"
  end

  add_check_constraint "learner_extensions", "(school_id IS NULL) = (curriculum_id IS NULL)", name: "chk_learner_extensions_ownership_keys", validate: false

  create_table "learner_nudges", force: :cascade do |t|
    t.bigint "enrollment_id", null: false
    t.string "kind", null: false
    t.string "threshold", null: false
    t.string "key", null: false
    t.boolean "essential", default: false, null: false
    t.datetime "event_at", null: false
    t.date "school_date", null: false
    t.string "title", null: false
    t.text "body"
    t.string "path", null: false
    t.string "email_status", default: "not_requested", null: false
    t.datetime "push_requested_at"
    t.datetime "push_settled_at"
    t.jsonb "web_push_attempted_notification_ids", default: [], null: false
    t.jsonb "expo_push_attempted_notification_ids", default: [], null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.index ["enrollment_id", "school_date"], name: "index_learner_nudges_on_enrollment_id_and_school_date"
    t.index ["key"], name: "index_learner_nudges_on_key", unique: true
    t.index ["push_requested_at"], name: "index_learner_nudges_on_email_pending", where: "((email_status)::text = 'pending'::text)"
    t.index ["push_requested_at"], name: "index_learner_nudges_on_push_pending", where: "((push_requested_at IS NOT NULL) AND (push_settled_at IS NULL))"
    t.check_constraint "email_status::text = ANY (ARRAY['not_requested'::character varying::text, 'pending'::character varying::text, 'sent'::character varying::text, 'failed'::character varying::text, 'not_configured'::character varying::text, 'no_address'::character varying::text])", name: "learner_nudges_email_status_valid"
    t.check_constraint "kind::text = ANY (ARRAY['due_soon'::character varying::text, 'inactive'::character varying::text, 'support_ending'::character varying::text, 'access_ending'::character varying::text])", name: "learner_nudges_kind_valid"
  end

  create_table "learning_objectives", force: :cascade do |t|
    t.boolean "active", default: true, null: false
    t.string "code", null: false
    t.datetime "created_at", null: false
    t.bigint "curriculum_id", null: false
    t.text "description"
    t.integer "position", default: 0, null: false
    t.text "success_criteria", null: false
    t.string "title", null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.index ["curriculum_id", "code"], name: "index_learning_objectives_on_curriculum_id_and_code", unique: true
    t.index ["curriculum_id"], name: "index_learning_objectives_on_curriculum_id"
    t.index ["school_id", "curriculum_id", "id"], name: "idx_learning_objectives_school_id_curriculum_id_id", unique: true
    t.check_constraint "\"position\" >= 0", name: "learning_objectives_position_nonnegative"
  end

  create_table "learning_plan_revisions", force: :cascade do |t|
    t.bigint "author_id", null: false
    t.datetime "created_at", null: false
    t.bigint "learning_plan_id", null: false
    t.jsonb "snapshot", null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.index ["author_id"], name: "index_learning_plan_revisions_on_author_id"
    t.index ["learning_plan_id"], name: "index_learning_plan_revisions_on_learning_plan_id"
  end

  create_table "learning_plans", force: :cascade do |t|
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.text "description"
    t.bigint "enrollment_id", null: false
    t.jsonb "lesson_overrides", default: [], null: false
    t.integer "lock_version", default: 0, null: false
    t.jsonb "milestones", default: [], null: false
    t.date "next_check_in_on"
    t.date "target_date"
    t.string "title", null: false
    t.datetime "updated_at", null: false
    t.string "source", default: "staff", null: false
    t.integer "pace_weeks"
    t.integer "pace_changes_count", default: 0, null: false
    t.bigint "school_id"
    t.index ["enrollment_id"], name: "index_learning_plans_on_enrollment_id", unique: true
    t.index ["school_id", "id"], name: "idx_learning_plans_school_id_id", unique: true
    t.check_constraint "pace_weeks IS NULL OR pace_weeks > 0", name: "learning_plans_pace_weeks_positive"
    t.check_constraint "source::text = ANY (ARRAY['staff'::character varying::text, 'learner_pace'::character varying::text])", name: "learning_plans_source_valid"
  end

  create_table "learning_skip_dates", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "cohort_id"
    t.date "skip_on", null: false
    t.string "label", limit: 120
    t.bigint "created_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_id"], name: "index_learning_skip_dates_on_created_by_id"
    t.index ["school_id", "cohort_id", "skip_on"], name: "idx_learning_skip_dates_cohort_unique", unique: true, where: "(cohort_id IS NOT NULL)"
    t.index ["school_id", "cohort_id"], name: "idx_learning_skip_dates_school_cohort"
    t.index ["school_id", "skip_on"], name: "idx_learning_skip_dates_school_unique", unique: true, where: "(cohort_id IS NULL)"
  end

  create_table "lesson_assignments", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "enrollment_id", null: false
    t.bigint "lesson_id", null: false
    t.date "unlock_date_override"
    t.boolean "unlocked", default: false, null: false
    t.datetime "updated_at", null: false
    t.datetime "availability_changed_at"
    t.bigint "school_id"
    t.bigint "curriculum_id"
    t.index ["enrollment_id", "lesson_id"], name: "index_lesson_assignments_on_enrollment_id_and_lesson_id", unique: true
    t.index ["enrollment_id"], name: "index_lesson_assignments_on_enrollment_id"
    t.index ["lesson_id"], name: "index_lesson_assignments_on_lesson_id"
  end

  add_check_constraint "lesson_assignments", "(school_id IS NULL) = (curriculum_id IS NULL)", name: "chk_lesson_assignments_ownership_keys", validate: false

  create_table "lesson_recordings", force: :cascade do |t|
    t.bigint "recording_id", null: false
    t.bigint "lesson_id", null: false
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.bigint "cohort_id"
    t.bigint "curriculum_id"
    t.index ["lesson_id", "position"], name: "index_lesson_recordings_on_lesson_id_and_position"
    t.index ["recording_id", "lesson_id"], name: "index_lesson_recordings_on_recording_id_and_lesson_id", unique: true
  end

  add_check_constraint "lesson_recordings", "(school_id IS NULL) = (cohort_id IS NULL) AND (school_id IS NULL) = (curriculum_id IS NULL)", name: "chk_lesson_recordings_ownership_keys", validate: false

  create_table "lessons", force: :cascade do |t|
    t.datetime "archived_at"
    t.datetime "created_at", null: false
    t.integer "lesson_type", default: 0, null: false
    t.bigint "module_id", null: false
    t.integer "position", default: 0, null: false
    t.integer "release_day", default: 0, null: false
    t.boolean "required", default: true, null: false
    t.boolean "requires_submission", default: false, null: false
    t.string "title", null: false
    t.datetime "updated_at", null: false
    t.boolean "published", default: true, null: false
    t.bigint "school_id"
    t.bigint "curriculum_id"
    t.string "video_layout", default: "stacked", null: false
    t.index "to_tsvector('simple'::regconfig, (COALESCE(title, ''::character varying))::text)", name: "index_lessons_search_document", using: :gin
    t.index ["module_id", "archived_at", "release_day", "position"], name: "idx_lessons_module_archive_release_position"
    t.index ["module_id", "position"], name: "index_lessons_on_module_id_and_position"
    t.index ["module_id", "release_day"], name: "index_lessons_on_module_id_and_release_day"
    t.index ["module_id"], name: "index_lessons_on_module_id"
    t.index ["school_id", "curriculum_id", "id"], name: "idx_lessons_school_id_curriculum_id_id", unique: true
  end

  add_check_constraint "lessons", "(school_id IS NULL) = (curriculum_id IS NULL)", name: "chk_lessons_ownership_keys", validate: false

  create_table "message_attachments", force: :cascade do |t|
    t.bigint "byte_size", null: false
    t.string "content_type", null: false
    t.datetime "created_at", null: false
    t.string "filename", null: false
    t.bigint "message_id", null: false
    t.string "s3_key", null: false
    t.datetime "updated_at", null: false
    t.bigint "uploaded_by_id", null: false
    t.bigint "school_id"
    t.index ["message_id"], name: "index_message_attachments_on_message_id"
    t.index ["s3_key"], name: "index_message_attachments_on_s3_key", unique: true
    t.index ["school_id", "message_id"], name: "idx_message_attachments_school_id_message_id"
    t.index ["uploaded_by_id"], name: "index_message_attachments_on_uploaded_by_id"
  end

  create_table "message_preferences", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.boolean "muted", default: false, null: false
    t.bigint "target_id", null: false
    t.string "target_type", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.bigint "school_id"
    t.bigint "channel_id"
    t.bigint "direct_conversation_id"
    t.index ["school_id", "user_id"], name: "idx_message_preferences_school_id_user_id"
    t.index ["target_type", "target_id"], name: "index_message_preferences_on_target"
    t.index ["user_id", "target_type", "target_id"], name: "idx_message_preferences_unique", unique: true
    t.index ["user_id"], name: "index_message_preferences_on_user_id"
  end

  add_check_constraint "message_preferences", "school_id IS NULL OR (channel_id IS NOT NULL) <> (direct_conversation_id IS NOT NULL) AND (channel_id IS NOT NULL AND target_type::text = 'Channel'::text AND target_id = channel_id OR direct_conversation_id IS NOT NULL AND target_type::text = 'DirectConversation'::text AND target_id = direct_conversation_id)", name: "message_preferences_one_target", validate: false

  create_table "message_reactions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "emoji", null: false
    t.bigint "message_id", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.bigint "school_id"
    t.index ["message_id", "user_id", "emoji"], name: "idx_message_reactions_unique", unique: true
    t.index ["message_id"], name: "index_message_reactions_on_message_id"
    t.index ["school_id", "message_id"], name: "idx_message_reactions_school_id_message_id"
    t.index ["user_id"], name: "index_message_reactions_on_user_id"
  end

  create_table "messages", force: :cascade do |t|
    t.bigint "author_id", null: false
    t.text "body"
    t.string "broadcast_delivery_claim", limit: 36
    t.datetime "broadcast_delivery_started_at"
    t.jsonb "broadcast_recipient_ids", default: [], null: false
    t.datetime "broadcasts_delivered_at"
    t.bigint "channel_id"
    t.string "client_message_id", limit: 100
    t.datetime "created_at", null: false
    t.datetime "deleted_at"
    t.boolean "delivery_push_requested", default: true, null: false
    t.datetime "delivery_recovery_attempted_at", default: "1970-01-01 00:00:00", null: false
    t.boolean "delivery_tracking_requested", default: false, null: false
    t.bigint "direct_conversation_id"
    t.datetime "edited_at"
    t.string "email_application", limit: 16
    t.jsonb "expo_push_attempted_notification_ids", default: [], null: false
    t.bigint "mention_user_ids", default: [], null: false, array: true
    t.datetime "notifications_delivered_at"
    t.string "notifications_delivery_claim", limit: 36
    t.datetime "notifications_delivery_started_at"
    t.bigint "parent_message_id"
    t.datetime "pinned_at"
    t.bigint "pinned_by_id"
    t.string "thread_broadcast_delivery_claim", limit: 36
    t.datetime "thread_broadcast_delivery_started_at"
    t.jsonb "thread_broadcast_recipient_ids", default: [], null: false
    t.datetime "thread_broadcasts_delivered_at"
    t.datetime "updated_at", null: false
    t.jsonb "web_push_attempted_notification_ids", default: [], null: false
    t.bigint "agent_posting_token_id"
    t.string "sent_via_label", limit: 60
    t.string "source_type", limit: 32
    t.bigint "source_id"
    t.bigint "school_id"
    t.index "to_tsvector('simple'::regconfig, COALESCE(body, ''::text))", name: "index_messages_search_document", using: :gin
    t.index ["agent_posting_token_id"], name: "idx_messages_on_agent_posting_token", where: "(agent_posting_token_id IS NOT NULL)"
    t.index ["author_id", "client_message_id"], name: "idx_messages_on_author_and_client_message_id", unique: true, where: "(client_message_id IS NOT NULL)"
    t.index ["author_id"], name: "index_messages_on_author_id"
    t.index ["channel_id", "created_at"], name: "index_messages_on_channel_id_and_created_at"
    t.index ["channel_id", "deleted_at"], name: "index_messages_on_channel_id_and_deleted_at"
    t.index ["channel_id"], name: "index_messages_on_channel_id"
    t.index ["delivery_recovery_attempted_at", "id"], name: "idx_messages_delivery_recovery_due", where: "((delivery_tracking_requested = true) AND ((notifications_delivered_at IS NULL) OR (broadcasts_delivered_at IS NULL) OR ((parent_message_id IS NOT NULL) AND (thread_broadcasts_delivered_at IS NULL))))"
    t.index ["direct_conversation_id", "created_at"], name: "idx_messages_on_direct_conversation_created"
    t.index ["direct_conversation_id"], name: "index_messages_on_direct_conversation_id"
    t.index ["parent_message_id"], name: "index_messages_on_parent_message_id"
    t.index ["pinned_at"], name: "index_messages_on_pinned_at"
    t.index ["pinned_by_id"], name: "index_messages_on_pinned_by_id"
    t.index ["school_id", "channel_id", "id"], name: "idx_messages_school_id_channel_id_id", unique: true
    t.index ["school_id", "direct_conversation_id", "id"], name: "idx_messages_school_id_dm_id_id", unique: true
    t.index ["school_id", "id"], name: "idx_messages_school_id_id", unique: true
    t.check_constraint "(source_type IS NULL) = (source_id IS NULL) AND (source_type IS NULL OR (source_type::text = ANY (ARRAY['Lesson'::character varying::text, 'Submission'::character varying::text, 'HelpRequest'::character varying::text, 'Intervention'::character varying::text, 'StudyHelperThread'::character varying::text])))", name: "messages_source_pair"
    t.check_constraint "email_application IS NULL OR email_application::text = 'csg_learn'::text", name: "messages_email_application_valid"
  end

  add_check_constraint "messages", "(channel_id IS NOT NULL) <> (direct_conversation_id IS NOT NULL)", name: "messages_one_destination", validate: false

  create_table "mobile_push_tokens", force: :cascade do |t|
    t.string "app_version"
    t.datetime "created_at", null: false
    t.string "device_id"
    t.datetime "failed_at"
    t.datetime "last_seen_at", null: false
    t.string "platform", null: false
    t.string "token", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["token"], name: "index_mobile_push_tokens_on_token", unique: true
    t.index ["user_id", "failed_at"], name: "index_mobile_push_tokens_on_user_id_and_failed_at"
    t.index ["user_id"], name: "index_mobile_push_tokens_on_user_id"
  end

  create_table "module_assignments", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "enrollment_id", null: false
    t.bigint "module_id", null: false
    t.date "unlock_date_override"
    t.boolean "unlocked", default: true, null: false
    t.datetime "updated_at", null: false
    t.datetime "availability_changed_at"
    t.bigint "school_id"
    t.bigint "curriculum_id"
    t.index ["enrollment_id", "module_id"], name: "index_module_assignments_on_enrollment_id_and_module_id", unique: true
    t.index ["enrollment_id"], name: "index_module_assignments_on_enrollment_id"
    t.index ["module_id"], name: "index_module_assignments_on_module_id"
  end

  add_check_constraint "module_assignments", "(school_id IS NULL) = (curriculum_id IS NULL)", name: "chk_module_assignments_ownership_keys", validate: false

  create_table "modules", force: :cascade do |t|
    t.string "course_package_key"
    t.datetime "created_at", null: false
    t.bigint "curriculum_id", null: false
    t.integer "day_offset", default: 0, null: false
    t.text "description"
    t.integer "module_type", default: 0, null: false
    t.string "name", null: false
    t.integer "position", default: 0, null: false
    t.string "schedule_days", default: "weekdays", null: false
    t.integer "total_days"
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.index "to_tsvector('simple'::regconfig, (((COALESCE(name, ''::character varying))::text || ' '::text) || COALESCE(description, ''::text)))", name: "index_modules_search_document", using: :gin
    t.index ["curriculum_id", "course_package_key"], name: "index_modules_on_curriculum_id_and_course_package_key", unique: true
    t.index ["curriculum_id", "position"], name: "index_modules_on_curriculum_id_and_position"
    t.index ["curriculum_id"], name: "index_modules_on_curriculum_id"
    t.index ["school_id", "curriculum_id", "id"], name: "idx_modules_school_id_curriculum_id_id", unique: true
  end

  create_table "notifications", force: :cascade do |t|
    t.bigint "actor_id"
    t.text "body"
    t.datetime "created_at", null: false
    t.string "email_application", limit: 16
    t.bigint "notifiable_id", null: false
    t.string "notifiable_type", null: false
    t.integer "notification_type", default: 0, null: false
    t.string "path", null: false
    t.datetime "read_at"
    t.string "title", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.bigint "school_id"
    t.string "legacy_push_retirement_reason"
    t.jsonb "legacy_push_retirement_audit"
    t.index ["actor_id"], name: "index_notifications_on_actor_id"
    t.index ["notifiable_type", "notifiable_id", "user_id"], name: "index_notifications_unique_source_per_user", unique: true
    t.index ["notifiable_type", "notifiable_id"], name: "index_notifications_on_notifiable"
    t.index ["school_id", "user_id", "read_at", "created_at"], name: "idx_notifications_school_id_user_read_created"
    t.index ["user_id", "read_at", "created_at"], name: "index_notifications_on_user_id_and_read_at_and_created_at"
    t.index ["user_id"], name: "index_notifications_on_user_id"
    t.check_constraint "email_application IS NULL OR email_application::text = 'csg_learn'::text", name: "notifications_email_application_valid"
  end

  add_check_constraint "notifications", "school_id IS NULL OR notification_type <> 10", name: "notifications_scope_shape", validate: false

  create_table "objective_alignments", force: :cascade do |t|
    t.bigint "content_block_id"
    t.datetime "created_at", null: false
    t.bigint "learning_objective_id", null: false
    t.bigint "lesson_id", null: false
    t.integer "position", default: 0, null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.bigint "curriculum_id"
    t.index ["content_block_id", "learning_objective_id"], name: "idx_objective_alignments_unique_block", unique: true, where: "(content_block_id IS NOT NULL)"
    t.index ["content_block_id"], name: "index_objective_alignments_on_content_block_id"
    t.index ["learning_objective_id"], name: "index_objective_alignments_on_learning_objective_id"
    t.index ["lesson_id", "learning_objective_id"], name: "idx_objective_alignments_unique_lesson", unique: true, where: "(content_block_id IS NULL)"
    t.index ["lesson_id"], name: "index_objective_alignments_on_lesson_id"
    t.check_constraint "\"position\" >= 0", name: "objective_alignments_position_nonnegative"
  end

  add_check_constraint "objective_alignments", "(school_id IS NULL) = (curriculum_id IS NULL)", name: "chk_objective_alignments_ownership_keys", validate: false

  create_table "observer_acknowledgements", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "user_id", null: false
    t.string "version", limit: 32, null: false
    t.datetime "accepted_at", null: false
    t.index ["school_id", "user_id", "version"], name: "idx_observer_acknowledgements_school_user_version", unique: true
    t.index ["user_id"], name: "index_observer_acknowledgements_on_user_id"
    t.check_constraint "btrim(version::text) <> ''::text", name: "chk_observer_acknowledgements_version_present"
  end

  create_table "office_hours", force: :cascade do |t|
    t.boolean "active", default: true, null: false
    t.bigint "cohort_id", null: false
    t.datetime "created_at", null: false
    t.bigint "created_by_id"
    t.text "description"
    t.datetime "ends_at", null: false
    t.integer "event_kind", default: 0, null: false
    t.string "meeting_url", null: false
    t.integer "recurrence", default: 0, null: false
    t.datetime "starts_at", null: false
    t.string "timezone", default: "Pacific/Guam", null: false
    t.string "title", null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.index ["cohort_id", "active", "starts_at"], name: "index_office_hours_on_cohort_id_and_active_and_starts_at"
    t.index ["cohort_id", "event_kind", "active"], name: "index_office_hours_on_cohort_kind_and_active"
    t.index ["cohort_id"], name: "index_office_hours_on_cohort_id"
    t.index ["created_by_id"], name: "index_office_hours_on_created_by_id"
  end

  create_table "ownership_stamp_entries", force: :cascade do |t|
    t.string "run_id", limit: 64, null: false
    t.string "table_name", limit: 63, null: false
    t.bigint "row_id", null: false
    t.string "key_columns", default: [], null: false, array: true
    t.datetime "stamped_at", null: false
    t.datetime "unstamped_at"
    t.string "unstamped_by_run_id", limit: 64
    t.index ["run_id", "table_name", "row_id"], name: "idx_ownership_stamp_entries_run_table_row", unique: true
    t.index ["table_name", "row_id"], name: "idx_ownership_stamp_entries_table_row"
  end

  create_table "ownership_stamp_runs", force: :cascade do |t|
    t.string "run_id", limit: 64, null: false
    t.string "kind", limit: 16, null: false
    t.string "status", limit: 16, default: "running", null: false
    t.string "target_run_id", limit: 64
    t.string "release", limit: 64
    t.bigint "row_count", default: 0, null: false
    t.datetime "started_at", null: false
    t.datetime "finished_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "(1)", name: "idx_ownership_stamp_runs_one_running", unique: true, where: "((status)::text = 'running'::text)"
    t.index ["run_id"], name: "index_ownership_stamp_runs_on_run_id", unique: true
    t.check_constraint "kind::text = ANY (ARRAY['stamp'::character varying::text, 'unstamp'::character varying::text])", name: "chk_ownership_stamp_runs_kind"
    t.check_constraint "status::text = ANY (ARRAY['running'::character varying::text, 'finished'::character varying::text, 'interrupted'::character varying::text, 'abandoned'::character varying::text])", name: "chk_ownership_stamp_runs_status"
  end

  create_table "pending_s3_deletions", force: :cascade do |t|
    t.string "key", limit: 1024, null: false
    t.string "reason", limit: 80, null: false
    t.integer "attempts", default: 0, null: false
    t.datetime "next_attempt_at", null: false
    t.string "last_error", limit: 200
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.index ["key"], name: "index_pending_s3_deletions_on_key", unique: true
    t.index ["next_attempt_at"], name: "index_pending_s3_deletions_on_next_attempt_at"
    t.index ["school_id", "next_attempt_at"], name: "idx_pending_s3_deletions_school_id_next_attempt_at"
  end

  create_table "pending_school_mail_acceptances", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.string "provider_id", null: false
    t.string "recipient_digest", null: false
    t.datetime "created_at", null: false
    t.index ["provider_id"], name: "index_pending_school_mail_acceptances_on_provider_id", unique: true
  end

  create_table "platform_maintenance_states", force: :cascade do |t|
    t.boolean "enabled", default: false, null: false
    t.text "reason"
    t.datetime "ends_at"
    t.integer "retry_after_seconds", default: 300, null: false
    t.string "updated_by", limit: 120
    t.datetime "enabled_at"
    t.datetime "disabled_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.check_constraint "id = 1", name: "platform_maintenance_states_singleton"
    t.check_constraint "retry_after_seconds > 0 AND retry_after_seconds <= 86400", name: "platform_maintenance_states_retry_after_valid"
  end

  create_table "private_meeting_booking_events", force: :cascade do |t|
    t.string "action", null: false
    t.bigint "actor_id", null: false
    t.datetime "created_at", null: false
    t.jsonb "details", default: {}, null: false
    t.bigint "private_meeting_booking_id", null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.index ["actor_id"], name: "index_private_meeting_booking_events_on_actor_id"
    t.index ["private_meeting_booking_id"], name: "idx_private_meeting_events_booking"
  end

  create_table "private_meeting_bookings", force: :cascade do |t|
    t.bigint "cohort_id", null: false
    t.datetime "created_at", null: false
    t.datetime "ends_at", null: false
    t.bigint "enrollment_id", null: false
    t.bigint "instructor_id", null: false
    t.bigint "private_meeting_slot_id", null: false
    t.datetime "starts_at", null: false
    t.integer "status", default: 0, null: false
    t.integer "student_change_count", default: 0, null: false
    t.bigint "student_id", null: false
    t.datetime "updated_at", null: false
    t.integer "week_number", null: false
    t.string "zoom_url"
    t.bigint "school_id"
    t.index ["cohort_id"], name: "index_private_meeting_bookings_on_cohort_id"
    t.index ["enrollment_id", "week_number"], name: "private_meeting_one_confirmed_per_week", unique: true, where: "(status = 0)"
    t.index ["enrollment_id"], name: "index_private_meeting_bookings_on_enrollment_id"
    t.index ["instructor_id"], name: "index_private_meeting_bookings_on_instructor_id"
    t.index ["private_meeting_slot_id"], name: "index_private_meeting_bookings_on_private_meeting_slot_id"
    t.index ["private_meeting_slot_id"], name: "private_meeting_one_confirmed_per_slot", unique: true, where: "(status = 0)"
    t.index ["school_id", "id"], name: "idx_pm_bookings_school_id_id", unique: true
    t.index ["student_id"], name: "index_private_meeting_bookings_on_student_id"
    t.check_constraint "ends_at > starts_at AND week_number > 0 AND student_change_count >= 0", name: "private_meeting_booking_valid_range"
    t.exclusion_constraint "instructor_id WITH =, tsrange(starts_at, (ends_at + 'PT15M'::interval), '[)'::text) WITH &&", where: "status = 0", using: :gist, name: "private_meeting_bookings_no_instructor_overlap"
    t.exclusion_constraint "student_id WITH =, tsrange(starts_at, ends_at, '[)'::text) WITH &&", where: "status = 0", using: :gist, name: "private_meeting_bookings_no_student_overlap"
  end

  create_table "private_meeting_configs", force: :cascade do |t|
    t.bigint "cohort_id", null: false
    t.datetime "created_at", null: false
    t.integer "duration_minutes", default: 60, null: false
    t.boolean "enabled", default: true, null: false
    t.bigint "instructor_id", null: false
    t.integer "max_student_changes", default: 1, null: false
    t.integer "reschedule_cutoff_hours", default: 24, null: false
    t.string "timezone", default: "Pacific/Guam", null: false
    t.datetime "updated_at", null: false
    t.integer "weeks", default: 3, null: false
    t.bigint "school_id"
    t.index ["cohort_id"], name: "index_private_meeting_configs_on_cohort_id", unique: true
    t.index ["instructor_id"], name: "index_private_meeting_configs_on_instructor_id"
    t.index ["school_id", "cohort_id", "id"], name: "idx_pm_configs_school_cohort_id", unique: true
    t.check_constraint "duration_minutes > 0 AND weeks > 0 AND reschedule_cutoff_hours >= 0 AND max_student_changes >= 0", name: "private_meeting_config_positive_policy"
  end

  create_table "private_meeting_slots", force: :cascade do |t|
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "ends_at", null: false
    t.bigint "instructor_id", null: false
    t.bigint "private_meeting_config_id", null: false
    t.datetime "starts_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.bigint "cohort_id"
    t.index ["instructor_id"], name: "index_private_meeting_slots_on_instructor_id"
    t.index ["private_meeting_config_id", "starts_at"], name: "idx_on_private_meeting_config_id_starts_at_70ff1018c5"
    t.index ["private_meeting_config_id"], name: "index_private_meeting_slots_on_private_meeting_config_id"
    t.index ["school_id", "cohort_id", "instructor_id", "id"], name: "idx_pm_slots_school_cohort_instructor_id", unique: true
    t.check_constraint "ends_at > starts_at", name: "private_meeting_slot_positive_duration"
    t.exclusion_constraint "instructor_id WITH =, tsrange(starts_at, (ends_at + 'PT15M'::interval), '[)'::text) WITH &&", where: "active = true", using: :gist, name: "private_meeting_slots_no_instructor_overlap"
  end

  add_check_constraint "private_meeting_slots", "(school_id IS NULL) = (cohort_id IS NULL)", name: "chk_pm_slots_ownership_keys", validate: false

  create_table "progresses", force: :cascade do |t|
    t.datetime "completed_at"
    t.bigint "content_block_id", null: false
    t.datetime "created_at", null: false
    t.bigint "enrollment_id"
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.integer "video_duration"
    t.integer "video_last_position", default: 0
    t.integer "video_total_watched", default: 0
    t.datetime "watch_credit_at"
    t.float "watch_credit_fraction", default: 0.0, null: false
    t.jsonb "completed_video_sections", default: {}, null: false
    t.bigint "school_id"
    t.bigint "curriculum_id"
    t.index ["content_block_id"], name: "index_progresses_on_content_block_id"
    t.index ["enrollment_id", "content_block_id"], name: "idx_progresses_enrollment_block", unique: true, where: "(enrollment_id IS NOT NULL)"
    t.index ["enrollment_id"], name: "index_progresses_on_enrollment_id"
    t.index ["school_id", "user_id"], name: "idx_progresses_school_user", where: "(school_id IS NOT NULL)"
    t.index ["user_id", "content_block_id"], name: "idx_progresses_legacy_user_block", unique: true, where: "(enrollment_id IS NULL)"
    t.index ["user_id"], name: "index_progresses_on_user_id"
  end

  add_check_constraint "progresses", "(school_id IS NULL) = (curriculum_id IS NULL)", name: "chk_progresses_ownership_keys", validate: false

  create_table "push_subscriptions", force: :cascade do |t|
    t.string "auth", null: false
    t.datetime "created_at", null: false
    t.text "endpoint", null: false
    t.datetime "failed_at"
    t.datetime "last_seen_at"
    t.string "p256dh", null: false
    t.datetime "updated_at", null: false
    t.string "user_agent"
    t.bigint "user_id", null: false
    t.index ["endpoint"], name: "index_push_subscriptions_on_endpoint", unique: true
    t.index ["user_id", "failed_at"], name: "index_push_subscriptions_on_user_id_and_failed_at"
    t.index ["user_id"], name: "index_push_subscriptions_on_user_id"
  end

  create_table "recording_plays", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "recording_id", null: false
    t.uuid "play_id", null: false
    t.boolean "public_link", null: false
    t.bigint "user_id"
    t.datetime "created_at", null: false
    t.index ["recording_id", "play_id"], name: "index_recording_plays_on_recording_id_and_play_id", unique: true
    t.index ["school_id", "user_id"], name: "index_recording_plays_on_school_id_and_user_id"
    t.check_constraint "NOT public_link OR user_id IS NULL", name: "anonymous_public_plays"
  end

  create_table "recording_shares", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "recording_id", null: false
    t.uuid "revision", null: false
    t.string "token_digest"
    t.text "encrypted_token"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["recording_id"], name: "index_recording_shares_on_recording_id", unique: true
    t.index ["token_digest"], name: "index_recording_shares_on_token_digest", unique: true
    t.check_constraint "(token_digest IS NULL) = (encrypted_token IS NULL)", name: "recording_share_token_pair"
  end

  create_table "recordings", force: :cascade do |t|
    t.bigint "cohort_id", null: false
    t.string "content_type"
    t.datetime "created_at", null: false
    t.text "description"
    t.integer "duration_seconds"
    t.bigint "file_size"
    t.string "legacy_key"
    t.integer "position", default: 0, null: false
    t.datetime "recorded_date"
    t.string "s3_key"
    t.string "source_kind", default: "uploaded", null: false
    t.text "source_url"
    t.integer "status", default: 0, null: false
    t.string "title", null: false
    t.datetime "updated_at", null: false
    t.bigint "uploaded_by_id"
    t.datetime "published_at"
    t.bigint "school_id"
    t.index "to_tsvector('simple'::regconfig, (((COALESCE(title, ''::character varying))::text || ' '::text) || COALESCE(description, ''::text)))", name: "index_recordings_search_document", using: :gin
    t.index ["cohort_id", "legacy_key"], name: "index_recordings_on_cohort_id_and_legacy_key", unique: true, where: "(legacy_key IS NOT NULL)"
    t.index ["cohort_id", "position"], name: "index_recordings_on_cohort_id_and_position"
    t.index ["cohort_id", "status", "position"], name: "index_recordings_on_cohort_id_and_status_and_position"
    t.index ["cohort_id"], name: "index_recordings_on_cohort_id"
    t.index ["s3_key"], name: "index_recordings_on_s3_key", unique: true
    t.index ["school_id", "cohort_id", "id"], name: "idx_recordings_school_id_cohort_id_id", unique: true
    t.index ["school_id", "id"], name: "idx_recordings_school_id_id", unique: true
    t.index ["uploaded_by_id"], name: "index_recordings_on_uploaded_by_id"
  end

  create_table "recovery_plan_check_ins", force: :cascade do |t|
    t.bigint "author_id", null: false
    t.text "body", null: false
    t.datetime "created_at", null: false
    t.datetime "next_check_in_at"
    t.bigint "recovery_plan_id", null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.index ["author_id"], name: "index_recovery_plan_check_ins_on_author_id"
    t.index ["recovery_plan_id", "created_at"], name: "index_recovery_plan_check_ins_history"
    t.index ["recovery_plan_id"], name: "index_recovery_plan_check_ins_on_recovery_plan_id"
  end

  create_table "recovery_plans", force: :cascade do |t|
    t.string "check_in_cadence", default: "weekly", null: false
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.bigint "created_by_id", null: false
    t.bigint "enrollment_id", null: false
    t.bigint "enrollment_restart_id"
    t.bigint "intervention_id"
    t.datetime "last_check_in_at"
    t.datetime "next_check_in_at", null: false
    t.text "optional_scope"
    t.text "outcome"
    t.bigint "owner_id", null: false
    t.text "required_scope", null: false
    t.integer "source", null: false
    t.integer "status", default: 0, null: false
    t.string "target_pace", null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.index ["created_by_id"], name: "index_recovery_plans_on_created_by_id"
    t.index ["enrollment_id"], name: "index_recovery_plans_on_enrollment_id"
    t.index ["enrollment_id"], name: "index_recovery_plans_one_active", unique: true, where: "(status = 0)"
    t.index ["enrollment_restart_id"], name: "index_recovery_plans_on_enrollment_restart_id"
    t.index ["intervention_id"], name: "index_recovery_plans_on_intervention_id"
    t.index ["owner_id"], name: "index_recovery_plans_on_owner_id"
    t.index ["school_id", "id"], name: "idx_recovery_plans_school_id_id", unique: true
    t.index ["school_id", "status", "created_at"], name: "idx_recovery_plans_school_status_created", where: "(school_id IS NOT NULL)"
    t.index ["status", "next_check_in_at"], name: "index_recovery_plans_due_check_in"
  end

  create_table "resend_mail_events", force: :cascade do |t|
    t.string "webhook_id", null: false
    t.string "provider_id", null: false
    t.string "recipient_digest", null: false
    t.string "kind", null: false
    t.boolean "suppress", null: false
    t.datetime "created_at", null: false
    t.datetime "reputation_checked_at"
    t.index ["created_at"], name: "index_resend_mail_events_reputation_pending", where: "(reputation_checked_at IS NULL)"
    t.index ["provider_id", "recipient_digest"], name: "index_resend_mail_events_on_provider_id_and_recipient_digest"
    t.index ["webhook_id"], name: "index_resend_mail_events_on_webhook_id", unique: true
  end

  create_table "rubric_criteria", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.text "description", null: false
    t.bigint "learning_objective_id"
    t.integer "position", default: 0, null: false
    t.bigint "rubric_id", null: false
    t.string "title", null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.bigint "curriculum_id"
    t.index ["learning_objective_id"], name: "index_rubric_criteria_on_learning_objective_id"
    t.index ["rubric_id"], name: "index_rubric_criteria_on_rubric_id"
    t.index ["school_id", "rubric_id", "id"], name: "idx_rubric_criteria_school_id_rubric_id_id", unique: true
    t.check_constraint "\"position\" >= 0", name: "rubric_criteria_position_nonnegative"
  end

  add_check_constraint "rubric_criteria", "(school_id IS NULL) = (curriculum_id IS NULL)", name: "chk_rubric_criteria_ownership_keys", validate: false

  create_table "rubrics", force: :cascade do |t|
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.bigint "curriculum_id", null: false
    t.text "description"
    t.string "title", null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.index ["curriculum_id"], name: "index_rubrics_on_curriculum_id"
    t.index ["school_id", "curriculum_id", "id"], name: "idx_rubrics_school_id_curriculum_id_id", unique: true
  end

  create_table "s3_object_grants", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "actor_id", null: false
    t.string "s3_key", limit: 1024, null: false
    t.string "purpose", limit: 64, null: false
    t.string "parent_type", limit: 64, null: false
    t.bigint "parent_id", null: false
    t.string "multipart_upload_id", limit: 255
    t.string "multipart_nonce"
    t.string "completion_attempt_token"
    t.datetime "attach_until"
    t.string "content_type", limit: 160
    t.bigint "max_size"
    t.string "state", limit: 20, default: "issued", null: false
    t.datetime "expires_at", null: false
    t.datetime "completed_at"
    t.datetime "aborted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "completion_claimed_at"
    t.index ["s3_key"], name: "index_s3_object_grants_on_s3_key", unique: true
    t.index ["school_id", "actor_id", "id"], name: "idx_s3_object_grants_school_id_actor_id_id", unique: true
    t.index ["school_id", "id"], name: "idx_s3_object_grants_school_id_id", unique: true
    t.index ["school_id", "parent_type", "parent_id"], name: "idx_s3_object_grants_school_parent"
    t.index ["state", "expires_at"], name: "idx_s3_object_grants_state_expires_at"
    t.check_constraint "(purpose::text = ANY (ARRAY['recording_multipart_upload'::character varying::text, 'content_video_multipart_upload'::character varying::text, 'lesson_video_new_multipart'::character varying::text])) = (multipart_upload_id IS NOT NULL)", name: "chk_s3_object_grants_multipart_binding"
    t.check_constraint "parent_type::text = ANY (ARRAY['Cohort'::character varying::text, 'CohortFile'::character varying::text, 'CohortFileVersion'::character varying::text, 'Curriculum'::character varying::text, 'CurriculumFile'::character varying::text, 'CurriculumResource'::character varying::text, 'Lesson'::character varying::text, 'ContentBlock'::character varying::text, 'Channel'::character varying::text, 'DirectConversation'::character varying::text])", name: "chk_s3_object_grants_parent_type_valid"
    t.check_constraint "purpose::text = ANY (ARRAY['cohort_file_upload'::character varying::text, 'cohort_file_version_upload'::character varying::text, 'curriculum_file_upload'::character varying::text, 'curriculum_resource_upload'::character varying::text, 'recording_upload'::character varying::text, 'recording_multipart_upload'::character varying::text, 'content_video_upload'::character varying::text, 'content_video_multipart_upload'::character varying::text, 'lesson_video_new'::character varying::text, 'lesson_video_new_multipart'::character varying::text, 'message_attachment_upload'::character varying::text])", name: "chk_s3_object_grants_purpose_valid"
    t.check_constraint "state::text = ANY (ARRAY['issued'::character varying::text, 'completing'::character varying::text, 'uploaded'::character varying::text, 'completed'::character varying::text, 'cancelled'::character varying::text, 'aborted'::character varying::text])", name: "chk_s3_object_grants_state_valid"
  end

  create_table "scheduled_notification_attempts", force: :cascade do |t|
    t.string "key", null: false
    t.datetime "created_at", null: false
    t.index ["key"], name: "index_scheduled_notification_attempts_on_key", unique: true
  end

  create_table "scheduled_task_runs", force: :cascade do |t|
    t.string "name", null: false
    t.datetime "last_succeeded_at"
    t.date "last_school_date"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "last_attempted_at"
    t.jsonb "last_result", default: {}, null: false
    t.index ["name"], name: "index_scheduled_task_runs_on_name", unique: true
  end

  create_table "school_access_audits", force: :cascade do |t|
    t.bigint "actor_id", null: false
    t.bigint "school_id", null: false
    t.bigint "cohort_id", null: false
    t.bigint "actor_reference_id"
    t.bigint "cohort_reference_id"
    t.string "export_kind", null: false
    t.integer "row_count", null: false
    t.string "request_id", null: false
    t.datetime "created_at", null: false
    t.index ["actor_id"], name: "index_school_access_audits_on_actor_id"
    t.index ["actor_reference_id"], name: "index_school_access_audits_on_actor_reference_id"
    t.index ["cohort_reference_id"], name: "index_school_access_audits_on_cohort_reference_id"
    t.index ["school_id"], name: "index_school_access_audits_on_school_id"
    t.check_constraint "row_count >= 0", name: "school_access_audits_nonnegative_row_count"
  end

  create_table "school_audit_events", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "actor_id"
    t.string "actor_kind", null: false
    t.string "actor_label"
    t.string "action", null: false
    t.string "subject_type", null: false
    t.bigint "subject_id"
    t.jsonb "changeset", default: {}, null: false
    t.jsonb "details", default: {}, null: false
    t.string "request_id"
    t.datetime "created_at", null: false
    t.index ["school_id", "action"], name: "idx_school_audit_events_school_action"
    t.index ["school_id", "created_at", "id"], name: "idx_school_audit_events_school_created"
    t.check_constraint "actor_kind::text = 'system'::text OR actor_id IS NOT NULL", name: "school_audit_events_actor_present"
    t.check_constraint "actor_kind::text = ANY (ARRAY['user'::character varying::text, 'platform_owner'::character varying::text, 'system'::character varying::text])", name: "school_audit_events_actor_kind_valid"
  end

  create_table "school_community_policies", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.string "version", limit: 32, null: false
    t.string "privacy_url", limit: 500
    t.string "terms_url", limit: 500
    t.string "deletion_url", limit: 500
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["school_id"], name: "idx_school_community_policies_school_id", unique: true
    t.check_constraint "btrim(version::text) <> ''::text", name: "chk_school_community_policies_version_present"
  end

  create_table "school_delivery_alerts", force: :cascade do |t|
    t.bigint "school_id"
    t.string "kind", limit: 64, null: false
    t.integer "count", null: false
    t.integer "threshold", null: false
    t.datetime "window_start", null: false
    t.string "dedupe_key", limit: 64, null: false
    t.datetime "created_at", null: false
    t.index "COALESCE(school_id, (0)::bigint), kind, dedupe_key", name: "index_school_delivery_alerts_dedupe", unique: true
    t.index ["school_id", "kind", "created_at"], name: "index_school_delivery_alerts_on_school_kind_created"
  end

  create_table "school_mail_deliveries", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.string "provider_id", null: false
    t.string "recipient_digest", null: false
    t.datetime "created_at", null: false
    t.index ["provider_id"], name: "index_school_mail_deliveries_on_provider_id", unique: true
    t.index ["school_id", "recipient_digest"], name: "index_school_mail_deliveries_on_school_id_and_recipient_digest"
  end

  create_table "school_mail_suppression_reversals", force: :cascade do |t|
    t.bigint "resend_mail_event_id", null: false
    t.string "operator", null: false
    t.text "reason", null: false
    t.datetime "created_at", null: false
    t.index ["resend_mail_event_id"], name: "idx_on_resend_mail_event_id_93653d909c", unique: true
  end

  create_table "school_memberships", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "user_id", null: false
    t.string "role", null: false
    t.string "state", default: "pending", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "invitation_sent_at"
    t.jsonb "invitation_dispatch"
    t.boolean "optional_cohort_email_enabled"
    t.index ["school_id", "state", "role"], name: "index_school_memberships_on_school_id_and_state_and_role"
    t.index ["school_id", "user_id"], name: "index_school_memberships_on_school_id_and_user_id", unique: true
    t.index ["user_id"], name: "index_school_memberships_on_user_id"
    t.check_constraint "state::text = ANY (ARRAY['pending'::character varying::text, 'active'::character varying::text, 'paused'::character varying::text, 'revoked'::character varying::text])", name: "school_memberships_state_valid"
  end

  add_check_constraint "school_memberships", "role::text = ANY (ARRAY['student'::character varying::text, 'instructor'::character varying::text, 'admin'::character varying::text, 'observer'::character varying::text])", name: "school_memberships_observer_role_valid", validate: false

  create_table "school_send_holds", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.string "reason", limit: 32, null: false
    t.jsonb "detail", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "released_at"
    t.bigint "released_by_id"
    t.string "release_note", limit: 500
    t.index ["school_id", "created_at"], name: "index_school_send_holds_on_school_id_and_created_at"
    t.index ["school_id"], name: "index_school_send_holds_one_active", unique: true, where: "(released_at IS NULL)"
    t.check_constraint "reason::text = ANY (ARRAY['email_budget'::character varying::text, 'push_budget'::character varying::text, 'announcement_budget'::character varying::text, 'complaint_rate'::character varying::text, 'bounce_rate'::character varying::text])", name: "school_send_holds_reason_valid"
  end

  create_table "school_settings", force: :cascade do |t|
    t.jsonb "features", default: {}, null: false
    t.string "public_catalog_mode", default: "automatic", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "review_response_time", default: "usually reviewed within 2 days", null: false
    t.date "review_sla_holidays", default: [], null: false, array: true
    t.bigint "school_id"
    t.string "cohort_email_reply_to", limit: 254
    t.jsonb "cohort_email_defaults", default: {}, null: false
    t.integer "cohort_email_activation_version", default: 0, null: false
    t.index ["school_id"], name: "index_school_settings_on_school_id", unique: true, where: "(school_id IS NOT NULL)"
    t.check_constraint "cohort_email_activation_version >= 0", name: "chk_school_settings_cohort_email_activation_version"
    t.check_constraint "cohort_email_reply_to IS NULL OR char_length(cohort_email_reply_to::text) <= 254 AND cohort_email_reply_to::text ~ '^[^@[:space:]]+@[^@[:space:]]+$'::text", name: "chk_school_settings_cohort_email_reply_to_format"
    t.check_constraint "id = 1 AND (school_id IS NULL OR school_id = 1) OR id <> 1 AND school_id IS NOT NULL AND school_id <> 1", name: "school_settings_csg_singleton"
  end

  create_table "schools", force: :cascade do |t|
    t.string "name", null: false
    t.string "slug", null: false
    t.string "time_zone", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "short_name"
    t.string "logo_url"
    t.string "accent_color"
    t.string "support_email"
    t.string "email_sender_name"
    t.string "site_url"
    t.index ["slug"], name: "index_schools_on_slug", unique: true
    t.check_constraint "(id = 1) = (slug::text = 'csg'::text)", name: "schools_csg_is_id_1"
    t.check_constraint "accent_color IS NULL OR accent_color::text ~ '^#[0-9a-f]{6}$'::text", name: "schools_accent_color_format"
    t.check_constraint "btrim(name::text) <> ''::text AND char_length(name::text) <= 120", name: "schools_name_present"
    t.check_constraint "btrim(time_zone::text) <> ''::text", name: "schools_time_zone_present"
    t.check_constraint "email_sender_name IS NULL OR btrim(email_sender_name::text) <> ''::text AND char_length(email_sender_name::text) <= 80 AND email_sender_name::text !~ '[<>\"@\\r\\n]'::text", name: "schools_email_sender_name_safe"
    t.check_constraint "logo_url IS NULL OR char_length(logo_url::text) <= 500 AND (logo_url::text ~ '^https://[^[:space:]]+$'::text OR logo_url::text ~ '^/[A-Za-z0-9._-][A-Za-z0-9._/-]*$'::text)", name: "schools_logo_url_format"
    t.check_constraint "short_name IS NULL OR btrim(short_name::text) <> ''::text AND char_length(short_name::text) <= 60", name: "schools_short_name_length"
    t.check_constraint "slug::text ~ '^[a-z0-9]+(-[a-z0-9]+)*$'::text AND char_length(slug::text) >= 2 AND char_length(slug::text) <= 63", name: "schools_slug_format"
    t.check_constraint "support_email IS NULL OR char_length(support_email::text) <= 254 AND support_email::text ~ '^[^@[:space:]]+@[^@[:space:]]+$'::text", name: "schools_support_email_format"
  end

  create_table "solid_queue_blocked_executions", force: :cascade do |t|
    t.string "concurrency_key", null: false
    t.datetime "created_at", null: false
    t.datetime "expires_at", null: false
    t.bigint "job_id", null: false
    t.integer "priority", default: 0, null: false
    t.string "queue_name", null: false
    t.index ["concurrency_key", "priority", "job_id"], name: "index_solid_queue_blocked_executions_for_release"
    t.index ["expires_at", "concurrency_key"], name: "index_solid_queue_blocked_executions_for_maintenance"
    t.index ["job_id"], name: "index_solid_queue_blocked_executions_on_job_id", unique: true
  end

  create_table "solid_queue_claimed_executions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "job_id", null: false
    t.bigint "process_id"
    t.index ["job_id"], name: "index_solid_queue_claimed_executions_on_job_id", unique: true
    t.index ["process_id", "job_id"], name: "index_solid_queue_claimed_executions_on_process_id_and_job_id"
  end

  create_table "solid_queue_failed_executions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.text "error"
    t.bigint "job_id", null: false
    t.index ["job_id"], name: "index_solid_queue_failed_executions_on_job_id", unique: true
  end

  create_table "solid_queue_jobs", force: :cascade do |t|
    t.string "active_job_id"
    t.text "arguments"
    t.string "class_name", null: false
    t.string "concurrency_key"
    t.datetime "created_at", null: false
    t.datetime "finished_at"
    t.integer "priority", default: 0, null: false
    t.string "queue_name", null: false
    t.datetime "scheduled_at"
    t.datetime "updated_at", null: false
    t.index ["active_job_id"], name: "index_solid_queue_jobs_on_active_job_id"
    t.index ["class_name"], name: "index_solid_queue_jobs_on_class_name"
    t.index ["finished_at"], name: "index_solid_queue_jobs_on_finished_at"
    t.index ["queue_name", "finished_at"], name: "index_solid_queue_jobs_for_filtering"
    t.index ["scheduled_at", "finished_at"], name: "index_solid_queue_jobs_for_alerting"
  end

  create_table "solid_queue_pauses", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "queue_name", null: false
    t.index ["queue_name"], name: "index_solid_queue_pauses_on_queue_name", unique: true
  end

  create_table "solid_queue_processes", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "hostname"
    t.string "kind", null: false
    t.datetime "last_heartbeat_at", null: false
    t.text "metadata"
    t.string "name", null: false
    t.integer "pid", null: false
    t.bigint "supervisor_id"
    t.index ["last_heartbeat_at"], name: "index_solid_queue_processes_on_last_heartbeat_at"
    t.index ["name", "supervisor_id"], name: "index_solid_queue_processes_on_name_and_supervisor_id", unique: true
    t.index ["supervisor_id"], name: "index_solid_queue_processes_on_supervisor_id"
  end

  create_table "solid_queue_ready_executions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "job_id", null: false
    t.integer "priority", default: 0, null: false
    t.string "queue_name", null: false
    t.index ["job_id"], name: "index_solid_queue_ready_executions_on_job_id", unique: true
    t.index ["priority", "job_id"], name: "index_solid_queue_poll_all"
    t.index ["queue_name", "priority", "job_id"], name: "index_solid_queue_poll_by_queue"
  end

  create_table "solid_queue_recurring_executions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "job_id", null: false
    t.datetime "run_at", null: false
    t.string "task_key", null: false
    t.index ["job_id"], name: "index_solid_queue_recurring_executions_on_job_id", unique: true
    t.index ["task_key", "run_at"], name: "index_solid_queue_recurring_executions_on_task_key_and_run_at", unique: true
  end

  create_table "solid_queue_recurring_tasks", force: :cascade do |t|
    t.text "arguments"
    t.string "class_name"
    t.string "command", limit: 2048
    t.datetime "created_at", null: false
    t.text "description"
    t.string "key", null: false
    t.integer "priority", default: 0
    t.string "queue_name"
    t.string "schedule", null: false
    t.boolean "static", default: true, null: false
    t.datetime "updated_at", null: false
    t.index ["key"], name: "index_solid_queue_recurring_tasks_on_key", unique: true
    t.index ["static"], name: "index_solid_queue_recurring_tasks_on_static"
  end

  create_table "solid_queue_scheduled_executions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "job_id", null: false
    t.integer "priority", default: 0, null: false
    t.string "queue_name", null: false
    t.datetime "scheduled_at", null: false
    t.index ["job_id"], name: "index_solid_queue_scheduled_executions_on_job_id", unique: true
    t.index ["scheduled_at", "priority", "job_id"], name: "index_solid_queue_dispatch_all"
  end

  create_table "solid_queue_semaphores", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "expires_at", null: false
    t.string "key", null: false
    t.datetime "updated_at", null: false
    t.integer "value", default: 1, null: false
    t.index ["expires_at"], name: "index_solid_queue_semaphores_on_expires_at"
    t.index ["key", "value"], name: "index_solid_queue_semaphores_on_key_and_value"
    t.index ["key"], name: "index_solid_queue_semaphores_on_key", unique: true
  end

  create_table "study_helper_alert_windows", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "user_id", null: false
    t.datetime "last_claimed_at", null: false
    t.bigint "last_flag_id"
    t.index ["last_claimed_at"], name: "idx_study_helper_alert_windows_claimed"
    t.index ["last_flag_id"], name: "idx_study_helper_alert_windows_last_flag", where: "(last_flag_id IS NOT NULL)"
    t.index ["school_id", "user_id"], name: "idx_study_helper_alert_windows_learner", unique: true
    t.index ["user_id"], name: "idx_study_helper_alert_windows_user"
  end

  create_table "study_helper_block_checks", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "curriculum_id", null: false
    t.bigint "content_block_id", null: false
    t.bigint "gate_record_id"
    t.string "kind", limit: 16, null: false
    t.string "version_set_digest", limit: 64, null: false
    t.string "fingerprint", limit: 64, null: false
    t.integer "fingerprint_version", limit: 2, null: false
    t.boolean "passed", null: false
    t.jsonb "report", default: {}, null: false
    t.bigint "recorded_by_user_id"
    t.datetime "recorded_at", null: false
    t.index ["content_block_id", "version_set_digest", "kind", "fingerprint_version", "fingerprint"], name: "idx_study_helper_block_checks_passing", unique: true, where: "passed"
    t.index ["curriculum_id", "version_set_digest"], name: "idx_study_helper_block_checks_course_version_set"
    t.index ["recorded_by_user_id"], name: "idx_study_helper_block_checks_recorded_by", where: "(recorded_by_user_id IS NOT NULL)"
    t.index ["school_id", "curriculum_id", "content_block_id"], name: "idx_study_helper_block_checks_school_block"
    t.index ["school_id", "curriculum_id", "gate_record_id"], name: "idx_study_helper_block_checks_gate_record", where: "(gate_record_id IS NOT NULL)"
    t.check_constraint "(kind::text = 'gate_fixture'::text) = (gate_record_id IS NOT NULL)", name: "chk_study_helper_block_checks_gate_record"
    t.check_constraint "fingerprint::text ~ '^[0-9a-f]{64}$'::text", name: "chk_study_helper_block_checks_fingerprint_format"
    t.check_constraint "fingerprint_version > 0", name: "chk_study_helper_block_checks_fingerprint_version"
    t.check_constraint "jsonb_typeof(report) = 'object'::text", name: "chk_study_helper_block_checks_report_object"
    t.check_constraint "kind::text = ANY (ARRAY['block_check'::character varying, 'gate_fixture'::character varying]::text[])", name: "chk_study_helper_block_checks_kind"
    t.check_constraint "version_set_digest::text ~ '^[0-9a-f]{64}$'::text", name: "chk_study_helper_block_checks_digest_format"
  end

  create_table "study_helper_disclosure_acks", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "user_id", null: false
    t.string "disclosure_version", limit: 32, null: false
    t.datetime "acknowledged_at", null: false
    t.index ["school_id", "user_id", "disclosure_version"], name: "idx_study_helper_disclosure_acks_learner_version", unique: true
    t.index ["user_id"], name: "idx_study_helper_disclosure_acks_user"
    t.check_constraint "length(btrim(disclosure_version::text)) > 0", name: "chk_study_helper_disclosure_acks_version"
  end

  create_table "study_helper_exercise_counters", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "cohort_id", null: false
    t.bigint "user_id", null: false
    t.bigint "curriculum_id", null: false
    t.bigint "content_block_id", null: false
    t.integer "examples_used", limit: 2, default: 0, null: false
    t.string "read_error_digests", default: [], null: false, array: true
    t.string "shown_raw_digests", default: [], null: false, array: true
    t.string "shown_structural_digests", default: [], null: false, array: true
    t.datetime "ladder_reset_at"
    t.datetime "metadata_expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["metadata_expires_at"], name: "idx_study_helper_exercise_counters_metadata_expiry"
    t.index ["school_id", "cohort_id", "user_id", "content_block_id"], name: "idx_study_helper_exercise_counters_learner_block", unique: true
    t.index ["school_id", "curriculum_id", "content_block_id"], name: "idx_study_helper_exercise_counters_block"
    t.index ["user_id"], name: "idx_study_helper_exercise_counters_user"
    t.check_constraint "cardinality(read_error_digests) <= 50", name: "chk_study_helper_exercise_counters_read_errors"
    t.check_constraint "examples_used >= 0 AND examples_used <= 2", name: "chk_study_helper_exercise_counters_examples_used"
  end

  create_table "study_helper_flags", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "thread_id", null: false
    t.string "kind", limit: 32, null: false
    t.bigint "turn_id"
    t.bigint "message_id"
    t.datetime "metadata_expires_at", null: false
    t.datetime "created_at", null: false
    t.string "alert_state", limit: 16, default: "none", null: false
    t.integer "alert_attempts", default: 0, null: false
    t.datetime "alert_first_attempted_at"
    t.datetime "alert_next_attempt_at"
    t.string "alert_last_error", limit: 64
    t.jsonb "web_push_attempted_notification_ids", default: [], null: false
    t.jsonb "expo_push_attempted_notification_ids", default: [], null: false
    t.datetime "alert_email_sent_at"
    t.datetime "alert_settled_at"
    t.bigint "help_request_id"
    t.bigint "dm_message_id"
    t.index ["alert_next_attempt_at", "id"], name: "idx_study_helper_flags_alert_due", where: "((alert_state)::text = 'pending'::text)"
    t.index ["dm_message_id"], name: "idx_study_helper_flags_dm_message", where: "(dm_message_id IS NOT NULL)"
    t.index ["help_request_id"], name: "idx_study_helper_flags_help_request", where: "(help_request_id IS NOT NULL)"
    t.index ["message_id"], name: "idx_study_helper_flags_message", where: "(message_id IS NOT NULL)"
    t.index ["metadata_expires_at"], name: "idx_study_helper_flags_metadata_expiry"
    t.index ["school_id", "thread_id"], name: "idx_study_helper_flags_thread"
    t.index ["thread_id", "dm_message_id"], name: "idx_study_helper_flags_ask_leon_dm_message", unique: true, where: "(((kind)::text = 'ask_leon'::text) AND (dm_message_id IS NOT NULL))"
    t.index ["thread_id", "help_request_id"], name: "idx_study_helper_flags_ask_leon_help_request", unique: true, where: "((kind)::text = 'ask_leon'::text)"
    t.index ["thread_id", "kind", "message_id"], name: "idx_study_helper_flags_reply_message", unique: true, where: "((kind)::text = 'blocked_reply'::text)"
    t.index ["thread_id", "kind"], name: "idx_study_helper_flags_once_per_thread", unique: true, where: "((kind)::text = ANY ((ARRAY['reached_step_4'::character varying, 'repeated_answer_requests'::character varying, 'many_new_threads'::character varying])::text[]))"
    t.index ["thread_id", "turn_id"], name: "idx_study_helper_flags_worrying_turn", unique: true, where: "((kind)::text = 'worrying'::text)"
    t.index ["turn_id"], name: "idx_study_helper_flags_turn", where: "(turn_id IS NOT NULL)"
    t.check_constraint "(kind::text = 'worrying'::text) = (alert_state::text <> 'none'::text)", name: "chk_study_helper_flags_worrying_alert"
    t.check_constraint "alert_state::text = ANY (ARRAY['none'::character varying, 'in_app_only'::character varying, 'pending'::character varying, 'delivered'::character varying, 'failed'::character varying]::text[])", name: "chk_study_helper_flags_alert_state"
    t.check_constraint "kind::text = ANY (ARRAY['blocked_reply'::character varying, 'reached_step_4'::character varying, 'repeated_answer_requests'::character varying, 'many_new_threads'::character varying, 'worrying'::character varying, 'ask_leon'::character varying]::text[])", name: "chk_study_helper_flags_kind"
  end

  create_table "study_helper_gate_records", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "curriculum_id", null: false
    t.jsonb "version_set", null: false
    t.string "version_set_digest", limit: 64, null: false
    t.jsonb "report", null: false
    t.datetime "approved_at", null: false
    t.bigint "recorded_by_user_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["curriculum_id", "version_set_digest"], name: "idx_study_helper_gate_records_course_version_set", unique: true
    t.index ["recorded_by_user_id"], name: "idx_study_helper_gate_records_recorded_by", where: "(recorded_by_user_id IS NOT NULL)"
    t.index ["school_id", "curriculum_id", "id"], name: "idx_study_helper_gate_records_school_curriculum_id", unique: true
    t.check_constraint "jsonb_typeof(report) = 'object'::text", name: "chk_study_helper_gate_records_report_object"
    t.check_constraint "jsonb_typeof(version_set) = 'object'::text", name: "chk_study_helper_gate_records_version_set_object"
    t.check_constraint "version_set_digest::text ~ '^[0-9a-f]{64}$'::text", name: "chk_study_helper_gate_records_digest_format"
  end

  create_table "study_helper_help_request_links", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "help_request_id", null: false
    t.bigint "thread_id"
    t.bigint "help_request_reply_id"
    t.string "client_request_id", limit: 64
    t.datetime "created_at", null: false
    t.index ["help_request_id", "thread_id"], name: "idx_study_helper_help_request_links_request_thread", unique: true
    t.index ["help_request_reply_id"], name: "idx_study_helper_help_request_links_reply", where: "(help_request_reply_id IS NOT NULL)"
    t.index ["school_id", "help_request_id"], name: "idx_study_helper_help_request_links_school_request"
    t.index ["thread_id", "client_request_id"], name: "idx_study_helper_help_request_links_thread", where: "(thread_id IS NOT NULL)"
  end

  create_table "study_helper_messages", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "thread_id", null: false
    t.bigint "turn_id"
    t.string "role", limit: 16, null: false
    t.string "visibility", limit: 16, null: false
    t.string "kind", limit: 24, null: false
    t.text "body"
    t.jsonb "code_card"
    t.boolean "error_turn", default: false, null: false
    t.string "error_digest", limit: 64
    t.jsonb "check_outcome", default: {}, null: false
    t.jsonb "redactions", default: [], null: false
    t.string "model_id", limit: 64, null: false
    t.string "prompt_version", limit: 64, null: false
    t.string "teaching_guide_version", limit: 64, null: false
    t.string "reply_check_version", limit: 64, null: false
    t.string "helper_logic_version", limit: 64, null: false
    t.integer "ladder_step", limit: 2, default: 0, null: false
    t.datetime "content_expires_at", null: false
    t.datetime "created_at", null: false
    t.index ["content_expires_at"], name: "idx_study_helper_messages_content_expiry", where: "((body IS NOT NULL) OR (code_card IS NOT NULL))"
    t.index ["school_id", "thread_id", "id"], name: "idx_study_helper_messages_thread"
    t.index ["turn_id"], name: "idx_study_helper_messages_turn", where: "(turn_id IS NOT NULL)"
    t.check_constraint "(kind::text = 'student'::text) = (role::text = 'student'::text)", name: "chk_study_helper_messages_kind_role"
    t.check_constraint "code_card IS NULL OR jsonb_typeof(code_card) = 'object'::text", name: "chk_study_helper_messages_code_card"
    t.check_constraint "error_digest IS NULL OR error_digest::text ~ '^[0-9a-f]{64}$'::text", name: "chk_study_helper_messages_error_digest"
    t.check_constraint "jsonb_typeof(check_outcome) = 'object'::text", name: "chk_study_helper_messages_check_outcome"
    t.check_constraint "jsonb_typeof(redactions) = 'array'::text", name: "chk_study_helper_messages_redactions"
    t.check_constraint "kind::text = ANY (ARRAY['student'::character varying, 'reply'::character varying, 'corrective'::character varying, 'fallback'::character varying, 'worrying_fixed'::character varying, 'blocked'::character varying, 'malformed'::character varying, 'discarded_worrying'::character varying, 'suppressed'::character varying, 'discarded_late'::character varying]::text[])", name: "chk_study_helper_messages_kind"
    t.check_constraint "ladder_step >= 0 AND ladder_step <= 4", name: "chk_study_helper_messages_ladder_step"
    t.check_constraint "role::text = ANY (ARRAY['student'::character varying, 'assistant'::character varying]::text[])", name: "chk_study_helper_messages_role"
    t.check_constraint "visibility::text = ANY (ARRAY['student'::character varying, 'staff_only'::character varying]::text[])", name: "chk_study_helper_messages_visibility"
  end

  create_table "study_helper_readiness", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "user_id", null: false
    t.string "status", limit: 32, null: false
    t.date "family_notified_on"
    t.bigint "set_by_user_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["school_id", "user_id"], name: "idx_study_helper_readiness_school_user", unique: true
    t.index ["set_by_user_id"], name: "idx_study_helper_readiness_set_by", where: "(set_by_user_id IS NOT NULL)"
    t.index ["user_id"], name: "idx_study_helper_readiness_user"
    t.check_constraint "(status::text = 'minor_family_notified'::text) = (family_notified_on IS NOT NULL)", name: "chk_study_helper_readiness_family_notified_on"
    t.check_constraint "status::text = ANY (ARRAY['adult'::character varying, 'minor_family_notified'::character varying]::text[])", name: "chk_study_helper_readiness_status"
  end

  create_table "study_helper_review_marks", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "thread_id", null: false
    t.bigint "reviewer_user_id"
    t.date "sample_week", null: false
    t.string "verdict", limit: 16
    t.text "note"
    t.datetime "marked_at"
    t.datetime "content_expires_at", null: false
    t.datetime "metadata_expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["content_expires_at"], name: "idx_study_helper_review_marks_content_expiry", where: "(note IS NOT NULL)"
    t.index ["marked_at", "id"], name: "idx_study_helper_review_marks_problems", where: "((verdict)::text = 'problem'::text)"
    t.index ["metadata_expires_at"], name: "idx_study_helper_review_marks_metadata_expiry"
    t.index ["reviewer_user_id"], name: "idx_study_helper_review_marks_reviewer", where: "(reviewer_user_id IS NOT NULL)"
    t.index ["sample_week", "verdict"], name: "idx_study_helper_review_marks_week"
    t.index ["school_id", "thread_id"], name: "idx_study_helper_review_marks_thread"
    t.index ["thread_id", "sample_week"], name: "idx_study_helper_review_marks_thread_week", unique: true
    t.check_constraint "(verdict IS NULL) = (marked_at IS NULL)", name: "chk_study_helper_review_marks_marked_at"
    t.check_constraint "EXTRACT(isodow FROM sample_week) = 1::numeric", name: "chk_study_helper_review_marks_sample_week"
    t.check_constraint "content_expires_at <= metadata_expires_at", name: "chk_study_helper_review_marks_expiry"
    t.check_constraint "note IS NULL OR verdict IS NOT NULL AND char_length(note) >= 1 AND char_length(note) <= 500", name: "chk_study_helper_review_marks_note"
    t.check_constraint "verdict IS NULL OR (verdict::text = ANY (ARRAY['fine'::character varying, 'problem'::character varying]::text[]))", name: "chk_study_helper_review_marks_verdict"
  end

  create_table "study_helper_test_cohorts", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "cohort_id", null: false
    t.integer "daily_limit_override", limit: 2
    t.bigint "set_by_user_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cohort_id"], name: "idx_study_helper_test_cohorts_cohort", unique: true
    t.index ["set_by_user_id"], name: "idx_study_helper_test_cohorts_set_by", where: "(set_by_user_id IS NOT NULL)"
    t.check_constraint "daily_limit_override IS NULL OR daily_limit_override >= 1 AND daily_limit_override <= 30", name: "chk_study_helper_test_cohorts_daily_limit_override"
  end

  create_table "study_helper_threads", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "cohort_id", null: false
    t.bigint "user_id", null: false
    t.bigint "curriculum_id", null: false
    t.bigint "content_block_id", null: false
    t.boolean "learner_visible", default: false, null: false
    t.integer "ladder_step", limit: 2, default: 0, null: false
    t.integer "highest_step", limit: 2, default: 0, null: false
    t.integer "answer_request_count", default: 0, null: false
    t.integer "message_count", default: 0, null: false
    t.datetime "last_message_at", null: false
    t.datetime "metadata_expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["metadata_expires_at"], name: "idx_study_helper_threads_metadata_expiry"
    t.index ["school_id", "cohort_id"], name: "idx_study_helper_threads_cohort"
    t.index ["school_id", "curriculum_id", "content_block_id"], name: "idx_study_helper_threads_block"
    t.index ["school_id", "id"], name: "idx_study_helper_threads_school_id", unique: true
    t.index ["school_id", "user_id", "cohort_id", "content_block_id", "last_message_at"], name: "idx_study_helper_threads_learner_block"
    t.index ["user_id"], name: "idx_study_helper_threads_user"
    t.check_constraint "answer_request_count >= 0 AND message_count >= 0", name: "chk_study_helper_threads_counts"
    t.check_constraint "highest_step >= 0 AND highest_step <= 4 AND highest_step >= ladder_step", name: "chk_study_helper_threads_highest_step"
    t.check_constraint "ladder_step >= 0 AND ladder_step <= 4", name: "chk_study_helper_threads_ladder_step"
  end

  create_table "study_helper_turns", force: :cascade do |t|
    t.uuid "envelope_id", null: false
    t.bigint "school_id", null: false
    t.bigint "user_id", null: false
    t.bigint "cohort_id", null: false
    t.bigint "thread_id"
    t.string "client_request_id", limit: 64, null: false
    t.string "request_digest", limit: 64, null: false
    t.string "block_fingerprint", limit: 64, null: false
    t.string "status", limit: 32, null: false
    t.string "error_code", limit: 64
    t.datetime "deadline_at", null: false
    t.string "quota_hold_token", limit: 64
    t.datetime "completed_at"
    t.datetime "metadata_expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["envelope_id"], name: "idx_study_helper_turns_envelope", unique: true
    t.index ["metadata_expires_at"], name: "idx_study_helper_turns_metadata_expiry"
    t.index ["school_id", "cohort_id"], name: "idx_study_helper_turns_cohort"
    t.index ["school_id", "user_id", "client_request_id"], name: "idx_study_helper_turns_request", unique: true
    t.index ["school_id", "user_id"], name: "idx_study_helper_turns_one_in_flight", unique: true, where: "((status)::text = 'in_progress'::text)"
    t.index ["thread_id"], name: "idx_study_helper_turns_thread", where: "(thread_id IS NOT NULL)"
    t.index ["user_id"], name: "idx_study_helper_turns_user"
    t.check_constraint "(status::text = ANY (ARRAY['received'::character varying, 'in_progress'::character varying]::text[])) = (completed_at IS NULL)", name: "chk_study_helper_turns_completed_at"
    t.check_constraint "block_fingerprint::text ~ '^[0-9a-f]{64}$'::text", name: "chk_study_helper_turns_block_fingerprint"
    t.check_constraint "length(btrim(client_request_id::text)) > 0", name: "chk_study_helper_turns_client_request_id"
    t.check_constraint "request_digest::text ~ '^[0-9a-f]{64}$'::text", name: "chk_study_helper_turns_request_digest"
    t.check_constraint "status::text = ANY (ARRAY['received'::character varying, 'in_progress'::character varying, 'completed'::character varying, 'worrying'::character varying, 'screen_blocked'::character varying, 'too_long'::character varying, 'burst_limited'::character varying, 'another_in_flight'::character varying, 'limit_reached'::character varying, 'busy'::character varying, 'budget_stop'::character varying, 'unavailable'::character varying, 'provider_failed'::character varying, 'interrupted'::character varying, 'discarded_late'::character varying]::text[])", name: "chk_study_helper_turns_status"
  end

  create_table "submission_audit_reviews", force: :cascade do |t|
    t.bigint "content_block_id", null: false
    t.bigint "reviewed_by_id"
    t.string "content_digest", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.bigint "curriculum_id"
    t.index ["content_block_id"], name: "index_submission_audit_reviews_on_content_block_id", unique: true
    t.index ["reviewed_by_id"], name: "index_submission_audit_reviews_on_reviewed_by_id"
  end

  add_check_constraint "submission_audit_reviews", "(school_id IS NULL) = (curriculum_id IS NULL)", name: "chk_submission_audit_reviews_ownership_keys", validate: false

  create_table "submission_criterion_results", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.text "feedback"
    t.integer "rating", null: false
    t.bigint "rubric_criterion_id", null: false
    t.bigint "submission_id", null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.bigint "rubric_id"
    t.index ["rubric_criterion_id"], name: "index_submission_criterion_results_on_rubric_criterion_id"
    t.index ["submission_id", "rubric_criterion_id"], name: "idx_submission_criterion_results_unique", unique: true
    t.index ["submission_id"], name: "index_submission_criterion_results_on_submission_id"
  end

  add_check_constraint "submission_criterion_results", "(school_id IS NULL) = (rubric_id IS NULL)", name: "chk_submission_criterion_results_ownership_keys", validate: false

  create_table "submission_grade_notification_intents", force: :cascade do |t|
    t.bigint "school_id", null: false
    t.bigint "submission_id", null: false
    t.bigint "recipient_id", null: false
    t.bigint "notification_id"
    t.integer "push_attempts", default: 0, null: false
    t.string "push_error"
    t.datetime "push_available_at"
    t.datetime "web_push_attempted_at"
    t.datetime "expo_push_attempted_at"
    t.string "grade_version", null: false
    t.string "status", default: "pending", null: false
    t.integer "attempts", default: 0, null: false
    t.string "email_status", default: "not_required", null: false
    t.integer "email_attempts", default: 0, null: false
    t.datetime "email_first_attempted_at"
    t.datetime "email_available_at"
    t.string "email_error"
    t.datetime "dispatched_at"
    t.text "last_error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["email_available_at", "id"], name: "idx_grade_notification_intents_email_due", where: "(((status)::text = 'sent'::text) AND ((email_status)::text = 'pending'::text))"
    t.index ["push_available_at", "id"], name: "idx_grade_notification_intents_push_due", where: "(((status)::text = 'sent'::text) AND (push_available_at IS NOT NULL))"
    t.index ["school_id", "submission_id", "grade_version"], name: "idx_grade_notification_intents_unique_version", unique: true
    t.index ["updated_at", "id"], name: "idx_grade_notification_intents_pending", where: "((status)::text = 'pending'::text)"
  end

  add_check_constraint "submission_grade_notification_intents", "attempts >= 0", name: "chk_grade_notification_intents_attempts_nonnegative", validate: false
  add_check_constraint "submission_grade_notification_intents", "status::text = ANY (ARRAY['pending'::character varying::text, 'sent'::character varying::text, 'superseded'::character varying::text, 'ineligible'::character varying::text, 'abandoned'::character varying::text])", name: "chk_grade_notification_intents_status", validate: false

  create_table "submission_grade_suggestions", force: :cascade do |t|
    t.bigint "submission_id", null: false
    t.bigint "enrollment_id", null: false
    t.bigint "content_block_id", null: false
    t.bigint "exercise_check_policy_id"
    t.integer "policy_version"
    t.string "commit_sha"
    t.string "outcome", null: false
    t.string "suggested_grade"
    t.string "reason_code", null: false
    t.text "reason_summary", null: false
    t.jsonb "evidence", default: {}, null: false
    t.datetime "evaluated_at", null: false
    t.string "decision"
    t.text "override_reason"
    t.bigint "decided_by_id"
    t.datetime "decided_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "school_id"
    t.bigint "curriculum_id"
    t.index ["content_block_id"], name: "index_submission_grade_suggestions_on_content_block_id"
    t.index ["decided_by_id"], name: "index_submission_grade_suggestions_on_decided_by_id"
    t.index ["enrollment_id", "content_block_id"], name: "index_submission_grade_suggestions_on_enrollment_and_block"
    t.index ["enrollment_id"], name: "index_submission_grade_suggestions_on_enrollment_id"
    t.index ["exercise_check_policy_id"], name: "index_submission_grade_suggestions_on_exercise_check_policy_id"
    t.index ["outcome"], name: "index_submission_grade_suggestions_on_outcome"
    t.index ["submission_id"], name: "index_submission_grade_suggestions_on_submission_id", unique: true
    t.check_constraint "decision IS NULL OR (decision::text = ANY (ARRAY['accepted'::character varying::text, 'overridden'::character varying::text, 'dismissed'::character varying::text]))", name: "submission_grade_suggestions_decision_valid"
    t.check_constraint "jsonb_typeof(evidence) = 'object'::text", name: "submission_grade_suggestions_evidence_object"
    t.check_constraint "outcome::text = 'suggest_b'::text AND suggested_grade IS NOT NULL AND suggested_grade::text = 'B'::text OR outcome::text = 'suggest_pass'::text AND suggested_grade IS NOT NULL AND suggested_grade::text = 'P'::text OR (outcome::text <> ALL (ARRAY['suggest_b'::character varying::text, 'suggest_pass'::character varying::text])) AND suggested_grade IS NULL", name: "submission_grade_suggestions_suggested_grade_valid"
    t.check_constraint "outcome::text = ANY (ARRAY['suggest_b'::character varying::text, 'suggest_pass'::character varying::text, 'review_for_redo'::character varying::text, 'no_suggestion'::character varying::text, 'stale_evidence'::character varying::text])", name: "submission_grade_suggestions_outcome_valid"
    t.check_constraint "policy_version IS NULL OR policy_version > 0", name: "submission_grade_suggestions_policy_version_positive"
    t.check_constraint "reason_code::text = ANY (ARRAY['all_required_checks_passed'::character varying::text, 'required_check_failed'::character varying::text, 'missing_policy'::character varying::text, 'unverified_revision'::character varying::text, 'missing_required_check'::character varying::text, 'check_pending'::character varying::text, 'check_inconclusive'::character varying::text, 'untrusted_producer'::character varying::text, 'workflow_tampered'::character varying::text, 'branch_mismatch'::character varying::text, 'stale_sha'::character varying::text, 'stale_policy'::character varying::text, 'superseded_submission'::character varying::text])", name: "submission_grade_suggestions_reason_code_valid"
  end

  add_check_constraint "submission_grade_suggestions", "(school_id IS NULL) = (curriculum_id IS NULL)", name: "chk_submission_grade_suggestions_ownership_keys", validate: false

  create_table "submissions", force: :cascade do |t|
    t.string "branch"
    t.string "commit_sha"
    t.bigint "content_block_id", null: false
    t.datetime "created_at", null: false
    t.bigint "enrollment_id"
    t.text "feedback"
    t.string "github_code_url"
    t.string "github_issue_url"
    t.integer "grade"
    t.datetime "graded_at"
    t.bigint "graded_by_id"
    t.string "live_url"
    t.text "notes"
    t.integer "num_submissions", default: 1, null: false
    t.string "pr_url"
    t.string "repo_url"
    t.integer "submission_type"
    t.text "text"
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.bigint "github_repository_id"
    t.jsonb "github_revision"
    t.bigint "school_id"
    t.bigint "curriculum_id"
    t.bigint "rubric_id"
    t.index "to_tsvector('simple'::regconfig, ((COALESCE(text, ''::text) || ' '::text) || COALESCE(notes, ''::text)))", name: "index_submissions_search_document", using: :gin
    t.index ["content_block_id", "user_id"], name: "index_submissions_on_content_block_id_and_user_id"
    t.index ["content_block_id"], name: "index_submissions_on_content_block_id"
    t.index ["enrollment_id", "content_block_id", "created_at"], name: "idx_submissions_enrollment_block_created"
    t.index ["enrollment_id"], name: "index_submissions_on_enrollment_id"
    t.index ["graded_by_id"], name: "index_submissions_on_graded_by_id"
    t.index ["school_id", "created_at", "id"], name: "idx_submissions_school_created_id", where: "(school_id IS NOT NULL)"
    t.index ["school_id", "id"], name: "idx_submissions_school_id_id", unique: true
    t.index ["school_id", "rubric_id", "id"], name: "idx_submissions_school_id_rubric_id_id", unique: true
    t.index ["submission_type"], name: "index_submissions_on_submission_type"
    t.index ["user_id"], name: "index_submissions_on_user_id"
  end

  add_check_constraint "submissions", "(school_id IS NULL) = (curriculum_id IS NULL)", name: "chk_submissions_ownership_keys", validate: false
  add_check_constraint "submissions", "school_id IS NOT NULL OR rubric_id IS NULL", name: "chk_submissions_rubric_ownership", validate: false

  create_table "user_blocks", force: :cascade do |t|
    t.bigint "blocked_user_id", null: false
    t.bigint "blocker_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["blocked_user_id"], name: "index_user_blocks_on_blocked_user_id"
    t.index ["blocker_id", "blocked_user_id"], name: "index_user_blocks_on_blocker_id_and_blocked_user_id", unique: true
    t.index ["blocker_id"], name: "index_user_blocks_on_blocker_id"
    t.check_constraint "blocker_id <> blocked_user_id", name: "user_blocks_distinct_users"
  end

  create_table "users", force: :cascade do |t|
    t.datetime "archived_at"
    t.string "avatar_url"
    t.string "clerk_id", null: false
    t.datetime "community_terms_accepted_at"
    t.string "community_terms_version"
    t.datetime "created_at", null: false
    t.boolean "editor_enter_sends"
    t.string "editor_mode"
    t.string "email", null: false
    t.string "first_name"
    t.string "github_username"
    t.string "handle", limit: 30
    t.string "invite_delivery_status", default: "not_sent", null: false
    t.text "invite_last_error"
    t.datetime "invite_sent_at"
    t.string "last_name"
    t.datetime "last_seen_at"
    t.datetime "last_sign_in_at"
    t.boolean "message_email_notifications_enabled", default: true, null: false
    t.boolean "mobile_push_notifications_enabled", default: true, null: false
    t.integer "role", default: 0, null: false
    t.datetime "updated_at", null: false
    t.boolean "web_push_notifications_enabled", default: true, null: false
    t.string "github_user_id"
    t.string "github_verified_login"
    t.datetime "github_verified_at"
    t.string "github_authorization_nonce_digest"
    t.string "github_authorization_generation"
    t.boolean "learner_nudges_enabled", default: true, null: false
    t.string "time_zone"
    t.string "time_zone_source"
    t.index "lower((github_user_id)::text)", name: "index_users_on_verified_github_user_id", unique: true, where: "(github_user_id IS NOT NULL)"
    t.index "to_tsvector('simple'::regconfig, (((((COALESCE(first_name, ''::character varying))::text || ' '::text) || (COALESCE(last_name, ''::character varying))::text) || ' '::text) || (COALESCE(handle, ''::character varying))::text))", name: "index_users_search_document", using: :gin
    t.index ["archived_at"], name: "index_users_on_archived_at"
    t.index ["clerk_id"], name: "index_users_on_clerk_id", unique: true
    t.index ["email"], name: "index_users_on_email", unique: true
    t.index ["handle"], name: "index_users_on_handle", unique: true, where: "(handle IS NOT NULL)"
    t.index ["invite_delivery_status"], name: "index_users_on_invite_delivery_status"
    t.index ["last_seen_at"], name: "index_users_on_last_seen_at"
    t.check_constraint "editor_mode IS NULL OR (editor_mode::text = ANY (ARRAY['rich'::character varying::text, 'markdown'::character varying::text]))", name: "users_editor_mode_known"
    t.check_constraint "handle::text = lower(handle::text)", name: "users_handle_lowercase"
  end

  create_table "watch_progresses", force: :cascade do |t|
    t.boolean "completed", default: false, null: false
    t.datetime "created_at", null: false
    t.integer "duration_seconds"
    t.integer "last_position_seconds", default: 0, null: false
    t.datetime "last_watched_at"
    t.bigint "recording_id", null: false
    t.integer "total_watched_seconds", default: 0, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.datetime "watch_credit_at"
    t.float "watch_credit_fraction", default: 0.0, null: false
    t.bigint "school_id"
    t.index ["recording_id"], name: "index_watch_progresses_on_recording_id"
    t.index ["user_id", "recording_id"], name: "index_watch_progresses_on_user_id_and_recording_id", unique: true
    t.index ["user_id"], name: "index_watch_progresses_on_user_id"
  end

  create_table "workspace_memberships", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.boolean "instructor_access_backfilled", default: false, null: false
    t.integer "role", default: 0, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.bigint "workspace_id", null: false
    t.bigint "school_id"
    t.index ["school_id", "workspace_id"], name: "idx_workspace_memberships_school_id_workspace_id"
    t.index ["user_id"], name: "index_workspace_memberships_on_user_id"
    t.index ["workspace_id", "user_id"], name: "index_workspace_memberships_on_workspace_id_and_user_id", unique: true
    t.index ["workspace_id"], name: "index_workspace_memberships_on_workspace_id"
  end

  create_table "workspaces", force: :cascade do |t|
    t.bigint "cohort_id"
    t.datetime "created_at", null: false
    t.text "description"
    t.string "name", null: false
    t.string "slug", null: false
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.integer "workspace_type", default: 0, null: false
    t.bigint "school_id"
    t.virtual "legacy_school_key", type: :boolean, as: "(school_id IS NULL)", stored: true
    t.index ["cohort_id"], name: "index_workspaces_on_cohort_id"
    t.index ["cohort_id"], name: "index_workspaces_on_cohort_id_unique", unique: true, where: "(cohort_id IS NOT NULL)"
    t.index ["id", "legacy_school_key"], name: "idx_workspaces_id_legacy_school", unique: true
    t.index ["school_id", "cohort_id", "id"], name: "idx_workspaces_school_id_cohort_id_id", unique: true
    t.index ["school_id", "id"], name: "idx_workspaces_school_id_id", unique: true
    t.index ["school_id", "slug"], name: "idx_workspaces_school_id_slug", unique: true, where: "(school_id IS NOT NULL)"
    t.index ["slug"], name: "index_workspaces_on_slug", unique: true
  end

  add_check_constraint "workspaces", "workspace_type = 0 AND cohort_id IS NOT NULL OR workspace_type = 1 AND cohort_id IS NULL", name: "workspaces_cohort_shape", validate: false

  add_foreign_key "activity_events", "agent_posting_tokens", name: "fk_activity_events_agent_posting_token", on_delete: :nullify
  add_foreign_key "activity_events", "cohorts"
  add_foreign_key "activity_events", "users", column: "actor_id"
  add_foreign_key "activity_events", "users", column: "subject_user_id"
  add_foreign_key "agent_posting_tokens", "school_memberships", column: ["school_id", "user_id"], primary_key: ["school_id", "user_id"], name: "fk_agent_posting_tokens_user_membership", validate: false
  add_foreign_key "agent_posting_tokens", "schools", name: "fk_agent_posting_tokens_school", validate: false
  add_foreign_key "agent_posting_tokens", "users"
  add_foreign_key "ai_audit_events", "cohorts", name: "fk_ai_audit_events_cohort", on_delete: :nullify
  add_foreign_key "ai_audit_events", "schools", name: "fk_ai_audit_events_school"
  add_foreign_key "ai_audit_events", "users", column: "actor_user_id", name: "fk_ai_audit_events_actor", on_delete: :nullify
  add_foreign_key "ai_audit_events", "users", column: "subject_user_id", name: "fk_ai_audit_events_subject", on_delete: :nullify
  add_foreign_key "ai_dispatch_claims", "cohorts", name: "fk_ai_dispatch_claims_cohort", on_delete: :nullify
  add_foreign_key "ai_dispatch_claims", "schools", name: "fk_ai_dispatch_claims_school"
  add_foreign_key "ai_dispatch_claims", "users", column: "reconciled_by_user_id", name: "fk_ai_dispatch_claims_reconciled_by", on_delete: :nullify
  add_foreign_key "ai_dispatch_claims", "users", column: "requester_user_id", name: "fk_ai_dispatch_claims_requester", on_delete: :nullify
  add_foreign_key "ai_dispatch_claims", "users", column: "subject_user_id", name: "fk_ai_dispatch_claims_subject", on_delete: :nullify
  add_foreign_key "ai_feature_approvals", "schools", name: "fk_ai_feature_approvals_school"
  add_foreign_key "ai_feature_approvals", "users", column: "approved_by_user_id", name: "fk_ai_feature_approvals_approved_by", on_delete: :nullify
  add_foreign_key "ai_feature_approvals", "users", column: "revoked_by_user_id", name: "fk_ai_feature_approvals_revoked_by", on_delete: :nullify
  add_foreign_key "ai_feature_budgets", "schools", name: "fk_ai_feature_budgets_school"
  add_foreign_key "ai_feature_budgets", "users", column: "updated_by_user_id", name: "fk_ai_feature_budgets_updated_by", on_delete: :nullify
  add_foreign_key "ai_grading_decision_events", "ai_grading_suggestions", name: "fk_ai_grading_decision_events_suggestion", on_delete: :nullify
  add_foreign_key "ai_grading_decision_events", "cohorts", name: "fk_ai_grading_decision_events_cohort", on_delete: :nullify
  add_foreign_key "ai_grading_decision_events", "schools", name: "fk_ai_grading_decision_events_school"
  add_foreign_key "ai_grading_decision_events", "submissions", name: "fk_ai_grading_decision_events_submission", on_delete: :nullify
  add_foreign_key "ai_grading_decision_events", "users", column: "actor_user_id", name: "fk_ai_grading_decision_events_actor", on_delete: :nullify
  add_foreign_key "ai_grading_decision_events", "users", column: "learner_user_id", name: "fk_ai_grading_decision_events_learner", on_delete: :nullify
  add_foreign_key "ai_grading_exercise_configs", "cohorts", column: "pilot_cohort_id", name: "fk_ai_grading_exercise_configs_pilot_cohort", on_delete: :nullify
  add_foreign_key "ai_grading_exercise_configs", "schools", name: "fk_ai_grading_exercise_configs_school"
  add_foreign_key "ai_grading_exercise_configs", "users", column: "updated_by_user_id", name: "fk_ai_grading_exercise_configs_updated_by", on_delete: :nullify
  add_foreign_key "ai_grading_suggestions", "ai_dispatch_claims", name: "fk_ai_grading_suggestions_dispatch_claim", on_delete: :nullify
  add_foreign_key "ai_grading_suggestions", "cohorts", name: "fk_ai_grading_suggestions_cohort", on_delete: :nullify
  add_foreign_key "ai_grading_suggestions", "schools", name: "fk_ai_grading_suggestions_school"
  add_foreign_key "ai_grading_suggestions", "submissions", name: "fk_ai_grading_suggestions_submission", on_delete: :nullify
  add_foreign_key "ai_grading_suggestions", "users", column: "learner_user_id", name: "fk_ai_grading_suggestions_learner", on_delete: :nullify
  add_foreign_key "ai_grading_suggestions", "users", column: "requested_by_user_id", name: "fk_ai_grading_suggestions_requested_by", on_delete: :nullify
  add_foreign_key "ai_learner_exclusions", "schools", name: "fk_ai_learner_exclusions_school"
  add_foreign_key "ai_learner_exclusions", "users", column: "cleared_by_user_id", name: "fk_ai_learner_exclusions_cleared_by", on_delete: :nullify
  add_foreign_key "ai_learner_exclusions", "users", column: "set_by_user_id", name: "fk_ai_learner_exclusions_set_by", on_delete: :nullify
  add_foreign_key "ai_learner_exclusions", "users", name: "fk_ai_learner_exclusions_user", on_delete: :cascade
  add_foreign_key "ai_spend_ledgers", "schools", name: "fk_ai_spend_ledgers_school"
  add_foreign_key "ai_throttle_buckets", "schools", name: "fk_ai_throttle_buckets_school"
  add_foreign_key "ai_throttle_holds", "ai_throttle_buckets", column: "bucket_id", name: "fk_ai_throttle_holds_bucket", on_delete: :cascade
  add_foreign_key "ai_throttle_holds", "schools", name: "fk_ai_throttle_holds_school"
  add_foreign_key "announcements", "cohorts"
  add_foreign_key "announcements", "school_memberships", column: ["school_id", "author_id"], primary_key: ["school_id", "user_id"], name: "fk_announcements_author_membership", validate: false
  add_foreign_key "announcements", "schools", name: "fk_announcements_school", validate: false
  add_foreign_key "announcements", "users", column: "author_id"
  add_foreign_key "announcements", "users", column: "edited_by_id", name: "fk_announcements_edited_by", on_delete: :nullify
  add_foreign_key "announcements", "users", column: "scheduled_by_id", name: "fk_announcements_scheduled_by", on_delete: :nullify
  add_foreign_key "attendance_records", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_attendance_cohort_school"
  add_foreign_key "attendance_records", "enrollments", column: ["school_id", "cohort_id", "enrollment_id", "user_id"], primary_key: ["school_id", "cohort_id", "id", "user_id"], name: "fk_attendance_enrollment_school_cohort_user", on_delete: :cascade
  add_foreign_key "attendance_records", "office_hours"
  add_foreign_key "attendance_records", "school_memberships", column: ["school_id", "marked_by_id"], primary_key: ["school_id", "user_id"], name: "fk_attendance_marked_by_membership"
  add_foreign_key "attendance_records", "schools"
  add_foreign_key "attendance_records", "users", column: "marked_by_id"
  add_foreign_key "auth_sessions", "users"
  add_foreign_key "authoring_clones", "school_memberships", column: ["school_id", "user_id"], primary_key: ["school_id", "user_id"], name: "fk_authoring_clones_user_membership", validate: false
  add_foreign_key "authoring_clones", "schools", name: "fk_authoring_clones_school", validate: false
  add_foreign_key "authoring_clones", "users"
  add_foreign_key "cable_token_nonces", "school_memberships", column: ["school_id", "user_id"], primary_key: ["school_id", "user_id"], name: "fk_cable_token_nonces_user_membership", validate: false
  add_foreign_key "cable_token_nonces", "schools", name: "fk_cable_token_nonces_school", validate: false
  add_foreign_key "cable_token_nonces", "users"
  add_foreign_key "calendar_subscriptions", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_calendar_subscriptions_cohort_school", on_delete: :cascade
  add_foreign_key "calendar_subscriptions", "schools"
  add_foreign_key "calendar_subscriptions", "users"
  add_foreign_key "certificates", "enrollments", on_delete: :cascade
  add_foreign_key "certificates", "users", column: "issued_by_id", on_delete: :nullify
  add_foreign_key "certificates", "users", column: "revoked_by_id", on_delete: :nullify
  add_foreign_key "channel_read_states", "channels"
  add_foreign_key "channel_read_states", "channels", column: ["school_id", "channel_id"], primary_key: ["school_id", "id"], name: "fk_channel_read_states_channel_school", validate: false
  add_foreign_key "channel_read_states", "messages", column: "last_read_message_id"
  add_foreign_key "channel_read_states", "school_memberships", column: ["school_id", "user_id"], primary_key: ["school_id", "user_id"], name: "fk_channel_read_states_user_membership", validate: false
  add_foreign_key "channel_read_states", "users"
  add_foreign_key "channels", "cohorts"
  add_foreign_key "channels", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_channels_cohort_school", validate: false
  add_foreign_key "channels", "workspaces"
  add_foreign_key "channels", "workspaces", column: ["school_id", "cohort_id", "workspace_id"], primary_key: ["school_id", "cohort_id", "id"], name: "fk_channels_workspace_cohort_school", validate: false
  add_foreign_key "channels", "workspaces", column: ["school_id", "workspace_id"], primary_key: ["school_id", "id"], name: "fk_channels_workspace_school", validate: false
  add_foreign_key "channels", "workspaces", column: ["workspace_id", "legacy_workspace_key"], primary_key: ["id", "legacy_school_key"], name: "fk_channels_legacy_workspace", deferrable: :immediate, validate: false
  add_foreign_key "checkout_guideline_receipts", "users"
  add_foreign_key "class_templates", "curricula", column: ["school_id", "curriculum_id"], primary_key: ["school_id", "id"]
  add_foreign_key "class_templates", "schools"
  add_foreign_key "class_templates", "users", column: "created_by_id"
  add_foreign_key "clerk_identities", "users"
  add_foreign_key "cohort_doc_revisions", "cohort_files", column: ["school_id", "cohort_file_id"], primary_key: ["school_id", "id"], name: "fk_cohort_doc_revisions_cohort_file_school", validate: false
  add_foreign_key "cohort_doc_revisions", "cohort_files", on_delete: :cascade
  add_foreign_key "cohort_doc_revisions", "users", column: "edited_by_id", on_delete: :nullify
  add_foreign_key "cohort_email_attention_items", "cohort_email_occurrences", column: ["school_id", "occurrence_id"], primary_key: ["school_id", "id"], name: "fk_cohort_email_attention_occurrence_school", on_delete: :restrict
  add_foreign_key "cohort_email_attention_items", "cohort_email_recipient_deliveries", column: ["school_id", "recipient_delivery_id"], primary_key: ["school_id", "id"], name: "fk_cohort_email_attention_delivery_school", on_delete: :restrict
  add_foreign_key "cohort_email_attention_items", "cohort_email_schedule_revisions", column: ["school_id", "schedule_revision_id"], primary_key: ["school_id", "id"], name: "fk_cohort_email_attention_revision_school", on_delete: :restrict
  add_foreign_key "cohort_email_attention_items", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_cohort_email_attention_cohort_school", on_delete: :cascade
  add_foreign_key "cohort_email_attention_items", "schools", name: "fk_cohort_email_attention_school"
  add_foreign_key "cohort_email_attention_items", "users", column: "resolved_by_id", name: "fk_cohort_email_attention_resolved_by", on_delete: :restrict
  add_foreign_key "cohort_email_configurations", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_cohort_email_configurations_cohort_school", on_delete: :cascade
  add_foreign_key "cohort_email_configurations", "schools", name: "fk_cohort_email_configurations_school"
  add_foreign_key "cohort_email_dispatch_controls", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_cohort_email_dispatch_controls_cohort_school", on_delete: :cascade
  add_foreign_key "cohort_email_dispatch_controls", "schools", name: "fk_cohort_email_dispatch_controls_school"
  add_foreign_key "cohort_email_dispatch_controls", "users", column: "paused_by_id", name: "fk_cohort_email_dispatch_controls_paused_by", on_delete: :restrict
  add_foreign_key "cohort_email_occurrences", "cohort_email_schedule_revisions", column: ["school_id", "schedule_revision_id"], primary_key: ["school_id", "id"], name: "fk_cohort_email_occurrences_revision_school", on_delete: :restrict
  add_foreign_key "cohort_email_occurrences", "cohort_email_template_versions", column: ["school_id", "template_version_id"], primary_key: ["school_id", "id"], name: "fk_cohort_email_occurrences_template_school", on_delete: :restrict
  add_foreign_key "cohort_email_occurrences", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_cohort_email_occurrences_cohort_school", on_delete: :restrict
  add_foreign_key "cohort_email_occurrences", "schools", name: "fk_cohort_email_occurrences_school"
  add_foreign_key "cohort_email_occurrences", "users", column: "created_by_id", name: "fk_cohort_email_occurrences_created_by", on_delete: :restrict
  add_foreign_key "cohort_email_recipient_deliveries", "cohort_email_occurrences", column: ["school_id", "occurrence_id"], primary_key: ["school_id", "id"], name: "fk_cohort_email_deliveries_occurrence_school", on_delete: :restrict
  add_foreign_key "cohort_email_recipient_deliveries", "school_mail_deliveries", name: "fk_cohort_email_deliveries_school_mail_delivery", on_delete: :nullify
  add_foreign_key "cohort_email_recipient_deliveries", "schools", name: "fk_cohort_email_deliveries_school"
  add_foreign_key "cohort_email_recipient_deliveries", "users", column: "recipient_user_id", name: "fk_cohort_email_deliveries_recipient_user", on_delete: :restrict
  add_foreign_key "cohort_email_role_assignments", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_cohort_email_role_assignments_cohort_school", on_delete: :cascade
  add_foreign_key "cohort_email_role_assignments", "school_memberships", column: ["school_id", "staff_user_id"], primary_key: ["school_id", "user_id"], name: "fk_cohort_email_role_assignments_staff_membership", on_delete: :cascade
  add_foreign_key "cohort_email_role_assignments", "schools", name: "fk_cohort_email_role_assignments_school"
  add_foreign_key "cohort_email_role_assignments", "users", column: "staff_user_id", name: "fk_cohort_email_role_assignments_staff_user", on_delete: :cascade
  add_foreign_key "cohort_email_schedule_revisions", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_cohort_email_sched_rev_cohort_school", on_delete: :restrict
  add_foreign_key "cohort_email_schedule_revisions", "schools", name: "fk_cohort_email_sched_rev_school"
  add_foreign_key "cohort_email_schedule_revisions", "users", column: "approved_by_id", name: "fk_cohort_email_sched_rev_approved_by", on_delete: :restrict
  add_foreign_key "cohort_email_template_versions", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_cohort_email_template_versions_cohort_school", on_delete: :cascade
  execute "ALTER TABLE \"cohort_email_template_versions\" ADD CONSTRAINT fk_cohort_email_template_versions_created_by_membership FOREIGN KEY (school_id, created_by_id) REFERENCES school_memberships(school_id, user_id) ON DELETE SET NULL (created_by_id)"
  add_foreign_key "cohort_email_template_versions", "schools", name: "fk_cohort_email_template_versions_school"
  add_foreign_key "cohort_email_template_versions", "users", column: "created_by_id", name: "fk_cohort_email_template_versions_created_by", on_delete: :nullify
  add_foreign_key "cohort_email_trigger_events", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_cohort_email_triggers_cohort_school", on_delete: :restrict
  add_foreign_key "cohort_email_trigger_events", "schools", name: "fk_cohort_email_triggers_school"
  add_foreign_key "cohort_email_trigger_events", "users", column: "recipient_user_id", name: "fk_cohort_email_triggers_recipient_user", on_delete: :restrict
  add_foreign_key "cohort_file_comments", "cohort_files", column: ["school_id", "cohort_file_id"], primary_key: ["school_id", "id"], name: "fk_cohort_file_comments_cohort_file_school", validate: false
  add_foreign_key "cohort_file_comments", "cohort_files", on_delete: :cascade
  add_foreign_key "cohort_file_comments", "school_memberships", column: ["school_id", "user_id"], primary_key: ["school_id", "user_id"], name: "fk_cohort_file_comments_user_membership", validate: false
  add_foreign_key "cohort_file_comments", "users", on_delete: :cascade
  add_foreign_key "cohort_file_versions", "cohort_files", column: ["school_id", "cohort_file_id"], primary_key: ["school_id", "id"], name: "fk_cohort_file_versions_cohort_file_school", validate: false
  add_foreign_key "cohort_file_versions", "cohort_files", on_delete: :cascade
  add_foreign_key "cohort_file_versions", "school_memberships", column: ["school_id", "uploaded_by_id"], primary_key: ["school_id", "user_id"], name: "fk_cohort_file_versions_uploaded_by_membership", validate: false
  add_foreign_key "cohort_file_versions", "users", column: "uploaded_by_id", on_delete: :nullify
  add_foreign_key "cohort_files", "cohort_files", column: "source_cohort_file_id", on_delete: :nullify
  add_foreign_key "cohort_files", "cohort_files", column: "source_file_id", on_delete: :nullify
  add_foreign_key "cohort_files", "cohort_files", column: ["school_id", "cohort_id", "source_file_id"], primary_key: ["school_id", "cohort_id", "id"], name: "fk_cohort_files_source_file_school", validate: false
  add_foreign_key "cohort_files", "cohort_files", column: ["school_id", "source_cohort_file_id"], primary_key: ["school_id", "id"], name: "fk_cohort_files_source_cohort_file_school", validate: false
  add_foreign_key "cohort_files", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_cohort_files_cohort_school", validate: false
  add_foreign_key "cohort_files", "cohorts", column: ["school_id", "curriculum_id", "cohort_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_cohort_files_cohort_curriculum_school", deferrable: :immediate, validate: false
  add_foreign_key "cohort_files", "cohorts", on_delete: :cascade
  add_foreign_key "cohort_files", "curriculum_files", column: "source_curriculum_file_id", on_delete: :nullify
  add_foreign_key "cohort_files", "curriculum_files", column: ["school_id", "curriculum_id", "source_curriculum_file_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_cohort_files_source_curriculum_file_school", deferrable: :immediate, validate: false
  add_foreign_key "cohort_files", "school_memberships", column: ["school_id", "student_id"], primary_key: ["school_id", "user_id"], name: "fk_cohort_files_student_membership", validate: false
  add_foreign_key "cohort_files", "school_memberships", column: ["school_id", "uploaded_by_id"], primary_key: ["school_id", "user_id"], name: "fk_cohort_files_uploaded_by_membership", validate: false
  add_foreign_key "cohort_files", "users", column: "doc_updated_by_id", on_delete: :nullify
  add_foreign_key "cohort_files", "users", column: "reviewed_by_id", on_delete: :nullify
  add_foreign_key "cohort_files", "users", column: "student_id", on_delete: :cascade
  add_foreign_key "cohort_files", "users", column: "uploaded_by_id", on_delete: :nullify
  add_foreign_key "cohort_instructor_assignments", "cohorts"
  add_foreign_key "cohort_instructor_assignments", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_cohort_instructor_assignments_cohort_school", validate: false
  add_foreign_key "cohort_instructor_assignments", "school_memberships", column: ["school_id", "edit_granted_by_id"], primary_key: ["school_id", "user_id"], name: "fk_cohort_instructor_assignments_edit_granted_by_membership", validate: false
  add_foreign_key "cohort_instructor_assignments", "school_memberships", column: ["school_id", "user_id"], primary_key: ["school_id", "user_id"], name: "fk_cohort_instructor_assignments_user_membership", validate: false
  add_foreign_key "cohort_instructor_assignments", "users"
  add_foreign_key "cohort_instructor_assignments", "users", column: "edit_granted_by_id", name: "fk_cohort_instructor_assignments_edit_granted_by", on_delete: :nullify
  add_foreign_key "cohort_learning_date_adjustments", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_cohort_learning_date_adjustments_cohort_school"
  add_foreign_key "cohort_learning_date_adjustments", "schools"
  add_foreign_key "cohort_module_schedules", "cohorts"
  add_foreign_key "cohort_module_schedules", "cohorts", column: ["school_id", "curriculum_id", "cohort_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_cohort_module_schedules_cohort_school", deferrable: :immediate, validate: false
  add_foreign_key "cohort_module_schedules", "modules"
  add_foreign_key "cohort_module_schedules", "modules", column: ["school_id", "curriculum_id", "module_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_cohort_module_schedules_module_school", validate: false
  add_foreign_key "cohort_module_submission_windows", "cohorts"
  add_foreign_key "cohort_module_submission_windows", "cohorts", column: ["school_id", "curriculum_id", "cohort_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_cohort_module_submission_windows_cohort_school", deferrable: :immediate, validate: false
  add_foreign_key "cohort_module_submission_windows", "modules"
  add_foreign_key "cohort_module_submission_windows", "modules", column: ["school_id", "curriculum_id", "module_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_cohort_module_submission_windows_module_school", validate: false
  add_foreign_key "cohort_module_submission_windows", "school_memberships", column: ["school_id", "created_by_id"], primary_key: ["school_id", "user_id"], name: "fk_cohort_module_submission_windows_created_by_membership", validate: false
  add_foreign_key "cohort_module_submission_windows", "school_memberships", column: ["school_id", "updated_by_id"], primary_key: ["school_id", "user_id"], name: "fk_cohort_module_submission_windows_updated_by_membership", validate: false
  add_foreign_key "cohort_module_submission_windows", "users", column: "created_by_id"
  add_foreign_key "cohort_module_submission_windows", "users", column: "updated_by_id"
  add_foreign_key "cohort_setup_session_drafts", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], on_delete: :cascade
  add_foreign_key "cohort_setup_session_drafts", "office_hours", column: "activated_event_id", on_delete: :nullify
  add_foreign_key "cohort_setup_session_drafts", "schools"
  add_foreign_key "cohort_setup_session_drafts", "users", column: "created_by_id"
  add_foreign_key "cohorts", "class_templates", column: ["school_id", "class_template_id"], primary_key: ["school_id", "id"]
  add_foreign_key "cohorts", "curricula", column: "curriculum_id"
  add_foreign_key "cohorts", "curricula", column: ["school_id", "curriculum_id"], primary_key: ["school_id", "id"], name: "fk_cohorts_curriculum_school", validate: false
  add_foreign_key "cohorts", "school_memberships", column: ["school_id", "checkout_test_student_id"], primary_key: ["school_id", "user_id"], name: "fk_cohorts_checkout_test_membership"
  add_foreign_key "cohorts", "school_memberships", column: ["school_id", "support_instructor_id"], primary_key: ["school_id", "user_id"], name: "fk_cohorts_support_instructor_membership", validate: false
  add_foreign_key "cohorts", "schools", name: "fk_cohorts_school", validate: false
  add_foreign_key "cohorts", "users", column: "checkout_test_student_id", name: "fk_cohorts_checkout_test_student"
  add_foreign_key "cohorts", "users", column: "support_instructor_id"
  add_foreign_key "community_policy_acceptances", "school_memberships", column: ["school_id", "user_id"], primary_key: ["school_id", "user_id"], name: "fk_community_policy_acceptances_user_membership"
  add_foreign_key "community_policy_acceptances", "schools", name: "fk_community_policy_acceptances_school"
  add_foreign_key "community_policy_acceptances", "users", name: "fk_community_policy_acceptances_user"
  add_foreign_key "content_blocks", "lessons"
  add_foreign_key "content_blocks", "lessons", column: ["school_id", "curriculum_id", "lesson_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_content_blocks_lesson_school", validate: false
  add_foreign_key "content_blocks", "rubrics"
  add_foreign_key "content_blocks", "rubrics", column: ["school_id", "curriculum_id", "rubric_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_content_blocks_rubric_school", validate: false
  add_foreign_key "content_blocks", "school_memberships", column: ["school_id", "s3_video_uploaded_by_id"], primary_key: ["school_id", "user_id"], name: "fk_content_blocks_s3_video_uploaded_by_membership", validate: false
  add_foreign_key "content_blocks", "users", column: "s3_video_uploaded_by_id"
  add_foreign_key "content_redirects", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_content_redirects_cohort_school", on_delete: :cascade, validate: false
  add_foreign_key "content_redirects", "cohorts", on_delete: :cascade
  add_foreign_key "content_redirects", "content_blocks", column: ["school_id", "destination_curriculum_id", "new_content_block_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_content_redirects_new_content_block_school", validate: false
  add_foreign_key "content_redirects", "curriculum_copies", column: ["school_id", "destination_curriculum_id", "curriculum_copy_id"], primary_key: ["school_id", "copy_curriculum_id", "id"], name: "fk_content_redirects_curriculum_copy_school", on_delete: :cascade, validate: false
  add_foreign_key "content_redirects", "curriculum_copies", on_delete: :cascade
  add_foreign_key "content_redirects", "knowledge_checks", column: ["school_id", "destination_curriculum_id", "new_knowledge_check_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_content_redirects_new_knowledge_check_school", validate: false
  add_foreign_key "content_redirects", "lessons", column: ["school_id", "destination_curriculum_id", "new_lesson_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_content_redirects_new_lesson_school", validate: false
  add_foreign_key "content_redirects", "modules", column: ["school_id", "destination_curriculum_id", "new_module_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_content_redirects_new_module_school", validate: false
  add_foreign_key "content_reports", "messages"
  add_foreign_key "content_reports", "messages", column: ["school_id", "message_id"], primary_key: ["school_id", "id"], name: "fk_content_reports_message_school", validate: false
  add_foreign_key "content_reports", "schools", name: "fk_content_reports_school", validate: false
  add_foreign_key "content_reports", "users", column: "reported_user_id"
  add_foreign_key "content_reports", "users", column: "reporter_id"
  add_foreign_key "content_reports", "users", column: "reviewed_by_id"
  add_foreign_key "course_payment_attempts", "course_purchases"
  add_foreign_key "course_payment_attempts", "course_purchases", column: ["school_id", "course_purchase_id"], primary_key: ["school_id", "id"], name: "fk_course_payment_attempts_purchase_school"
  add_foreign_key "course_payment_attempts", "schools"
  add_foreign_key "course_payment_events", "course_purchases"
  add_foreign_key "course_payment_events", "course_purchases", column: ["school_id", "course_purchase_id"], primary_key: ["school_id", "id"], name: "fk_course_payment_events_purchase_school"
  add_foreign_key "course_payment_events", "schools"
  add_foreign_key "course_payment_events", "users", column: "resolved_by_id"
  add_foreign_key "course_purchases", "cohorts"
  add_foreign_key "course_purchases", "schools", name: "fk_course_purchases_school", validate: false
  add_foreign_key "course_purchases", "users"
  add_foreign_key "curricula", "schools", name: "fk_curricula_school", validate: false
  add_foreign_key "curriculum_copies", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_curriculum_copies_cohort_school", on_delete: :cascade, validate: false
  add_foreign_key "curriculum_copies", "cohorts", on_delete: :cascade
  add_foreign_key "curriculum_copies", "curricula", column: "copy_curriculum_id", on_delete: :cascade
  add_foreign_key "curriculum_copies", "curricula", column: "source_curriculum_id", on_delete: :nullify
  add_foreign_key "curriculum_copies", "curricula", column: ["school_id", "copy_curriculum_id"], primary_key: ["school_id", "id"], name: "fk_curriculum_copies_copy_curriculum_school", on_delete: :cascade, validate: false
  add_foreign_key "curriculum_copies", "curricula", column: ["school_id", "source_curriculum_id"], primary_key: ["school_id", "id"], name: "fk_curriculum_copies_source_curriculum_school", validate: false
  add_foreign_key "curriculum_copies", "school_memberships", column: ["school_id", "created_by_id"], primary_key: ["school_id", "user_id"], name: "fk_curriculum_copies_created_by_membership", validate: false
  add_foreign_key "curriculum_copies", "users", column: "created_by_id", on_delete: :nullify
  add_foreign_key "curriculum_files", "curricula", column: "curriculum_id"
  add_foreign_key "curriculum_files", "curricula", column: ["school_id", "curriculum_id"], primary_key: ["school_id", "id"], name: "fk_curriculum_files_curriculum_school", validate: false
  add_foreign_key "curriculum_files", "school_memberships", column: ["school_id", "uploaded_by_id"], primary_key: ["school_id", "user_id"], name: "fk_curriculum_files_uploaded_by_membership", validate: false
  add_foreign_key "curriculum_files", "users", column: "doc_updated_by_id", on_delete: :nullify
  add_foreign_key "curriculum_files", "users", column: "uploaded_by_id", on_delete: :nullify
  add_foreign_key "curriculum_resources", "curricula", column: "curriculum_id"
  add_foreign_key "curriculum_resources", "curricula", column: ["school_id", "curriculum_id"], primary_key: ["school_id", "id"], name: "fk_curriculum_resources_curriculum_school", validate: false
  add_foreign_key "data_deletion_requests", "users"
  add_foreign_key "data_deletion_requests", "users", column: "resolved_by_id"
  add_foreign_key "direct_conversation_members", "direct_conversations"
  add_foreign_key "direct_conversation_members", "direct_conversations", column: ["school_id", "direct_conversation_id"], primary_key: ["school_id", "id"], name: "fk_dm_members_conversation_school", validate: false
  add_foreign_key "direct_conversation_members", "messages", column: "last_read_message_id"
  add_foreign_key "direct_conversation_members", "school_memberships", column: ["school_id", "user_id"], primary_key: ["school_id", "user_id"], name: "fk_dm_members_user_membership", validate: false
  add_foreign_key "direct_conversation_members", "users"
  add_foreign_key "direct_conversations", "cohorts"
  add_foreign_key "direct_conversations", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_dms_cohort_school", validate: false
  add_foreign_key "direct_conversations", "workspaces"
  add_foreign_key "direct_conversations", "workspaces", column: ["school_id", "cohort_id", "workspace_id"], primary_key: ["school_id", "cohort_id", "id"], name: "fk_dms_workspace_cohort_school", validate: false
  add_foreign_key "direct_conversations", "workspaces", column: ["school_id", "workspace_id"], primary_key: ["school_id", "id"], name: "fk_dms_workspace_school", validate: false
  add_foreign_key "enrollment_restarts", "cohorts"
  add_foreign_key "enrollment_restarts", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_enrollment_restarts_cohort_school", validate: false
  add_foreign_key "enrollment_restarts", "enrollments", column: ["school_id", "enrollment_id", "student_id"], primary_key: ["school_id", "id", "user_id"], name: "fk_enrollment_restarts_enrollment_school", validate: false
  add_foreign_key "enrollment_restarts", "enrollments", on_delete: :nullify
  add_foreign_key "enrollment_restarts", "school_memberships", column: ["school_id", "performed_by_id"], primary_key: ["school_id", "user_id"], name: "fk_enrollment_restarts_performed_by_membership", validate: false
  add_foreign_key "enrollment_restarts", "school_memberships", column: ["school_id", "student_id"], primary_key: ["school_id", "user_id"], name: "fk_enrollment_restarts_student_membership", validate: false
  add_foreign_key "enrollment_restarts", "users", column: "performed_by_id"
  add_foreign_key "enrollment_restarts", "users", column: "student_id"
  add_foreign_key "enrollments", "cohorts"
  add_foreign_key "enrollments", "cohorts", column: ["school_id", "curriculum_id", "cohort_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_enrollments_cohort_school", deferrable: :immediate, validate: false
  add_foreign_key "enrollments", "school_memberships", column: ["school_id", "user_id"], primary_key: ["school_id", "user_id"], name: "fk_enrollments_user_membership", validate: false
  add_foreign_key "enrollments", "users"
  add_foreign_key "exercise_check_policies", "content_blocks", column: ["school_id", "curriculum_id", "content_block_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_exercise_check_policies_content_block_school", on_delete: :cascade, validate: false
  add_foreign_key "exercise_check_policies", "content_blocks", on_delete: :cascade
  add_foreign_key "exercise_check_policies", "school_memberships", column: ["school_id", "created_by_id"], primary_key: ["school_id", "user_id"], name: "fk_exercise_check_policies_created_by_membership", validate: false
  add_foreign_key "exercise_check_policies", "users", column: "created_by_id", on_delete: :nullify
  add_foreign_key "expo_push_receipts", "mobile_push_tokens", on_delete: :cascade
  add_foreign_key "feature_switch_changes", "cohorts"
  add_foreign_key "feature_switch_changes", "schools", validate: false
  add_foreign_key "feature_switch_changes", "users", column: "actor_id"
  add_foreign_key "feedback_snippets", "school_memberships", column: ["school_id", "created_by_id"], primary_key: ["school_id", "user_id"], name: "fk_feedback_snippets_created_by_membership", validate: false
  add_foreign_key "feedback_snippets", "schools", name: "fk_feedback_snippets_school", validate: false
  add_foreign_key "feedback_snippets", "users", column: "created_by_id"
  add_foreign_key "github_app_installations", "cohorts"
  add_foreign_key "github_check_runs", "submissions"
  add_foreign_key "github_issue_deliveries", "content_blocks", on_delete: :cascade
  add_foreign_key "github_issue_deliveries", "enrollments", on_delete: :cascade
  add_foreign_key "github_issue_deliveries", "github_repository_bindings", on_delete: :nullify
  add_foreign_key "github_issue_deliveries", "submissions", on_delete: :cascade
  add_foreign_key "github_reconciliation_states", "github_repository_bindings", on_delete: :cascade
  add_foreign_key "github_repository_bindings", "enrollments"
  add_foreign_key "github_repository_bindings", "github_app_installations"
  add_foreign_key "github_repository_bindings", "modules", column: "curriculum_module_id"
  add_foreign_key "help_request_replies", "help_requests"
  add_foreign_key "help_request_replies", "help_requests", column: ["school_id", "help_request_id"], primary_key: ["school_id", "id"], name: "fk_help_request_replies_help_request_school", validate: false
  add_foreign_key "help_request_replies", "school_memberships", column: ["school_id", "author_id"], primary_key: ["school_id", "user_id"], name: "fk_help_request_replies_author_membership", validate: false
  add_foreign_key "help_request_replies", "users", column: "author_id"
  add_foreign_key "help_requests", "cohorts"
  add_foreign_key "help_requests", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_help_requests_cohort_school", validate: false
  add_foreign_key "help_requests", "school_memberships", column: ["school_id", "owner_id"], primary_key: ["school_id", "user_id"], name: "fk_help_requests_owner_membership", validate: false
  add_foreign_key "help_requests", "school_memberships", column: ["school_id", "student_id"], primary_key: ["school_id", "user_id"], name: "fk_help_requests_student_membership", validate: false
  add_foreign_key "help_requests", "users", column: "owner_id"
  add_foreign_key "help_requests", "users", column: "student_id"
  add_foreign_key "home_base_tokens", "users"
  add_foreign_key "intervention_notes", "interventions"
  add_foreign_key "intervention_notes", "interventions", column: ["school_id", "intervention_id"], primary_key: ["school_id", "id"], name: "fk_intervention_notes_intervention_school", validate: false
  add_foreign_key "intervention_notes", "school_memberships", column: ["school_id", "author_id"], primary_key: ["school_id", "user_id"], name: "fk_intervention_notes_author_membership", validate: false
  add_foreign_key "intervention_notes", "users", column: "author_id"
  add_foreign_key "interventions", "enrollments"
  add_foreign_key "interventions", "enrollments", column: ["school_id", "enrollment_id"], primary_key: ["school_id", "id"], name: "fk_interventions_enrollment_school", validate: false
  add_foreign_key "interventions", "help_requests"
  add_foreign_key "interventions", "help_requests", column: ["school_id", "help_request_id"], primary_key: ["school_id", "id"], name: "fk_interventions_help_request_school", validate: false
  add_foreign_key "interventions", "school_memberships", column: ["school_id", "created_by_id"], primary_key: ["school_id", "user_id"], name: "fk_interventions_created_by_membership", validate: false
  add_foreign_key "interventions", "school_memberships", column: ["school_id", "owner_id"], primary_key: ["school_id", "user_id"], name: "fk_interventions_owner_membership", validate: false
  add_foreign_key "interventions", "users", column: "created_by_id"
  add_foreign_key "interventions", "users", column: "owner_id"
  add_foreign_key "knowledge_check_attempts", "enrollments"
  add_foreign_key "knowledge_check_attempts", "enrollments", column: ["school_id", "curriculum_id", "enrollment_id", "user_id"], primary_key: ["school_id", "curriculum_id", "id", "user_id"], name: "fk_kc_attempts_enrollment_school", deferrable: :immediate, validate: false
  add_foreign_key "knowledge_check_attempts", "knowledge_checks"
  add_foreign_key "knowledge_check_attempts", "knowledge_checks", column: ["school_id", "curriculum_id", "knowledge_check_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_kc_attempts_check_school", deferrable: :immediate, validate: false
  add_foreign_key "knowledge_check_attempts", "school_memberships", column: ["school_id", "user_id"], primary_key: ["school_id", "user_id"], name: "fk_knowledge_check_attempts_user_membership", validate: false
  add_foreign_key "knowledge_check_attempts", "users"
  add_foreign_key "knowledge_checks", "content_blocks"
  add_foreign_key "knowledge_checks", "content_blocks", column: ["school_id", "curriculum_id", "content_block_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_knowledge_checks_content_block_school", validate: false
  add_foreign_key "knowledge_checks", "learning_objectives"
  add_foreign_key "knowledge_checks", "learning_objectives", column: ["school_id", "curriculum_id", "learning_objective_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_knowledge_checks_learning_objective_school", validate: false
  add_foreign_key "learner_extensions", "enrollments"
  add_foreign_key "learner_extensions", "enrollments", column: ["school_id", "curriculum_id", "enrollment_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_learner_extensions_enrollment_school", deferrable: :immediate, validate: false
  add_foreign_key "learner_extensions", "lessons", column: ["school_id", "curriculum_id", "lesson_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_learner_extensions_lesson_school", deferrable: :immediate, validate: false
  add_foreign_key "learner_extensions", "lessons", on_delete: :nullify
  add_foreign_key "learner_extensions", "modules"
  add_foreign_key "learner_extensions", "modules", column: ["school_id", "curriculum_id", "module_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_learner_extensions_module_school", deferrable: :immediate, validate: false
  add_foreign_key "learner_extensions", "school_memberships", column: ["school_id", "granted_by_id"], primary_key: ["school_id", "user_id"], name: "fk_learner_extensions_granted_by_membership", validate: false
  add_foreign_key "learner_extensions", "users", column: "granted_by_id"
  add_foreign_key "learner_nudges", "enrollments", column: ["school_id", "enrollment_id"], primary_key: ["school_id", "id"], name: "fk_learner_nudges_enrollment_school", on_delete: :cascade, validate: false
  add_foreign_key "learner_nudges", "enrollments", on_delete: :cascade
  add_foreign_key "learning_objectives", "curricula", column: "curriculum_id"
  add_foreign_key "learning_objectives", "curricula", column: ["school_id", "curriculum_id"], primary_key: ["school_id", "id"], name: "fk_learning_objectives_curriculum_school", validate: false
  add_foreign_key "learning_plan_revisions", "learning_plans"
  add_foreign_key "learning_plan_revisions", "learning_plans", column: ["school_id", "learning_plan_id"], primary_key: ["school_id", "id"], name: "fk_learning_plan_revisions_learning_plan_school", validate: false
  add_foreign_key "learning_plan_revisions", "school_memberships", column: ["school_id", "author_id"], primary_key: ["school_id", "user_id"], name: "fk_learning_plan_revisions_author_membership", validate: false
  add_foreign_key "learning_plan_revisions", "users", column: "author_id"
  add_foreign_key "learning_plans", "enrollments"
  add_foreign_key "learning_plans", "enrollments", column: ["school_id", "enrollment_id"], primary_key: ["school_id", "id"], name: "fk_learning_plans_enrollment_school", validate: false
  add_foreign_key "learning_skip_dates", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_learning_skip_dates_cohort_school"
  add_foreign_key "learning_skip_dates", "school_memberships", column: ["school_id", "created_by_id"], primary_key: ["school_id", "user_id"], name: "fk_learning_skip_dates_created_by_membership"
  add_foreign_key "learning_skip_dates", "schools"
  add_foreign_key "learning_skip_dates", "users", column: "created_by_id"
  add_foreign_key "lesson_assignments", "enrollments"
  add_foreign_key "lesson_assignments", "enrollments", column: ["school_id", "curriculum_id", "enrollment_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_lesson_assignments_enrollment_school", deferrable: :immediate, validate: false
  add_foreign_key "lesson_assignments", "lessons"
  add_foreign_key "lesson_assignments", "lessons", column: ["school_id", "curriculum_id", "lesson_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_lesson_assignments_lesson_school", validate: false
  add_foreign_key "lesson_recordings", "cohorts", column: ["school_id", "curriculum_id", "cohort_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_lesson_recordings_cohort_school", deferrable: :immediate, validate: false
  add_foreign_key "lesson_recordings", "lessons", column: ["school_id", "curriculum_id", "lesson_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_lesson_recordings_lesson_school", deferrable: :immediate, validate: false
  add_foreign_key "lesson_recordings", "lessons", on_delete: :cascade
  add_foreign_key "lesson_recordings", "recordings", column: ["school_id", "cohort_id", "recording_id"], primary_key: ["school_id", "cohort_id", "id"], name: "fk_lesson_recordings_recording_school", validate: false
  add_foreign_key "lesson_recordings", "recordings", on_delete: :cascade
  add_foreign_key "lessons", "modules"
  add_foreign_key "lessons", "modules", column: ["school_id", "curriculum_id", "module_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_lessons_module_school", validate: false
  add_foreign_key "message_attachments", "messages"
  add_foreign_key "message_attachments", "messages", column: ["school_id", "message_id"], primary_key: ["school_id", "id"], name: "fk_message_attachments_message_school", validate: false
  add_foreign_key "message_attachments", "school_memberships", column: ["school_id", "uploaded_by_id"], primary_key: ["school_id", "user_id"], name: "fk_message_attachments_uploaded_by_membership", validate: false
  add_foreign_key "message_attachments", "users", column: "uploaded_by_id"
  add_foreign_key "message_preferences", "channels", column: ["school_id", "channel_id"], primary_key: ["school_id", "id"], name: "fk_message_preferences_channel_school", validate: false
  add_foreign_key "message_preferences", "direct_conversations", column: ["school_id", "direct_conversation_id"], primary_key: ["school_id", "id"], name: "fk_message_preferences_dm_school", validate: false
  add_foreign_key "message_preferences", "school_memberships", column: ["school_id", "user_id"], primary_key: ["school_id", "user_id"], name: "fk_message_preferences_user_membership", validate: false
  add_foreign_key "message_preferences", "users"
  add_foreign_key "message_reactions", "messages"
  add_foreign_key "message_reactions", "messages", column: ["school_id", "message_id"], primary_key: ["school_id", "id"], name: "fk_message_reactions_message_school", validate: false
  add_foreign_key "message_reactions", "school_memberships", column: ["school_id", "user_id"], primary_key: ["school_id", "user_id"], name: "fk_message_reactions_user_membership", validate: false
  add_foreign_key "message_reactions", "users"
  add_foreign_key "messages", "agent_posting_tokens", column: ["school_id", "agent_posting_token_id", "author_id"], primary_key: ["school_id", "id", "user_id"], name: "fk_messages_agent_posting_token_school", validate: false
  add_foreign_key "messages", "agent_posting_tokens", on_delete: :nullify
  add_foreign_key "messages", "channels"
  add_foreign_key "messages", "channels", column: ["school_id", "channel_id"], primary_key: ["school_id", "id"], name: "fk_messages_channel_school", validate: false
  add_foreign_key "messages", "direct_conversations"
  add_foreign_key "messages", "direct_conversations", column: ["school_id", "direct_conversation_id"], primary_key: ["school_id", "id"], name: "fk_messages_dm_school", validate: false
  add_foreign_key "messages", "messages", column: "parent_message_id"
  add_foreign_key "messages", "messages", column: ["school_id", "channel_id", "parent_message_id"], primary_key: ["school_id", "channel_id", "id"], name: "fk_messages_parent_channel_school", validate: false
  add_foreign_key "messages", "messages", column: ["school_id", "direct_conversation_id", "parent_message_id"], primary_key: ["school_id", "direct_conversation_id", "id"], name: "fk_messages_parent_dm_school", validate: false
  add_foreign_key "messages", "school_memberships", column: ["school_id", "author_id"], primary_key: ["school_id", "user_id"], name: "fk_messages_author_membership", validate: false
  add_foreign_key "messages", "users", column: "author_id"
  add_foreign_key "messages", "users", column: "pinned_by_id"
  add_foreign_key "mobile_push_tokens", "users"
  add_foreign_key "module_assignments", "enrollments"
  add_foreign_key "module_assignments", "enrollments", column: ["school_id", "curriculum_id", "enrollment_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_module_assignments_enrollment_school", deferrable: :immediate, validate: false
  add_foreign_key "module_assignments", "modules"
  add_foreign_key "module_assignments", "modules", column: ["school_id", "curriculum_id", "module_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_module_assignments_module_school", validate: false
  add_foreign_key "modules", "curricula", column: "curriculum_id"
  add_foreign_key "modules", "curricula", column: ["school_id", "curriculum_id"], primary_key: ["school_id", "id"], name: "fk_modules_curriculum_school", validate: false
  add_foreign_key "notifications", "school_memberships", column: ["school_id", "user_id"], primary_key: ["school_id", "user_id"], name: "fk_notifications_user_membership", validate: false
  add_foreign_key "notifications", "schools", name: "fk_notifications_school", validate: false
  add_foreign_key "notifications", "users"
  add_foreign_key "notifications", "users", column: "actor_id"
  add_foreign_key "objective_alignments", "content_blocks"
  add_foreign_key "objective_alignments", "content_blocks", column: ["school_id", "curriculum_id", "content_block_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_objective_alignments_content_block_school", validate: false
  add_foreign_key "objective_alignments", "learning_objectives"
  add_foreign_key "objective_alignments", "learning_objectives", column: ["school_id", "curriculum_id", "learning_objective_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_objective_alignments_learning_objective_school", validate: false
  add_foreign_key "objective_alignments", "lessons"
  add_foreign_key "objective_alignments", "lessons", column: ["school_id", "curriculum_id", "lesson_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_objective_alignments_lesson_school", validate: false
  add_foreign_key "observer_acknowledgements", "schools"
  add_foreign_key "observer_acknowledgements", "users"
  add_foreign_key "office_hours", "cohorts"
  add_foreign_key "office_hours", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_office_hours_cohort_school", validate: false
  add_foreign_key "office_hours", "school_memberships", column: ["school_id", "created_by_id"], primary_key: ["school_id", "user_id"], name: "fk_office_hours_created_by_membership", validate: false
  add_foreign_key "office_hours", "users", column: "created_by_id"
  add_foreign_key "ownership_stamp_entries", "ownership_stamp_runs", column: "run_id", primary_key: "run_id", name: "fk_ownership_stamp_entries_run"
  add_foreign_key "pending_s3_deletions", "schools", name: "fk_pending_s3_deletions_school", validate: false
  add_foreign_key "pending_school_mail_acceptances", "schools", name: "fk_pending_school_mail_acceptances_school"
  add_foreign_key "private_meeting_booking_events", "private_meeting_bookings"
  add_foreign_key "private_meeting_booking_events", "private_meeting_bookings", column: ["school_id", "private_meeting_booking_id"], primary_key: ["school_id", "id"], name: "fk_pm_booking_events_booking_school", validate: false
  add_foreign_key "private_meeting_booking_events", "school_memberships", column: ["school_id", "actor_id"], primary_key: ["school_id", "user_id"], name: "fk_pm_booking_events_actor_membership", validate: false
  add_foreign_key "private_meeting_booking_events", "users", column: "actor_id"
  add_foreign_key "private_meeting_bookings", "cohorts"
  add_foreign_key "private_meeting_bookings", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_pm_bookings_cohort_school", validate: false
  add_foreign_key "private_meeting_bookings", "enrollments"
  add_foreign_key "private_meeting_bookings", "enrollments", column: ["school_id", "cohort_id", "enrollment_id", "student_id"], primary_key: ["school_id", "cohort_id", "id", "user_id"], name: "fk_pm_bookings_enrollment_school", validate: false
  add_foreign_key "private_meeting_bookings", "private_meeting_slots"
  add_foreign_key "private_meeting_bookings", "school_memberships", column: ["school_id", "student_id"], primary_key: ["school_id", "user_id"], name: "fk_pm_bookings_student_membership", validate: false
  add_foreign_key "private_meeting_bookings", "users", column: "instructor_id"
  add_foreign_key "private_meeting_bookings", "users", column: "student_id"
  add_foreign_key "private_meeting_configs", "cohorts"
  add_foreign_key "private_meeting_configs", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_pm_configs_cohort_school", validate: false
  add_foreign_key "private_meeting_configs", "school_memberships", column: ["school_id", "instructor_id"], primary_key: ["school_id", "user_id"], name: "fk_pm_configs_instructor_membership", validate: false
  add_foreign_key "private_meeting_configs", "users", column: "instructor_id"
  add_foreign_key "private_meeting_slots", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_pm_slots_cohort_school", validate: false
  add_foreign_key "private_meeting_slots", "private_meeting_configs"
  add_foreign_key "private_meeting_slots", "private_meeting_configs", column: ["school_id", "cohort_id", "private_meeting_config_id"], primary_key: ["school_id", "cohort_id", "id"], name: "fk_pm_slots_config_school", validate: false
  add_foreign_key "private_meeting_slots", "school_memberships", column: ["school_id", "instructor_id"], primary_key: ["school_id", "user_id"], name: "fk_pm_slots_instructor_membership", validate: false
  add_foreign_key "private_meeting_slots", "users", column: "instructor_id"
  add_foreign_key "progresses", "content_blocks"
  add_foreign_key "progresses", "content_blocks", column: ["school_id", "curriculum_id", "content_block_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_progresses_block_school", deferrable: :immediate, validate: false
  add_foreign_key "progresses", "enrollments"
  add_foreign_key "progresses", "enrollments", column: ["school_id", "curriculum_id", "enrollment_id", "user_id"], primary_key: ["school_id", "curriculum_id", "id", "user_id"], name: "fk_progresses_enrollment_school", deferrable: :immediate, validate: false
  add_foreign_key "progresses", "school_memberships", column: ["school_id", "user_id"], primary_key: ["school_id", "user_id"], name: "fk_progresses_user_membership", validate: false
  add_foreign_key "progresses", "users"
  add_foreign_key "push_subscriptions", "users"
  add_foreign_key "recording_plays", "recordings", column: ["school_id", "recording_id"], primary_key: ["school_id", "id"], on_delete: :cascade
  add_foreign_key "recording_plays", "school_memberships", column: ["school_id", "user_id"], primary_key: ["school_id", "user_id"]
  add_foreign_key "recording_shares", "recordings", column: ["school_id", "recording_id"], primary_key: ["school_id", "id"], on_delete: :cascade
  add_foreign_key "recordings", "cohorts"
  add_foreign_key "recordings", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_recordings_cohort_school", validate: false
  add_foreign_key "recordings", "school_memberships", column: ["school_id", "uploaded_by_id"], primary_key: ["school_id", "user_id"], name: "fk_recordings_uploaded_by_membership", validate: false
  add_foreign_key "recordings", "users", column: "uploaded_by_id", on_delete: :nullify
  add_foreign_key "recovery_plan_check_ins", "recovery_plans"
  add_foreign_key "recovery_plan_check_ins", "recovery_plans", column: ["school_id", "recovery_plan_id"], primary_key: ["school_id", "id"], name: "fk_recovery_plan_check_ins_recovery_plan_school", validate: false
  add_foreign_key "recovery_plan_check_ins", "school_memberships", column: ["school_id", "author_id"], primary_key: ["school_id", "user_id"], name: "fk_recovery_plan_check_ins_author_membership", validate: false
  add_foreign_key "recovery_plan_check_ins", "users", column: "author_id"
  add_foreign_key "recovery_plans", "enrollment_restarts"
  add_foreign_key "recovery_plans", "enrollment_restarts", column: ["school_id", "enrollment_id", "enrollment_restart_id"], primary_key: ["school_id", "enrollment_id", "id"], name: "fk_recovery_plans_restart_school", validate: false
  add_foreign_key "recovery_plans", "enrollments"
  add_foreign_key "recovery_plans", "enrollments", column: ["school_id", "enrollment_id"], primary_key: ["school_id", "id"], name: "fk_recovery_plans_enrollment_school", validate: false
  add_foreign_key "recovery_plans", "interventions"
  add_foreign_key "recovery_plans", "interventions", column: ["school_id", "enrollment_id", "intervention_id"], primary_key: ["school_id", "enrollment_id", "id"], name: "fk_recovery_plans_intervention_school", validate: false
  add_foreign_key "recovery_plans", "school_memberships", column: ["school_id", "created_by_id"], primary_key: ["school_id", "user_id"], name: "fk_recovery_plans_created_by_membership", validate: false
  add_foreign_key "recovery_plans", "school_memberships", column: ["school_id", "owner_id"], primary_key: ["school_id", "user_id"], name: "fk_recovery_plans_owner_membership", validate: false
  add_foreign_key "recovery_plans", "users", column: "created_by_id"
  add_foreign_key "recovery_plans", "users", column: "owner_id"
  add_foreign_key "rubric_criteria", "learning_objectives"
  add_foreign_key "rubric_criteria", "learning_objectives", column: ["school_id", "curriculum_id", "learning_objective_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_rubric_criteria_learning_objective_school", validate: false
  add_foreign_key "rubric_criteria", "rubrics"
  add_foreign_key "rubric_criteria", "rubrics", column: ["school_id", "curriculum_id", "rubric_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_rubric_criteria_rubric_school", validate: false
  add_foreign_key "rubrics", "curricula", column: "curriculum_id"
  add_foreign_key "rubrics", "curricula", column: ["school_id", "curriculum_id"], primary_key: ["school_id", "id"], name: "fk_rubrics_curriculum_school", validate: false
  add_foreign_key "s3_object_grants", "school_memberships", column: ["school_id", "actor_id"], primary_key: ["school_id", "user_id"], name: "fk_s3_object_grants_actor_membership", validate: false
  add_foreign_key "s3_object_grants", "schools", name: "fk_s3_object_grants_school", validate: false
  add_foreign_key "school_access_audits", "cohorts", column: "cohort_reference_id", on_delete: :nullify, validate: false
  add_foreign_key "school_access_audits", "schools", validate: false
  add_foreign_key "school_access_audits", "users", column: "actor_reference_id", on_delete: :nullify, validate: false
  add_foreign_key "school_audit_events", "schools", validate: false
  add_foreign_key "school_community_policies", "schools", name: "fk_school_community_policies_school"
  add_foreign_key "school_delivery_alerts", "schools", name: "fk_school_delivery_alerts_school"
  add_foreign_key "school_mail_deliveries", "schools", name: "fk_school_mail_deliveries_school"
  add_foreign_key "school_mail_suppression_reversals", "resend_mail_events"
  add_foreign_key "school_memberships", "schools"
  add_foreign_key "school_memberships", "users"
  add_foreign_key "school_send_holds", "schools", name: "fk_school_send_holds_school"
  add_foreign_key "school_send_holds", "users", column: "released_by_id", on_delete: :nullify
  add_foreign_key "school_settings", "schools", validate: false
  add_foreign_key "solid_queue_blocked_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_claimed_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_failed_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_ready_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_recurring_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_scheduled_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "study_helper_alert_windows", "schools", name: "fk_study_helper_alert_windows_school"
  add_foreign_key "study_helper_alert_windows", "study_helper_flags", column: "last_flag_id", name: "fk_study_helper_alert_windows_last_flag", on_delete: :nullify
  add_foreign_key "study_helper_alert_windows", "users", name: "fk_study_helper_alert_windows_user", on_delete: :cascade
  add_foreign_key "study_helper_block_checks", "content_blocks", column: ["school_id", "curriculum_id", "content_block_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_study_helper_block_checks_block_school", on_delete: :cascade
  add_foreign_key "study_helper_block_checks", "curricula", column: ["school_id", "curriculum_id"], primary_key: ["school_id", "id"], name: "fk_study_helper_block_checks_curriculum_school", on_delete: :cascade
  add_foreign_key "study_helper_block_checks", "schools", name: "fk_study_helper_block_checks_school"
  add_foreign_key "study_helper_block_checks", "study_helper_gate_records", column: ["school_id", "curriculum_id", "gate_record_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_study_helper_block_checks_gate_record", on_delete: :cascade
  add_foreign_key "study_helper_block_checks", "users", column: "recorded_by_user_id", name: "fk_study_helper_block_checks_recorded_by", on_delete: :nullify
  add_foreign_key "study_helper_disclosure_acks", "schools", name: "fk_study_helper_disclosure_acks_school"
  add_foreign_key "study_helper_disclosure_acks", "users", name: "fk_study_helper_disclosure_acks_user", on_delete: :cascade
  add_foreign_key "study_helper_exercise_counters", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_study_helper_exercise_counters_cohort_school", on_delete: :cascade
  add_foreign_key "study_helper_exercise_counters", "content_blocks", column: ["school_id", "curriculum_id", "content_block_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_study_helper_exercise_counters_block_school", on_delete: :cascade, deferrable: :immediate
  add_foreign_key "study_helper_exercise_counters", "schools", name: "fk_study_helper_exercise_counters_school"
  add_foreign_key "study_helper_exercise_counters", "users", name: "fk_study_helper_exercise_counters_user", on_delete: :cascade
  add_foreign_key "study_helper_flags", "help_requests", name: "fk_study_helper_flags_help_request", on_delete: :nullify
  add_foreign_key "study_helper_flags", "messages", column: "dm_message_id", name: "fk_study_helper_flags_dm_message", on_delete: :nullify
  add_foreign_key "study_helper_flags", "schools", name: "fk_study_helper_flags_school"
  add_foreign_key "study_helper_flags", "study_helper_messages", column: "message_id", name: "fk_study_helper_flags_message", on_delete: :nullify
  add_foreign_key "study_helper_flags", "study_helper_threads", column: ["school_id", "thread_id"], primary_key: ["school_id", "id"], name: "fk_study_helper_flags_thread_school", on_delete: :cascade
  add_foreign_key "study_helper_flags", "study_helper_turns", column: "turn_id", name: "fk_study_helper_flags_turn", on_delete: :nullify
  add_foreign_key "study_helper_gate_records", "curricula", column: ["school_id", "curriculum_id"], primary_key: ["school_id", "id"], name: "fk_study_helper_gate_records_curriculum_school", on_delete: :cascade
  add_foreign_key "study_helper_gate_records", "schools", name: "fk_study_helper_gate_records_school"
  add_foreign_key "study_helper_gate_records", "users", column: "recorded_by_user_id", name: "fk_study_helper_gate_records_recorded_by", on_delete: :nullify
  add_foreign_key "study_helper_help_request_links", "help_request_replies", name: "fk_study_helper_help_request_links_reply", on_delete: :nullify
  add_foreign_key "study_helper_help_request_links", "help_requests", column: ["school_id", "help_request_id"], primary_key: ["school_id", "id"], name: "fk_study_helper_help_request_links_request", on_delete: :cascade
  add_foreign_key "study_helper_help_request_links", "schools", name: "fk_study_helper_help_request_links_school"
  add_foreign_key "study_helper_help_request_links", "study_helper_threads", column: "thread_id", name: "fk_study_helper_help_request_links_thread", on_delete: :nullify
  add_foreign_key "study_helper_messages", "schools", name: "fk_study_helper_messages_school"
  add_foreign_key "study_helper_messages", "study_helper_threads", column: ["school_id", "thread_id"], primary_key: ["school_id", "id"], name: "fk_study_helper_messages_thread_school", on_delete: :cascade
  add_foreign_key "study_helper_messages", "study_helper_turns", column: "turn_id", name: "fk_study_helper_messages_turn", on_delete: :nullify
  add_foreign_key "study_helper_readiness", "schools", name: "fk_study_helper_readiness_school"
  add_foreign_key "study_helper_readiness", "users", column: "set_by_user_id", name: "fk_study_helper_readiness_set_by", on_delete: :nullify
  add_foreign_key "study_helper_readiness", "users", name: "fk_study_helper_readiness_user", on_delete: :cascade
  add_foreign_key "study_helper_review_marks", "schools", name: "fk_study_helper_review_marks_school"
  add_foreign_key "study_helper_review_marks", "study_helper_threads", column: ["school_id", "thread_id"], primary_key: ["school_id", "id"], name: "fk_study_helper_review_marks_thread_school", on_delete: :cascade
  add_foreign_key "study_helper_review_marks", "users", column: "reviewer_user_id", name: "fk_study_helper_review_marks_reviewer", on_delete: :nullify
  add_foreign_key "study_helper_test_cohorts", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_study_helper_test_cohorts_cohort_school", on_delete: :cascade
  add_foreign_key "study_helper_test_cohorts", "schools", name: "fk_study_helper_test_cohorts_school"
  add_foreign_key "study_helper_test_cohorts", "users", column: "set_by_user_id", name: "fk_study_helper_test_cohorts_set_by", on_delete: :nullify
  add_foreign_key "study_helper_threads", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_study_helper_threads_cohort_school", on_delete: :cascade
  add_foreign_key "study_helper_threads", "content_blocks", column: ["school_id", "curriculum_id", "content_block_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_study_helper_threads_block_school", deferrable: :immediate
  add_foreign_key "study_helper_threads", "schools", name: "fk_study_helper_threads_school"
  add_foreign_key "study_helper_threads", "users", name: "fk_study_helper_threads_user", on_delete: :cascade
  add_foreign_key "study_helper_turns", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_study_helper_turns_cohort_school", on_delete: :cascade
  add_foreign_key "study_helper_turns", "schools", name: "fk_study_helper_turns_school"
  add_foreign_key "study_helper_turns", "study_helper_threads", column: "thread_id", name: "fk_study_helper_turns_thread", on_delete: :nullify
  add_foreign_key "study_helper_turns", "users", name: "fk_study_helper_turns_user", on_delete: :cascade
  add_foreign_key "submission_audit_reviews", "content_blocks"
  add_foreign_key "submission_audit_reviews", "content_blocks", column: ["school_id", "curriculum_id", "content_block_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_submission_audit_reviews_content_block_school", validate: false
  add_foreign_key "submission_audit_reviews", "school_memberships", column: ["school_id", "reviewed_by_id"], primary_key: ["school_id", "user_id"], name: "fk_submission_audit_reviews_reviewed_by_membership", validate: false
  add_foreign_key "submission_audit_reviews", "users", column: "reviewed_by_id", on_delete: :nullify
  add_foreign_key "submission_criterion_results", "rubric_criteria", column: "rubric_criterion_id"
  add_foreign_key "submission_criterion_results", "rubric_criteria", column: ["school_id", "rubric_id", "rubric_criterion_id"], primary_key: ["school_id", "rubric_id", "id"], name: "fk_criterion_results_criterion_school", deferrable: :immediate, validate: false
  add_foreign_key "submission_criterion_results", "submissions"
  add_foreign_key "submission_criterion_results", "submissions", column: ["school_id", "rubric_id", "submission_id"], primary_key: ["school_id", "rubric_id", "id"], name: "fk_criterion_results_submission_school", deferrable: :immediate, validate: false
  add_foreign_key "submission_grade_notification_intents", "school_memberships", column: ["school_id", "recipient_id"], primary_key: ["school_id", "user_id"], name: "fk_grade_notification_intents_recipient_membership", validate: false
  add_foreign_key "submission_grade_notification_intents", "schools", name: "fk_grade_notification_intents_school", validate: false
  add_foreign_key "submission_grade_notification_intents", "submissions", column: ["school_id", "submission_id"], primary_key: ["school_id", "id"], name: "fk_grade_notification_intents_submission_school", on_delete: :cascade, validate: false
  add_foreign_key "submission_grade_suggestions", "content_blocks", column: ["school_id", "curriculum_id", "content_block_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_submission_grade_suggestions_content_block_school", on_delete: :cascade, deferrable: :immediate, validate: false
  add_foreign_key "submission_grade_suggestions", "content_blocks", on_delete: :cascade
  add_foreign_key "submission_grade_suggestions", "enrollments", column: ["school_id", "curriculum_id", "enrollment_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_submission_grade_suggestions_enrollment_school", on_delete: :cascade, deferrable: :immediate, validate: false
  add_foreign_key "submission_grade_suggestions", "enrollments", on_delete: :cascade
  add_foreign_key "submission_grade_suggestions", "exercise_check_policies", column: ["school_id", "curriculum_id", "exercise_check_policy_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_submission_grade_suggestions_exercise_check_policy_school", deferrable: :immediate, validate: false
  add_foreign_key "submission_grade_suggestions", "exercise_check_policies", on_delete: :nullify
  add_foreign_key "submission_grade_suggestions", "school_memberships", column: ["school_id", "decided_by_id"], primary_key: ["school_id", "user_id"], name: "fk_submission_grade_suggestions_decided_by_membership", validate: false
  add_foreign_key "submission_grade_suggestions", "submissions", column: ["school_id", "submission_id"], primary_key: ["school_id", "id"], name: "fk_submission_grade_suggestions_submission_school", on_delete: :cascade, validate: false
  add_foreign_key "submission_grade_suggestions", "submissions", on_delete: :cascade
  add_foreign_key "submission_grade_suggestions", "users", column: "decided_by_id", on_delete: :nullify
  add_foreign_key "submissions", "content_blocks"
  add_foreign_key "submissions", "content_blocks", column: ["school_id", "curriculum_id", "content_block_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_submissions_block_school", deferrable: :immediate, validate: false
  add_foreign_key "submissions", "enrollments"
  add_foreign_key "submissions", "enrollments", column: ["school_id", "curriculum_id", "enrollment_id", "user_id"], primary_key: ["school_id", "curriculum_id", "id", "user_id"], name: "fk_submissions_enrollment_school", deferrable: :immediate, validate: false
  add_foreign_key "submissions", "rubrics", column: ["school_id", "curriculum_id", "rubric_id"], primary_key: ["school_id", "curriculum_id", "id"], name: "fk_submissions_rubric_school", deferrable: :immediate, validate: false
  add_foreign_key "submissions", "school_memberships", column: ["school_id", "graded_by_id"], primary_key: ["school_id", "user_id"], name: "fk_submissions_graded_by_membership", validate: false
  add_foreign_key "submissions", "school_memberships", column: ["school_id", "user_id"], primary_key: ["school_id", "user_id"], name: "fk_submissions_user_membership", validate: false
  add_foreign_key "submissions", "users"
  add_foreign_key "submissions", "users", column: "graded_by_id"
  add_foreign_key "user_blocks", "users", column: "blocked_user_id"
  add_foreign_key "user_blocks", "users", column: "blocker_id"
  add_foreign_key "watch_progresses", "recordings"
  add_foreign_key "watch_progresses", "recordings", column: ["school_id", "recording_id"], primary_key: ["school_id", "id"], name: "fk_watch_progresses_recording_school", validate: false
  add_foreign_key "watch_progresses", "school_memberships", column: ["school_id", "user_id"], primary_key: ["school_id", "user_id"], name: "fk_watch_progresses_user_membership", validate: false
  add_foreign_key "watch_progresses", "users"
  add_foreign_key "workspace_memberships", "school_memberships", column: ["school_id", "user_id"], primary_key: ["school_id", "user_id"], name: "fk_workspace_memberships_user_membership", validate: false
  add_foreign_key "workspace_memberships", "users"
  add_foreign_key "workspace_memberships", "workspaces"
  add_foreign_key "workspace_memberships", "workspaces", column: ["school_id", "workspace_id"], primary_key: ["school_id", "id"], name: "fk_workspace_memberships_workspace_school", validate: false
  add_foreign_key "workspaces", "cohorts"
  add_foreign_key "workspaces", "cohorts", column: ["school_id", "cohort_id"], primary_key: ["school_id", "id"], name: "fk_workspaces_cohort_school", validate: false
  add_foreign_key "workspaces", "schools", name: "fk_workspaces_school", validate: false

  # ID 1 is reserved for CSG and assigned explicitly.
  execute "ALTER SEQUENCE school_settings_id_seq START WITH 2 RESTART WITH 2"

  # ID 1 is reserved for CSG and assigned explicitly.
  execute "ALTER SEQUENCE schools_id_seq START WITH 2 RESTART WITH 2"
end
