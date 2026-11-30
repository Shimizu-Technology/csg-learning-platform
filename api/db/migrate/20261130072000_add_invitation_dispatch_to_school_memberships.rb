class AddInvitationDispatchToSchoolMemberships < ActiveRecord::Migration[8.1]
  def change
    add_column :school_memberships, :invitation_dispatch, :jsonb
  end
end
