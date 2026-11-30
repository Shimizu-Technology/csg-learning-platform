class AddGradingLearnerWorkAndSupportOwnershipColumns < ActiveRecord::Migration[8.1]
  SCHOOL_TABLES = %i[
    submissions submission_criterion_results submission_audit_reviews submission_grade_suggestions
    feedback_snippets progresses knowledge_check_attempts
    enrollment_restarts learner_extensions learning_plans learning_plan_revisions learner_nudges
    help_requests help_request_replies interventions intervention_notes
    recovery_plans recovery_plan_check_ins
    office_hours private_meeting_configs private_meeting_slots
    private_meeting_bookings private_meeting_booking_events
  ].freeze
  CURRICULUM_KEY_TABLES = %i[
    submissions submission_audit_reviews submission_grade_suggestions
    progresses knowledge_check_attempts learner_extensions
  ].freeze
  RUBRIC_KEY_TABLES = %i[
    submissions submission_criterion_results
  ].freeze

  def up
    set_timeouts
    SCHOOL_TABLES.each { |table| add_column table, :school_id, :bigint unless column_exists?(table, :school_id) }
    CURRICULUM_KEY_TABLES.each { |table| add_column table, :curriculum_id, :bigint unless column_exists?(table, :curriculum_id) }
    RUBRIC_KEY_TABLES.each { |table| add_column table, :rubric_id, :bigint unless column_exists?(table, :rubric_id) }
    add_column :private_meeting_slots, :cohort_id, :bigint unless column_exists?(:private_meeting_slots, :cohort_id)
  end

  def down
    set_timeouts
    remove_column :private_meeting_slots, :cohort_id if column_exists?(:private_meeting_slots, :cohort_id)
    RUBRIC_KEY_TABLES.reverse_each { |table| remove_column table, :rubric_id if column_exists?(table, :rubric_id) }
    CURRICULUM_KEY_TABLES.reverse_each { |table| remove_column table, :curriculum_id if column_exists?(table, :curriculum_id) }
    SCHOOL_TABLES.reverse_each { |table| remove_column table, :school_id if column_exists?(table, :school_id) }
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
