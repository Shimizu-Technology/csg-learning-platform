require "test_helper"
require "rake"
require "minitest/mock"

class DeliveryTaskTest < ActiveSupport::TestCase
  FLAGS = %w[SCHOOL HOLD_ID NOTE].freeze

  setup do
    Rails.application.load_tasks unless Rake::Task.task_defined?("delivery:release_hold")
    @task = Rake::Task["delivery:release_hold"]
    @env = ENV.to_h.slice(*FLAGS)
    @school = School.create!(slug: "release-task", name: "Release Task", time_zone: "UTC")
    @hold = SchoolSendHold.trip!(@school.id, "email_budget", { "count" => 5_001 })
    ENV.update("SCHOOL" => @school.slug, "HOLD_ID" => @hold.id.to_s, "NOTE" => "Checked the sends")
  end

  teardown do
    @task.reenable
    FLAGS.each { |key| @env.key?(key) ? ENV[key] = @env[key] : ENV.delete(key) }
  end

  test "an operator release that does not happen exits non-zero" do
    error = nil
    SchoolSendHold.stub(:active_for, @hold) do
      @hold.stub(:release!, false) do
        error = assert_raises(SystemExit) { capture_io { @task.invoke } }
      end
    end
    assert_not error.success?
    assert SchoolSendHold.active_for(@school.id)
  end

  test "an operator release of the named hold succeeds" do
    output, = capture_io { @task.invoke }
    assert_includes output, "Released release-task send hold #{@hold.id}"
    assert_not @hold.reload.active?
  end

  test "an operator release of another hold id exits non-zero" do
    ENV["HOLD_ID"] = (@hold.id + 1).to_s
    error = assert_raises(SystemExit) { capture_io { @task.invoke } }
    assert_not error.success?
    assert @hold.reload.active?
  end
end
