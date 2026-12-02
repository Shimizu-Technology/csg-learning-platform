class SchoolCommunityPolicy < ApplicationRecord
  attr_readonly :school_id

  belongs_to :school

  # School audit ledger rows join this save's transaction (W5-AUDIT).
  after_save { SchoolAuditLedger.policy_saved(self) }

  validates :school_id, uniqueness: true
  validates :version, presence: true, length: { maximum: 32 }
  validates :privacy_url, :terms_url, :deletion_url, length: { maximum: 500 }, allow_nil: true

  def configured?
    version.present? && privacy_url.present? && terms_url.present? && deletion_url.present?
  end
end
