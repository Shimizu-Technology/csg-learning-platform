class AiDispatchClaim < ApplicationRecord
  STATUSES = %w[reserved dispatched settled released_unsent ambiguous_hold reconciled].freeze
  ACTIVE_STATUSES = %w[reserved dispatched].freeze
  UNSETTLED_STATUSES = %w[reserved dispatched ambiguous_hold].freeze
  TERMINAL_STATUSES = %w[settled released_unsent reconciled].freeze
  ALLOCATION_INDICES = [ 1, 2 ].freeze
  DEFAULT_METADATA_RETENTION = 12.months

  belongs_to :school
  belongs_to :requester_user, class_name: "User", optional: true
  belongs_to :subject_user, class_name: "User", optional: true
  belongs_to :cohort, optional: true
  belongs_to :reconciled_by_user, class_name: "User", optional: true

  scope :for_school_feature, ->(school_id, feature_key) { where(school_id: school_id, feature_key: feature_key.to_s) }
  scope :active, -> { where(status: ACTIVE_STATUSES) }
  scope :unsettled, -> { where(status: UNSETTLED_STATUSES) }
  scope :active_dedupe, ->(now: Time.current) {
    active.where("dedupe_expires_at IS NULL OR dedupe_expires_at > ?", now)
  }
  scope :stale_active, ->(now: Time.current) {
    active.where("dedupe_expires_at IS NOT NULL AND dedupe_expires_at <= ?", now)
  }

  validates :feature_key, presence: true, inclusion: { in: Ai::Features::KEYS }
  validates :turn_envelope_id, presence: true
  validates :allocation_index, presence: true, inclusion: { in: ALLOCATION_INDICES },
    uniqueness: { scope: :turn_envelope_id }
  validates :claim_token, presence: true, uniqueness: true
  validates :billing_month, presence: true, format: { with: AiSpendLedger::BILLING_MONTH_FORMAT }
  validates :status, presence: true, inclusion: { in: STATUSES }
  validates :model_id, presence: true, length: { maximum: 80 }
  validates :prompt_version, presence: true, length: { maximum: 64 }
  validates :teaching_guide_version, length: { maximum: 64 }, allow_nil: true
  validates :price_schedule_version, presence: true, length: { maximum: 64 }
  validates :reserved_microdollars, presence: true,
    numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :settled_microdollars, numericality: { only_integer: true, greater_than_or_equal_to: 0 }, allow_nil: true
  validates :input_tokens, :cache_write_tokens, :cache_read_tokens, :output_tokens,
    numericality: { only_integer: true, greater_than_or_equal_to: 0 }, allow_nil: true
  validates :metadata_expires_at, presence: true
  validate :cohort_belongs_to_school

  def reserved? = status == "reserved"
  def dispatched? = status == "dispatched"
  def settled? = status == "settled"
  def released_unsent? = status == "released_unsent"
  def ambiguous_hold? = status == "ambiguous_hold"
  def reconciled? = status == "reconciled"

  private

  def cohort_belongs_to_school
    return if cohort_id.nil? || school_id.nil?
    return if cohort&.school_id == school_id

    errors.add(:cohort, "must belong to the same school")
  end
end
