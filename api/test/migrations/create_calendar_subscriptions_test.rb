require "test_helper"
require Rails.root.join("db/migrate/20261204132100_create_calendar_subscriptions").to_s

class CreateCalendarSubscriptionsTest < ActiveSupport::TestCase
  test "both directions set transactional timeouts and reverse the table creation" do
    migration = CreateCalendarSubscriptions.new
    connection = ActiveRecord::Base.connection
    assert connection.table_exists?(:calendar_subscriptions)

    { down: false, up: true }.each do |direction, table_exists|
      connection.execute("SET LOCAL lock_timeout = '8s'")
      connection.execute("SET LOCAL statement_timeout = '1min'")
      migration.migrate(direction)

      assert_equal "2s", connection.select_value("SHOW lock_timeout")
      assert_equal "30s", connection.select_value("SHOW statement_timeout")
      assert_equal table_exists, connection.table_exists?(:calendar_subscriptions)
    end
  end
end
