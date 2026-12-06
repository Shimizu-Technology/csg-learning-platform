module CohortEmails
  class DueWorkSelector
    LIMIT = 40
    LEASE = 90.seconds
    QUEUED_STATES = %w[planned held retryable_uncertain].freeze
    SCHEDULED_SOURCE_KINDS = %w[fixed_schedule event_trigger].freeze

    def initialize(school_id:, clock: -> { Time.current }, live_clock: clock)
      @school_id, @clock, @live_clock = school_id, clock, live_clock
    end

    def claim(token:, handled_ids:)
      Transport.require_committed_transaction!
      CohortEmailRecipientDelivery.transaction do
        now = @clock.call
        live_now = @live_clock.call
        rows = due(now, handled_ids, live_now:).limit(LIMIT).lock("FOR NO KEY UPDATE SKIP LOCKED").to_a
        if rows.any?
          CohortEmailRecipientDelivery.where(id: rows.map(&:id)).update_all(
            queue_lease_token: token, queue_lease_expires_at: live_now + LEASE
          )
        end
        rows
      end
    end

    def release(token:)
      CohortEmailRecipientDelivery.where(school_id: @school_id, queue_lease_token: token, state: DeliveryAttempt::CLAIMABLE)
        .update_all(queue_lease_token: nil, queue_lease_expires_at: nil)
    end

    def preview_count(handled_ids: [])
      now = @clock.call
      live_now = @live_clock.call
      due(now, handled_ids, live_now:)
        .where("resolved_cutoff_at IS NULL OR resolved_cutoff_at > ?", now)
        .where("replay_deadline_at IS NULL OR replay_deadline_at > ?", live_now)
        .count
    end

    # Remaining due work accounting, counting rows with expired leases as available.
    def remaining_backlog(handled_ids:, next_hour_tick:, required_limit: 100)
      scope = due(@clock.call, handled_ids, live_now: @live_clock.call)
      total = scope.count
      return { total: 0, at_risk: 0, required_at_risk: [] } if total.zero?

      at_risk_scope = scope.where("cohort_email_recipient_deliveries.resolved_cutoff_at IS NOT NULL AND cohort_email_recipient_deliveries.resolved_cutoff_at <= ?", next_hour_tick)
      at_risk = at_risk_scope.count
      required_at_risk = if at_risk.positive?
        at_risk_scope.includes(occurrence: :cohort).limit(required_limit).select { |delivery| required_delivery?(delivery) }
      else
        []
      end
      { total:, at_risk:, required_at_risk: }
    end

    private

    def due(now, handled_ids, live_now: @live_clock.call)
      scope = CohortEmailRecipientDelivery.where(school_id: @school_id, scrubbed: false)
      queued = scope.where(state: QUEUED_STATES).where("next_eligible_at IS NULL OR next_eligible_at <= ?", now)
      scheduled = CohortEmailOccurrence.where(school_id: @school_id, source_kind: SCHEDULED_SOURCE_KINDS)
      paused = CohortEmailDispatchControl.where(school_id: @school_id).where.not(paused_at: nil).select(:cohort_id)
      available = Cohort.where(school_id: @school_id).where.not(status: :archived).where.not(id: paused)
      current = scheduled.where(state: %w[planned active], cohort_id: available.select(:id)).select(:id)
      unattempted = queued.where(first_attempted_at: nil, occurrence_id: current)
      attempted = queued.where("first_attempted_at IS NOT NULL OR state = ?", "retryable_uncertain")
      reclaimable = scope.where(state: "authorized", attempt_lease_expires_at: ..live_now)
      relation = unattempted.or(attempted).or(reclaimable)
        .where("queue_lease_expires_at IS NULL OR queue_lease_expires_at <= ?", live_now)
        .where(occurrence_id: scheduled.select(:id))
      excluded = handled_ids.to_a
      relation = relation.where.not(id: excluded) if excluded.any?
      relation.order(Arel.sql("resolved_cutoff_at ASC NULLS LAST, next_eligible_at ASC NULLS FIRST, id ASC"))
    end

    def required_delivery?(delivery)
      if delivery.first_attempted_at || delivery.attempt_number.positive? || delivery.ever_ambiguous?
        return delivery.attempt_required_logistics != false
      end

      rules = delivery.occurrence.message_snapshot.fetch("rules", {})
      variant = rules.fetch("variants", []).find { |item| item["key"] == delivery.variant_key }
      (variant || rules)["category"] == "required_logistics"
    end
  end
end
