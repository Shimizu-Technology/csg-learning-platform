module CohortEmails
  class TimelineWindowReview
    REVIEWABLE_WARNING_CODES = %w[date_shift recipient_before_session recipient_at_or_after_session recipient_before_phase recipient_at_or_after_phase].freeze

    delegate :zone_for, :first_tick, to: :@calculator

    def initialize(cohort, school_zone:, window:, identities:, now:)
      @cohort = cohort
      @identities = identities
      @now = now
      @calculator = WindowCalculator.new(school_zone:, window:, quiet_window: cohort.quiet_window)
      @school_zone = @calculator.school_zone
    end

    def before_start_audience(target, cutoff, learners, identity:, recipient_local:)
      return learners unless target && @cohort.start_date && learners.any?(&:pending)

      start_at = @calculator.school_cutoff(@cohort.start_date - 1)
      occurrence = fixed_occurrences[identity]
      plans = deliveries_by_occurrence.fetch(occurrence.id, {}) if occurrence
      prior = prior_entry(occurrence) if plans&.any?
      fits_by_zone = {}
      learners.select do |recipient|
        next true unless recipient.pending

        user = recipient.enrollment.user
        zone = recipient_zone(user, plans&.[](user.id), prior:, recipient_local:)
        fits_by_zone.fetch(zone) do
          fits_by_zone[zone] = pending_window_before_start?(target, cutoff, zone, start_at)
        end
      end
    end

    def projections(target, cutoff, learners, staff_count:, identity:, recipient_local:, session_at:, phase_start:)
      return [ [], [] ] unless target

      occurrence = fixed_occurrences[identity]
      return [ [], [] ] if occurrence&.state == "expired" || occurrence&.resolved_separately?

      zones = learner_zones(learners, occurrence:, target:, recipient_local:).tally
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

    def pending_window_before_start?(target, cutoff, zone, start_at)
      plan = @calculator.plan(target:, cutoff:, zone:)
      first, expires_at = plan.values_at(:next_eligible_at, :resolved_cutoff_at)
      return false unless first && expires_at

      deadline = [ expires_at, start_at ].min
      return false if @now >= deadline || first >= deadline
      return true if first >= @now || @calculator.open_at?(zone, target, @now)

      @calculator.find_tick(zone, target, @now, deadline).present?
    end

    def learner_zones(learners, occurrence:, target:, recipient_local:)
      return [] if learners.empty?

      plans = deliveries_by_occurrence.fetch(occurrence.id, {}) if occurrence
      prior = prior_entry(occurrence) if occurrence
      future = TimelineDates.fixed_planning_at(target) >= @now

      learners.filter_map do |recipient|
        user = recipient.enrollment.user
        delivery = plans&.[](user.id)
        if delivery
          # History cannot be replanned, even when the learner still matches the audience.
          next if delivery.first_attempted_at || delivery.state == "retryable_uncertain"
          next unless ScheduleReconciler::PENDING_DELIVERIES.include?(delivery.state) || ScheduleReconciler.reactivatable?(delivery, future:)
        end

        recipient_zone(user, delivery, prior:, recipient_local:)
      end
    end

    def recipient_zone(user, delivery, prior:, recipient_local:)
      frozen = ScheduleReconciler.frozen_timing(delivery, prior:) if delivery
      zone_for(user.time_zone, recipient_local, frozen:)
    end

    def prior_entry(occurrence)
      entries = occurrence.schedule_revision&.schedule_snapshot&.fetch("entries", [])
      entries&.find { |entry| entry["sequence_entry_key"] == occurrence.sequence_entry_key } || occurrence.message_snapshot.presence
    end

    def fixed_occurrences
      @fixed_occurrences ||= CohortEmailOccurrence.where(school_id: @cohort.school_id, cohort_id: @cohort.id, source_kind: "fixed_schedule")
        .where([ :sequence_entry_key, :template_key ] => @identities).includes(:schedule_revision)
        .index_by { |occurrence| [ occurrence.sequence_entry_key, occurrence.template_key ] }
    end

    def deliveries_by_occurrence
      @deliveries_by_occurrence ||= begin
        enrolled = Enrollment.active(at: @now).where(school_id: @cohort.school_id, cohort_id: @cohort.id).select(:user_id)
        CohortEmailRecipientDelivery.where(school_id: @cohort.school_id, occurrence_id: fixed_occurrences.values.map(&:id),
          recipient_user_id: enrolled, scrubbed: false)
          .select(:occurrence_id, :recipient_user_id, :state, :reason_code, :first_attempted_at, :attempt_number, :ever_ambiguous, :dispatch_timing)
          .group_by(&:occurrence_id).transform_values { |rows| rows.index_by(&:recipient_user_id) }
      end
    end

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
        warnings << details.merge(code: "recipient_#{side}_#{kind}", "#{kind}_at": start_at, school_send_at: school_tick, recipient_send_at: tick)
      end
      warnings
    end
  end
end
