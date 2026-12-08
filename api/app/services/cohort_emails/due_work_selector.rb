module CohortEmails
  class DueWorkSelector
    LIMIT = 40
    LEASE = 90.seconds
    QUEUED_STATES = %w[planned held retryable_uncertain].freeze
    SCHEDULED_SOURCE_KINDS = %w[fixed_schedule event_trigger].freeze
    REQUIRED_DELIVERY_SQL = <<~SQL.squish.freeze
      (
        (
          (cohort_email_recipient_deliveries.first_attempted_at IS NOT NULL
            OR cohort_email_recipient_deliveries.attempt_number > 0
            OR cohort_email_recipient_deliveries.ever_ambiguous = TRUE)
          AND cohort_email_recipient_deliveries.attempt_required_logistics IS DISTINCT FROM FALSE
        )
        OR (
          cohort_email_recipient_deliveries.first_attempted_at IS NULL
          AND cohort_email_recipient_deliveries.attempt_number <= 0
          AND cohort_email_recipient_deliveries.ever_ambiguous = FALSE
          AND COALESCE(
            (
              SELECT v
              FROM jsonb_array_elements(
                CASE WHEN jsonb_typeof(cohort_email_occurrences.message_snapshot #> '{rules,variants}') = 'array'
                     THEN cohort_email_occurrences.message_snapshot #> '{rules,variants}'
                     ELSE '[]'::jsonb
                END
              ) AS v
              WHERE v ->> 'key' IS NOT DISTINCT FROM cohort_email_recipient_deliveries.variant_key
              LIMIT 1
            ),
            cohort_email_occurrences.message_snapshot -> 'rules'
          ) ->> 'category' = 'required_logistics'
        )
      )
    SQL

    # Approved schedule entries. A confirmed manual template send carries its
    # approved revision; a manual occasion without one is not a schedule entry.
    def self.scheduled?(occurrence)
      SCHEDULED_SOURCE_KINDS.include?(occurrence.source_kind) ||
        (occurrence.source_kind == "manual" && occurrence.schedule_revision_id.present?)
    end

    def self.scheduled_occurrences(scope)
      scope.where(source_kind: SCHEDULED_SOURCE_KINDS).or(scope.where(source_kind: "manual").where.not(schedule_revision_id: nil))
    end

    # Scheduled entries and confirmed ad hoc mail. Schedule approval
    # reconciles only the scheduled ones.
    def self.dispatchable_occurrences(scope)
      scheduled_occurrences(scope).or(AdHocIntent.occurrences(scope))
    end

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

    def has_live_leased_due?(handled_ids: [])
      now = @clock.call
      live_now = @live_clock.call
      due_candidates(now, handled_ids, live_now:)
        .where("cohort_email_recipient_deliveries.queue_lease_expires_at > ?", live_now)
        .exists?
    end

    # Remaining due work accounting, counting rows with expired leases as available.
    def remaining_backlog(handled_ids:, next_hour_tick:, required_limit: 100)
      now = @clock.call
      live_now = @live_clock.call
      scope = due(now, handled_ids, live_now:)
      total = scope.count
      return { total: 0, at_risk: 0, required_at_risk: [] } if total.zero?

      at_risk_scope = scope
        .where("cohort_email_recipient_deliveries.resolved_cutoff_at IS NOT NULL")
        .where("cohort_email_recipient_deliveries.resolved_cutoff_at > ? AND cohort_email_recipient_deliveries.resolved_cutoff_at <= ?", now, next_hour_tick)
        .where("cohort_email_recipient_deliveries.replay_deadline_at IS NULL OR cohort_email_recipient_deliveries.replay_deadline_at > ?", live_now)
      at_risk = at_risk_scope.count
      required_at_risk = if at_risk.positive?
        excluded_statuses = DataDeletionRequest.statuses.values_at("pending", "processing", "completed")
        at_risk_scope
          .joins(:occurrence)
          .where.not(recipient_user_id: nil)
          .where(
            "NOT EXISTS (SELECT 1 FROM data_deletion_requests ddr WHERE ddr.status IN (?) AND ddr.user_id = cohort_email_recipient_deliveries.recipient_user_id)",
            excluded_statuses
          )
          .where(REQUIRED_DELIVERY_SQL)
          .includes(occurrence: :cohort)
          .limit(required_limit)
          .to_a
      else
        []
      end
      { total:, at_risk:, required_at_risk: }
    end

    private

    def due_candidates(now, handled_ids, live_now: @live_clock.call)
      scope = CohortEmailRecipientDelivery.where(school_id: @school_id, scrubbed: false)
      queued = scope.where(state: QUEUED_STATES)
        .where("cohort_email_recipient_deliveries.next_eligible_at IS NULL OR cohort_email_recipient_deliveries.next_eligible_at <= ?", now)
      scheduled = self.class.dispatchable_occurrences(CohortEmailOccurrence.where(school_id: @school_id))
      paused = CohortEmailDispatchControl.where(school_id: @school_id).where.not(paused_at: nil).select(:cohort_id)
      available = Cohort.where(school_id: @school_id).where.not(status: :archived).where.not(id: paused)
      current = scheduled.where(state: %w[planned active], cohort_id: available.select(:id)).select(:id)
      unattempted = queued.where(first_attempted_at: nil, occurrence_id: current)
      attempted = queued.where(
        "cohort_email_recipient_deliveries.first_attempted_at IS NOT NULL OR cohort_email_recipient_deliveries.state = ?",
        "retryable_uncertain"
      )
      reclaimable = scope.where(state: "authorized", attempt_lease_expires_at: ..live_now)
      relation = unattempted.or(attempted).or(reclaimable)
        .where(occurrence_id: scheduled.select(:id))
      excluded = handled_ids.to_a
      relation = relation.where.not(id: excluded) if excluded.any?
      relation
    end

    def due(now, handled_ids, live_now: @live_clock.call)
      due_candidates(now, handled_ids, live_now:)
        .where("cohort_email_recipient_deliveries.queue_lease_expires_at IS NULL OR cohort_email_recipient_deliveries.queue_lease_expires_at <= ?", live_now)
        .order(Arel.sql(
          "cohort_email_recipient_deliveries.resolved_cutoff_at ASC NULLS LAST, " \
          "cohort_email_recipient_deliveries.next_eligible_at ASC NULLS FIRST, " \
          "cohort_email_recipient_deliveries.id ASC"
        ))
    end
  end
end
