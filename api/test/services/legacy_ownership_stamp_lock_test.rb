require "test_helper"
require_relative "../support/legacy_ownership_seed"

# Committed rows and a second connection: a held row lock makes a batch hit
# lock_timeout. The run stops cleanly and a rerun resumes.
class LegacyOwnershipStampLockTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @activation = ENV.delete("ACTIVE_SCHOOL_SLUGS")
    @baseline = LegacyOwnershipSeed.baseline!
  end

  teardown do
    @locker&.close
    LegacyOwnershipSeed.restore!(@baseline) if @baseline
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
  end

  test "a lock timeout rolls back only the current batch and a rerun resumes" do
    seed = LegacyOwnershipSeed.build
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    @locker = PG.connect(host: config[:host], port: config[:port], user: config[:username], password: config[:password],
      dbname: config[:database])
    @locker.exec("BEGIN")
    @locker.exec("SELECT id FROM modules WHERE id = #{Integer(seed[:module].id)} FOR UPDATE")

    output = StringIO.new
    first = LegacyOwnershipStamp.new(apply: true, confirm: LegacyOwnershipStamp::CONFIRMATION, output: output)
    error = assert_raises(LegacyOwnershipStamp::Refused) { first.run }
    assert_match(/LockWaitTimeout|QueryCanceled/, error.message)
    assert_includes output.string, '"event":"interrupted"'
    assert_equal School::CSG_ID, seed[:curriculum].reload.school_id, "earlier batches stay committed"
    assert_equal School::CSG_ID, seed[:cohort].reload.school_id
    assert_nil seed[:module].reload.school_id
    assert_nil seed[:foreign_module].reload.school_id
    connection = ActiveRecord::Base.connection
    first_tables = connection.select_values(
      "SELECT DISTINCT table_name FROM ownership_stamp_entries WHERE run_id = '#{first.run_id}'"
    )
    assert_includes first_tables, "curricula"
    assert_includes first_tables, "cohorts"
    assert_not_includes first_tables, "modules", "only committed batches are recorded"
    assert_equal "interrupted", connection.select_value("SELECT status FROM ownership_stamp_runs WHERE run_id = '#{first.run_id}'")

    @locker.exec("ROLLBACK")
    second = LegacyOwnershipStamp.new(apply: true, confirm: LegacyOwnershipStamp::CONFIRMATION, output: StringIO.new).run
    tables = second[:tables].index_by { |row| row[:table] }
    assert_equal 0, tables.fetch("curricula")[:stamped]
    assert_equal School::CSG_ID, seed[:module].reload.school_id
    assert_equal School::CSG_ID, seed[:submission].reload.school_id
    assert_equal({}, OwnershipValidatePlan.new.blocker_counts)

    # The first run stamped only curricula and cohorts. Their children were
    # stamped by the second run, so the preflight names them and refuses...
    preflight = StringIO.new
    error = assert_raises(LegacyOwnershipUnstamp::Refused) do
      LegacyOwnershipUnstamp.new(run_id: first.run_id, apply: true,
        confirm: LegacyOwnershipUnstamp::CONFIRMATION, output: preflight).run
    end
    assert_match(/ALLOW_PARTIAL=1/, error.message)
    assert_includes preflight.string, "stamped by later run(s) #{second[:summary][:run_id]}"
    # ...and a partial rollback reports them as blocked instead of orphaning
    # the children, leaving their records in place.
    rollback = LegacyOwnershipUnstamp.new(run_id: first.run_id, apply: true, allow_partial: true,
      confirm: LegacyOwnershipUnstamp::CONFIRMATION, output: StringIO.new).run
    assert_operator rollback[:summary][:blocked], :>=, 2
    assert_equal School::CSG_ID, seed[:cohort].reload.school_id
    assert_equal School::CSG_ID, seed[:curriculum].reload.school_id

    # Rolling back the second run first frees them.
    LegacyOwnershipUnstamp.new(run_id: second[:summary][:run_id], apply: true,
      confirm: LegacyOwnershipUnstamp::CONFIRMATION, output: StringIO.new).run
    LegacyOwnershipUnstamp.new(run_id: first.run_id, apply: true,
      confirm: LegacyOwnershipUnstamp::CONFIRMATION, output: StringIO.new).run
    assert_nil seed[:curriculum].reload.school_id
    assert_nil seed[:cohort].reload.school_id
  end
end
