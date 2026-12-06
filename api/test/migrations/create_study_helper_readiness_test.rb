require "test_helper"
require Rails.root.join("db/migrate/20261206030000_create_study_helper_readiness").to_s

class CreateStudyHelperReadinessTest < ActiveSupport::TestCase
  test "both directions set transactional timeouts and reverse the table creation" do
    migration = CreateStudyHelperReadiness.new
    connection = ActiveRecord::Base.connection
    assert connection.table_exists?(:study_helper_readiness)

    { down: false, up: true }.each do |direction, table_exists|
      connection.execute("SET LOCAL lock_timeout = '8s'")
      connection.execute("SET LOCAL statement_timeout = '1min'")
      migration.migrate(direction)

      assert_equal "5s", connection.select_value("SHOW lock_timeout")
      assert_equal "30s", connection.select_value("SHOW statement_timeout")
      assert_equal table_exists, connection.table_exists?(:study_helper_readiness)
    end
    refute connection.columns(:study_helper_readiness).find { |column| column.name == "school_id" }.null
  end
end
