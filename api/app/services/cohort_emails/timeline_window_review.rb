module CohortEmails
  class TimelineWindowReview
    DEFAULT = { "weekdays" => TemplateRules::WEEKDAYS, "start_minute" => 0, "end_minute" => 24 * 60 }.freeze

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
      zones.filter_map do |zone, count|
        tick = first_tick(target, cutoff, zone)
        next({ code: "no_eligible_tick", zone: zone.identifier, count: count }) unless tick
        next unless recipient_local && zone != @school_zone

        school_date = @school_zone.to_local(tick).to_date
        local_date = zone.to_local(tick).to_date
        next if school_date == local_date && (!session_at || tick >= session_at)

        { code: "date_shift", zone: zone.identifier, count: count, school_date: school_date, recipient_date: local_date }
      end.sort_by { |warning| warning.fetch(:zone) }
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
