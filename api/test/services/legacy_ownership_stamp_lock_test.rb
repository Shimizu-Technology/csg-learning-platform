require "test_helper"
require_relative "../support/legacy_ownership_seed"

# Committed rows and a second connection: a held row lock makes a batch hit
# lock_timeout. The run stops cleanly and a rerun resumes.
class LegacyOwnershipStampLockTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @activation = ENV.delete("ACTIVE_SCHOOL_SLUGS")
    @dir = Dir.mktmpdir("ownership-stamp-lock")
    @empty_tables = ActiveRecord::Base.connection.select_values(<<~SQL)
      SELECT c.relname FROM pg_class c WHERE c.relkind = 'r' AND c.relnamespace = 'public'::regnamespace
        AND c.relname NOT IN ('schema_migrations', 'ar_internal_metadata')
    SQL
    nonempty = @empty_tables.select { |table| ActiveRecord::Base.connection.select_value("SELECT 1 FROM #{table} LIMIT 1") }
    raise "Lock test needs an empty database; found rows in #{nonempty.join(', ')}" if nonempty.any?
  end

  teardown do
    @locker&.close
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    FileUtils.remove_entry(@dir) if @dir
    ActiveRecord::Base.connection.execute("TRUNCATE #{@empty_tables.map { |t| ActiveRecord::Base.connection.quote_table_name(t) }.join(', ')} RESTART IDENTITY CASCADE")
  end

  test "a lock timeout rolls back only the current batch and a rerun resumes" do
    seed = LegacyOwnershipSeed.build
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    @locker = PG.connect(host: config[:host], port: config[:port], user: config[:username], password: config[:password],
      dbname: config[:database])
    @locker.exec("BEGIN")
    @locker.exec("SELECT id FROM modules WHERE id = #{Integer(seed[:module].id)} FOR UPDATE")

    first_ledger = File.join(@dir, "first.jsonl")
    output = StringIO.new
    error = assert_raises(LegacyOwnershipStamp::Refused) do
      LegacyOwnershipStamp.new(apply: true, confirm: LegacyOwnershipStamp::CONFIRMATION, ledger_path: first_ledger, output: output).run
    end
    assert_match(/LockWaitTimeout|QueryCanceled/, error.message)
    assert_includes output.string, '"event":"interrupted"'
    assert_equal School::CSG_ID, seed[:curriculum].reload.school_id, "earlier batches stay committed"
    assert_equal School::CSG_ID, seed[:cohort].reload.school_id
    assert_nil seed[:module].reload.school_id
    assert_equal 0, CurriculumModule.where.not(school_id: nil).count, "the interrupted batch rolled back"
    first_tables = File.readlines(first_ledger).map { |line| JSON.parse(line) }.filter_map { |line| line["table"] }
    assert_equal %w[curricula cohorts], first_tables

    @locker.exec("ROLLBACK")
    second = LegacyOwnershipStamp.new(apply: true, confirm: LegacyOwnershipStamp::CONFIRMATION,
      ledger_path: File.join(@dir, "second.jsonl"), output: StringIO.new).run
    tables = second[:tables].index_by { |row| row[:table] }
    assert_equal 0, tables.fetch("curricula")[:stamped]
    assert_equal 1, tables.fetch("modules")[:stamped]
    assert_equal School::CSG_ID, seed[:submission].reload.school_id
    assert_equal({}, OwnershipValidatePlan.new.blocker_counts)

    # The first run's ledger names only curricula and cohorts. Their children
    # are stamped now, so rollback reports them as blocked instead of
    # orphaning the children.
    rollback = LegacyOwnershipUnstamp.new(ledger_path: first_ledger, apply: true,
      confirm: LegacyOwnershipUnstamp::CONFIRMATION, output: StringIO.new).run
    assert_equal 0, rollback[:summary][:unstamped]
    assert_equal 2, rollback[:summary][:blocked]
    assert_equal School::CSG_ID, seed[:cohort].reload.school_id
    assert_equal School::CSG_ID, seed[:module].reload.school_id
  end
end
