class CohortModuleSchedule < ApplicationRecord
  include TeachingSpineOwnership
  teaching_spine_parent :cohort

  # Lock order (Cohort -> Enrollment, matching CurriculumCopyForCohort):
  # lock the parent Cohort FOR NO KEY UPDATE on create before
  # preserve_missing_paused_libraries locks paused enrollments.
  before_save :lock_parent_cohort_for_insert, if: :new_record?, prepend: true
  before_save :preserve_missing_paused_libraries

  def preserve_missing_paused_libraries
    return unless will_save_change_to_start_date?

    Enrollment.capture_missing_paused_libraries!(Enrollment.where(cohort_id: cohort_id))
  end

  belongs_to :cohort
  belongs_to :curriculum_module, foreign_key: :module_id

  validates :module_id, uniqueness: { scope: :cohort_id }
  validates :start_date, presence: true
  validate :start_date_matches_module_schedule

  private

  def lock_parent_cohort_for_insert
    return if cohort_id.blank?

    Cohort.where(id: cohort_id).lock("FOR NO KEY UPDATE").pick(:id)
  end

  def start_date_matches_module_schedule
    return if start_date.blank? || curriculum_module.blank?

    expected_weekday_index = curriculum_module.first_scheduled_day_index
    actual_weekday_index = (start_date.wday + 6) % 7
    return if actual_weekday_index == expected_weekday_index

    errors.add(:start_date, "must fall on #{CurriculumModule::DAY_NAMES[expected_weekday_index]} for this module schedule")
  end
end
