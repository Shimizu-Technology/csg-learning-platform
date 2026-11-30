class SchoolCommunityPolicy < ApplicationRecord
  attr_readonly :school_id

  belongs_to :school

  validates :school_id, uniqueness: true
  validates :version, presence: true, length: { maximum: 32 }
  validates :privacy_url, :terms_url, :deletion_url, length: { maximum: 500 }, allow_nil: true

  def configured?
    version.present? && privacy_url.present? && terms_url.present? && deletion_url.present?
  end
end
