class AddInvitationDeliveryToSchoolMemberships < ActiveRecord::Migration[8.1]
  def change
    add_column :school_memberships, :invitation_sent_at, :datetime
  end
end
