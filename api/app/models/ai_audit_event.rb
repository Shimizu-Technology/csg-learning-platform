class AiAuditEvent < ApplicationRecord
  EVENT_TYPES = %w[
    approval_recorded
    approval_revoked
    budget_updated
    budget_warning_emitted
    reconciliation_applied
    stale_claim_swept
    unbilled_dispatch_released
    cost_overrun
    exclusion_set
    exclusion_cleared
    operator_purge
    config_updated
    readiness_set
    readiness_cleared
    ladder_reset
    conversation_read
    review_marked
    worrying_alert_sent
    test_cohort_set
  ].freeze
  DEFAULT_RETENTION = 12.months

  belongs_to :school
  belongs_to :actor_user, class_name: "User", optional: true
  belongs_to :subject_user, class_name: "User", optional: true
  belongs_to :cohort, optional: true

  scope :for_school_feature, ->(school_id, feature_key) { where(school_id: school_id, feature_key: feature_key.to_s) }

  validates :feature_key, presence: true, inclusion: { in: Ai::Features::KEYS }
  validates :event_type, presence: true, inclusion: { in: EVENT_TYPES }
  validates :expires_at, presence: true
  validate :payload_meta_must_be_hash
  validate :cohort_belongs_to_school

  private

  def payload_meta_must_be_hash
    errors.add(:payload_meta, "must be an object") unless payload_meta.is_a?(Hash)
  end

  def cohort_belongs_to_school
    return if cohort_id.nil? || school_id.nil?
    return if cohort&.school_id == school_id

    errors.add(:cohort, "must belong to the same school")
  end
end
