class AiFeatureApproval < ApplicationRecord
  STATUSES = %w[active revoked].freeze

  belongs_to :school
  belongs_to :approved_by_user, class_name: "User", optional: true
  belongs_to :revoked_by_user, class_name: "User", optional: true

  scope :active, -> { where(status: "active") }
  scope :revoked, -> { where(status: "revoked") }
  scope :for_school_feature, ->(school_id, feature_key) { where(school_id: school_id, feature_key: feature_key.to_s) }

  validates :feature_key, presence: true, inclusion: { in: Ai::Features::KEYS }
  validates :status, presence: true, inclusion: { in: STATUSES }
  validates :approval_reference, presence: true, length: { maximum: 160 }
  validates :permitted_use, presence: true
  validates :policy_version, presence: true, length: { maximum: 64 }
  validates :effective_on, presence: true
  validates :disclosure_summary, presence: true
  validates :revoked_at, absence: true, if: :active?
  validates :revoked_at, presence: true, if: :revoked?
  validates :feature_key, uniqueness: {
    scope: :school_id,
    conditions: -> { where(status: "active") },
    message: "already has an active approval for this school"
  }, if: :active?

  def active?
    status == "active"
  end

  def revoked?
    status == "revoked"
  end
end
