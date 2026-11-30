class IndexGradingLearnerWorkAndSupportOwnership < ActiveRecord::Migration[8.1]
  INDEX_SPECS = [
    { table: :enrollments, columns: %i[school_id cohort_id id user_id], name: "idx_enrollments_school_cohort_id_user", unique: true },
    { table: :submissions, columns: %i[school_id id], name: "idx_submissions_school_id_id", unique: true },
    { table: :submissions, columns: %i[school_id rubric_id id], name: "idx_submissions_school_id_rubric_id_id", unique: true },
    { table: :submissions, columns: %i[school_id created_at id], name: "idx_submissions_school_created_id", unique: false, where: "school_id IS NOT NULL" },
    { table: :feedback_snippets, columns: %i[school_id active usage_count], name: "idx_feedback_snippets_school_active_usage", unique: false, where: "school_id IS NOT NULL" },
    { table: :progresses, columns: %i[school_id user_id], name: "idx_progresses_school_user", unique: false, where: "school_id IS NOT NULL" },
    { table: :enrollment_restarts, columns: %i[school_id enrollment_id id], name: "idx_enrollment_restarts_school_enrollment_id", unique: true },
    { table: :learning_plans, columns: %i[school_id id], name: "idx_learning_plans_school_id_id", unique: true },
    { table: :help_requests, columns: %i[school_id id], name: "idx_help_requests_school_id_id", unique: true },
    { table: :help_requests, columns: %i[school_id status created_at], name: "idx_help_requests_school_status_created", unique: false, where: "school_id IS NOT NULL" },
    { table: :interventions, columns: %i[school_id id], name: "idx_interventions_school_id_id", unique: true },
    { table: :interventions, columns: %i[school_id enrollment_id id], name: "idx_interventions_school_enrollment_id", unique: true },
    { table: :interventions, columns: %i[school_id status created_at], name: "idx_interventions_school_status_created", unique: false, where: "school_id IS NOT NULL" },
    { table: :recovery_plans, columns: %i[school_id id], name: "idx_recovery_plans_school_id_id", unique: true },
    { table: :recovery_plans, columns: %i[school_id status created_at], name: "idx_recovery_plans_school_status_created", unique: false, where: "school_id IS NOT NULL" },
    { table: :private_meeting_configs, columns: %i[school_id cohort_id id], name: "idx_pm_configs_school_cohort_id", unique: true },
    { table: :private_meeting_slots, columns: %i[school_id cohort_id instructor_id id], name: "idx_pm_slots_school_cohort_instructor_id", unique: true },
    { table: :private_meeting_bookings, columns: %i[school_id id], name: "idx_pm_bookings_school_id_id", unique: true }
  ].freeze

  def up
    set_timeouts
    INDEX_SPECS.each do |spec|
      table = spec.fetch(:table)
      name = spec.fetch(:name)
      next if index_name_exists?(table, name)

      options = { name: name, unique: spec.fetch(:unique) }
      options[:where] = spec[:where] if spec[:where]
      add_index table, spec.fetch(:columns), **options
    end
  end

  def down
    set_timeouts
    INDEX_SPECS.reverse_each do |spec|
      remove_index spec.fetch(:table), name: spec.fetch(:name), if_exists: true
    end
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
