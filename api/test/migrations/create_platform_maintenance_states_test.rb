require "test_helper"
require Rails.root.join("db/migrate/20261202010000_create_platform_maintenance_states").to_s

class CreatePlatformMaintenanceStatesTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  test "round trip creates singleton platform_maintenance_states table with constraints" do
    migration = CreatePlatformMaintenanceStates.new.tap { |m| m.verbose = false }
    migration.migrate(:down)
    reset_cache
    migration.migrate(:up)
    reset_cache

    row = PlatformMaintenanceState.create!(id: 1, enabled: false, retry_after_seconds: 300)
    assert_equal 1, row.id
    assert_equal false, row.enabled?

    assert_raises(ActiveRecord::StatementInvalid) do
      PlatformMaintenanceState.transaction(requires_new: true) do
        ActiveRecord::Base.connection.execute(
          "INSERT INTO platform_maintenance_states (id, enabled, retry_after_seconds, created_at, updated_at) " \
          "VALUES (2, false, 300, NOW(), NOW())"
        )
      end
    end

    assert_raises(ActiveRecord::StatementInvalid) do
      PlatformMaintenanceState.transaction(requires_new: true) do
        ActiveRecord::Base.connection.execute(
          "UPDATE platform_maintenance_states SET retry_after_seconds = 0 WHERE id = 1"
        )
      end
    end
  ensure
    unless ActiveRecord::Base.connection.table_exists?(:platform_maintenance_states)
      CreatePlatformMaintenanceStates.new.tap { |m| m.verbose = false }.migrate(:up)
    end
    PlatformMaintenanceState.delete_all
    reset_cache
  end

  private

  def reset_cache
    ActiveRecord::Base.connection_handler.connection_pool_list.each do |pool|
      pool.with_connection(&:clear_cache!)
    end
    PlatformMaintenanceState.reset_column_information
    MaintenanceMode.reset_cache!
  end
end
