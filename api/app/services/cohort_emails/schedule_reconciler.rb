module CohortEmails
  class ScheduleReconciler
    LOCK = "FOR NO KEY UPDATE"
    OPEN_OCCURRENCES = %w[planned active review_required].freeze
    UNSTARTED = %w[planned held review_required].freeze
    REACTIVATABLE = %w[school_disabled schedule_entry_removed].freeze
    REVIEW_REASONS = %w[reapproval_required signer_needs_reassignment no_eligible_tick schedule_entry_invalid].freeze
    TIMING_INPUTS = %w[target_date cutoff_date school_time_zone send_window quiet_window].freeze
    RESET_FANOUT = { initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: nil, staff_fanout_completed_at: nil }.freeze
    TRIGGER_KINDS = { "first_enrollment" => "first_enrollment", "certificate_issued" => "certificate_issued",
      "purchase_fulfillment" => "purchase_fulfilled", "first_course_open" => "first_course_open" }.freeze

    def initialize(revision, actor:)
      @revision, @actor = revision, actor
      @cohort = revision.cohort
      @now = revision.approved_at
      @entries_by_revision = {}
      @entries = entries(revision)
      @attention = []
      @resolutions = {}
    end

    def call
      # The caller holds the cohort and revision fences. Lock all occurrences
      # before taking any delivery lock, then reconcile attention last.
      occurrences = occurrence_scope.order(:id).lock(LOCK).includes(:schedule_revision).to_a
      plans = occurrences.filter_map { |occurrence| reconcile_occurrence(occurrence) }.index_by { |plan| plan.fetch(:occurrence).id }
      deliveries = CohortEmailRecipientDelivery.where(school_id: @cohort.school_id, occurrence_id: plans.keys, scrubbed: false)
        .where(state: UNSTARTED + %w[cancelled retryable_uncertain]).order(:id).lock(LOCK).to_a
      @recipient_ids = deliveries.filter_map(&:recipient_user_id).uniq
      deliveries.each do |delivery|
          reconcile_delivery(delivery, plans.fetch(delivery.occurrence_id))
        end
      reconcile_attention
    end

    private

    def occurrence_scope
      scope = CohortEmailOccurrence.where(school_id: @cohort.school_id, cohort_id: @cohort.id,
        source_kind: %w[fixed_schedule event_trigger])
      deliveries = CohortEmailRecipientDelivery.where(school_id: @cohort.school_id, scrubbed: false)
      pending = deliveries.where(state: UNSTARTED, first_attempted_at: nil).or(deliveries.where(state: "retryable_uncertain"))
      scope.where(state: OPEN_OCCURRENCES + %w[cancelled]).or(scope.where(state: "completed", id: pending.select(:occurrence_id)))
    end

    def entries(revision)
      return {} unless revision

      @entries_by_revision[revision.id] ||= revision.schedule_snapshot.fetch("entries", []).index_by { |entry| entry["sequence_entry_key"] }
    end

    def reconcile_occurrence(occurrence)
      entry = @entries[occurrence.sequence_entry_key]
      prior = entries(occurrence.schedule_revision)[occurrence.sequence_entry_key]
      plan = { occurrence:, prior:, entry: }
      if entry.nil? || entry.fetch("template_key") != occurrence.template_key || entry.dig("rules", "trigger", "kind") == "manual"
        return stop_occurrence(plan, "cancelled", "schedule_entry_removed")
      end

      event = trigger_event(occurrence, entry)
      target = Date.iso8601(entry["target_date"]) if entry["target_date"]
      fixed = TimelineDates::FIXED.include?(entry.dig("rules", "trigger", "kind"))
      if fixed != (occurrence.source_kind == "fixed_schedule") || (!fixed && !event) || (fixed && !target)
        return stop_occurrence(plan, "review_required", "schedule_entry_invalid")
      end

      school_zone = ActiveSupport::TimeZone[entry.fetch("school_time_zone")]
      cutoff_date = Date.iso8601(entry["cutoff_date"]) if entry["cutoff_date"]
      cutoff = end_of_date(cutoff_date, school_zone) if cutoff_date
      scheduled_at = target ? Time.utc(target.year, target.month, target.day) - 14.hours : event.occurred_at
      reopening = occurrence.state.in?(%w[cancelled review_required])
      changed = prior&.fetch("material_digest", nil) != entry["material_digest"]
      unless changed || reopening
        occurrence.update!(schedule_revision: @revision, activation_version: @revision.activation_version)
        return
      end
      if cutoff && cutoff <= @now
        return stop_occurrence(plan.merge(cutoff:), "expired", "cutoff_expired")
      end
      return if occurrence.state == "cancelled" && !fixed

      timing_changed = prior.nil? || prior.slice(*TIMING_INPUTS) != entry.slice(*TIMING_INPUTS) ||
        prior.dig("rules", "trigger") != entry.dig("rules", "trigger") ||
        recipient_local?(prior) != recipient_local?(entry)
      future = scheduled_at >= @now
      occurrence.assign_attributes(schedule_revision: @revision, template_version_id: entry.fetch("template_version_id"),
        activation_version: @revision.activation_version, anchor_date: target, scheduled_at:, expires_at: cutoff, message_snapshot: entry)
      occurrence.state = "planned" if reopening || (occurrence.state == "completed" && future)
      occurrence.assign_attributes(RESET_FANOUT) if future
      occurrence.save!
      resolve_review(occurrence:, code: "reapproved")

      plan.merge(target:, cutoff_date:, cutoff:, event:, timing_changed: timing_changed || reopening, future:,
        window: TimelineWindowReview.new(@cohort, school_zone: school_zone.tzinfo.identifier, window: entry.fetch("send_window")))
    end

    def stop_occurrence(plan, state, reason)
      occurrence, prior = plan.values_at(:occurrence, :prior)
      return if occurrence.state == "cancelled"

      occurrence.assign_attributes(state:)
      occurrence.expires_at = plan[:cutoff] if plan[:cutoff]
      occurrence.save! if occurrence.changed?
      resolve_review(occurrence:, code: "no_longer_applicable") if state.in?(%w[cancelled expired])
      if state == "review_required" || (state == "expired" && required?(plan[:entry] || prior))
        reason_code = state == "review_required" ? "reapproval_required" : "required_mail_at_cutoff"
        @attention << { occurrence:, reason_code: }
      end
      plan.merge(state:, reason:)
    end

    def trigger_event(occurrence, entry)
      return if occurrence.source_kind == "fixed_schedule"

      trigger = entry.fetch("rules").fetch("trigger")
      kind = TRIGGER_KINDS[trigger["kind"] == "personal_start" ? trigger["event"] : trigger["kind"]]
      prefix = "entry:#{occurrence.sequence_entry_key}:trigger:"
      return unless kind && occurrence.occurrence_key.start_with?(prefix)

      id = occurrence.occurrence_key.delete_prefix(prefix)
      return unless id.match?(/\A[1-9]\d*\z/)

      CohortEmailTriggerEvent.find_by(id:, school_id: @cohort.school_id, cohort_id: @cohort.id, kind:, scrubbed: false)
    end

    def reconcile_delivery(delivery, plan)
      if delivery.state == "retryable_uncertain"
        quarantine(delivery, plan)
        return
      end
      return if delivery.first_attempted_at
      if delivery.state == "cancelled"
        return unless plan[:future] && REACTIVATABLE.include?(delivery.reason_code)
      end

      attributes = { queue_lease_token: nil, queue_lease_expires_at: nil, replay_body: nil }
      if plan[:state]
        attributes.merge!(state: plan.fetch(:state), reason_code: plan.fetch(:reason), next_eligible_at: nil)
        attributes[:resolved_cutoff_at] = plan[:cutoff] if plan[:cutoff]
      else
        if plan.fetch(:timing_changed) || delivery.reason_code == "no_eligible_tick"
          attributes.merge!(revised_timing(delivery, plan))
        end
        if !attributes.key?(:state) && (delivery.state == "cancelled" || REVIEW_REASONS.include?(delivery.reason_code))
          attributes.merge!(state: "planned", reason_code: nil)
        end
      end
      delivery.assign_attributes(attributes)
      delivery.save! if delivery.changed?
      update_delivery_attention(delivery, plan)
    end

    def revised_timing(delivery, plan)
      entry, prior, target, event, cutoff_date, cutoff, window = plan.values_at(:entry, :prior, :target, :event, :cutoff_date, :cutoff, :window)
      frozen_zone = delivery.dispatch_timing["send_zone"] if prior.nil? || recipient_local?(prior)
      zone = window.zone_for(frozen_zone || learner_zone(delivery), recipient_local?(entry))
      if event
        offset = entry.dig("rules", "trigger", "offset_days") || 0
        target = zone.to_local(event.occurred_at).to_date + offset
      end
      nominal = window.first_tick(target, cutoff_date, zone, not_before: event&.occurred_at)
      cutoff ||= end_of_date(zone.to_local(nominal).to_date, ActiveSupport::TimeZone[zone.identifier]) if nominal
      next_tick = nominal
      if nominal && nominal < @now
        next_tick = window.first_tick(target, cutoff_date, zone, not_before: @now) if cutoff > @now
      end
      start_minute = entry.fetch("send_window").fetch("start_minute", 0)
      timing = { send_zone: zone.identifier, local_target_date: target, local_target_time: format("%02d:%02d", *start_minute.divmod(60)),
        first_eligible_utc_at: nominal, window_rule: entry.fetch("send_window").presence || TimelineWindowReview::DEFAULT }
      if cutoff && (cutoff <= @now || (nominal && (!next_tick || next_tick >= cutoff)))
        return { dispatch_timing: timing, next_eligible_at: nil, resolved_cutoff_at: cutoff, state: "expired", reason_code: "cutoff_expired" }
      end
      { dispatch_timing: timing, next_eligible_at: next_tick, resolved_cutoff_at: cutoff }.tap do |attributes|
        attributes.merge!(state: "review_required", reason_code: "no_eligible_tick") unless next_tick
      end
    end

    def learner_zone(delivery)
      return unless delivery.recipient_user_id

      learner_zones[delivery.recipient_user_id]
    end

    def learner_zones
      @learner_zones ||= Enrollment.where(cohort_id: @cohort.id, school_id: @cohort.school_id).joins(:user)
        .pluck(:user_id, "users.time_zone").to_h
    end

    def end_of_date(date, zone)
      following = date + 1
      zone.local(following.year, following.month, following.day).utc
    end

    def recipient_local?(entry)
      entry.dig("rules", "recipient_local_send_window") && entry.dig("rules", "audience", "students")
    end

    def quarantine(delivery, plan)
      prior, entry, occurrence = plan.values_at(:prior, :entry, :occurrence)
      unchanged_copy = prior && entry && (prior["material_digest"] == entry["material_digest"] ||
        (prior["message_digest"].present? && prior["message_digest"] == entry["message_digest"]))
      return if !plan[:state] && unchanged_copy

      delivery.update!(state: "uncertain", reason_code: "reapproval_after_ambiguous_attempt", settled_at: @now,
        replay_body: nil, queue_lease_token: nil, queue_lease_expires_at: nil)
      if required?(prior, delivery.variant_key) && !excluded?(delivery)
        @attention << { occurrence:, recipient_delivery_id: delivery.id, reason_code: "required_mail_uncertain" }
      end
    end

    def required?(entry, variant_key = nil)
      rules = entry&.fetch("rules")
      variant = rules&.fetch("variants", [])&.find { |item| item["key"] == variant_key }
      (variant || rules)&.fetch("category") == "required_logistics"
    end

    def update_delivery_attention(delivery, plan)
      occurrence = plan.fetch(:occurrence)
      if delivery.state.in?(%w[planned held cancelled])
        resolve_review(occurrence:, delivery:, code: delivery.state == "cancelled" ? "no_longer_applicable" : "reapproved")
      elsif delivery.state.in?(%w[review_required expired]) && required?(plan[:entry] || plan[:prior]) && !excluded?(delivery)
        resolve_review(occurrence:, delivery:, code: "no_longer_applicable") if delivery.state == "expired"
        reason_code = delivery.state == "expired" ? "required_mail_at_cutoff" : "reapproval_required"
        @attention << { occurrence:, recipient_delivery_id: delivery.id, reason_code: }
      end
    end

    def excluded?(delivery)
      @excluded_ids ||= DataDeletionRequest.excluding_from_grade_exports.where(user_id: @recipient_ids).distinct.pluck(:user_id).to_set
      @excluded_ids.include?(delivery.recipient_user_id)
    end

    def resolve_review(occurrence:, code:, delivery: nil)
      @resolutions[[ occurrence.id, delivery&.id ]] = code
    end

    def reconcile_attention
      occurrence_ids = @resolutions.keys.map(&:first).uniq
      scope = CohortEmailAttentionItem.open.where(school_id: @cohort.school_id, cohort_id: @cohort.id,
        reason_code: %w[reapproval_required signer_needs_reassignment])
      cohort_review = scope.where(reason_code: "reapproval_required", occurrence_id: nil, recipient_delivery_id: nil)
      scope.where(occurrence_id: occurrence_ids).or(cohort_review).order(:id).lock(LOCK).each do |item|
        code = item.occurrence_id ? @resolutions[[ item.occurrence_id, item.recipient_delivery_id ]] : "reapproved"
        item.update!(resolved_at: @now, resolved_by: @actor, resolution_code: code) if code
      end
      @attention.each do |issue|
        occurrence = issue.fetch(:occurrence)
        delivery_id = issue[:recipient_delivery_id]
        reason = issue.fetch(:reason_code)
        target = delivery_id ? "delivery:#{delivery_id}" : "occurrence:#{occurrence.id}"
        CohortEmailAttentionItem.create_or_find_open!(cohort: @cohort, dedupe_key: "#{reason}:#{target}", reason_code: reason,
          schedule_revision_id: @revision.id, occurrence_id: occurrence.id, recipient_delivery_id: delivery_id)
      end
    end
  end
end
