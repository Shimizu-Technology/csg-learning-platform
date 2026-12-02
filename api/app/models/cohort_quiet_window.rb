# Weekly intervals in class time, including the entire end minute.
class CohortQuietWindow
  DEFAULT = { "days" => [ 5 ], "start_time" => "12:00", "end_time" => "23:59", "ends_next_day" => true }.freeze
  DAY = 24 * 60
  CLOCK = /\A(?:[01]\d|2[0-3]):[0-5]\d\z/

  def self.normalize(input)
    return if input.nil?

    unless input.is_a?(Hash) && input.keys.sort == DEFAULT.keys.sort
      raise ArgumentError, "Enter the start days, start time and end time for the quiet window."
    end

    days, start_time, end_time, overnight = input.values_at("days", "start_time", "end_time", "ends_next_day")
    unless days.is_a?(Array) && days.any? && days.all? { |day| (0..6).include?(day) && day.is_a?(Integer) }
      raise ArgumentError, "Choose at least one start day for the quiet window."
    end
    unless [ start_time, end_time ].all? { |value| value.is_a?(String) && CLOCK.match?(value) } && [ true, false ].include?(overnight)
      raise ArgumentError, "Enter valid quiet window times."
    end

    duration = minutes(end_time) - minutes(start_time) + (overnight ? DAY : 0)
    raise ArgumentError, "The end of the quiet window must follow its start." unless duration.positive?

    days = days.uniq.sort
    gaps = days.each_cons(2).map { |a, b| b - a } + [ days.first + 7 - days.last ]
    # At least one hour between windows gives the hourly tick a chance to
    # release a digest regardless of the school's offset from UTC.
    raise ArgumentError, "Leave at least one hour outside the quiet window each week." if gaps.max * DAY - duration - 1 < 60

    input.merge("days" => days)
  end

  def self.minutes(clock)
    hours, minutes = clock.split(":").map(&:to_i)
    hours * 60 + minutes
  end

  attr_reader :settings

  def initialize(settings, zone)
    @settings = settings
    @zone = TZInfo::Timezone.get(zone)
  end

  def quiet?(at)
    intervals(at, days_back: 2, days_ahead: 0).any? { |interval| interval.cover?(at) }
  end

  def covering(at)
    intervals(at, days_back: 8, days_ahead: 8).find { |interval| interval.cover?(at) }
  end

  def overlaps?(start_at, end_at)
    return false unless end_at > start_at

    days = (@zone.to_local(end_at).to_date - @zone.to_local(start_at).to_date).to_i
    intervals(start_at, days_back: 2, days_ahead: days).any? do |interval|
      interval.begin < end_at && start_at < interval.end
    end
  end

  def elapsed_open_time(start_at, end_at)
    days = (@zone.to_local(end_at).to_date - @zone.to_local(start_at).to_date).to_i
    quiet_seconds = intervals(start_at, days_back: 2, days_ahead: days).sum do |interval|
      [ 0, [ interval.end, end_at ].min - [ interval.begin, start_at ].max ].max
    end
    end_at - start_at - quiet_seconds
  end

  private

  def intervals(at, days_back:, days_ahead:)
    date = @zone.to_local(at).to_date
    ((date - days_back)..(date + days_ahead)).each_with_object([]) do |day, merged|
      next unless @settings.fetch("days").include?(day.wday)

      start_at = boundary(day, @settings.fetch("start_time"), :first)
      end_day = day + (@settings.fetch("ends_next_day") ? 1 : 0)
      end_at = boundary(end_day, @settings.fetch("end_time"), :last, include_minute: true)
      next unless start_at < end_at

      previous = merged.last
      if previous && start_at <= previous.end
        merged[-1] = previous.begin...[ previous.end, end_at ].max
      else
        merged << (start_at...end_at)
      end
    end
  end

  def boundary(day, clock, occurrence, include_minute: false)
    hour, minute = clock.split(":").map(&:to_i)
    wall = Time.utc(day.year, day.month, day.day, hour, minute)
    periods = @zone.periods_for_local(wall)
    # A skipped wall time resolves to the instant the clock jumps forward.
    if periods.empty?
      return @zone.transitions_up_to(wall + 2.days, wall - 2.days).find do |transition|
        instant = transition.at.to_i
        before = instant + transition.previous_offset.observed_utc_offset
        after = instant + transition.offset.observed_utc_offset
        before <= wall.to_i && wall.to_i < after
      end.at.to_time
    end

    instant = periods.map { |period| wall - period.observed_utc_offset }.sort.public_send(occurrence)
    include_minute ? instant + 1.minute : instant
  end
end
