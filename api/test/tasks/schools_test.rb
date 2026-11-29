require "test_helper"
require "rake"

class SchoolsTaskTest < ActiveSupport::TestCase
  setup do
    Rails.application.load_tasks unless Rake::Task.task_defined?("schools:bootstrap_csg")
    @task = Rake::Task["schools:bootstrap_csg"]
    @env = ENV.to_h.slice("APPLY", "DRY_RUN", "CONFIRM")
    %w[APPLY DRY_RUN CONFIRM].each { |key| ENV.delete(key) }
  end

  teardown do
    %w[APPLY DRY_RUN CONFIRM].each { |key| ENV.delete(key) }
    @env.each { |key, value| ENV[key] = value }
  end

  test "the task is a dry run unless APPLY=1 and then creates CSG once" do
    output, = capture_io { invoke }
    assert_equal "would_create", JSON.parse(output)["status"]
    assert_equal 0, School.count

    ENV["APPLY"] = "1"
    ENV["DRY_RUN"] = "1"
    capture_io { invoke }
    assert_equal 0, School.count, "DRY_RUN=1 wins over APPLY=1"

    ENV.delete("DRY_RUN")
    output, = capture_io { invoke }
    assert_equal "created", JSON.parse(output)["status"]
    output, = capture_io { invoke }
    assert_equal "already_present", JSON.parse(output)["status"]
    assert_equal [ 1 ], School.pluck(:id)
  end

  test "production applies only with the explicit confirmation" do
    ENV["APPLY"] = "1"
    previous = Rails.env
    Rails.env = "production"

    error = assert_raises(SystemExit) { capture_io { invoke } }
    assert_equal 1, error.status
    assert_equal 0, School.count

    ENV["CONFIRM"] = CsgSchoolBootstrap::PRODUCTION_CONFIRMATION
    output, = capture_io { invoke }
    assert_equal "created", JSON.parse(output)["status"]
  ensure
    Rails.env = previous
  end

  test "a refusal exits nonzero and writes nothing" do
    now = Time.current
    School.insert!({ id: 1, name: "Code School of Guam", slug: "csg", time_zone: "UTC", created_at: now, updated_at: now })
    ENV["APPLY"] = "1"

    error = assert_raises(SystemExit) { capture_io { invoke } }

    assert_equal 1, error.status
    assert_equal "UTC", School.csg.time_zone
  end

  private

  def invoke
    @task.reenable
    @task.invoke
  end
end
