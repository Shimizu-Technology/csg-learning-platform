class LessonRecording < ApplicationRecord
  attr_readonly :school_id

  belongs_to :school, optional: true
  belongs_to :recording
  belongs_to :lesson

  before_validation :derive_school_ownership, if: -> { SchoolContext.enabled? }

  validates :lesson_id, uniqueness: { scope: :recording_id }
  validates :position, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validate :lesson_belongs_to_recording_curriculum

  private

  def derive_school_ownership
    return unless recording&.school_id && (new_record? || school_id)

    self.school_id ||= recording.school_id
    self.cohort_id = recording.cohort_id
    self.curriculum_id = recording.cohort&.curriculum_id
  end

  def lesson_belongs_to_recording_curriculum
    return unless lesson && recording&.cohort
    if SchoolContext.enabled? && recording.school_id && lesson.school_id != recording.school_id
      errors.add(:lesson, "must belong to the recording's school")
      return
    end
    return if lesson.curriculum_module.curriculum_id == recording.cohort.curriculum_id

    errors.add(:lesson, "must belong to the recording cohort's curriculum")
  end
end
