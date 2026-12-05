require "test_helper"

class CohortEmails::WindowCalculatorTest < ActiveSupport::TestCase
  Calculator = CohortEmails::WindowCalculator
  Chicago = "America/Chicago"
  Guam = "Pacific/Guam"

  test "h5 date line horizon upcoming cohort retry window and DST edges" do
    window = calculator(540, 600, weekdays: %w[monday tuesday friday])
    friday, monday = [ Date.new(2027, 3, 12), Date.new(2027, 3, 15) ]
    assert_equal Time.utc(2027, 3, 12, 15), tick(window, friday)
    assert_equal Time.utc(2027, 3, 15, 14), tick(window, monday)
    assert_equal Time.utc(2027, 3, 11, 23), tick(window, friday, zone: Guam)
    assert_equal Time.utc(2027, 3, 14, 23), tick(window, monday, zone: Guam, from: Time.utc(2027, 3, 13, 5))
    assert_equal Time.utc(2027, 3, 16, 14), tick(window, monday, from: Time.utc(2027, 3, 16, 1))
  end

  test "an exclusive frozen cutoff gates retries and held work" do
    monday = Date.new(2027, 3, 15)
    window = calculator(540, 600)
    explicit = delivery(window.plan(target: monday, cutoff: monday + 2, zone: window.school_zone))
    assert_equal Time.utc(2027, 3, 18, 5), explicit.resolved_cutoff_at
    assert Calculator.eligible_at?(explicit, instant: Time.utc(2027, 3, 15, 14, 30), quiet_window: nil)
    refute Calculator.eligible_at?(explicit, instant: Time.utc(2027, 3, 15, 15), quiet_window: nil)
    refute Calculator.eligible_at?(explicit, instant: explicit.resolved_cutoff_at, quiet_window: nil)
    assert_equal Time.utc(2027, 3, 17, 14), Calculator.next_eligible_tick(explicit, from: Time.utc(2027, 3, 16, 15), quiet_window: nil)
    assert_nil Calculator.next_eligible_tick(explicit, from: explicit.resolved_cutoff_at, quiet_window: nil)

    default = delivery(window.plan(target: monday, cutoff: nil, zone: window.school_zone))
    assert_equal Time.utc(2027, 3, 16, 5), default.resolved_cutoff_at
    assert_nil Calculator.next_eligible_tick(default, from: Time.utc(2027, 3, 15, 15), quiet_window: nil)
    quiet = CohortQuietWindow.new({ "days" => [ 1 ], "start_time" => "08:30", "end_time" => "09:15", "ends_next_day" => false }, Chicago)
    refute Calculator.eligible_at?(explicit, instant: Time.utc(2027, 3, 15, 14), quiet_window: quiet)
    assert_equal Time.utc(2027, 3, 16, 14), Calculator.next_eligible_tick(explicit, from: Time.utc(2027, 3, 15, 14), quiet_window: quiet)
  end

  test "the spring gap gives a wholly skipped window one hour and respects quiet time" do
    sunday = Date.new(2027, 3, 14)
    quiet = CohortQuietWindow.new({ "days" => [ 0 ], "start_time" => "03:00", "end_time" => "03:15", "ends_next_day" => false }, Chicago)
    slot = calculator(120, 180)
    assert_equal Time.utc(2027, 3, 14, 8), tick(slot, sunday)
    frozen = delivery(slot.plan(target: sunday, cutoff: sunday + 1, zone: slot.school_zone))
    assert Calculator.eligible_at?(frozen, instant: Time.utc(2027, 3, 14, 8, 30), quiet_window: nil)
    refute Calculator.eligible_at?(frozen, instant: Time.utc(2027, 3, 14, 9), quiet_window: nil)
    assert_equal Time.utc(2027, 3, 15, 7), Calculator.next_eligible_tick(frozen, from: Time.utc(2027, 3, 14, 8, 1), quiet_window: nil)

    blocked = calculator(120, 180, quiet_window: quiet)
    assert_nil tick(blocked, sunday, cutoff: sunday)
    deferred = blocked.plan(target: sunday, cutoff: nil, zone: blocked.school_zone)
    assert_equal Time.utc(2027, 3, 15, 7), deferred[:next_eligible_at]
    assert_equal Time.utc(2027, 3, 16, 5), deferred[:resolved_cutoff_at]
    assert_equal Time.utc(2027, 3, 14, 9), tick(calculator(120, 300, quiet_window: quiet), sunday)
  end

  test "the fall overlap picks the earlier eligible instant" do
    sunday = Date.new(2027, 11, 7)
    assert_equal Time.utc(2027, 11, 7, 6), tick(calculator(60, 120), sunday)
    assert_equal Time.utc(2027, 11, 7, 8), tick(calculator(90, 1020), sunday)
  end

  test "exclusive cutoffs end at the first midnight when the next date starts twice" do
    date = Date.new(2020, 10, 31)
    havana = "America/Havana"
    window = Calculator.new(school_zone: havana, window: nil, quiet_window: nil)
    first_midnight = Time.utc(2020, 11, 1, 4)

    assert_equal [ -5.hours, -4.hours ], window.school_zone.periods_for_local(Time.utc(2020, 11, 1)).map(&:observed_utc_offset).sort
    assert_equal first_midnight, window.school_cutoff(date)
    assert_nil tick(window, date, zone: havana, from: first_midnight, cutoff: date)

    recipient = calculator(0, 1440)
    planned = delivery(recipient.plan(target: date, cutoff: nil, zone: recipient.profile_zone(havana)))
    assert_equal first_midnight, planned.resolved_cutoff_at
    assert Calculator.eligible_at?(planned, instant: first_midnight - 1.second, quiet_window: nil)
    refute Calculator.eligible_at?(planned, instant: first_midnight, quiet_window: nil)
    assert_nil Calculator.next_eligible_tick(planned, from: first_midnight, quiet_window: nil)
  end

  test "narrow windows keep their width at fractional offsets" do
    target = Date.new(2027, 3, 15)
    assert_nil tick(calculator(540, 555), target, zone: "Asia/Kolkata")
    assert_nil tick(calculator(540, 555), target, zone: "Asia/Kathmandu")
    assert_equal Time.utc(2027, 3, 15, 4), tick(calculator(555, 585), target, zone: "Asia/Kolkata")
    assert_equal Time.utc(2027, 3, 14, 23), tick(calculator(540, 555), target, zone: Guam)
  end

  test "personal starts count local days and require the recorded event instant" do
    window = calculator(540, 600, weekdays: %w[monday tuesday wednesday thursday friday])
    zone = window.zone_for("America/Los_Angeles", true)
    plan = window.plan(target: nil, cutoff: nil, zone:, event_at: Time.utc(2027, 3, 11, 5), offset_days: 3)
    assert_equal "2027-03-13", plan.dig(:dispatch_timing, "local_target_date")
    assert_equal Time.utc(2027, 3, 15, 16), plan[:next_eligible_at]
    assert_equal Time.utc(2027, 3, 12, 17), window.plan(target: nil, cutoff: nil, zone:, event_at: Time.utc(2027, 3, 11, 17, 1))[:next_eligible_at]
  end

  test "blank invalid and staff-only zones use the school zone" do
    window = calculator(540, 600)
    assert_equal Chicago, window.zone_for(nil, true).identifier
    assert_equal Chicago, window.zone_for("Bad/Zone", true).identifier
    assert_equal Chicago, window.zone_for(Guam, false).identifier
    assert_equal Guam, window.zone_for(Guam, true).identifier
  end

  private

  def calculator(start_minute, end_minute, weekdays: CohortEmails::TemplateRules::WEEKDAYS, quiet_window: nil)
    Calculator.new(school_zone: Chicago, quiet_window:,
      window: { "weekdays" => weekdays, "start_minute" => start_minute, "end_minute" => end_minute })
  end

  def tick(window, target, zone: Chicago, from: nil, cutoff: nil)
    window.first_tick(target, cutoff, window.zone_for(zone, true), not_before: from)
  end

  def delivery(plan)
    CohortEmailRecipientDelivery.new(**plan)
  end
end
