class AttendanceRecord < ApplicationRecord
  enum :status, { present: 0, late: 1, absent: 2, excused: 3 }, validate: true

  belongs_to :school
  belongs_to :cohort
  belongs_to :office_hour
  belongs_to :enrollment
  belongs_to :user
  belongs_to :marked_by, class_name: "User"

  attr_readonly :school_id, :cohort_id, :office_hour_id, :enrollment_id, :user_id, :occurrence_starts_at

  validates :occurrence_starts_at, presence: true
  validates :note, length: { maximum: 280 }
  validate :live_class_in_school_cohort

  scope :for_cohort, ->(cohort) { where(school_id: cohort.school_id, cohort_id: cohort.id) }

  def class_date
    occurrence_starts_at.in_time_zone(office_hour.timezone).to_date
  end

  private

  def live_class_in_school_cohort
    return if office_hour&.event_kind_live_class? && office_hour.school_id == school_id && office_hour.cohort_id == cohort_id

    errors.add(:office_hour, "must be a live class in this school and cohort")
  end
end
