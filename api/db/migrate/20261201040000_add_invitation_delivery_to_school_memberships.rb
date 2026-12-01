class AddInvitationDeliveryToSchoolMemberships < ActiveRecord::Migration[8.1]
  def up
    set_timeouts
    add_column :school_memberships, :invitation_sent_at, :datetime
  end

  def down
    set_timeouts
    remove_column :school_memberships, :invitation_sent_at
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
