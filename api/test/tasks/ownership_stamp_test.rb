require "test_helper"
require "rake"
require_relative "../support/legacy_ownership_seed"

class OwnershipStampTaskTest < ActiveSupport::TestCase
  FLAGS = %w[APPLY DRY_RUN CONFIRM LEDGER BATCH_SIZE COUNTS ACTIVE_SCHOOL_SLUGS].freeze

  setup do
    Rails.application.load_tasks unless Rake::Task.task_defined?("schools:stamp_legacy_ownership")
    @env = ENV.to_h.slice(*FLAGS)
    FLAGS.each { |key| ENV.delete(key) }
    @dir = Dir.mktmpdir("ownership-stamp-task")
    @seed = LegacyOwnershipSeed.build
  end

  teardown do
    FLAGS.each { |key| ENV.delete(key) }
    @env.each { |key, value| ENV[key] = value }
    FileUtils.remove_entry(@dir) if @dir
  end

  test "the stamp task is a dry run by default; DRY_RUN=1 wins; APPLY needs the confirmation" do
    output = run_task("schools:stamp_legacy_ownership")
    assert_includes output, '"mode":"dry_run"'
    assert_nil @seed[:curriculum].reload.school_id

    ENV.update("APPLY" => "1", "LEDGER" => File.join(@dir, "a.jsonl"))
    assert_raises(SystemExit) { run_task("schools:stamp_legacy_ownership") }
    ENV.update("CONFIRM" => LegacyOwnershipStamp::CONFIRMATION, "DRY_RUN" => "1")
    assert_includes run_task("schools:stamp_legacy_ownership"), '"mode":"dry_run"'
    ENV["APPLY"] = "yes"
    assert_raises(SystemExit) { run_task("schools:stamp_legacy_ownership") }
    assert_nil @seed[:curriculum].reload.school_id
    assert_not File.exist?(ENV["LEDGER"])

    ENV.update("APPLY" => "1", "DRY_RUN" => "0")
    assert_includes run_task("schools:stamp_legacy_ownership"), '"mode":"apply"'
    assert_equal School::CSG_ID, @seed[:curriculum].reload.school_id

    ENV.update("CONFIRM" => LegacyOwnershipUnstamp::CONFIRMATION)
    assert_includes run_task("schools:unstamp_legacy_ownership"), '"unstamped"'
    assert_nil @seed[:curriculum].reload.school_id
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
