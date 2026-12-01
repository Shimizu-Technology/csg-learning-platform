class CreatePlatformMaintenanceStates < ActiveRecord::Migration[8.1]
  def up
    set_timeouts

    create_table :platform_maintenance_states do |t|
      t.boolean :enabled, null: false, default: false
      t.text :reason
      t.datetime :ends_at
      t.integer :retry_after_seconds, null: false, default: 300
      t.string :updated_by, limit: 120
      t.datetime :enabled_at
      t.datetime :disabled_at
      t.timestamps
    end

    add_check_constraint :platform_maintenance_states, "id = 1",
      name: "platform_maintenance_states_singleton"
    add_check_constraint :platform_maintenance_states,
      "retry_after_seconds > 0 AND retry_after_seconds <= 86400",
      name: "platform_maintenance_states_retry_after_valid"
  end

  def down
    set_timeouts
    drop_table :platform_maintenance_states
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
