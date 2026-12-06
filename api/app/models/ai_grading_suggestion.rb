class AiGradingSuggestion < ApplicationRecord
  STATUSES = %w[
    pending
    ready
    insufficient_evidence
    validation_failed
    interrupted
    dismissed
    failed
    suppressed
    purged
  ].freeze
  DEFAULT_CONTENT_RETENTION = 90.days
  DEFAULT_METADATA_RETENTION = 12.months

  belongs_to :school
  belongs_to :cohort, optional: true
  belongs_to :submission, optional: true
  belongs_to :learner_user, class_name: "User", optional: true
  belongs_to :requested_by_user, class_name: "User", optional: true
  belongs_to :ai_dispatch_claim, optional: true
  has_many :ai_grading_decision_events, dependent: :nullify

  scope :for_school, ->(school_id) { where(school_id: school_id) }
  scope :unpurged_content, -> { where(content_purged_at: nil) }
  scope :content_expired, ->(now: Time.current) { unpurged_content.where("content_expires_at <= ?", now) }
  scope :metadata_expired, ->(now: Time.current) { where("metadata_expires_at <= ?", now) }
  scope :active, -> { where(suppressed_at: nil, content_purged_at: nil) }

  validates :attempt_number, presence: true, numericality: { only_integer: true, greater_than_or_equal_to: 1 }
  validates :status, presence: true, inclusion: { in: STATUSES }
  validates :safe_reason, length: { maximum: 120 }, allow_nil: true
  validates :input_fingerprint, presence: true, length: { maximum: 128 }
  validates :exercise_config_version, presence: true, numericality: { only_integer: true, greater_than_or_equal_to: 1 }
  validates :model, length: { maximum: 80 }, allow_nil: true
  validates :prompt_version, length: { maximum: 64 }, allow_nil: true
  validates :teaching_guide_version, length: { maximum: 64 }, allow_nil: true
  validates :price_schedule_version, length: { maximum: 64 }, allow_nil: true
  validates :provider_request_id, length: { maximum: 128 }, allow_nil: true
  validates :recommended_grade, length: { maximum: 16 }, allow_nil: true
  validates :content_expires_at, presence: true
  validates :metadata_expires_at, presence: true
  validate :cohort_belongs_to_school
  validate :jsonb_fields_have_expected_shapes

  def content_purged?
    content_purged_at.present? || status == "purged"
  end

  def suppressed?
    suppressed_at.present? || status == "suppressed"
  end

  def interrupted?
    status == "interrupted"
  end

  def dismissed?
    status == "dismissed"
  end

  def content_expired?(now: Time.current)
    content_expires_at.present? && content_expires_at <= now
  end

  private

  def cohort_belongs_to_school
    return if cohort_id.nil? || school_id.nil?
    return if cohort&.school_id == school_id

    errors.add(:cohort, "must belong to the same school")
  end

  def jsonb_fields_have_expected_shapes
    errors.add(:evidence_segments, "must be an array") unless evidence_segments.is_a?(Array)
    errors.add(:validated_claims, "must be an array") unless validated_claims.is_a?(Array)
    errors.add(:criterion_ratings, "must be an array") unless criterion_ratings.is_a?(Array)
    errors.add(:validation_outcome, "must be an object") unless validation_outcome.is_a?(Hash)
  end
end
