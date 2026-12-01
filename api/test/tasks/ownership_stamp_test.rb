require "test_helper"
require "rake"
require_relative "../support/legacy_ownership_seed"

# Non-transactional: an APPLY refuses to run inside an open transaction.
class OwnershipStampTaskTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  FLAGS = %w[APPLY DRY_RUN CONFIRM RUN_ID BATCH_SIZE COUNTS TAKEOVER_RUN ALLOW_PARTIAL FROM LOCK_TIMEOUT STATEMENT_TIMEOUT
    ACTIVE_SCHOOL_SLUGS].freeze

  setup do
    Rails.application.load_tasks unless Rake::Task.task_defined?("schools:stamp_legacy_ownership")
    @env = ENV.to_h.slice(*FLAGS)
    FLAGS.each { |key| ENV.delete(key) }
    @baseline = LegacyOwnershipSeed.baseline!
    @seed = LegacyOwnershipSeed.build
  end

  teardown do
    FLAGS.each { |key| ENV.delete(key) }
    LegacyOwnershipSeed.restore!(@baseline) if @baseline
    @env.each { |key, value| ENV[key] = value }
  end

  test "the stamp task is a dry run by default; DRY_RUN=1 wins; APPLY needs the confirmation" do
    output = run_task("schools:stamp_legacy_ownership")
    assert_includes output, '"mode":"dry_run"'
    assert_nil @seed[:curriculum].reload.school_id

    ENV["APPLY"] = "1"
    assert_raises(SystemExit) { run_task("schools:stamp_legacy_ownership") }
    ENV.update("CONFIRM" => LegacyOwnershipStamp::CONFIRMATION, "DRY_RUN" => "1")
    assert_includes run_task("schools:stamp_legacy_ownership"), '"mode":"dry_run"'
    ENV["APPLY"] = "yes"
    assert_raises(SystemExit) { run_task("schools:stamp_legacy_ownership") }
    assert_nil @seed[:curriculum].reload.school_id
    assert_equal @baseline[:runs].size, OwnershipStampRun.count, "refused and dry runs record nothing"

    ENV.update("APPLY" => "1", "DRY_RUN" => "0")
    applied = run_task("schools:stamp_legacy_ownership")
    assert_includes applied, '"mode":"apply"'
    assert_equal School::CSG_ID, @seed[:curriculum].reload.school_id
    run_id = JSON.parse(applied.lines.find { |line| line.include?('"event":"summary"') })["run_id"]

    ENV.update("CONFIRM" => LegacyOwnershipUnstamp::CONFIRMATION, "RUN_ID" => run_id)
    assert_includes run_task("schools:unstamp_legacy_ownership"), '"unstamped"'
    assert_nil @seed[:curriculum].reload.school_id
  end

  # Dry run and refusals only: this class commits, and an APPLY would leave
  # the shared test database's constraints validated for later tests.
  test "the validate task is a dry run by default and APPLY needs the confirmation" do
    before = ActiveRecord::Base.connection.select_value("SELECT count(*) FROM pg_constraint WHERE NOT convalidated").to_i
    output = run_task("schools:ownership_validate")
    assert_includes output, '"event":"plan"'
    assert_includes output, '"mode":"dry_run"'

    ENV["APPLY"] = "1"
    assert_raises(SystemExit) { run_task("schools:ownership_validate") }
    ENV.update("CONFIRM" => OwnershipValidateRunner::CONFIRMATION, "FROM" => "no_such_constraint")
    assert_raises(SystemExit) { run_task("schools:ownership_validate") }
    assert_equal before, ActiveRecord::Base.connection.select_value("SELECT count(*) FROM pg_constraint WHERE NOT convalidated").to_i
  end

  test "the validate plan task prints every NOT VALID constraint" do
    ENV["COUNTS"] = "1"
    output = run_task("schools:ownership_validate_plan")
    assert_includes output, 'ALTER TABLE "curricula" VALIDATE CONSTRAINT "fk_curricula_school";'
    assert_match(/-- \d+ NOT VALID constraint\(s\); 0 violating row\(s\)/, output)
  end

  private

  def run_task(name)
    task = Rake::Task[name]
    task.reenable
    capture_io { task.invoke }.first
  end
end
