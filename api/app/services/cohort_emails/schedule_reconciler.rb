module CohortEmails
  class ScheduleReconciler
    LOCK = "FOR NO KEY UPDATE"
    OPEN_OCCURRENCES = %w[planned active review_required].freeze
    PENDING_DELIVERIES = %w[planned held review_required retryable_uncertain].freeze
    CLEAR_RETRY = { replay_body: nil, next_eligible_at: nil, queue_lease_token: nil, queue_lease_expires_at: nil,
      attempt_token: nil, attempt_lease_expires_at: nil }.freeze
    REACTIVATABLE = %w[school_disabled cohort_archived schedule_entry_removed].freeze
    REVIEW_REASONS = %w[reapproval_required signer_needs_reassignment no_eligible_tick schedule_entry_invalid missing_required_field
      progress_unavailable].freeze
    TIMING_INPUTS = %w[target_date cutoff_date school_time_zone send_window quiet_window].freeze
    RESET_FANOUT = { initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: nil, staff_fanout_completed_at: nil }.freeze

    def self.recipient_local?(entry)
      entry.dig("rules", "recipient_local_send_window") && entry.dig("rules", "audience", "students")
    end

    def self.frozen_timing(delivery, prior:)
      delivery.dispatch_timing if prior.nil? || recipient_local?(prior)
    end

    def self.ambiguous_attempt?(delivery)
      delivery.ever_ambiguous? || delivery.state == "retryable_uncertain"
    end

    def self.attempted?(delivery)
      delivery.first_attempted_at.present? || delivery.attempt_number.positive? || ambiguous_attempt?(delivery)
    end

    def self.reactivatable?(delivery, future:)
      delivery.state == "cancelled" && future && !attempted?(delivery) && REACTIVATABLE.include?(delivery.reason_code)
    end

    def initialize(revision, actor:, locked_users: nil, locked_memberships: nil, locked_user_ids: nil, clock: -> { Time.current })
      @revision, @actor = revision, actor
      @locked_users = locked_users
      @locked_memberships = locked_memberships
      @locked_user_ids = locked_user_ids
      @clock = clock
      @cohort = revision.cohort
      @now = revision.approved_at
      @entries_by_revision = {}
      @entries = entries(revision)
      @attention = []
      @resolutions = {}
      @private_delivery_ids = Set.new
    end

    def call
      # The caller holds the cohort and revision fences. Lock all occurrences
      # before taking any delivery lock, then reconcile attention last.
      occurrences = occurrence_scope.order(:id).lock(LOCK).includes(:schedule_revision).to_a
      @progress_held = progress_holds(occurrences)
      @signer_review_occurrence_ids, @cutoff_only_signer_review_occurrence_ids, @signer_held_delivery_occurrence_ids =
        signer_review_occurrences(occurrences)
      trigger_ids = occurrences.to_h { |occurrence| [ occurrence.id, trigger_event_id(occurrence) ] }
      events = CohortEmailTriggerEvent.where(school_id: @cohort.school_id, cohort_id: @cohort.id, id: trigger_ids.values.compact).index_by(&:id)
      plans = occurrences.filter_map do |occurrence|
        plan = reconcile_occurrence(occurrence, events[trigger_ids.fetch(occurrence.id)])
        unchanged_signer_review_plan(occurrence, plan)
      end.index_by { |plan| plan.fetch(:occurrence).id }
      deliveries = CohortEmailRecipientDelivery.where(school_id: @cohort.school_id, occurrence_id: plans.keys, scrubbed: false)
        .where(state: PENDING_DELIVERIES + %w[cancelled]).order(:id).lock(LOCK).to_a
      @recipient_ids = deliveries.filter_map(&:recipient_user_id).uniq
      verify_locked_signer_recipients!(deliveries)
      deliveries.each do |delivery|
        reconcile_delivery(delivery, plans.fetch(delivery.occurrence_id))
      end
      reconcile_attention
    end

    private

    def occurrence_scope
      scope = DueWorkSelector.scheduled_occurrences(CohortEmailOccurrence.where(school_id: @cohort.school_id, cohort_id: @cohort.id))
      deliveries = CohortEmailRecipientDelivery.where(school_id: @cohort.school_id, scrubbed: false)
      pending = deliveries.where(state: PENDING_DELIVERIES)
      scope.where(state: OPEN_OCCURRENCES + %w[cancelled])
        .or(scope.where(state: "completed", id: pending.select(:occurrence_id)))
        .or(scope.where(state: "expired", id: pending.where.not(first_attempted_at: nil).select(:occurrence_id)))
    end

    def entries(revision)
      return {} unless revision

      @entries_by_revision[revision.id] ||= revision.schedule_snapshot.fetch("entries", []).index_by { |entry| entry["sequence_entry_key"] }
    end

    def reconcile_occurrence(occurrence, event)
      return if occurrence.resolved_separately?

      entry = @entries[occurrence.sequence_entry_key]
      prior = entries(occurrence.schedule_revision)[occurrence.sequence_entry_key] || occurrence.message_snapshot.presence
      plan = { occurrence:, prior:, entry: }
      if event&.scrubbed?
        return stop_occurrence(plan, "cancelled", "not_eligible_for_email")
      end
      if occurrence.state == "expired"
        return plan.merge(state: "expired", reason: "cutoff_expired", already_expired: true)
      end
      return reconcile_manual(plan) if occurrence.source_kind == "manual"
      if entry.nil? || entry.fetch("template_key") != occurrence.template_key || entry.dig("rules", "trigger", "kind") == "manual"
        return stop_occurrence(plan, "cancelled", "schedule_entry_removed")
      end

      reopening = occurrence.state.in?(%w[cancelled review_required])
      signer_held = @signer_held_delivery_occurrence_ids.include?(occurrence.id)
      changed = prior&.fetch("material_digest", nil) != entry["material_digest"]
      unless changed || reopening
        occurrence.update!(schedule_revision: @revision, activation_version: @revision.activation_version)
        return progress_retry_plan(plan) unless signer_held

        # Unchanged copy with signer-held rows: replan only those rows and
        # keep the occurrence, its fan-out and every other row (including
        # the progress retry) as they are.
        return signer_targeted_plan(plan, event)
      end

      target = Date.iso8601(entry["target_date"]) if entry["target_date"]
      fixed = TimelineDates::FIXED.include?(entry.dig("rules", "trigger", "kind"))
      if fixed != (occurrence.source_kind == "fixed_schedule") || (!fixed && !matches_trigger?(event, entry)) || (fixed && !target)
        return stop_occurrence(plan, "review_required", "schedule_entry_invalid")
      end

      window = WindowCalculator.new(school_zone: entry.fetch("school_time_zone"), window: entry.fetch("send_window"),
        quiet_window: @cohort.quiet_window)
      cutoff_date = Date.iso8601(entry["cutoff_date"]) if entry["cutoff_date"]
      cutoff = window.school_cutoff(cutoff_date)
      scheduled_at = target ? TimelineDates.fixed_planning_at(target) : event.occurred_at
      if cutoff && cutoff <= @now
        return stop_occurrence(plan.merge(cutoff:), "expired", "cutoff_expired")
      end
      return stop_occurrence(plan, "cancelled", "schedule_entry_removed") if occurrence.state == "cancelled" && !fixed

      timing_changed = prior.nil? || prior.slice(*TIMING_INPUTS) != entry.slice(*TIMING_INPUTS) ||
        prior.dig("rules", "trigger") != entry.dig("rules", "trigger") ||
        self.class.recipient_local?(prior) != self.class.recipient_local?(entry)
      future = scheduled_at >= @now
      occurrence.assign_attributes(schedule_revision: @revision, template_version_id: entry.fetch("template_version_id"),
        activation_version: @revision.activation_version, anchor_date: target, scheduled_at:, expires_at: cutoff, message_snapshot: entry)
      occurrence.state = "planned" if reopening || (occurrence.state == "completed" && future)
      occurrence.assign_attributes(RESET_FANOUT) if future
      occurrence.save!
      resolve_review(occurrence:, code: "reapproved")

      plan.merge(target:, cutoff_date:, cutoff:, event:, timing_changed: timing_changed || reopening, future:, window:)
    end

    # The plan for an unchanged scheduled entry whose occurrence holds signer
    # reviews. Only signer-held rows take new timing (the full path below for
    # them); the occurrence keeps its state, schedule and fan-out, and other
    # rows keep their leases and timing. An entry that no longer validates
    # falls back to the unchanged plan, as before signer recovery.
    def signer_targeted_plan(plan, event)
      occurrence, entry = plan.values_at(:occurrence, :entry)
      unchanged = progress_retry_plan(plan)
      target = Date.iso8601(entry["target_date"]) if entry["target_date"]
      fixed = TimelineDates::FIXED.include?(entry.dig("rules", "trigger", "kind"))
      if fixed != (occurrence.source_kind == "fixed_schedule") || (!fixed && !matches_trigger?(event, entry)) || (fixed && !target)
        return unchanged
      end

      window = WindowCalculator.new(school_zone: entry.fetch("school_time_zone"), window: entry.fetch("send_window"),
        quiet_window: @cohort.quiet_window)
      cutoff_date = Date.iso8601(entry["cutoff_date"]) if entry["cutoff_date"]
      cutoff = window.school_cutoff(cutoff_date)
      scheduled_at = target ? TimelineDates.fixed_planning_at(target) : event.occurred_at
      resolve_review(occurrence:, code: "reapproved")
      plan.merge(target:, cutoff_date:, cutoff:, event:, timing_changed: false, future: scheduled_at >= @now, window:,
        signer_targeted: true, progress_retry: unchanged.present?)
    end

    # A confirmed manual send keeps the copy that was confirmed. When the
    # approved entry still renders that copy, the occasion moves to the new
    # revision with the new entry as its snapshot (so dispatch accepts its
    # binding), and unsent deliveries take any new timing, such as a changed
    # send window. A review hold reopens, and an unchanged occasion retries
    # unattempted progress_unavailable holds before cutoff. Any copy change
    # stops unsent mail, and the admin confirms the newly approved version
    # again if needed.
    def reconcile_manual(plan)
      occurrence, prior, entry = plan.values_at(:occurrence, :prior, :entry)
      if occurrence.state == "cancelled" || entry.nil? || entry.fetch("template_key") != occurrence.template_key ||
          entry.dig("rules", "trigger", "kind") != "manual" || entry["review_required"] || !unchanged_copy?(prior, entry)
        return stop_occurrence(plan, "cancelled", "schedule_entry_removed")
      end

      binding = %w[template_version_id template_key rules signer_inputs progress_modules message_digest material_digest]
      reopening = occurrence.state == "review_required"
      signer_held = @signer_held_delivery_occurrence_ids.include?(occurrence.id)
      rebinding = occurrence.message_snapshot.slice(*binding) != entry.slice(*binding)
      window = WindowCalculator.new(school_zone: entry.fetch("school_time_zone"), window: entry.fetch("send_window"),
        quiet_window: @cohort.quiet_window)
      cutoff_date = Date.iso8601(entry["cutoff_date"]) if entry["cutoff_date"]
      cutoff = window.school_cutoff(cutoff_date)
      return stop_occurrence(plan.merge(cutoff:), "expired", "cutoff_expired") if cutoff && cutoff <= @now

      occurrence.assign_attributes(schedule_revision: @revision, activation_version: @revision.activation_version,
        template_version_id: entry.fetch("template_version_id"), message_snapshot: entry, expires_at: cutoff)
      occurrence.state = "active" if reopening
      occurrence.save!
      resolve_review(occurrence:, code: "reapproved")
      return progress_retry_plan(plan) unless rebinding || reopening || signer_held

      timing_changed = prior.nil? || prior.slice(*TIMING_INPUTS) != entry.slice(*TIMING_INPUTS) ||
        self.class.recipient_local?(prior) != self.class.recipient_local?(entry)
      # Unchanged binding with signer-held rows: only those rows replan.
      targeted = !rebinding && !reopening
      plan = plan.merge(signer_targeted: true, progress_retry: progress_retry_plan(plan).present?) if targeted
      plan.merge(target: nil, cutoff_date:, cutoff:, event: nil, event_at: occurrence.scheduled_at,
        timing_changed: timing_changed || reopening, future: false, window:)
    end

    def stop_occurrence(plan, state, reason)
      occurrence, prior = plan.values_at(:occurrence, :prior)
      if occurrence.state == "cancelled" && state != "cancelled"
        return plan.except(:cutoff).merge(state: "cancelled", reason: "schedule_entry_removed")
      end

      occurrence.assign_attributes(state:)
      occurrence.expires_at = plan[:cutoff] if plan[:cutoff]
      occurrence.save! if occurrence.changed?
      resolve_review(occurrence:, code: "no_longer_applicable") if state.in?(%w[cancelled expired])
      if state == "review_required" || (state == "expired" && occurrence_required_for_alert?(occurrence, plan[:entry] || prior))
        reason_code = state == "review_required" ? "reapproval_required" : "required_mail_at_cutoff"
        @attention << { occurrence:, reason_code: }
      end
      plan.merge(state:, reason:)
    end

    def trigger_event_id(occurrence)
      return unless occurrence.source_kind == "event_trigger"

      prefix = "entry:#{occurrence.sequence_entry_key}:trigger:"
      return unless occurrence.occurrence_key.start_with?(prefix)

      id = occurrence.occurrence_key.delete_prefix(prefix)
      id.to_i if id.match?(/\A[1-9]\d*\z/)
    end

    def matches_trigger?(event, entry)
      return false unless event

      kind = PlanningEntries.trigger_event_kind(entry)
      kind.present? && event.kind == kind
    end

    def reconcile_delivery(delivery, plan)
      if plan[:signer_targeted] ? !signer_held_row?(delivery) : (plan[:progress_retry] || plan[:unchanged_signer_review])
        retry_progress_hold(delivery, plan) if plan[:progress_retry]
        recheck_unchanged_signer_review(delivery, plan) if plan[:unchanged_signer_review]
        return
      end
      if self.class.attempted?(delivery)
        reconcile_attempt(delivery, plan) if PENDING_DELIVERIES.include?(delivery.state)
        return
      end
      if delivery.state == "cancelled"
        return unless self.class.reactivatable?(delivery, future: plan[:future])
      end

      signer_review = DeletionHandler.unattempted_signer_review?(delivery)
      had_signer_hidden = AttentionManager.signer_review_ineligible_hidden?(delivery)
      signer_tracked = signer_review || had_signer_hidden
      attributes = { queue_lease_token: nil, queue_lease_expires_at: nil, replay_body: nil }
      if plan[:state]
        attributes.merge!(state: plan.fetch(:state), reason_code: plan.fetch(:reason), next_eligible_at: nil)
        attributes[:resolved_cutoff_at] = plan[:cutoff] if plan[:cutoff]
      else
        # A signer-held row lost its next tick when it returned to review.
        if plan.fetch(:timing_changed) || delivery.reason_code == "no_eligible_tick" || signer_held_row?(delivery)
          attributes.merge!(revised_timing(delivery, plan))
        end
        effective_cutoff = attributes.key?(:resolved_cutoff_at) ? attributes[:resolved_cutoff_at] : delivery.resolved_cutoff_at
        if !attributes.key?(:state) && signer_tracked && effective_cutoff && effective_cutoff <= @now
          attributes.merge!(state: "expired", reason_code: "cutoff_expired", next_eligible_at: nil, settled_at: @now)
        elsif !attributes.key?(:state) && (delivery.state == "cancelled" || REVIEW_REASONS.include?(delivery.reason_code))
          attributes.merge!(state: "planned", reason_code: nil)
        end
        attributes[:settled_at] = attributes[:state] == "expired" ? @now : nil if delivery.state == "cancelled"
      end
      resulting_state = attributes[:state] || delivery.state
      resulting_reason = attributes.key?(:reason_code) ? attributes[:reason_code] : delivery.reason_code
      lapsing = resulting_state == "expired"
      no_eligible_tick_review = !plan[:state] &&
        resulting_state == "review_required" &&
        resulting_reason == "no_eligible_tick"
      plan_state_review = resulting_state == "review_required" && !no_eligible_tick_review
      valid_timeable_recovery = resulting_state.in?(%w[planned held])
      deferred_signer_expiry = false
      pre_cutoff_deferred_review = false
      fenced_ineligible = nil
      pre_cutoff_no_tick = false
      pre_cutoff_plan_review = false
      cancelled_signer_ineligible = false
      deciding_revision_id = nil
      private_review = excluded?(delivery)
      if signer_tracked && (lapsing || no_eligible_tick_review) && !private_review
        effective_cutoff = (attributes.key?(:resolved_cutoff_at) ? attributes[:resolved_cutoff_at] : delivery.resolved_cutoff_at) ||
          plan.fetch(:occurrence).expires_at
        effective_cutoff ||= @now if lapsing
        pre_cutoff_no_tick = !plan[:state] && (effective_cutoff.nil? || effective_cutoff > @now)
        # Defer terminal expiry/skip adjudication to MaintenancePass (Settlement#expire)
        # under L4->L5->L6->L11->L12 without making cutoff-only work sendable via DueWorkSelector.
        # When cutoff is still in the future (or absent) with no eligible tick (whether a
        # nominal tick already passed or the new window has no nominal tick at all), evaluate
        # fenced L4->L5->L6->L11 eligibility so an eligible definite-required copy keeps
        # an actionable pre-cutoff review item while ineligible/private or
        # optional/unknown-category copies stay hidden/unalerted.
        attributes[:state] = "review_required"
        attributes[:reason_code] = if pre_cutoff_no_tick || (effective_cutoff && effective_cutoff > @now)
          "no_eligible_tick"
        else
          delivery.reason_code.presence || DeletionHandler::REVIEW
        end
        attributes[:resolved_cutoff_at] = effective_cutoff if effective_cutoff
        attributes[:next_eligible_at] = nil
        attributes[:settled_at] = nil
        deferred_signer_expiry = true
        if pre_cutoff_no_tick
          fenced_ineligible, pre_cutoff_deferred_review = evaluate_fenced_signer_review(delivery, plan)
          private_review = fenced_ineligible == true
        else
          deciding_revision_id = if plan[:already_expired]
            prior_rev_id = delivery.dispatch_timing["signer_cutoff_revision_id"] if delivery.dispatch_timing.is_a?(Hash)
            prior_rev_id if PhaseBindingValidator.id?(prior_rev_id)
          elsif plan[:entry] && plan.fetch(:occurrence).schedule_revision_id != @revision.id
            @revision.id
          end
          cutoff_approval = DeletionHandler.deciding_approval(delivery, plan.fetch(:occurrence), revision_id: deciding_revision_id)
          fenced_ineligible, = evaluate_fenced_signer_review(delivery, plan, approval: cutoff_approval)
          private_review = fenced_ineligible == true || had_signer_hidden
        end
      elsif signer_tracked && plan_state_review && !private_review
        effective_cutoff = (attributes.key?(:resolved_cutoff_at) ? attributes[:resolved_cutoff_at] : delivery.resolved_cutoff_at) ||
          plan.fetch(:occurrence).expires_at
        pre_cutoff_plan_review = effective_cutoff.nil? || effective_cutoff > @now
        attributes[:state] = "review_required"
        attributes[:next_eligible_at] = nil
        attributes[:settled_at] = nil
        deferred_signer_expiry = true
        fenced_ineligible, eligible_required = evaluate_fenced_signer_review(delivery, plan)
        pre_cutoff_deferred_review = pre_cutoff_plan_review && eligible_required
        private_review = fenced_ineligible == true || (!pre_cutoff_plan_review && had_signer_hidden)
      elsif signer_tracked && resulting_state == "cancelled" && !private_review
        fenced_ineligible, = evaluate_fenced_signer_review(delivery, plan)
        cancelled_signer_ineligible = fenced_ineligible == true
        private_review = cancelled_signer_ineligible || had_signer_hidden
      elsif signer_tracked && valid_timeable_recovery && !private_review
        fenced_ineligible, = evaluate_fenced_signer_review(delivery, plan)
        private_review = fenced_ineligible == true
      end
      if signer_tracked ||
          (delivery.dispatch_timing.is_a?(Hash) &&
            DeletionHandler::EPHEMERAL_SIGNER_TIMING_KEYS.any? { |key| delivery.dispatch_timing.key?(key) })
        raw_timing = attributes[:dispatch_timing] || delivery.dispatch_timing
        timing = DeletionHandler.preserve_signer_timing(delivery, raw_timing)
        if deferred_signer_expiry
          if pre_cutoff_no_tick
            if fenced_ineligible == true
              timing = timing.merge("signer_review_ineligible" => true)
            elsif fenced_ineligible == false
              timing = timing.except("signer_review_ineligible")
            end
          elsif plan_state_review
            if fenced_ineligible == true
              timing = timing.merge("signer_review_ineligible" => true)
            elsif pre_cutoff_plan_review && fenced_ineligible == false
              timing = timing.except("signer_review_ineligible")
            end
          else
            timing = timing.merge("signer_review_ineligible" => true) if fenced_ineligible == true
            timing = timing.merge("signer_cutoff_revision_id" => deciding_revision_id) if deciding_revision_id
          end
        elsif cancelled_signer_ineligible
          timing = timing.merge("signer_review_ineligible" => true)
        elsif valid_timeable_recovery && !fenced_ineligible.nil?
          timing = fenced_ineligible ? timing.merge("signer_review_ineligible" => true) : timing.except("signer_review_ineligible")
        end
        attributes[:dispatch_timing] = timing unless timing == raw_timing
      end
      delivery.assign_attributes(attributes)
      delivery.save! if delivery.changed?
      update_delivery_attention(delivery, plan, signer_review: signer_tracked, deferred_signer_expiry:,
        pre_cutoff_deferred_review:, private_review:)
    end

    # An unattempted row held in signer reassignment review (the rows
    # signer_review_occurrences counts as signer-held).
    def signer_held_row?(delivery)
      delivery.state == "review_required" && delivery.reason_code == DeletionHandler::REVIEW && !self.class.attempted?(delivery)
    end

    def progress_retry_plan(plan)
      occurrence = plan.fetch(:occurrence)
      plan.merge(progress_retry: true) if occurrence.state != "completed" && @progress_held.include?(occurrence.id)
    end

    # Occurrences whose unchanged entry holds a learner because their progress
    # could not be read. Reapproval tries that learner again.
    def progress_holds(occurrences)
      CohortEmailRecipientDelivery.where(school_id: @cohort.school_id, occurrence_id: occurrences.map(&:id), scrubbed: false,
        state: "review_required", reason_code: "progress_unavailable", first_attempted_at: nil)
        .distinct.pluck(:occurrence_id).to_set
    end

    # An unchanged entry keeps its other deliveries and fan-out as they are.
    def retry_progress_hold(delivery, plan)
      return unless delivery.state == "review_required" && delivery.reason_code == "progress_unavailable" &&
        !self.class.attempted?(delivery) && (delivery.resolved_cutoff_at.nil? || delivery.resolved_cutoff_at > @now)

      signer_tracked = DeletionHandler.unattempted_signer_tracked?(delivery)
      attrs = { state: "planned", reason_code: nil, queue_lease_token: nil, queue_lease_expires_at: nil, replay_body: nil }
      private_review = excluded?(delivery)
      if signer_tracked && !private_review
        fenced_ineligible, = evaluate_fenced_signer_review(delivery, plan)
        private_review = fenced_ineligible == true
        raw_timing = delivery.dispatch_timing
        timing = AdHocIntent.preserve_reconfirm_timing(delivery, raw_timing, fenced_ineligible:)
        attrs[:dispatch_timing] = timing unless timing == raw_timing
      end
      delivery.update!(attrs)
      update_delivery_attention(delivery, plan, signer_review: signer_tracked, private_review:)
    end

    def revised_timing(delivery, plan)
      entry, prior, target, event, cutoff_date, window = plan.values_at(:entry, :prior, :target, :event, :cutoff_date, :window)
      local = self.class.recipient_local?(entry) && learner_zones.key?(delivery.recipient_user_id)
      frozen = self.class.frozen_timing(delivery, prior:)
      profile_zone = window.profile_zone(learner_zones[delivery.recipient_user_id], frozen:) if local
      zone = profile_zone || window.school_zone
      offset_days = entry.dig("rules", "trigger", "offset_days") || 0
      timing = window.plan(target:, cutoff: cutoff_date, zone:, event_at: plan[:event_at] || event&.occurred_at, offset_days:)
      nominal, cutoff = timing.values_at(:next_eligible_at, :resolved_cutoff_at)
      timing.fetch(:dispatch_timing).merge!("school_zone" => window.school_zone.identifier, "school_fallback" => !!(local && !profile_zone))

      next_tick = nominal
      if nominal && nominal < @now
        target_date = Date.iso8601(timing.fetch(:dispatch_timing).fetch("local_target_date"))
        next_tick = window.find_tick(zone, target_date, @now, cutoff)
      end
      if cutoff && (cutoff <= @now || (nominal && !next_tick))
        return timing.merge(next_eligible_at: nil, state: "expired", reason_code: "cutoff_expired")
      end
      timing.merge(next_eligible_at: next_tick).tap do |attributes|
        attributes.merge!(state: "review_required", reason_code: "no_eligible_tick") unless next_tick
      end
    end

    def learner_zones
      @learner_zones ||= begin
        student_ids = SchoolMembership.student.where(school_id: @cohort.school_id, state: %i[active pending], user_id: @recipient_ids).select(:user_id)
        Enrollment.active(at: @now).where(cohort_id: @cohort.id, school_id: @cohort.school_id, user_id: student_ids)
          .joins(:user).pluck(:user_id, "users.time_zone").to_h
      end
    end

    def reconcile_attempt(delivery, plan)
      prior, entry = plan.values_at(:prior, :entry)
      return if !plan[:state] && unchanged_copy?(prior, entry)

      if self.class.ambiguous_attempt?(delivery)
        quarantine(delivery, plan)
        return
      end

      state, reason = if plan[:reason] == "not_eligible_for_email"
        [ "cancelled", "not_eligible_for_email" ]
      else
        [ "review_required", "reapproval_required" ]
      end
      delivery.assign_attributes(**CLEAR_RETRY, state:, reason_code: reason)
      return unless delivery.changed?

      delivery.save!
      update_delivery_attention(delivery, plan)
    end

    def unchanged_copy?(prior, entry)
      return false unless prior && entry
      return true if prior["material_digest"].present? && prior["material_digest"] == entry["material_digest"]

      digest = prior["message_digest"]
      return false if digest.blank?
      return true if digest == entry["message_digest"]

      # Older snapshots stored only the base digest. Apply their recorded progress inputs.
      return true if TimelineBuilder.progress_message_digest(digest, prior.dig("rules", "progress_scope"),
        prior["progress_modules"]) == entry["message_digest"]

      legacy_phase_date_copy_unchanged?(prior, entry)
    end

    def legacy_phase_date_copy_unchanged?(prior, entry)
      return false unless prior["template_version_id"] == entry["template_version_id"] &&
        prior["rules"] == entry["rules"] &&
        prior["signer_inputs"] == entry["signer_inputs"] &&
        prior["progress_modules"] == entry["progress_modules"]

      rules = entry["rules"]
      return false unless rules.is_a?(Hash) && rules.key?("fields") && rules.key?("variants") && rules.key?("signer_role_key")

      template = template_for(entry["template_version_id"])
      inputs = approved_inputs
      return false unless template && inputs

      fields = inputs.field_names(template, rules)
      return false unless fields.any? { |field| ApprovedInputs.phase_date_field?(field) }

      signers = Array(entry["signer_inputs"]).map { |signer| signer.is_a?(Hash) ? signer.deep_symbolize_keys : signer }
      return false unless entry["message_digest"] == inputs.message_digest_for(template, rules, signers, fields, entry["progress_modules"])

      legacy_digest = inputs.message_digest_for(template, rules, signers, fields, entry["progress_modules"], legacy_phase_dates: true)
      digest = prior["message_digest"]
      digest == legacy_digest ||
        TimelineBuilder.progress_message_digest(digest, prior.dig("rules", "progress_scope"), prior["progress_modules"]) == legacy_digest
    end

    def template_for(template_version_id)
      return unless template_version_id

      @templates_by_id ||= {}
      return @templates_by_id[template_version_id] if @templates_by_id.key?(template_version_id)

      @templates_by_id[template_version_id] = CohortEmailTemplateVersion.find_by(school_id: @cohort.school_id, id: template_version_id)
    end

    def approved_inputs
      return @approved_inputs if defined?(@approved_inputs)

      school = School.find_by(id: @cohort.school_id)
      setting = SchoolSetting.for_school_id(@cohort.school_id)
      return @approved_inputs = nil unless school && setting

      configuration = CohortEmailConfiguration.find_by(school_id: @cohort.school_id, cohort_id: @cohort.id)
      context = SchoolContext.new(
        user_id: @actor&.id,
        school_id: school.id,
        school_slug: school.slug,
        membership_id: nil,
        state: "active",
        role: "admin"
      )
      @approved_inputs = ApprovedInputs.new(@cohort, school:, setting:, configuration:, context:, now: @now)
    end

    def quarantine(delivery, plan)
      occurrence = plan.fetch(:occurrence)
      delivery.update!(**CLEAR_RETRY, state: "uncertain", reason_code: "reapproval_after_ambiguous_attempt", settled_at: @now)
      resolve_review(occurrence:, delivery:, code: "no_longer_applicable")
      if delivery.attempt_required_logistics != false && plan[:reason] != "not_eligible_for_email" && !excluded?(delivery)
        @attention << { occurrence:, recipient_delivery_id: delivery.id, reason_code: "required_mail_uncertain" }
      end
    end

    def signer_review_occurrences(occurrences)
      ids = occurrences.map(&:id)
      return [ Set.new, Set.new, Set.new ] if ids.empty?

      delivery_rows = CohortEmailRecipientDelivery.where(school_id: @cohort.school_id, occurrence_id: ids, scrubbed: false, state: PENDING_DELIVERIES)
        .where(DeletionHandler::UNATTEMPTED_SIGNER_REVIEW_SQL, DeletionHandler::REVIEW)
        .distinct.pluck(
          :occurrence_id,
          Arel.sql("state = 'review_required' AND reason_code = 'no_eligible_tick' AND first_attempted_at IS NULL AND attempt_number = 0 AND ever_ambiguous = FALSE"),
          Arel.sql("state = 'review_required' AND reason_code = 'signer_needs_reassignment' AND first_attempted_at IS NULL AND attempt_number = 0 AND ever_ambiguous = FALSE")
        )
      by_delivery = delivery_rows.map(&:first)
      bool = ActiveModel::Type::Boolean.new
      cutoff_only = delivery_rows.filter_map { |occ_id, is_cutoff_only, _| occ_id if bool.cast(is_cutoff_only) }.to_set
      signer_held = delivery_rows.filter_map { |occ_id, _, is_signer_held| occ_id if bool.cast(is_signer_held) }.to_set
      by_attention = CohortEmailAttentionItem.open.where(school_id: @cohort.school_id, cohort_id: @cohort.id,
        occurrence_id: ids, reason_code: DeletionHandler::REVIEW).distinct.pluck(:occurrence_id)
      [ (by_delivery + by_attention).to_set, cutoff_only, signer_held ]
    end

    def verify_locked_signer_recipients!(deliveries)
      return unless @locked_users && @locked_memberships && @locked_user_ids

      missing = deliveries.filter_map do |delivery|
        next unless DeletionHandler.unattempted_signer_tracked?(delivery)

        recipient_id = delivery.recipient_user_id
        recipient_id if recipient_id && !@locked_user_ids.include?(recipient_id)
      end.uniq
      raise ScheduleApprover::MissingRecipientLocks.new(missing) if missing.any?
    end

    def unchanged_signer_review_plan(occurrence, plan)
      return plan if occurrence.resolved_separately?
      return plan if plan && !plan[:progress_retry] && !plan[:signer_targeted]
      return plan unless @cutoff_only_signer_review_occurrence_ids.include?(occurrence.id)

      if plan
        plan.merge(unchanged_signer_review: true)
      else
        entry = @entries[occurrence.sequence_entry_key]
        prior = entries(occurrence.schedule_revision)[occurrence.sequence_entry_key] || occurrence.message_snapshot.presence
        { occurrence:, prior:, entry:, unchanged_signer_review: true }
      end
    end

    def recheck_unchanged_signer_review(delivery, plan)
      return unless delivery.state == "review_required" && delivery.reason_code == "no_eligible_tick" &&
        DeletionHandler.unattempted_signer_tracked?(delivery)

      occurrence = plan.fetch(:occurrence)
      if excluded?(delivery)
        resolve_review(occurrence:, delivery:, code: "no_longer_applicable", private_review: true)
        return
      end

      effective_cutoff = delivery.resolved_cutoff_at || occurrence.expires_at
      pre_cutoff = effective_cutoff.nil? || effective_cutoff > @now
      approval = pre_cutoff ? nil : DeletionHandler.deciding_approval(delivery, occurrence)
      fenced_ineligible, eligible_required = evaluate_fenced_signer_review(delivery, plan, approval:)
      pre_cutoff_deferred_review = pre_cutoff && eligible_required
      private_review = fenced_ineligible == true || (!pre_cutoff && AttentionManager.signer_review_ineligible_hidden?(delivery))

      raw_timing = delivery.dispatch_timing
      timing = DeletionHandler.preserve_signer_timing(delivery, raw_timing)
      if fenced_ineligible == true
        timing = timing.merge("signer_review_ineligible" => true)
      elsif pre_cutoff && fenced_ineligible == false
        timing = timing.except("signer_review_ineligible")
      end
      delivery.update!(dispatch_timing: timing) unless timing == raw_timing
      update_delivery_attention(delivery, plan, signer_review: true, deferred_signer_expiry: true,
        pre_cutoff_deferred_review:, private_review:)
    end

    def evaluate_fenced_signer_review(delivery, plan, approval: nil)
      return [ nil, false ] unless @locked_users && @locked_memberships && @locked_user_ids

      recipient_id = delivery.recipient_user_id
      if recipient_id && !@locked_user_ids.include?(recipient_id)
        raise ScheduleApprover::MissingRecipientLocks.new([ recipient_id ])
      end

      occurrence = plan.fetch(:occurrence)
      # Use the single approval governing the occurrence (already updated to
      # @revision for applied plans, or frozen on the occurrence for invalid or
      # cancelled plans, or the explicit cutoff deciding approval for deferred
      # expiry) for both requiredness and fenced recipient eligibility so an
      # unapplied replacement template never mixes its category with the
      # frozen occurrence's audience.
      approval ||= {
        snapshot: occurrence.message_snapshot,
        anchor_date: occurrence.anchor_date,
        template_version_id: occurrence.template_version_id,
        from_deciding_revision: false
      }
      definite_required = DeletionHandler.definite_required_unattempted?(approval.fetch(:snapshot))
      fenced_ineligible = DeletionHandler.recipient_ineligible?(
        delivery:,
        occurrence:,
        cohort: @cohort,
        user: @locked_users[recipient_id],
        membership: @locked_memberships[recipient_id],
        now: @clock.call,
        excluded: false,
        check_optional_opt_out: false,
        approval:
      )
      [ fenced_ineligible, !fenced_ineligible && definite_required ]
    end

    def occurrence_required_for_alert?(occurrence, entry)
      return DeletionHandler.definite_required_unattempted?(entry) if @signer_review_occurrence_ids.include?(occurrence.id)

      required?(entry)
    end

    def required?(entry, variant_key = nil)
      rules = entry&.fetch("rules")
      variant = rules&.fetch("variants", [])&.find { |item| item["key"] == variant_key }
      (variant || rules)&.fetch("category") == "required_logistics"
    end

    def update_delivery_attention(delivery, plan, signer_review: false, deferred_signer_expiry: false,
      pre_cutoff_deferred_review: false, private_review: false)
      occurrence = plan.fetch(:occurrence)
      if private_review
        resolve_review(occurrence:, delivery:, code: "no_longer_applicable", private_review: true)
        return
      end
      if deferred_signer_expiry
        resolve_review(occurrence:, delivery:, code: "no_longer_applicable")
        if pre_cutoff_deferred_review
          @attention << { occurrence:, recipient_delivery_id: delivery.id, reason_code: "reapproval_required" }
        end
        return
      end
      if excluded?(delivery)
        resolve_review(occurrence:, delivery:, code: "no_longer_applicable", private_review: true)
      elsif delivery.state.in?(%w[cancelled expired skipped])
        resolve_review(occurrence:, delivery:, code: "no_longer_applicable")
      elsif delivery.state.in?(%w[planned held])
        resolve_review(occurrence:, delivery:, code: "reapproved")
      end

      return unless delivery.state.in?(%w[review_required expired]) && !excluded?(delivery) &&
        !AttentionManager.signer_review_ineligible_hidden?(delivery)
      return if signer_review

      target_entry = plan[:entry] || plan[:prior] || occurrence.message_snapshot.presence
      is_required = if self.class.attempted?(delivery)
        delivery.attempt_required_logistics != false
      else
        required?(target_entry, delivery.variant_key)
      end
      return unless is_required

      reason_code = delivery.state == "expired" ? "required_mail_at_cutoff" : "reapproval_required"
      @attention << { occurrence:, recipient_delivery_id: delivery.id, reason_code: }
    end

    def excluded?(delivery)
      @excluded_ids ||= DataDeletionRequest.excluding_from_grade_exports.where(user_id: @recipient_ids).distinct.pluck(:user_id).to_set
      delivery.recipient_user_id.nil? || delivery.reason_code == "not_eligible_for_email" || @excluded_ids.include?(delivery.recipient_user_id)
    end

    def resolve_review(occurrence:, code:, delivery: nil, private_review: false)
      @resolutions[[ occurrence.id, delivery&.id ]] = code
      @private_delivery_ids.add(delivery.id) if private_review && delivery
    end

    def reconcile_attention
      occurrence_ids = @resolutions.keys.map(&:first).uniq
      all_open = CohortEmailAttentionItem.open.where(school_id: @cohort.school_id, cohort_id: @cohort.id)
      scope = all_open.where(reason_code: %w[reapproval_required signer_needs_reassignment])
      # Cohort-wide reviews, including a signer or approver who lost authority.
      cohort_review = scope.where(occurrence_id: nil, recipient_delivery_id: nil)
      # A scrubbed, excluded, or privately skipped recipient can have a stale alert even if their occurrence was unchanged.
      deliveries = CohortEmailRecipientDelivery.where(school_id: @cohort.school_id)
      excluded_users = DataDeletionRequest.excluding_from_grade_exports.select(:user_id)
      inapplicable = deliveries.where(recipient_user_id: excluded_users)
        .or(deliveries.where(scrubbed: true))
        .or(deliveries.where(state: "skipped"))
        .or(deliveries.where(reason_code: "not_eligible_for_email"))
      inapplicable_item_ids = all_open.where(recipient_delivery_id: inapplicable.select(:id)).ids.to_set

      kept_keys = @attention.to_set do |issue|
        reason = issue.fetch(:reason_code)
        target = issue[:recipient_delivery_id] ? "delivery:#{issue[:recipient_delivery_id]}" : "occurrence:#{issue[:occurrence].id}"
        "#{reason}:#{target}"
      end
      items_to_lock = scope.where(occurrence_id: occurrence_ids).or(cohort_review).or(all_open.where(id: inapplicable_item_ids.to_a))
      items_to_lock = items_to_lock.or(all_open.where(recipient_delivery_id: @private_delivery_ids.to_a)) if @private_delivery_ids.any?
      items_to_lock = items_to_lock.or(scope.where(dedupe_key: kept_keys.to_a)) if kept_keys.any?
      items_to_lock.order(:id).lock(LOCK).each do |item|
        private_item = inapplicable_item_ids.include?(item.id) ||
          (item.recipient_delivery_id && @private_delivery_ids.include?(item.recipient_delivery_id))
        if !private_item && kept_keys.include?(item.dedupe_key)
          item.update!(schedule_revision_id: @revision.id) if item.schedule_revision_id != @revision.id
          next
        end

        if private_item
          item.update!(resolved_at: @now, resolved_by: nil, resolution_code: "no_longer_applicable")
          next
        end

        code = if item.occurrence_id
          @resolutions[[ item.occurrence_id, item.recipient_delivery_id ]]
        else
          "reapproved"
        end
        item.update!(resolved_at: @now, resolved_by: @actor, resolution_code: code) if code
      end
      occurrence_issues = @attention.filter_map { |issue| issue[:occurrence].id unless issue[:recipient_delivery_id] }
      private_ids = AttentionManager.private_only_occurrences(@cohort.school_id).where(id: occurrence_issues).ids.to_set
      @attention.each do |issue|
        occurrence = issue.fetch(:occurrence)
        delivery_id = issue[:recipient_delivery_id]
        next if !delivery_id && private_ids.include?(occurrence.id)

        reason = issue.fetch(:reason_code)
        target = delivery_id ? "delivery:#{delivery_id}" : "occurrence:#{occurrence.id}"
        CohortEmailAttentionItem.create_or_find_open!(cohort: @cohort, dedupe_key: "#{reason}:#{target}", reason_code: reason,
          schedule_revision_id: @revision.id, occurrence_id: occurrence.id, recipient_delivery_id: delivery_id)
      end
    end
  end
end
