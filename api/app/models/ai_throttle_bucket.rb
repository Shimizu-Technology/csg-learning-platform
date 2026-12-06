class AiThrottleBucket < ApplicationRecord
  SCOPE_TYPES = %w[actor_minute actor_day school_minute attempt_dispatch actor_daily_quota].freeze

  belongs_to :school
  has_many :ai_throttle_holds, foreign_key: :bucket_id, dependent: :delete_all

  validates :feature_key, presence: true, inclusion: { in: Ai::Features::KEYS }
  validates :scope_type, presence: true, inclusion: { in: SCOPE_TYPES }
  validates :scope_key, presence: true, length: { maximum: 160 }
  validates :window_key, presence: true, length: { maximum: 64 },
    uniqueness: { scope: [ :school_id, :feature_key, :scope_type, :scope_key ] }
  validates :committed_count, presence: true, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :held_count, presence: true, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :expires_at, presence: true
end
