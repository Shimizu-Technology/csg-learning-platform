require "test_helper"
require "open3"
require "fugit"

class SchoolTimeTest < ActiveSupport::TestCase
  test "defaults to Guam and validates the boot configuration" do
    assert_equal "Pacific/Guam", SchoolTime.configure("Pacific/Guam")[:time_zone]
    assert_equal "ChST", SchoolTime.configure("Pacific/Guam")[:time_zone_label]
    previous = ENV["SCHOOL_TIME_ZONE"]
    begin
      [ nil, "" ].each do |value|
        ENV["SCHOOL_TIME_ZONE"] = value
        assert_equal "Pacific/Guam", SchoolTime.configure[:time_zone]
      end
    ensure
      ENV["SCHOOL_TIME_ZONE"] = previous
    end
    error = assert_raises(ArgumentError) { SchoolTime.configure("Mars/Olympus") }
    assert_match "Invalid SCHOOL_TIME_ZONE", error.message
  end

  test "another environment zone drives calendar boundaries and model defaults at boot" do
    script = <<~RUBY
      require_relative "config/environment"
      require "fugit"
      abort "LearningCalendar zone should be New York" unless LearningCalendar::TIMEZONE == "America/New_York"
      abort "School date should be April 5 before local midnight" unless LearningCalendar.today(at: Time.utc(2026, 4, 6, 3, 59)) == Date.new(2026, 4, 5)
      abort "School date should be April 6 after local midnight" unless LearningCalendar.today(at: Time.utc(2026, 4, 6, 4)) == Date.new(2026, 4, 6)
      hour = OfficeHour.new(starts_at: "2026-04-06T18:00:00-04:00", ends_at: "2026-04-06T19:00:00-04:00")
      abort "New office hours should default to New York" unless hour.timezone == "America/New_York"
      abort "Recurring office hour should remain at 18:00 local time" unless hour.upcoming_occurrences(from: Time.utc(2026, 4, 6)).first[:starts_at].in_time_zone(hour.timezone).hour == 18
      abort "New meeting config should default to New York" unless PrivateMeetingConfig.new.timezone == "America/New_York"
      config = YAML.safe_load(ERB.new(Rails.root.join("config/recurring.yml").read).result)
      cron = Fugit.parse(config.dig("production", "scheduled_tick", "schedule"))
      abort "Hourly registry should run in either school zone" unless cron.next_time(Time.utc(2026, 4, 6)).utc == Time.utc(2026, 4, 6, 1)
      abort "Daily unlock hour should default to 7" unless ScheduledTick::TASKS.find { |task| task.name == "daily_unlocks" }.daily_hour == 7
    RUBY
    output, status = Open3.capture2e({ "SCHOOL_TIME_ZONE" => "America/New_York" }, "bundle", "exec", "ruby", "-e", script, chdir: Rails.root)
    assert status.success?, output
  end

  test "invalid environment zone fails at application boot" do
    output, status = Open3.capture2e({ "SCHOOL_TIME_ZONE" => "Mars/Olympus" }, "bundle", "exec", "ruby", "-e", 'require_relative "config/environment"', chdir: Rails.root)
    assert_not status.success?
    assert_match "Invalid SCHOOL_TIME_ZONE", output
  end

  test "recipient time comes first across both 2027 Central time transitions" do
    csg_zone = SchoolTime.configure.fetch(:time_zone)
    recipient = User.new(time_zone: csg_zone, time_zone_source: "manual")
    cases = {
      Time.utc(2027, 3, 14, 7, 59) => "Sun 5:59 PM your time · Sun 1:59 AM class time (CT)",
      Time.utc(2027, 3, 14, 8) => "Sun 6:00 PM your time · Sun 3:00 AM class time (CT)",
      Time.utc(2027, 11, 7, 6, 59) => "Sun 4:59 PM your time · Sun 1:59 AM class time (CT)",
      Time.utc(2027, 11, 7, 7) => "Sun 5:00 PM your time · Sun 1:00 AM class time (CT)"
    }
    cases.each do |instant, expected|
      assert_equal expected, SchoolTime.format_for_viewer(instant, recipient: recipient, class_zone: "America/Chicago", pattern: "%a %-I:%M %p")
    end

    instant = Time.utc(2027, 11, 7, 22)
    legacy = SchoolTime.format_for_viewer(instant, recipient: nil, class_zone: csg_zone, legacy_label: true)
    assert_equal "Nov 8 at 8:00 AM ChST", legacy
    assert_equal legacy, SchoolTime.format_for_viewer(instant, recipient: recipient, class_zone: csg_zone, legacy_label: true)
    recipient.time_zone = "America/Chicago"
    assert_equal "Nov 7 at 4:00 PM your time · Nov 8 at 8:00 AM class time (ChST)",
      SchoolTime.format_for_viewer(instant, recipient: recipient, class_zone: csg_zone, legacy_label: true)
  end

  test "recurring YAML evaluates the configured school zone" do
    config = YAML.safe_load(ERB.new(Rails.root.join("config/recurring.yml").read).result)
    cron = Fugit.parse(config.dig("production", "scheduled_tick", "schedule"))
    assert cron
    assert_equal Time.utc(2026, 4, 6, 1), cron.next_time(Time.utc(2026, 4, 6)).utc
  end
end
