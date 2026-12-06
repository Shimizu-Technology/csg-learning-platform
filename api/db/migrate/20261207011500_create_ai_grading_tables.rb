# Phase 1 AI grading tables (p1.02a / #663).
# Additive DDL only: three new school-scoped tables with short lock_timeout
# guards and explicit reversible down. No existing tables are rewritten.
class CreateAiGradingTables < ActiveRecord::Migration[8.1]
  DECISION_DISPOSITIONS = %w[adopted edited overridden dismissed unused].freeze

  def up
    set_timeouts

    create_table :ai_grading_exercise_configs do |t|
      t.bigint :school_id, null: false
      t.bigint :pilot_cohort_id
      t.jsonb :approved_exercise_ids, null: false, default: []
      t.jsonb :criterion_overrides, null: false, default: {}
      t.integer :config_version, null: false, default: 1
      t.string :gate_decision_ref, limit: 160
      t.bigint :updated_by_user_id
      t.timestamps

      t.check_constraint "config_version >= 1", name: "chk_ai_grading_exercise_configs_version"
      t.check_constraint "jsonb_typeof(approved_exercise_ids) = 'array'",
        name: "chk_ai_grading_exercise_configs_approved_ids_array"
      t.check_constraint "jsonb_typeof(criterion_overrides) = 'object'",
        name: "chk_ai_grading_exercise_configs_overrides_object"

      t.index :school_id, unique: true, name: "idx_ai_grading_exercise_configs_school"
      t.index :pilot_cohort_id, where: "pilot_cohort_id IS NOT NULL",
        name: "idx_ai_grading_exercise_configs_pilot_cohort"
      t.index :updated_by_user_id, where: "updated_by_user_id IS NOT NULL",
        name: "idx_ai_grading_exercise_configs_updated_by"
    end
    add_foreign_key :ai_grading_exercise_configs, :schools,
      name: "fk_ai_grading_exercise_configs_school"
    add_foreign_key :ai_grading_exercise_configs, :cohorts, column: :pilot_cohort_id, on_delete: :nullify,
      name: "fk_ai_grading_exercise_configs_pilot_cohort"
    add_foreign_key :ai_grading_exercise_configs, :users, column: :updated_by_user_id, on_delete: :nullify,
      name: "fk_ai_grading_exercise_configs_updated_by"

    create_table :ai_grading_suggestions do |t|
      t.bigint :school_id, null: false
      t.bigint :cohort_id
      t.bigint :submission_id
      t.bigint :learner_user_id
      t.bigint :requested_by_user_id
      t.bigint :ai_dispatch_claim_id
      t.integer :attempt_number, null: false, default: 1
      t.string :status, limit: 32, null: false
      t.string :safe_reason, limit: 120
      t.string :input_fingerprint, limit: 128, null: false
      t.integer :exercise_config_version, null: false, default: 1
      t.string :model, limit: 80
      t.string :prompt_version, limit: 64
      t.string :teaching_guide_version, limit: 64
      t.string :price_schedule_version, limit: 64
      t.string :provider_request_id, limit: 128
      t.jsonb :evidence_segments, null: false, default: []
      t.text :attested_excerpt
      t.datetime :attested_excerpt_confirmed_at
      t.jsonb :validated_claims, null: false, default: []
      t.jsonb :criterion_ratings, null: false, default: []
      t.string :recommended_grade, limit: 16
      t.text :draft_feedback
      t.jsonb :validation_outcome, null: false, default: {}
      t.datetime :content_expires_at, null: false
      t.datetime :content_purged_at
      t.datetime :metadata_expires_at, null: false
      t.datetime :suppressed_at
      t.timestamps

      t.check_constraint "attempt_number >= 1", name: "chk_ai_grading_suggestions_attempt_number"
      t.check_constraint "exercise_config_version >= 1", name: "chk_ai_grading_suggestions_config_version"
      t.check_constraint "char_length(status) > 0", name: "chk_ai_grading_suggestions_status_present"
      t.check_constraint "jsonb_typeof(evidence_segments) = 'array'",
        name: "chk_ai_grading_suggestions_evidence_segments_array"
      t.check_constraint "jsonb_typeof(validated_claims) = 'array'",
        name: "chk_ai_grading_suggestions_validated_claims_array"
      t.check_constraint "jsonb_typeof(criterion_ratings) = 'array'",
        name: "chk_ai_grading_suggestions_criterion_ratings_array"
      t.check_constraint "jsonb_typeof(validation_outcome) = 'object'",
        name: "chk_ai_grading_suggestions_validation_outcome_object"

      t.index [ :school_id, :submission_id, :attempt_number ],
        name: "idx_ai_grading_suggestions_school_submission_attempt"
      t.index [ :school_id, :learner_user_id ],
        name: "idx_ai_grading_suggestions_school_learner"
      t.index [ :school_id, :cohort_id ],
        name: "idx_ai_grading_suggestions_school_cohort"
      t.index :content_expires_at,
        name: "idx_ai_grading_suggestions_content_expires_at"
      t.index :metadata_expires_at,
        name: "idx_ai_grading_suggestions_metadata_expires_at"
      t.index :ai_dispatch_claim_id,
        name: "idx_ai_grading_suggestions_dispatch_claim"
      t.index :requested_by_user_id, where: "requested_by_user_id IS NOT NULL",
        name: "idx_ai_grading_suggestions_requested_by"
      t.index :submission_id, where: "submission_id IS NOT NULL",
        name: "idx_ai_grading_suggestions_submission"
    end
    add_foreign_key :ai_grading_suggestions, :schools,
      name: "fk_ai_grading_suggestions_school"
    add_foreign_key :ai_grading_suggestions, :cohorts, column: :cohort_id, on_delete: :nullify,
      name: "fk_ai_grading_suggestions_cohort"
    add_foreign_key :ai_grading_suggestions, :submissions, column: :submission_id, on_delete: :nullify,
      name: "fk_ai_grading_suggestions_submission"
    add_foreign_key :ai_grading_suggestions, :users, column: :learner_user_id, on_delete: :nullify,
      name: "fk_ai_grading_suggestions_learner"
    add_foreign_key :ai_grading_suggestions, :users, column: :requested_by_user_id, on_delete: :nullify,
      name: "fk_ai_grading_suggestions_requested_by"
    add_foreign_key :ai_grading_suggestions, :ai_dispatch_claims, column: :ai_dispatch_claim_id, on_delete: :nullify,
      name: "fk_ai_grading_suggestions_dispatch_claim"

    create_table :ai_grading_decision_events do |t|
      t.bigint :school_id, null: false
      t.bigint :cohort_id
      t.bigint :submission_id
      t.bigint :learner_user_id
      t.bigint :actor_user_id
      t.bigint :ai_grading_suggestion_id
      t.integer :attempt_number, null: false
      t.string :grade_disposition, limit: 24, null: false
      t.string :feedback_disposition, limit: 24, null: false
      t.jsonb :metadata, null: false, default: {}
      t.datetime :metadata_expires_at, null: false
      t.timestamps

      t.check_constraint "attempt_number >= 1", name: "chk_ai_grading_decision_events_attempt_number"
      t.check_constraint "grade_disposition IN (#{sql_list(DECISION_DISPOSITIONS)})",
        name: "chk_ai_grading_decision_events_grade_disposition"
      t.check_constraint "feedback_disposition IN (#{sql_list(DECISION_DISPOSITIONS)})",
        name: "chk_ai_grading_decision_events_feedback_disposition"
      t.check_constraint "jsonb_typeof(metadata) = 'object'",
        name: "chk_ai_grading_decision_events_metadata_object"

      t.index [ :school_id, :submission_id ],
        name: "idx_ai_grading_decision_events_school_submission"
      t.index [ :school_id, :learner_user_id ],
        name: "idx_ai_grading_decision_events_school_learner"
      t.index :metadata_expires_at,
        name: "idx_ai_grading_decision_events_metadata_expires_at"
      t.index :cohort_id, where: "cohort_id IS NOT NULL",
        name: "idx_ai_grading_decision_events_cohort"
      t.index :actor_user_id, where: "actor_user_id IS NOT NULL",
        name: "idx_ai_grading_decision_events_actor"
      t.index :ai_grading_suggestion_id, where: "ai_grading_suggestion_id IS NOT NULL",
        name: "idx_ai_grading_decision_events_suggestion"
    end
    add_foreign_key :ai_grading_decision_events, :schools,
      name: "fk_ai_grading_decision_events_school"
    add_foreign_key :ai_grading_decision_events, :cohorts, column: :cohort_id, on_delete: :nullify,
      name: "fk_ai_grading_decision_events_cohort"
    add_foreign_key :ai_grading_decision_events, :submissions, column: :submission_id, on_delete: :nullify,
      name: "fk_ai_grading_decision_events_submission"
    add_foreign_key :ai_grading_decision_events, :users, column: :learner_user_id, on_delete: :nullify,
      name: "fk_ai_grading_decision_events_learner"
    add_foreign_key :ai_grading_decision_events, :users, column: :actor_user_id, on_delete: :nullify,
      name: "fk_ai_grading_decision_events_actor"
    add_foreign_key :ai_grading_decision_events, :ai_grading_suggestions, column: :ai_grading_suggestion_id,
      on_delete: :nullify, name: "fk_ai_grading_decision_events_suggestion"
  end

  def down
    set_timeouts

    drop_table :ai_grading_decision_events
    drop_table :ai_grading_suggestions
    drop_table :ai_grading_exercise_configs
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
