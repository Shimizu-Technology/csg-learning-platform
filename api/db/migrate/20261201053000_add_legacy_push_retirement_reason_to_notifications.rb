class AddLegacyPushRetirementReasonToNotifications < ActiveRecord::Migration[8.1]
  def up
    set_timeouts
    add_column :notifications, :legacy_push_retirement_reason, :string
  end

  def down
    set_timeouts
    remove_column :notifications, :legacy_push_retirement_reason
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
