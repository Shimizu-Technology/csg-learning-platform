require "test_helper"

class CohortQuietWindowTest < ActiveSupport::TestCase
  test "Friday at noon through Saturday 23:59 uses class time and includes the full end minute" do
    window = quiet
    start_at = Time.utc(2027, 3, 12, 18)
    finish = Time.utc(2027, 3, 14, 6)
    assert_nil window.covering(start_at - 1.second)
    assert_equal(start_at...finish, window.covering(start_at))
    assert window.covering(finish - 1.second)
    assert_nil window.covering(finish)
    assert window.overlaps?(start_at - 30.minutes, start_at + 30.minutes)
    assert_not window.overlaps?(start_at - 30.minutes, start_at)
  end

  test "spring gap rolls a boundary forward and overnight duration follows the zone" do
    window = quiet("days" => [ 6 ], "start_time" => "22:00", "end_time" => "02:30")
    finish = Time.utc(2027, 3, 14, 8)
    assert_equal(Time.utc(2027, 3, 14, 4)...finish, window.covering(finish - 1.second))
    assert_nil window.covering(finish)
  end

  test "fall fold covers both 1:30 occurrences and ends at the later boundary" do
    window = quiet("days" => [ 0 ], "start_time" => "01:15", "end_time" => "01:45", "ends_next_day" => false)
    start_at = Time.utc(2027, 11, 7, 6, 15)
    finish = Time.utc(2027, 11, 7, 7, 46)
    assert_nil window.covering(start_at - 1.second)
    assert_equal(start_at...finish, window.covering(Time.utc(2027, 11, 7, 6, 30)))
    assert_equal(start_at...finish, window.covering(Time.utc(2027, 11, 7, 7, 30)))
    assert_nil window.covering(finish)
  end

  test "a window ending before the fall fold does not include the first repeated hour" do
    window = quiet("days" => [ 0 ], "start_time" => "00:00", "end_time" => "00:59", "ends_next_day" => false)
    finish = Time.utc(2027, 11, 7, 6)
    assert window.quiet?(finish - 1.second)
    assert_not window.quiet?(finish)
  end

  test "overlapping starts extend through the final end" do
    window = quiet("days" => [ 5, 6 ])
    time = Time.utc(2027, 11, 7, 18)
    assert_equal Time.utc(2027, 11, 8, 6), window.covering(time).end
  end

  test "validates settings and prevents a permanently closed week" do
    assert_nil CohortQuietWindow.normalize(nil)
    [ { "days" => [] }, { "days" => [ "5" ] }, { "days" => (0..6).to_a },
      { "end_time" => "24:00" }, { "ends_next_day" => false, "end_time" => "12:00" } ].each do |invalid|
      assert_raises(ArgumentError) { CohortQuietWindow.normalize(CohortQuietWindow::DEFAULT.merge(invalid)) }
    end
  end

  test "requires an hour outside the window so an hourly digest can be released" do
    daily = CohortQuietWindow::DEFAULT.merge("days" => (0..6).to_a, "start_time" => "00:00", "ends_next_day" => false)
    assert_raises(ArgumentError) { CohortQuietWindow.normalize(daily.merge("end_time" => "23:58")) }
    assert_equal "22:59", CohortQuietWindow.normalize(daily.merge("end_time" => "22:59")).fetch("end_time")
  end

  test "long overlap checks find the next occurrence after a spring gap" do
    window = quiet("days" => [ 0 ], "start_time" => "02:30", "end_time" => "02:45", "ends_next_day" => false)
    start_at = Time.utc(2027, 3, 7, 18)
    assert_not window.overlaps?(start_at, Time.utc(2027, 3, 21, 7, 30))
    assert window.overlaps?(start_at, Time.utc(2027, 3, 22, 18))
  end

  private

  def quiet(overrides = {})
    CohortQuietWindow.new(CohortQuietWindow::DEFAULT.merge(overrides), "America/Chicago")
  end
end
