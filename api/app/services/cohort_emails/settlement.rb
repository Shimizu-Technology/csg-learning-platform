module CohortEmails
  class Settlement
    BACKOFF = [ 5.minutes, 15.minutes, 1.hour, 4.hours ].freeze
    REJECTIONS = [ 400, 401, 403, 422 ].freeze
    CUTOFF_STATES = %w[planned held review_required retryable_uncertain].freeze

    def initialize(clock: -> { Time.current })
      @clock = clock
    end

    def call(attempt, response)
      Transport.require_committed_transaction!
      provider_id, outcome = classify(response)
      address = json_object(attempt.replay_body)["to"] if provider_id
      accepted = with_delivery(attempt) do |delivery, user, membership, cohort|
        if provider_id
          accept(delivery, attempt, provider_id, address)
        elsif !delivery.scrubbed? && delivery.state == "authorized" &&
            attempt.attempt_token.present? && delivery.attempt_token == attempt.attempt_token &&
            delivery.attempt_number == attempt.attempt_number
          settle_failure(delivery, outcome, response, user, membership, cohort)
          false
        end
      end
      SchoolMailAcceptanceRecorder.drain_one!(provider_id) if accepted
    end

    def expire(candidate)
      Transport.require_committed_transaction!
      with_delivery(candidate, nonblocking: true) do |delivery, user, _membership, _cohort|
        next if delivery.scrubbed?

        now = @clock.call
        replay_elapsed = delivery.replay_body && delivery.replay_deadline_at <= now
        cutoff_elapsed = delivery.resolved_cutoff_at && delivery.resolved_cutoff_at <= now
        expired_authorization = delivery.state == "authorized" &&
          delivery.attempt_lease_expires_at && delivery.attempt_lease_expires_at <= now
        next unless replay_elapsed || (cutoff_elapsed && (CUTOFF_STATES.include?(delivery.state) || expired_authorization))

        delivery.ever_ambiguous ||= delivery.state.in?(%w[authorized retryable_uncertain])
        reason = if delivery.retry_invalidated?
          delivery.reason_code
        elsif replay_elapsed
          "replay_deadline_expired"
        else
          delivery.first_attempted_at ? "cutoff_expired_after_attempt" : "cutoff_expired"
        end
        state = cutoff_elapsed ? "expired" : "failed"
        terminal(delivery, now, state, reason, excluded: excluded?(user))
        true
      end
    rescue ActiveRecord::LockWaitTimeout
      false
    end

    private

    def with_delivery(candidate, nonblocking: false)
      school_id = candidate.school_id
      share = nonblocking ? "FOR SHARE NOWAIT" : "FOR SHARE"
      write = nonblocking ? "FOR NO KEY UPDATE NOWAIT" : "FOR NO KEY UPDATE"
      CohortEmailRecipientDelivery.uncached do
        CohortEmailRecipientDelivery.transaction do
          # NOWAIT handles the explicit locks. Bound waits on FK checks or
          # attention rows too so a maintenance pass can move to the next row.
          CohortEmailRecipientDelivery.connection.execute("SET LOCAL lock_timeout = '100ms'") if nonblocking
          user = User.lock(share).find_by(id: candidate.recipient_user_id) if candidate.recipient_user_id # L4
          if !nonblocking && user && candidate.attempt_required_logistics == false
            membership = SchoolMembership.lock(share).find_by(school_id: candidate.school_id, user_id: user.id) # L5
          end
          occurrence = CohortEmailOccurrence.find_by(id: candidate.occurrence_id, school_id:)
          next unless occurrence

          cohort = Cohort.lock(share).find_by(id: occurrence.cohort_id, school_id:) # L6
          next unless cohort

          delivery = CohortEmailRecipientDelivery.lock(write).find_by(id: candidate.id, school_id:, occurrence_id: occurrence.id) # L11
          next unless delivery
          next if !delivery.scrubbed? && delivery.recipient_user_id != candidate.recipient_user_id

          # The initial lookup only locates the cohort. Lifecycle writers may
          # have committed while we were waiting to acquire the cohort fence.
          occurrence.reload
          delivery.association(:occurrence).target = occurrence
          occurrence.association(:cohort).target = cohort
          yield delivery, user, membership, cohort
        end
      end
    end

    def classify(response)
      return [ nil, response ] if response.is_a?(Symbol)

      status = response.status
      if (200..299).cover?(status)
        id = json_object(response.body)["id"]
        return [ id, :accepted ] if id.is_a?(String) && id.ascii_only? && id.match?(/\A[a-zA-Z0-9_-]{1,100}\z/)
      elsif status == 409 && json_object(response.body)["name"] == "invalid_idempotent_request"
        return [ nil, :payload_mismatch ]
      elsif status == 429
        return [ nil, :transient ]
      elsif REJECTIONS.include?(status)
        return [ nil, :rejected ]
      end
      [ nil, :ambiguous ]
    end

    def json_object(body)
      value = JSON.parse(body.to_s)
      value.is_a?(Hash) ? value : {}
    rescue JSON::ParserError, EncodingError
      {}
    end

    def accept(delivery, attempt, provider_id, address)
      return unless attempt.attempt_number.positive? && attempt.attempt_token.present?

      if delivery.scrubbed?
        delivery.update_columns(state: "accepted") if delivery.state == "uncertain"
        return
      end
      return if delivery.state == "accepted" || delivery.attempt_number < attempt.attempt_number
      return if delivery.attempt_number == attempt.attempt_number && delivery.attempt_token.present? &&
        delivery.attempt_token != attempt.attempt_token

      return unless address.is_a?(String) && address.present?

      now = @clock.call
      # A trusted receipt can reconcile an older attempt after reclaim or expiry.
      delivery.update!(closed_attributes(now).merge(state: "accepted", reason_code: nil, provider_id:))
      SchoolMailAcceptanceRecorder.enqueue_in_transaction!(school_id: delivery.school_id,
        recipient_digest: SchoolMailDelivery.recipient_digest(address), provider_id:)
      resolve_attention(delivery, now, "cleared_automatically")
      true
    end

    def settle_failure(delivery, outcome, response, user, membership, cohort)
      now = @clock.call
      # The current attempt can still prove zero bytes after its lease expires.
      unless outcome == :not_started
        delivery.ever_ambiguous ||= outcome.in?(%i[ambiguous payload_mismatch]) ||
          delivery.attempt_lease_expires_at.nil? || now >= delivery.attempt_lease_expires_at
      end
      return terminal(delivery, now, "skipped", "not_eligible_for_email", excluded: true) if excluded?(user)

      if delivery.attempt_required_logistics == false && membership && !membership.effective_optional_cohort_email_enabled?(user)
        return terminal(delivery, now, "skipped", "optional_opt_out")
      end

      case outcome
      when :payload_mismatch
        terminal(delivery, now, "uncertain", "idempotency_payload_mismatch")
      when :rejected
        DeliverySignals.failure!(delivery.school_id, :email, now:)
        terminal(delivery, now, "failed", "provider_rejected")
      else
        if delivery.retry_invalidated?
          state, reason = invalidated_failure(delivery, now)
          terminal(delivery, now, state, reason)
        else
          retry_or_close(delivery, now, outcome, response, cohort.quiet_window)
        end
      end
    end

    def invalidated_failure(delivery, now)
      return [ "cancelled", delivery.reason_code ] unless delivery.reason_code == "reapproval_required"
      return [ "uncertain", delivery.reason_code ] if delivery.ever_ambiguous?
      return [ "expired", "cutoff_expired_after_attempt" ] if delivery.resolved_cutoff_at && now >= delivery.resolved_cutoff_at

      [ "failed", delivery.reason_code ]
    end

    def retry_or_close(delivery, now, outcome, response, quiet_window)
      from = now
      unless outcome == :not_started
        from += BACKOFF.fetch([ delivery.attempt_number - 1, BACKOFF.size - 1 ].min)
        from = [ from, retry_after(response.headers, now) ].compact.max if response.is_a?(Transport::Response)
      end

      deadline = [ delivery.replay_deadline_at, delivery.resolved_cutoff_at ].compact.min
      tick = WindowCalculator.next_eligible_tick(delivery, from:, quiet_window:, deadline:) if deadline && from < deadline
      if tick && tick < deadline
        delivery.update!(state: delivery.ever_ambiguous? ? "retryable_uncertain" : "planned",
          reason_code: nil, attempt_token: nil, attempt_lease_expires_at: nil, next_eligible_at: tick,
          queue_lease_token: nil, queue_lease_expires_at: nil)
      else
        state = outcome == :not_started ? "expired" : "failed"
        reason = if now >= delivery.replay_deadline_at
          "replay_deadline_expired"
        elsif delivery.resolved_cutoff_at && now >= delivery.resolved_cutoff_at
          "cutoff_expired_after_attempt"
        elsif delivery.ever_ambiguous?
          "timeout_quarantined"
        else
          "no_eligible_tick"
        end
        terminal(delivery, now, state, reason)
      end
    end

    def retry_after(headers, now)
      value = if headers.is_a?(Hash)
        headers.find { |name, _| name.to_s.casecmp?("Retry-After") }&.last
      else
        headers.to_s.lines.grep(/\ARetry-After:/i).last&.split(":", 2)&.last
      end
      value = value.to_s.strip
      return if value.empty?
      # A longer value exceeds the fixed replay horizon.
      return now + [ value.to_i, 1.day.to_i ].min if value.match?(/\A[0-9]+\z/)

      Time.httpdate(value)
    rescue ArgumentError
      nil
    end

    def excluded?(user)
      !user || DataDeletionRequest.excluding_from_grade_exports.exists?(user_id: user.id)
    end

    def terminal(delivery, now, state, reason, excluded: false)
      state = "uncertain" if delivery.ever_ambiguous?
      delivery.update!(closed_attributes(now).merge(state:, reason_code: reason))
      return resolve_attention(delivery, now, "no_longer_applicable") if excluded
      return if reason == "resolved_separately" || delivery.occurrence.resolved_separately?
      return if delivery.attempt_required_logistics == false || (delivery.first_attempted_at.nil? && !required_by_snapshot?(delivery))

      code = { "uncertain" => "required_mail_uncertain", "expired" => "required_mail_at_cutoff",
        "failed" => "required_mail_failed" }[state]
      return unless code

      occurrence = delivery.occurrence
      CohortEmailAttentionItem.create_or_find_open!(cohort: occurrence.cohort, dedupe_key: "#{code}:delivery:#{delivery.id}",
        reason_code: code, schedule_revision_id: occurrence.schedule_revision_id, occurrence_id: occurrence.id,
        recipient_delivery_id: delivery.id, cohort_locked: true)
    end

    def required_by_snapshot?(delivery)
      rules = delivery.occurrence.message_snapshot["rules"]
      variant = rules&.fetch("variants", [])&.find { |item| item["key"] == delivery.variant_key }
      (variant || rules)&.fetch("category", nil) == "required_logistics"
    end

    def closed_attributes(now)
      { replay_body: nil, settled_at: now, next_eligible_at: nil, queue_lease_token: nil,
        queue_lease_expires_at: nil, attempt_token: nil, attempt_lease_expires_at: nil }
    end

    def resolve_attention(delivery, now, resolution)
      items = CohortEmailAttentionItem.open.where(school_id: delivery.school_id, cohort_id: delivery.occurrence.cohort_id,
        recipient_delivery_id: delivery.id)
      items.order(:id).lock("FOR NO KEY UPDATE").each do |item|
        item.update!(resolved_at: now, resolution_code: resolution)
      end
    end
  end
end
