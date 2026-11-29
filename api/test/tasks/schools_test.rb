require "test_helper"
require "rake"

class SchoolsTaskTest < ActiveSupport::TestCase
  FLAGS = %w[APPLY DRY_RUN CONFIRM].freeze

  setup do
    Rails.application.load_tasks unless Rake::Task.task_defined?("schools:bootstrap_csg")
    @task = Rake::Task["schools:bootstrap_csg"]
    @env = ENV.to_h.slice(*FLAGS)
    FLAGS.each { |key| ENV.delete(key) }
  end

  teardown do
    FLAGS.each { |key| ENV.delete(key) }
    @env.each { |key, value| ENV[key] = value }
  end

  test "the task is a dry run by default and applies once with APPLY=1 and the confirmation" do
    assert_equal "would_create", run_task["status"]
    assert_equal 0, School.count

    set(APPLY: "1", CONFIRM: CsgSchoolBootstrap::CONFIRMATION, DRY_RUN: "1")
    assert_equal "would_create", run_task["status"], "DRY_RUN=1 wins over APPLY=1"
    assert_equal 0, School.count

    set(DRY_RUN: "0")
    assert_equal "created", run_task["status"]
    assert_equal "already_present", run_task["status"]
    assert_equal [ 1 ], School.pluck(:id)
  end

  test "every apply needs the exact confirmation, in any environment" do
    set(APPLY: "1")
    assert_refused("confirmation_missing")

    set(CONFIRM: "yes")
    assert_refused("confirmation_missing")
    assert_equal 0, School.count
  end

  test "a production dry run without the confirmation writes nothing" do
    with_rails_env("production") do
      assert_equal "would_create", run_task["status"]
      set(APPLY: "1")
      assert_refused("confirmation_missing")
    end
    assert_equal 0, School.count
  end

  test "flag values other than empty, 0 or 1 abort before any query" do
    [ { APPLY: "true" }, { APPLY: "yes" }, { DRY_RUN: "false" }, { APPLY: "1", DRY_RUN: "no" } ].each do |flags|
      FLAGS.each { |key| ENV.delete(key) }
      set(**flags, CONFIRM: CsgSchoolBootstrap::CONFIRMATION)
      assert_refused("invalid_flag")
    end
    assert_equal 0, School.count
  end

  test "a bootstrap refusal exits nonzero and writes nothing" do
    now = Time.current
    School.insert!({ id: 1, name: "Code School of Guam", slug: "csg", time_zone: "UTC", created_at: now, updated_at: now })
    set(APPLY: "1", CONFIRM: CsgSchoolBootstrap::CONFIRMATION)

    assert_refused("attribute_drift")
    assert_equal "UTC", School.csg.time_zone
  end

  private

  def set(**values)
    values.each { |key, value| ENV[key.to_s] = value }
  end

  def run_task
    output, = capture_io { invoke }
    JSON.parse(output)
  end

  # abort raises SystemExit, so capture the streams by hand to read the refusal.
  def assert_refused(reason)
    streams = [ $stdout, $stderr ]
    $stdout, $stderr = StringIO.new, StringIO.new
    error = assert_raises(SystemExit) { invoke }
    output = $stdout.string
    $stdout, $stderr = streams
    assert_equal 1, error.status
    assert_equal reason, JSON.parse(output.lines.last)["reason"]
  ensure
    $stdout, $stderr = streams if streams
  end

  def invoke
    @task.reenable
    @task.invoke
  end

  def with_rails_env(name)
    previous = Rails.env
    Rails.env = name
    yield
  ensure
    Rails.env = previous
  end
end
