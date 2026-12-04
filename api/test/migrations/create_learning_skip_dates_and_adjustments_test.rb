require "test_helper"
require Rails.root.join("db/migrate/20261204120000_create_learning_skip_dates_and_adjustments").to_s

class CreateLearningSkipDatesAndAdjustmentsTest < ActiveSupport::TestCase
  test "both directions set transactional timeouts and round-trip tables and causes jsonb column" do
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
    column = CohortLearningDateAdjustment.columns_hash.fetch("causes")
    assert_equal :jsonb, column.type
    assert_not column.array?
    assert_equal false, column.null
    assert_equal "[]", column.default
    assert_equal [], CohortLearningDateAdjustment.new.causes
    assert connection.check_constraint_exists?(:cohort_learning_date_adjustments, name: "chk_learning_date_adjustments_causes_array")
    assert connection.index_exists?(:cohort_learning_date_adjustments, :causes, name: "idx_cohort_learning_date_adjustments_causes")
    causes_index = connection.indexes(:cohort_learning_date_adjustments).find { |index| index.name == "idx_cohort_learning_date_adjustments_causes" }
    assert_not_nil causes_index
    assert_equal :gin, causes_index.using
  end

  test "adjustment model validates and canonicalizes structured causes entries" do
    school = School.create!(slug: "causes-val-school", name: "Causes School", time_zone: "America/Chicago")
    curriculum = Curriculum.create!(name: "Core", school_id: school.id)
    cohort = Cohort.create!(curriculum: curriculum, school_id: school.id, name: "C1", start_date: Date.new(2027, 3, 8))

    valid = CohortLearningDateAdjustment.new(
      school: school,
      cohort: cohort,
      schedule_item_key: "module:1:week:1:close",
      nominal_value: "2027-03-13T23:00:00Z",
      effective_value: "2027-03-17T22:00:00Z",
      causes: [
        { "skip_date_id" => 20, "date" => "2027-03-16", "effect_at" => "2027-03-16T17:00:00-05:00" },
        { "skip_date_id" => 10, "date" => "2027-03-12", "effect_at" => "2027-03-13T23:00:00Z" }
      ]
    )
    assert valid.valid?, valid.errors.full_messages.join(", ")
    assert_equal [
      { "skip_date_id" => 10, "date" => "2027-03-12", "effect_at" => "2027-03-13T23:00:00Z" },
      { "skip_date_id" => 20, "date" => "2027-03-16", "effect_at" => "2027-03-16T22:00:00Z" }
    ], valid.causes

    invalid_cases = [
      { "not" => "an array" },
      [ { "skip_date_id" => nil, "date" => "2027-03-16", "effect_at" => "2027-03-16T22:00:00Z" } ],
      [ { "skip_date_id" => 0, "date" => "2027-03-16", "effect_at" => "2027-03-16T22:00:00Z" } ],
      [ { "skip_date_id" => 10, "date" => "not-a-date", "effect_at" => "2027-03-16T22:00:00Z" } ],
      [ { "skip_date_id" => 10, "date" => "2027-03-16", "effect_at" => "2027-03-16T22:00:00" } ],
      [ { "skip_date_id" => 10, "date" => "2027-03-16", "effect_at" => "2027-03-16T22:00:00Z", "extra" => true } ]
    ]

    invalid_cases.each do |bad_causes|
      record = CohortLearningDateAdjustment.new(
        school: school,
        cohort: cohort,
        schedule_item_key: "module:1:slot:0",
        nominal_value: "2027-03-15",
        effective_value: "2027-03-16",
        causes: bad_causes
      )
      assert_not record.valid?, "Expected #{bad_causes.inspect} to be invalid"
      assert_includes record.errors[:causes], "must be an array of {skip_date_id, date, effect_at} entries"
    end
  end
end
