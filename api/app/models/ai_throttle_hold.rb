class AiThrottleHold < ApplicationRecord
  STATUSES = %w[held committed released].freeze

  belongs_to :school
  belongs_to :bucket, class_name: "AiThrottleBucket"

  scope :active, -> { where(status: "held") }
  scope :stale, ->(now: Time.current) { active.where("expires_at <= ?", now) }

  validates :feature_key, presence: true, inclusion: { in: Ai::Features::KEYS }
  validates :hold_token, presence: true, uniqueness: true
  validates :status, presence: true, inclusion: { in: STATUSES }
  validates :expires_at, presence: true
  validate :bucket_matches_scope

  private

  def bucket_matches_scope
    return unless bucket

    if bucket.school_id != school_id || bucket.feature_key != feature_key
      errors.add(:bucket, "must match school and feature_key")
    end
  end
end
