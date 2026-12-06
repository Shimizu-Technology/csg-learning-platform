# Marks a cohort as a study helper test cohort. Only a test cohort can run
# with a lower daily message limit (owner-only, audited as test_cohort_set).
class StudyHelperTestCohort < ApplicationRecord
  belongs_to :school
  belongs_to :cohort
  belongs_to :set_by_user, class_name: "User", optional: true

  validates :cohort_id, uniqueness: true
  validates :daily_limit_override,
    numericality: { only_integer: true, greater_than_or_equal_to: 1, less_than_or_equal_to: StudyHelper::Limits::DAILY_LIMIT },
    allow_nil: true
  validate :cohort_belongs_to_school

  private

  def cohort_belongs_to_school
    return if cohort_id.nil? || school_id.nil?
    return if cohort&.school_id == school_id

    errors.add(:cohort, "must belong to the same school")
  end
end
