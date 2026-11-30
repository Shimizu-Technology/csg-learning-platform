class AddTeachingSpineOwnershipColumns < ActiveRecord::Migration[8.1]
  TABLES = %i[
    curricula cohorts enrollments cohort_instructor_assignments modules lessons content_blocks
    cohort_module_schedules cohort_module_submission_windows module_assignments lesson_assignments
    rubrics rubric_criteria learning_objectives objective_alignments
  ].freeze
  CURRICULUM_KEYS = %i[
    enrollments lessons content_blocks cohort_module_schedules cohort_module_submission_windows
    module_assignments lesson_assignments rubric_criteria objective_alignments
  ].freeze

  def change
    reversible { |direction| direction.up { set_timeouts } }
    TABLES.each { |table| add_column table, :school_id, :bigint }
    CURRICULUM_KEYS.each { |table| add_column table, :curriculum_id, :bigint }
    reversible { |direction| direction.down { set_timeouts } }
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
