class AddTimeZoneToUsers < ActiveRecord::Migration[8.1]
  def change
    reversible do |direction|
      direction.up { set_timeouts }
    end
    change_table :users, bulk: true do |table|
      table.string :time_zone
      table.string :time_zone_source
    end
    reversible do |direction|
      direction.down { set_timeouts }
    end
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
