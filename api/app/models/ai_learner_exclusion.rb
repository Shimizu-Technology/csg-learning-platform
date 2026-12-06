class AiLearnerExclusion < ApplicationRecord
  belongs_to :school
  belongs_to :user
  belongs_to :set_by_user, class_name: "User", optional: true
  belongs_to :cleared_by_user, class_name: "User", optional: true

  scope :active, -> { where(active: true) }
  scope :for_school_feature, ->(school_id, feature_key) { where(school_id: school_id, feature_key: feature_key.to_s) }

  validates :feature_key, presence: true, inclusion: { in: Ai::Features::KEYS }
  validates :user_id, uniqueness: { scope: [ :school_id, :feature_key ] }
  validates :active, inclusion: { in: [ true, false ] }
  validates :set_at, presence: true
end
