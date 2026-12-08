class AiFeatureApproval < ApplicationRecord
  STATUSES = %w[active revoked].freeze
  # A [[...]] placeholder in a draft entry (StudyHelper::PrivacyEntry) marks
  # text still to be verified. An approval publishes its disclosure_summary on
  # /privacy, so one that still holds a placeholder is refused. Checked on
  # create only, so a revoke always goes through. A placeholder runs to the
  # first "]]", so one holding a single "]" still counts.
  PLACEHOLDER = /\[\[.*?\]\]/m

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
  validate :disclosure_summary_filled_in, on: :create
  validate :study_helper_worrying_text_filled_in, on: :create
  validates :revoked_at, absence: true, if: :active?
  validates :revoked_at, presence: true, if: :revoked?
  validates :feature_key, uniqueness: {
    scope: :school_id,
    conditions: -> { where(status: "active") },
    message: "already has an active approval for this school"
  }, if: :active?

  def self.unfilled_placeholder?(text)
    PLACEHOLDER.match?(text.to_s)
  end

  def active?
    status == "active"
  end

  def revoked?
    status == "revoked"
  end

  private

  def disclosure_summary_filled_in
    errors.add(:disclosure_summary, "still has a placeholder to fill in") if self.class.unfilled_placeholder?(disclosure_summary)
  end

  # The study helper shows its worrying-message text to learners, so it is
  # refused, like a draft disclosure, while that text has a placeholder.
  def study_helper_worrying_text_filled_in
    return unless feature_key == "study_helper" && StudyHelper::WorryingText.pending?

    errors.add(:base, "The study helper's worrying-message text still needs its approved crisis line")
  end
end
