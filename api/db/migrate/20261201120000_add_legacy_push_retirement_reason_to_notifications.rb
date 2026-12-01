class AddLegacyPushRetirementReasonToNotifications < ActiveRecord::Migration[8.1]
  def up
    set_timeouts
    change_table :notifications, bulk: true do |table|
      table.string :legacy_push_retirement_reason
      table.jsonb :legacy_push_retirement_audit
    end
  end

  def down
    set_timeouts
    remove_columns :notifications, :legacy_push_retirement_reason, :legacy_push_retirement_audit
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
