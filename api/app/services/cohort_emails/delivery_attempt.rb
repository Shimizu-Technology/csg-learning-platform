module CohortEmails
  # The dispatcher will supply an approved request and handle provider receipts.
  # This service owns deadline-related transitions for a single attempt.
  class DeliveryAttempt
    CLAIMABLE = %w[planned held retryable_uncertain authorized].freeze
    Result = Data.define(:attempt, :response)

    def initialize(transport:, clock: -> { Time.current })
      @transport, @clock = transport, clock
    end

    def call(delivery, body: nil, queue_token: nil, &authorize)
      Transport.require_committed_transaction!
      raise ArgumentError, "Attempt authorization is required" unless authorize
      attempt, quiet_window = claim(delivery, body, queue_token, authorize)
      return unless attempt

      response = @transport.post!(attempt, quiet_window:)
      Result.new(attempt:, response:)
    rescue Transport::NotStarted
      settle_interrupted(attempt, ambiguous: false)
      nil
    rescue Transport::Uncertain
      settle_interrupted(attempt, ambiguous: true)
      nil
    end

    private

    def claim(candidate, body, queue_token, authorize)
      CohortEmailRecipientDelivery.uncached do
        CohortEmailRecipientDelivery.transaction do
          school = School.lock("FOR SHARE").find(candidate.school_id)
          setting = SchoolSetting.lock("FOR SHARE").find_by(school_id: school.id)
          User.lock("FOR SHARE").find_by(id: candidate.recipient_user_id) if candidate.recipient_user_id
          cohort = Cohort.lock("FOR SHARE").find(candidate.occurrence.cohort_id)
          control = CohortEmailDispatchControl.lock("FOR SHARE").find_by(cohort_id: cohort.id)
          occurrence = CohortEmailOccurrence.lock("FOR SHARE").find(candidate.occurrence_id)
          delivery = CohortEmailRecipientDelivery.lock("FOR NO KEY UPDATE").find(candidate.id)

          now = @clock.call
          next if delivery.scrubbed? || !CLAIMABLE.include?(delivery.state)
          next if delivery.queue_lease_expires_at && delivery.queue_lease_expires_at > now && delivery.queue_lease_token != queue_token
          next if delivery.state == "authorized" && delivery.attempt_lease_expires_at && delivery.attempt_lease_expires_at > now

          reclaim = delivery.state == "authorized"
          delivery.ever_ambiguous = true if reclaim || delivery.state == "retryable_uncertain"
          if (reason = elapsed_deadline(delivery, now))
            finish(delivery, now, reason)
            next
          end

          if reclaim
            delivery.update!(state: "retryable_uncertain", reason_code: "attempt_lease_expired", attempt_lease_expires_at: nil)
          end
          next unless Gate.new(school, setting).enabled? && !control&.paused_at && cohort.status != "archived"
          next unless occurrence.activation_version == setting.cohort_email_activation_version && occurrence.state.in?(%w[planned active])
          next if delivery.next_eligible_at && now < delivery.next_eligible_at
          quiet_window = cohort.quiet_window
          next unless WindowCalculator.eligible_at?(delivery, instant: now, quiet_window:)
          next if delivery.recipient_user_id.nil? || excluded?(delivery)
          # The dispatcher performs its remaining authorization checks in this transaction.
          next unless authorize.call(delivery)

          request = delivery.first_attempted_at ? delivery.replay_body : body
          next if request.blank?

          now = @clock.call
          if (reason = elapsed_deadline(delivery, now))
            finish(delivery, now, reason)
            next
          end
          deadline = delivery.replay_deadline_at || now + 23.hours
          delivery.update!(state: "authorized", reason_code: nil, attempt_token: SecureRandom.uuid,
            attempt_number: delivery.attempt_number + 1, first_attempted_at: delivery.first_attempted_at || now,
            replay_body: request, replay_deadline_at: deadline, attempt_lease_expires_at: [ now + 2.minutes, deadline ].min,
            queue_lease_token: nil, queue_lease_expires_at: nil)
          [ delivery, quiet_window ]
        end
      end
    end

    def settle_interrupted(attempt, ambiguous:)
      return unless attempt

      CohortEmailRecipientDelivery.transaction do
        User.lock("FOR SHARE").find_by(id: attempt.recipient_user_id) if attempt.recipient_user_id
        cohort = Cohort.lock("FOR SHARE").find(attempt.occurrence.cohort_id)
        delivery = CohortEmailRecipientDelivery.lock("FOR NO KEY UPDATE").find(attempt.id)
        next unless delivery.state == "authorized" && delivery.attempt_token == attempt.attempt_token

        now = @clock.call
        delivery.ever_ambiguous = true if ambiguous
        reason = elapsed_deadline(delivery, now)
        if reason
          finish(delivery, now, reason)
          next
        end

        from = ambiguous ? now + 5.minutes : now
        next_tick = WindowCalculator.next_eligible_tick(delivery, from:, quiet_window: cohort.quiet_window)
        if next_tick && next_tick < delivery.replay_deadline_at && !excluded?(delivery)
          delivery.update!(state: delivery.ever_ambiguous? ? "retryable_uncertain" : "planned",
            reason_code: ambiguous ? "provider_outcome_uncertain" : "attempt_not_started",
            attempt_lease_expires_at: nil, next_eligible_at: next_tick)
        else
          finish(delivery, now, delivery.ever_ambiguous? ? "timeout_quarantined" : "no_eligible_tick")
        end
      end
    end

    def elapsed_deadline(delivery, now)
      return "replay_deadline_expired" if delivery.replay_deadline_at && now >= delivery.replay_deadline_at
      return unless delivery.resolved_cutoff_at && now >= delivery.resolved_cutoff_at

      delivery.first_attempted_at ? "cutoff_expired_after_attempt" : "cutoff_expired"
    end

    def finish(delivery, now, reason)
      state = delivery.ever_ambiguous? ? "uncertain" : "expired"
      delivery.update!(state:, reason_code: reason, replay_body: nil, settled_at: now, next_eligible_at: nil,
        queue_lease_token: nil, queue_lease_expires_at: nil, attempt_lease_expires_at: nil)
      return unless required?(delivery) && !excluded?(delivery)

      occurrence = delivery.occurrence
      code = state == "uncertain" ? "required_mail_uncertain" : "required_mail_at_cutoff"
      CohortEmailAttentionItem.create_or_find_open!(cohort: occurrence.cohort, dedupe_key: "#{code}:delivery:#{delivery.id}",
        reason_code: code, schedule_revision_id: occurrence.schedule_revision_id, occurrence_id: occurrence.id,
        recipient_delivery_id: delivery.id)
    end

    def required?(delivery)
      rules = delivery.occurrence.message_snapshot["rules"]
      variant = rules&.fetch("variants", [])&.find { |item| item["key"] == delivery.variant_key }
      (variant || rules)&.fetch("category") == "required_logistics"
    end

    def excluded?(delivery)
      DataDeletionRequest.excluding_from_grade_exports.exists?(user_id: delivery.recipient_user_id)
    end
  end
end
