module CohortEmails
  class WindowCalculator
    DEFAULT = { "weekdays" => TemplateRules::WEEKDAYS, "start_minute" => 0, "end_minute" => 24 * 60 }.freeze
    HOUR = 3600

    attr_reader :school_zone

    def initialize(window:, quiet_window:, school_zone: nil)
      @school_zone = TZInfo::Timezone.get(school_zone) if school_zone
      @window = window.presence || DEFAULT
      @minutes = @window.fetch("start_minute")...@window.fetch("end_minute")
      @quiet = quiet_window
    end

    def zone_for(saved_zone, recipient_local, frozen: nil)
      (profile_zone(saved_zone, frozen:) if recipient_local) || school_zone
    end

    def profile_zone(saved_zone, frozen: nil)
      return if frozen&.fetch("school_fallback", false)

      saved_zone = frozen&.fetch("send_zone", nil) || saved_zone
      TZInfo::Timezone.get(saved_zone) if saved_zone.present?
    rescue TZInfo::InvalidTimezoneIdentifier
      nil
    end

    # Event-based callers supply the persisted event instant and any later
    # eligibility floor. Date-based callers supply a resolved school date.
    def plan(target:, cutoff:, zone:, from: nil, event_at: nil, offset_days: 0)
      target ||= zone.to_local(event_at).to_date + offset_days if event_at
      return unless target

      tick = first_tick(target, cutoff, zone, not_before: [ from, event_at ].compact.max)
      expires_at = school_cutoff(cutoff)
      expires_at ||= end_of_date(zone.to_local(tick).to_date, zone) if tick
      {
        next_eligible_at: tick, resolved_cutoff_at: expires_at,
        dispatch_timing: {
          "send_zone" => zone.identifier, "local_target_date" => target.iso8601,
          "local_target_time" => format("%02d:%02d", *@minutes.begin.divmod(60)),
          "first_eligible_utc_at" => tick&.iso8601, "window_rule" => @window
        }
      }
    end

    def first_tick(target, cutoff, zone, not_before: nil)
      find_tick(zone, target, not_before, school_cutoff(cutoff))
    end

    def school_cutoff(date)
      end_of_date(date, school_zone) if date
    end

    # Recheck the live clock before an attempt. Hourly tick alignment applies
    # to scheduling, while the live guard also accepts instants within a slot.
    def self.eligible_at?(delivery, instant:, quiet_window:)
      frozen(delivery, quiet_window) do |calculator, send_zone, target, cutoff, first|
        instant >= first && instant < cutoff && calculator.open_at?(send_zone, target, instant)
      end || false
    end

    def self.next_eligible_tick(delivery, from:, quiet_window:, deadline: nil)
      frozen(delivery, quiet_window) do |calculator, send_zone, target, cutoff, first|
        calculator.find_tick(send_zone, target, [ from, first ].max, [ cutoff, deadline ].compact.min)
      end
    end

    def self.frozen(delivery, quiet_window)
      timing = delivery.dispatch_timing
      send_zone, target, first, window = timing.values_at("send_zone", "local_target_date", "first_eligible_utc_at", "window_rule")
      cutoff = delivery.resolved_cutoff_at
      return unless send_zone && target && first && window && cutoff

      calculator = new(window:, quiet_window:)
      yield calculator, TZInfo::Timezone.get(send_zone), Date.iso8601(target), cutoff, Time.iso8601(first)
    end
    private_class_method :frozen

    def find_tick(zone, target, from, cutoff)
      # Every IANA offset is less than 24 hours ahead of UTC.
      start = [ wall_time(target) - 1.day, from ].compact.max
      # Without explicit validity, project up to two weekly cycles to cover
      # offset changes near the target without holding mail for a season.
      limit = cutoff || start + 16.days
      seconds = (start.to_r / HOUR).ceil * HOUR
      while seconds < limit.to_r
        tick = Time.at(seconds).utc
        return tick if open_at?(zone, target, tick)

        seconds += HOUR
      end
      nil
    end

    def open_at?(zone, target, instant)
      local = zone.to_local(instant.to_time.utc)
      return false if local.to_date < target || !@window.fetch("weekdays").include?(TemplateRules::WEEKDAYS[local.to_date.cwday - 1])

      minute = local.hour * 60 + local.min
      (@minutes.cover?(minute) || spring_gap_slot?(instant, zone, local)) && !@quiet&.quiet?(instant)
    end

    private

    def spring_gap_slot?(instant, zone, local)
      before = zone.period_for_utc(instant - 1.hour).observed_utc_offset
      return false unless local.utc_offset > before

      transition = zone.transitions_up_to(Time.at(instant.to_i + 1).utc, instant - 1.hour).last
      return false unless transition && instant >= transition.at.to_time && instant < transition.at.to_time + 1.hour

      wall = wall_time(local.to_date).to_i
      skipped_start = transition.at.to_i + before
      skipped_end = transition.at.to_i + local.utc_offset
      skipped_start <= wall + @minutes.begin * 60 && wall + @minutes.end * 60 <= skipped_end
    end

    def end_of_date(date, zone)
      midnight = wall_time(date + 1)
      periods = zone.periods_for_local(midnight)
      return midnight - periods.map(&:observed_utc_offset).max if periods.any?

      # Some IANA zones advance their clocks at midnight.
      zone.transitions_up_to(midnight + 2.days, midnight - 2.days).find do |transition|
        before = transition.at.to_i + transition.previous_offset.observed_utc_offset
        after = transition.at.to_i + transition.offset.observed_utc_offset
        before <= midnight.to_i && midnight.to_i < after
      end.at.to_time
    end

    def wall_time(date) = Time.utc(date.year, date.month, date.day)
  end
end
