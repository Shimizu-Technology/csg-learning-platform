class AiGradingDecisionEvent < ApplicationRecord
  DISPOSITIONS = %w[adopted edited overridden dismissed unused].freeze
  DEFAULT_METADATA_RETENTION = 12.months

  belongs_to :school
  belongs_to :cohort, optional: true
  belongs_to :submission, optional: true
  belongs_to :learner_user, class_name: "User", optional: true
  belongs_to :actor_user, class_name: "User", optional: true
  belongs_to :ai_grading_suggestion, optional: true

  scope :for_school, ->(school_id) { where(school_id: school_id) }
  scope :metadata_expired, ->(now: Time.current) { where("metadata_expires_at <= ?", now) }

  validates :attempt_number, presence: true, numericality: { only_integer: true, greater_than_or_equal_to: 1 }
  validates :grade_disposition, presence: true, inclusion: { in: DISPOSITIONS }
  validates :feedback_disposition, presence: true, inclusion: { in: DISPOSITIONS }
  validates :metadata_expires_at, presence: true
  validate :metadata_must_be_hash
  validate :cohort_belongs_to_school

  private

  def metadata_must_be_hash
    errors.add(:metadata, "must be an object") unless metadata.is_a?(Hash)
  end

  def cohort_belongs_to_school
    return if cohort_id.nil? || school_id.nil?
    return if cohort&.school_id == school_id

    errors.add(:cohort, "must belong to the same school")
  end
end
