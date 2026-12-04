require "test_helper"
require Rails.root.join("db/migrate/20261204120000_create_learning_skip_dates_and_adjustments").to_s

class CreateLearningSkipDatesAndAdjustmentsTest < ActiveSupport::TestCase
  test "both directions set transactional timeouts and round-trip tables and caused_by_skip_dates column" do
    migration = CreateLearningSkipDatesAndAdjustments.new.tap { |m| m.verbose = false }
    connection = ActiveRecord::Base.connection
    assert connection.table_exists?(:learning_skip_dates)
    assert connection.table_exists?(:cohort_learning_date_adjustments)

    { down: false, up: true }.each do |direction, tables_exist|
      connection.execute("SET LOCAL lock_timeout = '8s'")
      connection.execute("SET LOCAL statement_timeout = '1min'")
      migration.migrate(direction)

      assert_equal "2s", connection.select_value("SHOW lock_timeout")
      assert_equal "30s", connection.select_value("SHOW statement_timeout")
      assert_equal tables_exist, connection.table_exists?(:learning_skip_dates)
      assert_equal tables_exist, connection.table_exists?(:cohort_learning_date_adjustments)
    end

    CohortLearningDateAdjustment.reset_column_information
    column = CohortLearningDateAdjustment.columns_hash.fetch("caused_by_skip_dates")
    assert_equal :date, column.type
    assert column.array?
    assert_equal false, column.null
    assert_equal "{}", column.default
    assert_equal [], CohortLearningDateAdjustment.new.caused_by_skip_dates
    assert connection.check_constraint_exists?(:cohort_learning_date_adjustments, name: "chk_learning_date_adjustments_causes_no_nulls")
  end
end
