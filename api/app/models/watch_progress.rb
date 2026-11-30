class WatchProgress < ApplicationRecord
  belongs_to :school, optional: true
  belongs_to :user
  belongs_to :recording

  before_validation :derive_school_ownership, if: -> { SchoolContext.enabled? }

  validates :recording_id, uniqueness: { scope: :user_id }
  validates :last_position_seconds, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :total_watched_seconds, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validate :keep_assigned_school

  before_save :check_completion

  def progress_percentage
    return 0 unless duration_seconds&.positive?
    [ (total_watched_seconds.to_f / duration_seconds * 100).round(1), 100.0 ].min
  end

  private

  def keep_assigned_school
    if has_attribute?(:school_id) && school_id_in_database && will_save_change_to_school_id?
      errors.add(:school_id, "cannot be changed once assigned")
    end
  end

  def derive_school_ownership
    self.school_id ||= recording.school_id if recording&.school_id && (new_record? || school_id)
  end

  def check_completion
    return unless duration_seconds&.positive?
    return if completed?
    self.completed = total_watched_seconds >= (duration_seconds * 0.9)
  end
end
