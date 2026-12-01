require "test_helper"
require_relative "../support/legacy_ownership_seed"

class OwnershipValidateRunnerTest < ActiveSupport::TestCase
  setup do
    @activation = ENV.delete("ACTIVE_SCHOOL_SLUGS")
    @seed = LegacyOwnershipSeed.build
    LegacyOwnershipStamp.new(apply: true, confirm: LegacyOwnershipStamp::CONFIRMATION, output: StringIO.new,
      allow_open_transaction: true).run
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
  end

  test "a dry run prints the plan with would-block counts and validates nothing" do
    before = not_valid_count
    output = StringIO.new
    summary = runner(output: output).run

    assert_equal before, not_valid_count
    assert_equal before, summary[:constraints]
    assert_equal 0, summary[:violating_rows]
    assert summary[:ready]
    plan = events(output).select { |line| line["event"] == "plan" }
    assert_equal before, plan.size
    assert(plan.all? { |line| line["validate"].start_with?("ALTER TABLE") && line["would_block"].zero? })
  end

  test "apply validates every NOT VALID constraint in its own transaction, logs timing, and a rerun skips them" do
    output = StringIO.new
    summary = runner(apply: true, output: output).run

    assert_equal 0, not_valid_count
    assert_equal 0, summary[:remaining_not_valid]
    validated = events(output).select { |line| line["event"] == "validated" }
    assert_equal summary[:validated], validated.size
    assert(validated.all? { |line| line["ms"].is_a?(Integer) })

    again = runner(apply: true).run
    assert_equal 0, again[:validated]
    assert_equal 0, again[:remaining_not_valid]
  end

  test "apply stops at the first violating constraint with its count and a FROM= to resume" do
    connection = ActiveRecord::Base.connection
    # A pre-existing violation on a leaf table: NOT VALID checks reject new
    # ones, so re-add the check after the write.
    alert = Notification.create!(user: @seed[:admin], notifiable: @seed[:admin], notification_type: :data_deletion_request,
      title: "Deletion request", body: "b", path: "/admin/safety")
    connection.execute("ALTER TABLE notifications DROP CONSTRAINT notifications_scope_shape")
    Notification.where(id: alert.id).update_all(school_id: School::CSG_ID)
    connection.execute("ALTER TABLE notifications ADD CONSTRAINT notifications_scope_shape CHECK (school_id IS NULL OR notification_type <> 10) NOT VALID")
    output = StringIO.new

    error = assert_raises(OwnershipValidateRunner::Refused) { runner(apply: true, output: output).run }

    assert_match(/notifications_scope_shape \(1 violating row/, error.message)
    stopped = events(output).find { |line| line["event"] == "stopped" }
    assert_equal [ "notifications", "notifications_scope_shape", 1 ], stopped.values_at("table", "constraint", "violating_rows")
    assert_includes stopped["resume"], "FROM=notifications_scope_shape"
    assert validated?("fk_curricula_school"), "constraints before the failure stay validated"
    assert_not validated?("notifications_scope_shape")

    Notification.where(id: alert.id).update_all(school_id: nil)
    resumed = runner(apply: true, from: "notifications_scope_shape").run
    assert_operator resumed[:validated], :>, 0
    assert_equal 0, not_valid_count
  end

  test "a failing VALIDATE stops cleanly with the error and the rows it found" do
    failing = Class.new(OwnershipValidateRunner) do
      define_method(:validate) { |step| raise ActiveRecord::LockWaitTimeout, "canceling statement due to lock timeout" if step[:constraint] == "fk_cohorts_school"; super(step) }
    end
    output = StringIO.new

    error = assert_raises(OwnershipValidateRunner::Refused) do
      failing.new(apply: true, confirm: OwnershipValidateRunner::CONFIRMATION, output: output, allow_open_transaction: true).run
    end

    assert_match(/LockWaitTimeout/, error.message)
    stopped = events(output).find { |line| line["event"] == "stopped" }
    assert_nil stopped["violating_rows"], "not recounted after a failed VALIDATE"
    assert_includes stopped["resume"], "FROM=fk_cohorts_school"
    assert_not validated?("fk_cohorts_school")
    assert validated?("fk_curricula_school")
  end

  test "a pre-check that cannot finish stops with FROM= instead of being skipped" do
    failing = Class.new(OwnershipValidateRunner) do
      define_method(:count) do |step|
        raise ActiveRecord::LockWaitTimeout, "canceling statement due to lock timeout" if step[:constraint] == "fk_cohorts_school"

        super(step)
      end
    end
    output = StringIO.new

    error = assert_raises(OwnershipValidateRunner::Refused) do
      failing.new(apply: true, confirm: OwnershipValidateRunner::CONFIRMATION, output: output, allow_open_transaction: true).run
    end

    assert_match(/pre-check failed: ActiveRecord::LockWaitTimeout/, error.message)
    stopped = events(output).find { |line| line["event"] == "stopped" }
    assert_equal [ "fk_cohorts_school", nil ], stopped.values_at("constraint", "violating_rows")
    assert_includes stopped["resume"], "FROM=fk_cohorts_school"
    assert_not validated?("fk_cohorts_school")

    dry = failing.new(output: StringIO.new).run
    assert_equal 1, dry[:precheck_failures]
    assert_not dry[:ready], "a dry run with a failed pre-check is not ready"
  end

  test "FROM= refuses to skip constraints that are still NOT VALID, naming them" do
    error = assert_raises(OwnershipValidateRunner::Refused) { runner(from: "fk_cohorts_school").run }
    assert_match(/would skip \d+ constraint\(s\) that are still NOT VALID: curricula\.fk_curricula_school/, error.message)
    assert_raises(OwnershipValidateRunner::Refused) { runner(apply: true, from: "fk_cohorts_school").run }
    assert_not validated?("fk_curricula_school")

    first = OwnershipValidatePlan.new.plan.first[:constraint]
    assert_operator runner(from: first).run[:constraints], :>, 0, "FROM= the first remaining constraint is allowed"
  end

  test "apply refuses without confirmation, with an unknown FROM, or with a malformed timeout" do
    %w[0ms 0s 0min 00s].each do |zero|
      assert_raises(OwnershipValidateRunner::Refused, "#{zero} would disable the limit") { runner(lock_timeout: zero).run }
    end
    assert_raises(OwnershipValidateRunner::Refused) { OwnershipValidateRunner.new(apply: true, output: StringIO.new).run }
    assert_raises(OwnershipValidateRunner::Refused) { runner(from: "no_such_constraint").run }
    assert_raises(OwnershipValidateRunner::Refused) { runner(lock_timeout: "5 seconds; DROP TABLE x").run }
    error = assert_raises(OwnershipValidateRunner::Refused) do
      OwnershipValidateRunner.new(apply: true, confirm: OwnershipValidateRunner::CONFIRMATION, output: StringIO.new).run
    end
    assert_match(/outside any transaction/, error.message)
    assert_operator not_valid_count, :>, 0
  end

  test "the runner leaves the caller's transaction timeouts alone" do
    connection = ActiveRecord::Base.connection
    connection.execute("SET LOCAL lock_timeout = '7s'")
    connection.execute("SET LOCAL statement_timeout = '45s'")

    runner.run

    assert_equal %w[7s 45s], [ connection.select_value("SHOW lock_timeout"), connection.select_value("SHOW statement_timeout") ]
  end

  private

  def runner(apply: false, from: nil, lock_timeout: nil, output: StringIO.new)
    OwnershipValidateRunner.new(apply: apply, confirm: (OwnershipValidateRunner::CONFIRMATION if apply), from: from,
      lock_timeout: lock_timeout, output: output, allow_open_transaction: true)
  end

  def events(output) = output.string.lines.map { |line| JSON.parse(line) }

  def not_valid_count
    ActiveRecord::Base.connection.select_value(
      "SELECT count(*) FROM pg_constraint WHERE NOT convalidated AND connamespace = 'public'::regnamespace"
    ).to_i
  end

  def validated?(name)
    ActiveRecord::Base.connection.select_value("SELECT convalidated FROM pg_constraint WHERE conname = #{ActiveRecord::Base.connection.quote(name)}")
  end
end
