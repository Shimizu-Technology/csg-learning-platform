module CohortEmails
  class Settlement
    BACKOFF = [ 5.minutes, 15.minutes, 1.hour, 4.hours ].freeze
    REJECTIONS = [ 400, 401, 403, 422 ].freeze
    CUTOFF_STATES = %w[planned held review_required retryable_uncertain].freeze
    STALE_TERMINAL_ATTENTION = %w[reapproval_required signer_needs_reassignment required_mail_held].freeze

    def initialize(clock: -> { Time.current }, live_clock: clock)
      @clock, @live_clock = clock, live_clock
    end

    def call(attempt, response, drain_acceptance: true)
      Transport.require_committed_transaction!
      provider_id, outcome = classify(response)
      address = json_object(attempt.replay_body)["to"] if provider_id
      accepted = if provider_id
        accept_fast(attempt, provider_id, address)
      else
        with_delivery(attempt) do |delivery, user, membership, cohort|
          if !delivery.scrubbed? && delivery.state == "authorized" &&
              attempt.attempt_token.present? && delivery.attempt_token == attempt.attempt_token &&
              delivery.attempt_number == attempt.attempt_number
            settle_failure(delivery, outcome, response, user, membership, cohort)
          end
          false
        end
      end
      SchoolMailAcceptanceRecorder.drain_one!(provider_id) if accepted && drain_acceptance
      accepted ? provider_id : nil
    end

    def expire(candidate)
      Transport.require_committed_transaction!
      with_delivery(candidate, nonblocking: true) do |delivery, user, membership, cohort|
        next false if delivery.scrubbed?

        now = @clock.call
        live_now = @live_clock.call
        replay_elapsed = delivery.replay_body && delivery.replay_deadline_at <= live_now
        cutoff_elapsed = delivery.resolved_cutoff_at && delivery.resolved_cutoff_at <= now
        expired_authorization = delivery.state == "authorized" &&
          delivery.attempt_lease_expires_at && delivery.attempt_lease_expires_at <= live_now
        next false unless replay_elapsed || (cutoff_elapsed && (CUTOFF_STATES.include?(delivery.state) || expired_authorization))

        delivery.ever_ambiguous ||= delivery.state.in?(%w[authorized retryable_uncertain])
        if unattempted_update_review_ineligible?(delivery, user, membership, cohort, now) ||
            delivery.reason_code == "not_eligible_for_email" ||
            signer_review_ineligible?(delivery, user, membership, cohort, now)
          terminal(delivery, now, "skipped", "not_eligible_for_email", excluded: true)
          next true
        end
        reason = if delivery.retry_invalidated?
          delivery.reason_code
        elsif replay_elapsed
          "replay_deadline_expired"
        else
          delivery.first_attempted_at ? "cutoff_expired_after_attempt" : "cutoff_expired"
        end
        state = cutoff_elapsed ? "expired" : "failed"
        clear_signer_flags = eligible_to_clear_signer_flags?(delivery, user, membership, cohort, now)
        terminal(delivery, now, state, reason, excluded: excluded?(user), clear_signer_flags:)
        true
      end || false
    rescue ActiveRecord::LockWaitTimeout
      :locked
    end

    # Fenced L4->L5->L6->L11->L12 recheck for an unattempted pre-cutoff
    # signer-review row previously marked signer_review_ineligible whose
    # recipient appeared eligible again on a subsequent authority loss.
    def recheck_signer_review(candidate)
      Transport.require_committed_transaction!
      with_delivery(candidate, nonblocking: true) do |delivery, user, membership, cohort|
        next false if delivery.scrubbed?
        next false unless delivery.dispatch_timing.is_a?(Hash) && delivery.dispatch_timing["signer_review_recheck"] == true

        now = @clock.call
        occurrence = delivery.occurrence
        if delivery.state != "review_required" || delivery.reason_code != DeletionHandler::REVIEW ||
            ScheduleReconciler.attempted?(delivery) || occurrence.state == "cancelled" ||
            occurrence.resolved_separately? || cohort.archived?
          delivery.update!(dispatch_timing: delivery.dispatch_timing.except("signer_review_recheck"))
          next true
        end
        next false if delivery.resolved_cutoff_at && delivery.resolved_cutoff_at <= now

        ineligible = DeletionHandler.recipient_ineligible?(
          delivery:, occurrence:, cohort:, user:, membership:, now:,
          excluded: excluded?(user), check_optional_opt_out: false
        )
        if ineligible
          timing = delivery.dispatch_timing.except("signer_review_recheck").merge("signer_review_ineligible" => true)
          delivery.update!(dispatch_timing: timing)
          AdHocIntent.resolve_delivery_attention_and_summary!(delivery, now)
        else
          timing = delivery.dispatch_timing.except("signer_review_ineligible", "signer_review_recheck")
          delivery.update!(dispatch_timing: timing)
          if DeletionHandler.definite_required_unattempted?(occurrence)
            CohortEmailAttentionItem.create_or_find_open!(
              cohort:,
              dedupe_key: "#{DeletionHandler::REVIEW}:delivery:#{delivery.id}",
              reason_code: DeletionHandler::REVIEW,
              schedule_revision_id: occurrence.schedule_revision_id,
              occurrence_id: occurrence.id,
              recipient_delivery_id: delivery.id,
              cohort_locked: true
            )
          elsif occurrence.schedule_revision_id.nil?
            CohortEmailAttentionItem.create_or_find_open!(
              cohort:,
              dedupe_key: "#{DeletionHandler::REVIEW}:occurrence:#{occurrence.id}",
              reason_code: DeletionHandler::REVIEW,
              occurrence_id: occurrence.id,
              cohort_locked: true
            )
          end
        end
        true
      end || false
    rescue ActiveRecord::LockWaitTimeout
      :locked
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
          occurrence = CohortEmailOccurrence.find_by(id: candidate.occurrence_id, school_id:)
          next unless occurrence

          if user
            membership = SchoolMembership.lock(share).find_by(school_id: candidate.school_id, user_id: user.id) # L5
          end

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

    def accept_fast(attempt, provider_id, address)
      return false unless attempt.attempt_number.positive? && attempt.attempt_token.present? &&
        address.is_a?(String) && address.present?

      cohort_id = if attempt.association(:occurrence).loaded? && attempt.occurrence
        attempt.occurrence.cohort_id
      else
        CohortEmailOccurrence.where(id: attempt.occurrence_id, school_id: attempt.school_id).pick(:cohort_id)
      end
      return false unless cohort_id

      accepted = CohortEmailRecipientDelivery.uncached do
        CohortEmailRecipientDelivery.transaction do
          now = @clock.call
          binds = {
            recipient_user_id: attempt.recipient_user_id,
            cohort_id: cohort_id,
            school_id: attempt.school_id,
            id: attempt.id,
            occurrence_id: attempt.occurrence_id,
            provider_id: provider_id,
            now: now,
            attempt_number: attempt.attempt_number,
            attempt_token: attempt.attempt_token
          }
          sql = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, binds ])
            WITH l4 AS MATERIALIZED (
              SELECT id FROM users WHERE id = :recipient_user_id FOR SHARE
            ),
            l6 AS MATERIALIZED (
              SELECT id FROM cohorts
              WHERE id = :cohort_id AND school_id = :school_id
                AND (SELECT COUNT(*) FROM l4) >= 0
              FOR SHARE
            ),
            locked AS MATERIALIZED (
              SELECT d.id, d.school_id, d.occurrence_id, d.state, d.scrubbed,
                     d.recipient_user_id, d.attempt_number, d.attempt_token, d.ever_ambiguous,
                     (COALESCE(d.dispatch_timing ->> 'signer_invalidated', 'false') = 'true'
                       OR COALESCE(d.dispatch_timing ->> 'signer_review_ineligible', 'false') = 'true') AS signer_attributed
              FROM cohort_email_recipient_deliveries d
              WHERE d.id = :id AND d.school_id = :school_id AND d.occurrence_id = :occurrence_id
                AND EXISTS (SELECT 1 FROM l6)
              FOR NO KEY UPDATE OF d
            ),
            scrubbed_accept AS (
              UPDATE cohort_email_recipient_deliveries d
              SET state = 'accepted'
              FROM locked
              WHERE d.id = locked.id AND locked.scrubbed AND locked.state = 'uncertain'
              RETURNING d.id
            ),
            normal_accept AS (
              UPDATE cohort_email_recipient_deliveries d
              SET state = 'accepted',
                  reason_code = NULL,
                  provider_id = :provider_id,
                  replay_body = NULL,
                  settled_at = :now,
                  next_eligible_at = NULL,
                  queue_lease_token = NULL,
                  queue_lease_expires_at = NULL,
                  attempt_token = NULL,
                  attempt_lease_expires_at = NULL,
                  updated_at = :now
              FROM locked
              WHERE d.id = locked.id
                AND NOT locked.scrubbed
                AND NOT locked.signer_attributed
                AND locked.recipient_user_id IS NOT DISTINCT FROM :recipient_user_id
                AND locked.state <> 'accepted'
                AND locked.attempt_number >= :attempt_number
                AND (locked.attempt_number > :attempt_number OR locked.attempt_token IS NULL OR locked.attempt_token = :attempt_token)
              RETURNING d.id
            ),
            resolved_attention AS (
              UPDATE cohort_email_attention_items a
              SET resolved_at = :now, resolution_code = 'cleared_automatically', updated_at = :now
              FROM normal_accept na
              WHERE a.school_id = :school_id
                AND a.cohort_id = :cohort_id
                AND a.recipient_delivery_id = na.id
                AND a.resolved_at IS NULL
              RETURNING a.id
            )
            SELECT EXISTS (SELECT 1 FROM normal_accept) AS accepted,
                   (SELECT COUNT(*) FROM scrubbed_accept) AS scrubbed_count,
                   (SELECT COUNT(*) FROM resolved_attention) AS resolved_count,
                   COALESCE((
                     SELECT locked.attempt_number > :attempt_number
                         OR locked.ever_ambiguous
                         OR locked.state <> 'authorized'
                     FROM locked
                   ), FALSE) AS needs_attention_recheck,
                   COALESCE((
                     SELECT locked.signer_attributed
                        AND NOT locked.scrubbed
                        AND locked.recipient_user_id IS NOT DISTINCT FROM :recipient_user_id
                        AND locked.state <> 'accepted'
                        AND locked.attempt_number >= :attempt_number
                        AND (locked.attempt_number > :attempt_number OR locked.attempt_token IS NULL OR locked.attempt_token = :attempt_token)
                     FROM locked
                   ), FALSE) AS needs_signer_accept
          SQL
          row = CohortEmailRecipientDelivery.connection.exec_query(sql, "CohortEmailSettlement Accept").rows.first
          bool = ActiveModel::Type::Boolean.new
          accepted_row = bool.cast(row&.first)
          needs_attention_recheck = bool.cast(row&.[](3))
          needs_signer_accept = bool.cast(row&.[](4))
          next :signer_accept if needs_signer_accept

          if accepted_row
            if needs_attention_recheck
              recheck_sql = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, { now:, school_id: attempt.school_id, cohort_id:, id: attempt.id } ])
                UPDATE cohort_email_attention_items
                SET resolved_at = :now, resolution_code = 'cleared_automatically', updated_at = :now
                WHERE school_id = :school_id
                  AND cohort_id = :cohort_id
                  AND recipient_delivery_id = :id
                  AND resolved_at IS NULL
              SQL
              CohortEmailRecipientDelivery.connection.exec_update(recheck_sql, "CohortEmailSettlement RecheckAttention")
            end
            SchoolMailAcceptanceRecorder.enqueue_in_transaction!(school_id: attempt.school_id,
              recipient_digest: SchoolMailDelivery.recipient_digest(address), provider_id:)
          end
          accepted_row
        end
      end
      return accept_signer_attributed(attempt, provider_id, address) if accepted == :signer_accept

      accepted
    end

    # Signer-attributed late 2xx receipts lock L4->L5->L6->L11->L12 so current
    # recipient eligibility is checked before clearing reason_code. Keeps
    # receipt idempotency, scrubbed acceptance, and ordered L12 semantics.
    def accept_signer_attributed(attempt, provider_id, address)
      with_delivery(attempt) do |delivery, user, membership, cohort|
        if delivery.scrubbed?
          delivery.update_columns(state: "accepted") if delivery.state == "uncertain"
          next false
        end

        next false unless delivery.state != "accepted" &&
          delivery.attempt_number >= attempt.attempt_number &&
          (delivery.attempt_number > attempt.attempt_number ||
            delivery.attempt_token.nil? ||
            delivery.attempt_token == attempt.attempt_token)

        now = @clock.call
        ineligible = delivery.reason_code == "not_eligible_for_email" ||
          ((DeletionHandler.signer_attributed?(delivery) || AttentionManager.signer_review_ineligible_hidden?(delivery)) &&
            DeletionHandler.recipient_ineligible?(
              delivery:, occurrence: delivery.occurrence, cohort:, user:, membership:, now:,
              excluded: excluded?(user)
            ))
        attrs = closed_attributes(now).merge(state: "accepted", reason_code: nil, provider_id:)
        if ineligible
          timing = (delivery.dispatch_timing || {}).except(*DeletionHandler::EPHEMERAL_SIGNER_TIMING_KEYS)
            .merge("signer_review_ineligible" => true)
          attrs[:dispatch_timing] = timing unless timing == delivery.dispatch_timing
        elsif delivery.dispatch_timing.is_a?(Hash) &&
            DeletionHandler::SIGNER_TIMING_KEYS.any? { |key| delivery.dispatch_timing.key?(key) }
          attrs[:dispatch_timing] = delivery.dispatch_timing.except(*DeletionHandler::SIGNER_TIMING_KEYS)
        end
        delivery.update!(attrs)
        AdHocIntent.resolve_delivery_attention_and_summary!(delivery, now, resolution: "cleared_automatically")
        SchoolMailAcceptanceRecorder.enqueue_in_transaction!(school_id: delivery.school_id,
          recipient_digest: SchoolMailDelivery.recipient_digest(address), provider_id:)
        true
      end || false
    end

    def settle_failure(delivery, outcome, response, user, membership, cohort)
      now = @clock.call
      live_now = @live_clock.call
      # The current attempt can still prove zero bytes after its lease expires.
      unless outcome == :not_started
        delivery.ever_ambiguous ||= outcome.in?(%i[ambiguous payload_mismatch]) ||
          delivery.attempt_lease_expires_at.nil? || live_now >= delivery.attempt_lease_expires_at
      end
      if excluded?(user) || delivery.reason_code == "not_eligible_for_email" ||
          signer_invalidated_ineligible?(delivery, user, membership, cohort, now)
        return terminal(delivery, now, "skipped", "not_eligible_for_email", excluded: true)
      end

      if delivery.attempt_required_logistics == false && membership && !membership.effective_optional_cohort_email_enabled?(user)
        return terminal(delivery, now, "skipped", "optional_opt_out")
      end

      clear_signer_flags = eligible_to_clear_signer_flags?(delivery, user, membership, cohort, now)
      case outcome
      when :payload_mismatch
        terminal(delivery, now, "uncertain", "idempotency_payload_mismatch", clear_signer_flags:)
      when :rejected
        DeliverySignals.failure!(delivery.school_id, :email, now:)
        terminal(delivery, now, "failed", "provider_rejected", clear_signer_flags:)
      else
        if delivery.retry_invalidated?
          state, reason = invalidated_failure(delivery, now)
          terminal(delivery, now, state, reason, clear_signer_flags:)
        else
          retry_or_close(delivery, now, live_now, outcome, response, cohort.quiet_window, clear_signer_flags:)
        end
      end
    end

    def invalidated_failure(delivery, now)
      return [ "cancelled", delivery.reason_code ] unless delivery.reason_code == "reapproval_required"
      return [ "uncertain", delivery.reason_code ] if delivery.ever_ambiguous?
      return [ "expired", "cutoff_expired_after_attempt" ] if delivery.resolved_cutoff_at && now >= delivery.resolved_cutoff_at

      [ "failed", delivery.reason_code ]
    end

    def retry_or_close(delivery, now, live_now, outcome, response, quiet_window, clear_signer_flags: false)
      from = now
      unless outcome == :not_started
        from += BACKOFF.fetch([ delivery.attempt_number - 1, BACKOFF.size - 1 ].min)
        from = [ from, retry_after(response.headers, now) ].compact.max if response.is_a?(Transport::Response)
      end

      replay_limit = delivery.replay_deadline_at ? now + (delivery.replay_deadline_at - live_now) : nil
      deadline = [ replay_limit, delivery.resolved_cutoff_at ].compact.min
      tick = WindowCalculator.next_eligible_tick(delivery, from:, quiet_window:, deadline:) if deadline && from < deadline
      if tick && tick < deadline
        delivery.update!(state: delivery.ever_ambiguous? ? "retryable_uncertain" : "planned",
          reason_code: nil, attempt_token: nil, attempt_lease_expires_at: nil, next_eligible_at: tick,
          queue_lease_token: nil, queue_lease_expires_at: nil)
      else
        state = outcome == :not_started ? "expired" : "failed"
        reason = if delivery.replay_deadline_at && live_now >= delivery.replay_deadline_at
          "replay_deadline_expired"
        elsif delivery.resolved_cutoff_at && now >= delivery.resolved_cutoff_at
          "cutoff_expired_after_attempt"
        elsif delivery.ever_ambiguous?
          "timeout_quarantined"
        else
          "no_eligible_tick"
        end
        terminal(delivery, now, state, reason, clear_signer_flags:)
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

    def unattempted_update_review_ineligible?(delivery, user, membership, cohort, now)
      return false unless delivery.state == "review_required" && delivery.first_attempted_at.nil? &&
        delivery.attempt_number.zero? && !delivery.ever_ambiguous? &&
        AdHocIntent.occurrence?(delivery.occurrence) && delivery.occurrence.source_kind == UpdateEmail::SOURCE_KIND
      return false if excluded?(user)

      rules = delivery.occurrence.message_snapshot["rules"]
      return false unless rules.is_a?(Hash)

      learners, staff = AdHocIntent.recipients(
        cohort,
        users: [ user ],
        memberships: [ membership ].compact,
        now:,
        students: rules.dig("audience", "students"),
        staff: rules.dig("audience", "staff"),
        category: rules["category"]
      )
      !(learners.include?(user.id) || staff.include?(user.id))
    end

    def signer_invalidated_ineligible?(delivery, user, membership, cohort, now)
      return false unless DeletionHandler.signer_invalidated_in_flight?(delivery)

      DeletionHandler.recipient_ineligible?(
        delivery:, occurrence: delivery.occurrence, cohort:, user:, membership:, now:, excluded: false
      )
    end

    def signer_review_ineligible?(delivery, user, membership, cohort, now)
      return false unless DeletionHandler.signer_invalidated_in_flight?(delivery) ||
        DeletionHandler.unattempted_signer_review?(delivery)

      DeletionHandler.recipient_ineligible?(
        delivery:, occurrence: delivery.occurrence, cohort:, user:, membership:, now:,
        excluded: excluded?(user),
        check_optional_opt_out: check_optional_opt_out?(delivery)
      )
    end

    def eligible_to_clear_signer_flags?(delivery, user, membership, cohort, now)
      return false if excluded?(user)
      return true unless AttentionManager.signer_review_ineligible_hidden?(delivery)

      !DeletionHandler.recipient_ineligible?(
        delivery:, occurrence: delivery.occurrence, cohort:, user:, membership:, now:,
        excluded: false,
        check_optional_opt_out: check_optional_opt_out?(delivery)
      )
    end

    def check_optional_opt_out?(delivery)
      !ScheduleReconciler.attempted?(delivery) &&
        !(delivery.dispatch_timing.is_a?(Hash) && delivery.dispatch_timing["signer_cutoff_required"] == true)
    end

    def terminal(delivery, now, state, reason, excluded: false, clear_signer_flags: false)
      state = "uncertain" if delivery.ever_ambiguous?
      # Capture classification before update! clears signer flags/reason_code.
      required = !excluded && required_for_terminal_alert?(delivery)
      attrs = closed_attributes(now).merge(state:, reason_code: reason)
      if excluded && DeletionHandler.signer_attributed?(delivery)
        timing = (delivery.dispatch_timing || {}).except(*DeletionHandler::EPHEMERAL_SIGNER_TIMING_KEYS)
          .merge("signer_review_ineligible" => true)
        attrs[:dispatch_timing] = timing unless timing == delivery.dispatch_timing
      elsif !excluded && clear_signer_flags && delivery.dispatch_timing.is_a?(Hash) &&
          DeletionHandler::SIGNER_TIMING_KEYS.any? { |key| delivery.dispatch_timing.key?(key) }
        attrs[:dispatch_timing] = delivery.dispatch_timing.except(*DeletionHandler::SIGNER_TIMING_KEYS)
      elsif delivery.dispatch_timing.is_a?(Hash) &&
          DeletionHandler::EPHEMERAL_SIGNER_TIMING_KEYS.any? { |key| delivery.dispatch_timing.key?(key) }
        attrs[:dispatch_timing] = delivery.dispatch_timing.except(*DeletionHandler::EPHEMERAL_SIGNER_TIMING_KEYS)
      end
      delivery.update!(attrs)
      if excluded
        AdHocIntent.resolve_delivery_attention_and_summary!(delivery, now)
        return
      end

      AdHocIntent.resolve_delivery_attention_and_summary!(delivery, now, reasons: STALE_TERMINAL_ATTENTION)
      return if reason == "resolved_separately" || delivery.occurrence.resolved_separately?
      return unless required

      code = { "uncertain" => "required_mail_uncertain", "expired" => "required_mail_at_cutoff",
        "failed" => "required_mail_failed" }[state]
      return unless code

      occurrence = delivery.occurrence
      CohortEmailAttentionItem.create_or_find_open!(cohort: occurrence.cohort, dedupe_key: "#{code}:delivery:#{delivery.id}",
        reason_code: code, schedule_revision_id: occurrence.schedule_revision_id, occurrence_id: occurrence.id,
        recipient_delivery_id: delivery.id, cohort_locked: true)
    end

    def required_for_terminal_alert?(delivery)
      return delivery.attempt_required_logistics != false if ScheduleReconciler.attempted?(delivery)

      if DeletionHandler.unattempted_signer_review?(delivery)
        if delivery.dispatch_timing.is_a?(Hash) && delivery.dispatch_timing.key?("signer_cutoff_required")
          return delivery.dispatch_timing["signer_cutoff_required"] == true
        end
        return DeletionHandler.definite_required_unattempted?(delivery.occurrence)
      end

      required_by_snapshot?(delivery)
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
  end
end
