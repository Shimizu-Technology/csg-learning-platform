module CohortEmails
  class DueWorkSelector
    LIMIT = 40
    LEASE = 90.seconds
    QUEUED_STATES = %w[planned held retryable_uncertain].freeze

    def initialize(school_id:, clock: -> { Time.current })
      @school_id, @clock = school_id, clock
    end

    def claim(token:, handled_ids:)
      Transport.require_committed_transaction!
      CohortEmailRecipientDelivery.transaction do
        now = @clock.call
        rows = due(now, handled_ids).limit(LIMIT).lock("FOR NO KEY UPDATE SKIP LOCKED").to_a
        CohortEmailRecipientDelivery.where(id: rows.map(&:id)).update_all(
          queue_lease_token: token, queue_lease_expires_at: now + LEASE
        )
        rows
      end
    end

    def release(token:)
      CohortEmailRecipientDelivery.where(school_id: @school_id, queue_lease_token: token, state: DeliveryAttempt::CLAIMABLE)
        .update_all(queue_lease_token: nil, queue_lease_expires_at: nil)
    end

    private

    def due(now, handled_ids)
      scope = CohortEmailRecipientDelivery.where(school_id: @school_id, scrubbed: false)
      queued = scope.where(state: QUEUED_STATES).where("next_eligible_at IS NULL OR next_eligible_at <= ?", now)
      fixed = CohortEmailOccurrence.where(school_id: @school_id, source_kind: "fixed_schedule")
      paused = CohortEmailDispatchControl.where(school_id: @school_id).where.not(paused_at: nil).select(:cohort_id)
      available = Cohort.where(school_id: @school_id).where.not(status: :archived).where.not(id: paused)
      current = fixed.where(state: %w[planned active], cohort_id: available.select(:id)).select(:id)
      unattempted = queued.where(first_attempted_at: nil, occurrence_id: current)
      attempted = queued.where("first_attempted_at IS NOT NULL OR state = ?", "retryable_uncertain")
      reclaimable = scope.where(state: "authorized", attempt_lease_expires_at: ..now)
      unattempted.or(attempted).or(reclaimable)
        .where("queue_lease_expires_at IS NULL OR queue_lease_expires_at <= ?", now)
        .where(occurrence_id: fixed.select(:id))
        .where.not(id: handled_ids.to_a)
        .order(Arel.sql("resolved_cutoff_at ASC NULLS LAST, next_eligible_at ASC NULLS FIRST, id ASC"))
    end
  end
end
