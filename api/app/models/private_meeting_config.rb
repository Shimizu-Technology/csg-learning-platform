class PrivateMeetingConfig < ApplicationRecord
  include LearnerWorkOwnership
  learner_work_owned_by :cohort

  # Existing rows retain their saved zone when the school default changes.
  attribute :timezone, :string, default: nil

  belongs_to :cohort
  belongs_to :instructor, class_name: "User"
  has_many :private_meeting_slots, dependent: :restrict_with_error

  before_validation :set_default_timezone, on: :create

  validates :cohort_id, uniqueness: true
  validates :instructor, presence: true
  validate :instructor_is_staff

  def week_for(time)
    local_date = time.in_time_zone(timezone).to_date
    number = (local_date - cohort.start_date).to_i.div(7) + 1
    return nil unless number.between?(1, weeks)
    return nil if cohort.end_date && local_date > cohort.end_date

    number
  end

  private

  def set_default_timezone
    self.timezone = LearningCalendar.time_zone(school_id: school_id || cohort&.school_id) if timezone.blank?
  end

  def instructor_is_staff
    return unless instructor

    allowed = SchoolContext.enabled? ? SupportStaffAccess.staff_in_school?(instructor, school_id: school_id || cohort&.school_id) : instructor.staff?
    errors.add(:instructor, "must be an instructor or admin") unless allowed
  end
end
