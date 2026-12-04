require "test_helper"

class CohortEmails::TimelineDatesTest < ActiveSupport::TestCase
  setup do
    @dates = CohortEmails::TimelineDates.new(Cohort.new(start_date: Date.new(2027, 3, 15), end_date: Date.new(2027, 3, 20)),
      "live" => { start_date: Date.new(2027, 3, 17), end_date: Date.new(2027, 3, 31) })
  end

  test "calendar offsets use the resolved cohort or phase date and allow zero" do
    assert_equal Date.new(2027, 3, 12), @dates.resolve("kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => -3)
    assert_equal Date.new(2027, 3, 20), @dates.resolve("kind" => "date_offset", "anchor" => "cohort_end", "offset_days" => 0)
    assert_equal Date.new(2027, 4, 2), @dates.resolve("kind" => "date_offset", "anchor" => "phase_end", "phase_key" => "live", "offset_days" => 2)
  end

  test "weekday rules are strict and phase weeks are seven day blocks from the start" do
    assert_equal Date.new(2027, 3, 8), @dates.resolve("kind" => "previous_weekday", "anchor" => "cohort_start", "weekday" => "monday")
    assert_equal Date.new(2027, 3, 22), @dates.resolve("kind" => "next_weekday", "anchor" => "cohort_start", "weekday" => "monday")
    assert_equal Date.new(2027, 3, 29), @dates.resolve("kind" => "phase_weekday", "phase_key" => "live", "week" => 2, "weekday" => "monday")
    assert_equal Date.new(2027, 3, 30), @dates.resolve("kind" => "phase_week_end", "phase_key" => "live", "week" => 2)
  end

  test "missing anchors are unresolved" do
    assert_nil @dates.resolve("kind" => "date_offset", "anchor" => "phase_end", "phase_key" => "absent", "offset_days" => 1)
  end
end
