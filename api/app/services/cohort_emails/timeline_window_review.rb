module CohortEmails
  class TimelineWindowReview
    DEFAULT = { "weekdays" => TemplateRules::WEEKDAYS, "start_minute" => 0, "end_minute" => 24 * 60 }.freeze
    REVIEWABLE_WARNING_CODES = %w[date_shift recipient_before_session recipient_at_or_after_session].freeze

    def initialize(cohort, school_zone:, window:)
      @school_zone = TZInfo::Timezone.get(school_zone)
      @window = window.presence || DEFAULT
      @quiet = cohort.quiet_window
    end

    def warnings(target, cutoff, learners, staff_count:, recipient_local:, session_at:)
      return [] unless target

      zones = learners.map { |recipient| zone_for(recipient.enrollment.user.time_zone, recipient_local) }.tally
      zones[@school_zone] = zones.fetch(@school_zone, 0) + staff_count if staff_count.positive?
      zones[@school_zone] = 0 if zones.empty?
      school_tick = first_tick(target, cutoff, @school_zone) if session_at && recipient_local
      zones.sort_by { |zone, _| zone.identifier }.flat_map do |zone, count|
        tick = first_tick(target, cutoff, zone)
        details = { zone: zone.identifier, count: count }
        next [ details.merge(code: "no_eligible_tick") ] unless tick
        next [] unless recipient_local && zone != @school_zone

        school_date = @school_zone.to_local(tick).to_date
        local_date = zone.to_local(tick).to_date
        warnings = []
        if local_date != school_date
          warnings << details.merge(code: "date_shift", school_date: school_date, recipient_date: local_date)
        end
        if school_tick && (tick < session_at) != (school_tick < session_at)
          code = tick < session_at ? "recipient_before_session" : "recipient_at_or_after_session"
          warnings << details.merge(code: code, session_at: session_at, school_send_at: school_tick, recipient_send_at: tick)
        end
        warnings
      end
    end

    def zone_for(zone_id, recipient_local)
      return @school_zone unless recipient_local && zone_id.present?

      TZInfo::Timezone.get(zone_id)
    rescue TZInfo::InvalidTimezoneIdentifier
      @school_zone
    end

    def first_tick(target, cutoff, zone, not_before: nil)
      noon = Time.utc(target.year, target.month, target.day, 12)
      # Two weeks covers a whole weekday and quiet-window cycle plus DST.
      start = [ noon - 2.days, not_before ].compact.max
      first_hour = (start.to_r / 3600).ceil * 3600
      (first_hour..(start + 17.days).to_i).step(3600) do |seconds|
        tick = Time.at(seconds).utc
        local = zone.to_local(tick)
        next if local.to_date < target
        break if cutoff && @school_zone.to_local(tick).to_date > cutoff

        minute = local.hour * 60 + local.min
        next unless @window.fetch("weekdays").include?(TemplateRules::WEEKDAYS[local.to_date.cwday - 1])
        next unless window_minutes.cover?(minute) || spring_gap_slot?(tick, zone, local)
        next if @quiet&.quiet?(tick)

        return tick
      end
      nil
    end

    private

    def window_minutes
      @window_minutes ||= @window.fetch("start_minute")...@window.fetch("end_minute")
    end

    def spring_gap_slot?(tick, zone, local)
      before = zone.period_for_utc(tick - 1.hour).observed_utc_offset
      return false unless local.utc_offset > before

      transition = zone.transitions_up_to(tick + 1.second, tick - 1.hour + 1.second).last
      return false unless transition

      instant = transition.at.to_time
      skipped_start = (instant + before).utc
      skipped_end = (instant + local.utc_offset).utc
      return false unless skipped_start.to_date == local.to_date && skipped_end.to_date == local.to_date

      (skipped_start.hour * 60 + skipped_start.min) <= window_minutes.begin &&
        window_minutes.end <= (skipped_end.hour * 60 + skipped_end.min)
    end
  end
end
