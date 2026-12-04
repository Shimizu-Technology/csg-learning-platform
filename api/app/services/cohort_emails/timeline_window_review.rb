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

      zones = learners.map { |recipient| zone_for(recipient, recipient_local) }.tally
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

    private

    def zone_for(recipient, recipient_local)
      id = recipient.enrollment.user.time_zone
      return @school_zone unless recipient_local && id.present?

      TZInfo::Timezone.get(id)
    rescue TZInfo::InvalidTimezoneIdentifier
      @school_zone
    end

    def first_tick(target, cutoff, zone)
      noon = Time.utc(target.year, target.month, target.day, 12)
      # Search actual UTC ticks starting before the earliest possible local
      # target. Two weeks covers a whole weekday and quiet-window cycle plus DST.
      ((noon - 2.days).to_i..(noon + 15.days).to_i).step(3600) do |seconds|
        tick = Time.at(seconds).utc
        local = zone.to_local(tick)
        next if local.to_date < target
        break if cutoff && @school_zone.to_local(tick).to_date > cutoff

        minute = local.hour * 60 + local.min
        next unless @window.fetch("weekdays").include?(TemplateRules::WEEKDAYS[local.to_date.cwday - 1])
        next unless (@window.fetch("start_minute")...@window.fetch("end_minute")).cover?(minute)
        next if @quiet&.quiet?(tick)

        return tick
      end
      nil
    end
  end
end
