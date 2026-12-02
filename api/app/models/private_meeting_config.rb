class PrivateMeetingConfig < ApplicationRecord
  include LearnerWorkOwnership
  learner_work_owned_by :cohort

  belongs_to :cohort
  belongs_to :instructor, class_name: "User"
  has_many :private_meeting_slots, dependent: :restrict_with_error

  before_validation :set_default_timezone, on: :create

  validates :cohort_id, uniqueness: true
  validates :instructor, presence: true
  validate :instructor_is_staff, if: :checking_host_eligibility

  def timezone
    return super unless new_record? && !timezone_came_from_user?

    LearningCalendar.time_zone(school_id: school_id || cohort&.school_id)
  end

  def week_for(time)
    local_date = time.in_time_zone(timezone).to_date
    number = (local_date - cohort.start_date).to_i.div(7) + 1
    return nil unless number.between?(1, weeks)
    return nil if cohort.end_date && local_date > cohort.end_date

    number
  end

  private

  def set_default_timezone
    self.timezone = timezone unless timezone_came_from_user?
  end

  def checking_host_eligibility
    new_record? || will_save_change_to_instructor_id? || will_save_change_to_school_id? ||
      (enabled? && will_save_change_to_enabled?)
  end

  def instructor_is_staff
    return unless instructor

    allowed = SchoolContext.enabled? ? SupportStaffAccess.staff_in_school?(instructor, school_id: school_id || cohort&.school_id) : instructor.staff?
    errors.add(:instructor, "must be an instructor or admin") unless allowed
  end
end
