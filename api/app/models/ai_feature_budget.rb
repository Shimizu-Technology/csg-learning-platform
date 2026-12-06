class AiFeatureBudget < ApplicationRecord
  DEFAULT_WARNING_THRESHOLD_BPS = 8000

  belongs_to :school
  belongs_to :updated_by_user, class_name: "User", optional: true

  scope :for_school_feature, ->(school_id, feature_key) { where(school_id: school_id, feature_key: feature_key.to_s) }

  validates :feature_key, presence: true, inclusion: { in: Ai::Features::KEYS }, uniqueness: { scope: :school_id }
  validates :monthly_limit_microdollars, presence: true,
    numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :warning_threshold_bps, presence: true,
    numericality: { only_integer: true, greater_than_or_equal_to: 0, less_than_or_equal_to: 10_000 }
  validates :dispatch_paused, inclusion: { in: [ true, false ] }
end
