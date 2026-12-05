module CohortEmails
  class TimelineWindowReview
    DEFAULT = WindowCalculator::DEFAULT
    REVIEWABLE_WARNING_CODES = %w[date_shift recipient_before_session recipient_at_or_after_session recipient_before_phase recipient_at_or_after_phase no_eligible_tick].freeze

    delegate :zone_for, :first_tick, to: :@calculator

    def initialize(cohort, school_zone:, window:)
      @calculator = WindowCalculator.new(school_zone:, window:, quiet_window: cohort.quiet_window)
      @school_zone = @calculator.school_zone
    end

    def projections(target, cutoff, learners, staff_count:, recipient_local:, session_at:, phase_start:)
      return [ [], [] ] unless target

      zones = learners.map { |recipient| zone_for(recipient.enrollment.user.time_zone, recipient_local) }.tally
      zones[@school_zone] = zones.fetch(@school_zone, 0) + staff_count if staff_count.positive?
      zones[@school_zone] = 0 if zones.empty?
      school_tick = first_tick(target, cutoff, @school_zone)
      warnings = []
      groups = zones.sort_by { |zone, _| zone.identifier }.map do |zone, count|
        plan = @calculator.plan(target:, cutoff:, zone:)
        tick = plan.fetch(:next_eligible_at)
        details = { zone: zone.identifier, count: count }
        if !tick
          warnings << details.merge(code: "no_eligible_tick")
        elsif recipient_local && zone.identifier != @school_zone.identifier
          warnings.concat(zone_warnings(details, tick:, school_tick:, target:, zone:, session_at:, phase_start:))
        end
        details.merge(send_at: tick, cutoff_at: plan.fetch(:resolved_cutoff_at))
      end
      [ groups, warnings ]
    end

    private

    def zone_warnings(details, tick:, school_tick:, target:, zone:, session_at:, phase_start:)
      school_date = @school_zone.to_local(tick).to_date
      local_date = zone.to_local(tick).to_date
      warnings = []
      if local_date != school_date || (school_date != target && school_tick && school_date != @school_zone.to_local(school_tick).to_date)
        warnings << details.merge(code: "date_shift", school_date:, recipient_date: local_date)
      end

      phase_at = phase_start&.in_time_zone(@school_zone.identifier)&.utc
      { session: session_at, phase: phase_at }.each do |kind, start_at|
        next unless start_at && school_tick && (tick < start_at) != (school_tick < start_at)

        side = tick < start_at ? "before" : "at_or_after"
        warnings << details.merge(code: "recipient_#{side}_#{kind}", session_at: start_at, school_send_at: school_tick, recipient_send_at: tick)
      end
      warnings
    end
  end
end
