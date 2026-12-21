# CSG checkout only. Like school acceptances, these are user history and
# their foreign key is included in User.hard_delete_blocking_references.
class CheckoutGuidelineReceipt < ApplicationRecord
  belongs_to :user
  validates :version, :accepted_at, presence: true

  # Called under the buyer lock, after the membership exists. Never upgrade
  # an old receipt to a version the buyer hasn't seen.
  def self.copy_to_membership!(membership)
    return unless membership.school_id == School::CSG_ID

    where(user_id: membership.user_id).each do |receipt|
      CommunityPolicyAcceptance.find_or_create_by!(school_id: membership.school_id,
        user_id: receipt.user_id, version: receipt.version) { |row| row.accepted_at = receipt.accepted_at }
    end
  end
end
