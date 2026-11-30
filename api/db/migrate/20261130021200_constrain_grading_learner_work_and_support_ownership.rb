class ConstrainGradingLearnerWorkAndSupportOwnership < ActiveRecord::Migration[8.1]
  # Mutable staff-attribution membership FKs (submissions.graded_by_id,
  # submission_audit_reviews.reviewed_by_id, submission_grade_suggestions.decided_by_id,
  # help_requests.owner_id, interventions.owner_id, recovery_plans.owner_id,
  # learner_extensions.granted_by_id, private_meeting_configs.instructor_id) are
  # intentionally held back until flag-off rollback is retired so a legacy global
  # admin with no school_memberships row can still update already-tagged CSG rows
  # after a rollback. Plain user FKs remain in place and activated write paths
  # enforce active school membership in application code.
  def change
    reversible do |direction|
      direction.up { apply_constraints(:add) }
      direction.down { apply_constraints(:remove) }
    end
  end

  private

  def apply_constraints(operation)
    @operation = operation
    set_timeouts

    # Submissions, rubric criterion results, and grade notification intents
    school_edge :submissions, :content_block, :content_blocks, curriculum: true, deferrable: :immediate, name: "fk_submissions_block_school"
    foreign_key :submissions, :enrollments,
      column: %i[school_id curriculum_id enrollment_id user_id],
      primary_key: %i[school_id curriculum_id id user_id],
      name: "fk_submissions_enrollment_school",
      validate: false,
      deferrable: :immediate
    school_edge :submissions, :rubric, :rubrics, curriculum: true, deferrable: :immediate
    member_edge :submissions, :user
    check_constraint :submissions, "(school_id IS NULL) = (curriculum_id IS NULL)", name: "chk_submissions_ownership_keys"
    check_constraint :submissions, "school_id IS NOT NULL OR rubric_id IS NULL", name: "chk_submissions_rubric_ownership"

    foreign_key :submission_grade_notification_intents, :schools,
      validate: false, name: "fk_grade_notification_intents_school"
    school_edge :submission_grade_notification_intents, :submission, :submissions,
      on_delete: :cascade, name: "fk_grade_notification_intents_submission_school"
    member_edge :submission_grade_notification_intents, :recipient,
      name: "fk_grade_notification_intents_recipient_membership"
    check_constraint :submission_grade_notification_intents,
      "status IN ('pending', 'sent', 'superseded', 'ineligible')",
      name: "chk_grade_notification_intents_status"
    check_constraint :submission_grade_notification_intents,
      "attempts >= 0",
      name: "chk_grade_notification_intents_attempts_nonnegative"

    foreign_key :submission_criterion_results, :submissions,
      column: %i[school_id rubric_id submission_id],
      primary_key: %i[school_id rubric_id id],
      name: "fk_criterion_results_submission_school",
      validate: false,
      deferrable: :immediate
    foreign_key :submission_criterion_results, :rubric_criteria,
      column: %i[school_id rubric_id rubric_criterion_id],
      primary_key: %i[school_id rubric_id id],
      name: "fk_criterion_results_criterion_school",
      validate: false,
      deferrable: :immediate
    check_constraint :submission_criterion_results, "(school_id IS NULL) = (rubric_id IS NULL)",
      name: "chk_submission_criterion_results_ownership_keys"

    # Submission audits, grade suggestions, feedback snippets
    school_edge :submission_audit_reviews, :content_block, :content_blocks, curriculum: true
    check_constraint :submission_audit_reviews, "(school_id IS NULL) = (curriculum_id IS NULL)",
      name: "chk_submission_audit_reviews_ownership_keys"

    school_edge :submission_grade_suggestions, :submission, :submissions, on_delete: :cascade
    school_edge :submission_grade_suggestions, :enrollment, :enrollments, curriculum: true, deferrable: :immediate, on_delete: :cascade
    school_edge :submission_grade_suggestions, :content_block, :content_blocks, curriculum: true, deferrable: :immediate, on_delete: :cascade
    school_edge :submission_grade_suggestions, :exercise_check_policy, :exercise_check_policies, curriculum: true, deferrable: :immediate
    check_constraint :submission_grade_suggestions, "(school_id IS NULL) = (curriculum_id IS NULL)",
      name: "chk_submission_grade_suggestions_ownership_keys"

    foreign_key :feedback_snippets, :schools, validate: false, name: "fk_feedback_snippets_school"
    member_edge :feedback_snippets, :created_by

    # Learner progress and knowledge check attempts
    school_edge :progresses, :content_block, :content_blocks, curriculum: true, deferrable: :immediate, name: "fk_progresses_block_school"
    foreign_key :progresses, :enrollments,
      column: %i[school_id curriculum_id enrollment_id user_id],
      primary_key: %i[school_id curriculum_id id user_id],
      name: "fk_progresses_enrollment_school",
      validate: false,
      deferrable: :immediate
    member_edge :progresses, :user
    check_constraint :progresses, "(school_id IS NULL) = (curriculum_id IS NULL)", name: "chk_progresses_ownership_keys"

    school_edge :knowledge_check_attempts, :knowledge_check, :knowledge_checks, curriculum: true, deferrable: :immediate, name: "fk_kc_attempts_check_school"
    foreign_key :knowledge_check_attempts, :enrollments,
      column: %i[school_id curriculum_id enrollment_id user_id],
      primary_key: %i[school_id curriculum_id id user_id],
      name: "fk_kc_attempts_enrollment_school",
      validate: false,
      deferrable: :immediate
    member_edge :knowledge_check_attempts, :user
    check_constraint :knowledge_check_attempts, "(school_id IS NULL) = (curriculum_id IS NULL)",
      name: "chk_knowledge_check_attempts_ownership_keys"

    # Restarts, extensions, learning plans, nudges
    school_edge :enrollment_restarts, :cohort, :cohorts
    foreign_key :enrollment_restarts, :enrollments,
      column: %i[school_id enrollment_id student_id],
      primary_key: %i[school_id id user_id],
      name: "fk_enrollment_restarts_enrollment_school",
      validate: false
    member_edge :enrollment_restarts, :student
    member_edge :enrollment_restarts, :performed_by

    school_edge :learner_extensions, :enrollment, :enrollments, curriculum: true, deferrable: :immediate
    school_edge :learner_extensions, :lesson, :lessons, curriculum: true, deferrable: :immediate
    school_edge :learner_extensions, :module, :modules, curriculum: true, deferrable: :immediate
    check_constraint :learner_extensions, "(school_id IS NULL) = (curriculum_id IS NULL)",
      name: "chk_learner_extensions_ownership_keys"

    school_edge :learning_plans, :enrollment, :enrollments
    school_edge :learning_plan_revisions, :learning_plan, :learning_plans
    member_edge :learning_plan_revisions, :author

    school_edge :learner_nudges, :enrollment, :enrollments, on_delete: :cascade

    # Support: help requests, interventions, recovery plans
    school_edge :help_requests, :cohort, :cohorts
    member_edge :help_requests, :student

    school_edge :help_request_replies, :help_request, :help_requests
    member_edge :help_request_replies, :author

    school_edge :interventions, :enrollment, :enrollments
    school_edge :interventions, :help_request, :help_requests
    member_edge :interventions, :created_by

    school_edge :intervention_notes, :intervention, :interventions
    member_edge :intervention_notes, :author

    school_edge :recovery_plans, :enrollment, :enrollments
    foreign_key :recovery_plans, :enrollment_restarts,
      column: %i[school_id enrollment_id enrollment_restart_id],
      primary_key: %i[school_id enrollment_id id],
      name: "fk_recovery_plans_restart_school",
      validate: false
    foreign_key :recovery_plans, :interventions,
      column: %i[school_id enrollment_id intervention_id],
      primary_key: %i[school_id enrollment_id id],
      name: "fk_recovery_plans_intervention_school",
      validate: false
    member_edge :recovery_plans, :created_by

    school_edge :recovery_plan_check_ins, :recovery_plan, :recovery_plans
    member_edge :recovery_plan_check_ins, :author

    # Meetings: office hours and private meetings (pinning cohort, enrollment, slot and participants)
    school_edge :office_hours, :cohort, :cohorts
    member_edge :office_hours, :created_by

    school_edge :private_meeting_configs, :cohort, :cohorts, name: "fk_pm_configs_cohort_school"

    foreign_key :private_meeting_slots, :private_meeting_configs,
      column: %i[school_id cohort_id private_meeting_config_id],
      primary_key: %i[school_id cohort_id id],
      name: "fk_pm_slots_config_school",
      validate: false
    school_edge :private_meeting_slots, :cohort, :cohorts, name: "fk_pm_slots_cohort_school"
    member_edge :private_meeting_slots, :instructor, name: "fk_pm_slots_instructor_membership"
    check_constraint :private_meeting_slots, "(school_id IS NULL) = (cohort_id IS NULL)",
      name: "chk_pm_slots_ownership_keys"

    school_edge :private_meeting_bookings, :cohort, :cohorts, name: "fk_pm_bookings_cohort_school"
    foreign_key :private_meeting_bookings, :enrollments,
      column: %i[school_id cohort_id enrollment_id student_id],
      primary_key: %i[school_id cohort_id id user_id],
      name: "fk_pm_bookings_enrollment_school",
      validate: false
    foreign_key :private_meeting_bookings, :private_meeting_slots,
      column: %i[school_id cohort_id instructor_id private_meeting_slot_id],
      primary_key: %i[school_id cohort_id instructor_id id],
      name: "fk_pm_bookings_slot_school",
      validate: false
    member_edge :private_meeting_bookings, :instructor, name: "fk_pm_bookings_instructor_membership"
    member_edge :private_meeting_bookings, :student, name: "fk_pm_bookings_student_membership"

    school_edge :private_meeting_booking_events, :private_meeting_booking, :private_meeting_bookings, name: "fk_pm_booking_events_booking_school"
    member_edge :private_meeting_booking_events, :actor, name: "fk_pm_booking_events_actor_membership"
  end

  def foreign_key(table, parent, name:, **options)
    if @operation == :add
      add_foreign_key table, parent, name: name, **options unless foreign_key_exists?(table, name: name)
    else
      remove_foreign_key table, name: name if foreign_key_exists?(table, name: name)
    end
  end

  def check_constraint(table, expression, name:)
    if @operation == :add
      add_check_constraint table, expression, name: name, validate: false unless check_constraint_exists?(table, name: name)
    else
      remove_check_constraint table, name: name if check_constraint_exists?(table, name: name)
    end
  end

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end

  def school_edge(table, edge, parent, curriculum: false, name: nil, **options)
    keys = curriculum ? %i[school_id curriculum_id] : %i[school_id]
    fk_name = name || "fk_#{table}_#{edge}_school"
    foreign_key table, parent, column: [ *keys, :"#{edge}_id" ], primary_key: [ *keys, :id ],
      name: fk_name, validate: false, **options
  end

  def member_edge(table, person, name: nil)
    fk_name = name || "fk_#{table}_#{person}_membership"
    foreign_key table, :school_memberships, column: [ :school_id, :"#{person}_id" ],
      primary_key: %i[school_id user_id], name: fk_name, validate: false
  end
end
