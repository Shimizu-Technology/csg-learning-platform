require "test_helper"
require "minitest/mock"
require "rake"
require "stringio"

class NotificationsTaskTest < ActiveSupport::TestCase
  test "scheduled tick logs its revision before it runs tasks" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("scheduled:tick")
    task = Rake::Task["scheduled:tick"]
    log = StringIO.new
    logger = ActiveSupport::Logger.new(log)
    tick = ScheduledTick.new(tasks: [], dry_run: true, logger: logger)

    Rails.stub(:logger, logger) do
      AppRevision.stub(:current, "abc123de") do
        ScheduledTick.stub(:new, ->(**) { tick }) do
          task.reenable
          task.invoke
        end
      end
    end

    lines = log.string.lines.grep(/\A\[ScheduledTick\]/)
    assert_equal "[ScheduledTick] revision=abc123de\n", lines.first
    assert_equal 1, lines.count { |line| line.include?("revision=") }
  end

  test "legacy unlock command uses scheduler checkpoints and dry run" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("notifications:send_daily_unlocks")
    travel_to Time.utc(2026, 11, 17, 22)
    task = Rake::Task["notifications:send_daily_unlocks"]
    previous = ENV["SCHEDULED_TICK_DRY_RUN"]
    ENV["SCHEDULED_TICK_DRY_RUN"] = "1"
    assert_no_difference("ScheduledTaskRun.count") { task.reenable; task.invoke }
    ENV["SCHEDULED_TICK_DRY_RUN"] = nil
    original = NotificationEmailService.method(:configured?)
    NotificationEmailService.define_singleton_method(:configured?) { true }
    task.reenable
    task.invoke
    state = ScheduledTaskRun.find_by!(name: "daily_unlocks")
    assert_equal LearningCalendar.today, state.last_school_date
    assert_no_difference("ScheduledTaskRun.count") { task.reenable; task.invoke }
  ensure
    NotificationEmailService.define_singleton_method(:configured?, original) if original
    ENV["SCHEDULED_TICK_DRY_RUN"] = previous
  end

  test "failed tick command exits nonzero after running independent tasks" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("scheduled:tick")
    original = NotificationEmailService.method(:configured?)
    NotificationEmailService.define_singleton_method(:configured?) { false }
    travel_to Time.utc(2026, 11, 17, 22)
    task = Rake::Task["scheduled:tick"]
    error = assert_raises(SystemExit) { task.reenable; capture_io { task.invoke } }
    assert_equal 1, error.status
    assert ScheduledTaskRun.find_by(name: "expo_push_receipts")
  ensure
    NotificationEmailService.define_singleton_method(:configured?, original) if original
  end
end

class NotificationsTaskTest
  test "invalid dry-run flags abort before any checkpoint or notification writes" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("scheduled:tick")
    previous = ENV["SCHEDULED_TICK_DRY_RUN"]
    ENV["SCHEDULED_TICK_DRY_RUN"] = "flase"
    %w[scheduled:tick notifications:send_daily_unlocks].each do |name|
      assert_no_difference([ "ScheduledTaskRun.count", "ScheduledNotificationAttempt.count", "Notification.count" ]) do
        assert_raises(ArgumentError) { Rake::Task[name].reenable; Rake::Task[name].invoke }
      end
    end
  ensure
    ENV["SCHEDULED_TICK_DRY_RUN"] = previous
  end
end
