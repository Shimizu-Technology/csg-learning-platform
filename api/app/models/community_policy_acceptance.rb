class CommunityPolicyAcceptance < ApplicationRecord
  attr_readonly :school_id

  belongs_to :school
  belongs_to :user

  validates :version, presence: true, length: { maximum: 32 }
  validates :accepted_at, presence: true
  validates :version, uniqueness: { scope: %i[school_id user_id] }
end
