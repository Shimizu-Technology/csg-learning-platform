module CohortEmails
  # The dispatcher will supply an approved request and handle provider receipts.
  # This service owns deadline-related transitions for a single attempt.
  class DeliveryAttempt
    CLAIMABLE = %w[planned held retryable_uncertain authorized].freeze
    Result = Data.define(:attempt, :response)
    Authorization = Data.define(:school, :setting, :users, :memberships, :cohort, :control,
      :configuration, :role_assignments, :revision, :occurrence)

    def initialize(transport:, clock: -> { Time.current })
      @transport, @clock = transport, clock
    end

    # Prefetch every referenced people-role assignment before calling. A changed assignment
    # rejects this claim so the caller can retry with fresh inputs in a new transaction.
    # The final predicate consumes these locked records and the fresh delivery.
    # It may return the serialized first-attempt body. It must not perform
    # external work or change a replay variant. The optional admission callback
    # may register post-commit charging once preparation and timing pass.
    def call(delivery, body: nil, queue_token: nil, signer_ids: {}, approved_signer_ids: [],
      admit: nil, remaining: nil, on_handled: nil, &authorize)
      raise ArgumentError, "Attempt authorization is required" unless authorize

      attempt, quiet_window = claim(delivery, body:, queue_token:, signer_ids:, approved_signer_ids:, authorize:,
        admit:, remaining:, on_handled:)
      return unless attempt

      options = { quiet_window: }
      options[:remaining] = remaining if remaining
      response = @transport.post!(attempt, **options)
      Result.new(attempt:, response:)
    rescue Transport::NotStarted
      settle_interrupted(attempt, ambiguous: false)
      nil
    rescue Transport::Uncertain
      settle_interrupted(attempt, ambiguous: true)
      nil
    end

    private

    def claim(candidate, body:, queue_token:, signer_ids:, approved_signer_ids:, authorize:, admit:, remaining:, on_handled:)
      # Own the outer transaction. An open caller transaction could already hold
      # higher locks and would also postpone the in-flight authorization commit.
      Transport.require_committed_transaction!

      CohortEmailRecipientDelivery.uncached do
        CohortEmailRecipientDelivery.transaction do |transaction|
          locks = lock_authorization(candidate, signer_ids:, approved_signer_ids:)
          occurrence = CohortEmailOccurrence.lock("FOR SHARE").find(candidate.occurrence_id) # L10
          delivery = CohortEmailRecipientDelivery.lock("FOR NO KEY UPDATE").find(candidate.id) # L11

          occurrence.association(:cohort).target = locks.cohort
          delivery.association(:occurrence).target = occurrence
          locks = locks.with(occurrence:)
          now = @clock.call
          next if delivery.scrubbed? || !CLAIMABLE.include?(delivery.state)
          # A stale candidate must never authorize for a recipient we did not prelock.
          next if delivery.recipient_user_id && delivery.recipient_user_id != candidate.recipient_user_id
          next unless signer_ids == signer_ids.keys.index_with { |key| locks.role_assignments[key]&.staff_user_id }
          if queue_token
            next unless delivery.queue_lease_token == queue_token && delivery.queue_lease_expires_at && delivery.queue_lease_expires_at > now
          else
            next if delivery.queue_lease_expires_at && delivery.queue_lease_expires_at > now
          end
          next if delivery.state == "authorized" && delivery.attempt_lease_expires_at && delivery.attempt_lease_expires_at > now

          next unless pass_time?(remaining)

          result = authorize_locked(delivery, locks, now, body:, authorize:, admit:, remaining:)
          if on_handled && queue_token && delivery.queue_lease_token.nil?
            transaction.after_commit(&on_handled)
          end
          result
        end
      end
    end

    def authorize_locked(delivery, locks, now, body:, authorize:, admit:, remaining:)
      occurrence = locks.occurrence
      reclaim = delivery.state == "authorized"
      delivery.ever_ambiguous = true if reclaim || delivery.state == "retryable_uncertain"
      if delivery.recipient_user_id.nil? || excluded?(delivery)
        settle_excluded(delivery, now)
        return
      end

      unless current_approval?(locks, occurrence)
        if delivery.ever_ambiguous?
          finish(delivery, now, nil, state: "uncertain")
        else
          release_queue_lease(delivery)
        end
        return
      end

      if (reason = elapsed_deadline(delivery, now))
        finish(delivery, now, reason)
        return
      end

      if reclaim
        delivery.update!(state: "retryable_uncertain", reason_code: nil, attempt_token: nil, attempt_lease_expires_at: nil)
      end
      if locks.control&.paused_at || (delivery.next_eligible_at && now < delivery.next_eligible_at)
        release_queue_lease(delivery)
        return
      end
      quiet_window = locks.cohort.quiet_window
      return unless window_open?(delivery, now, quiet_window)

      replay = delivery.first_attempted_at || delivery.attempt_number.positive? ||
        delivery.ever_ambiguous? || delivery.replay_body.present?
      if replay
        approval_digest = approval_digest(occurrence, delivery)
        required = required_by_snapshot?(occurrence, delivery)
        unless replay_allowed?(delivery, occurrence, approval_digest, required, body)
          reject_replay(delivery, now, current_required: required)
          return
        end
      end

      variant = delivery.variant_key
      approval = authorize.call(delivery, locks)
      return unless approval

      request = replay ? delivery.replay_body : (body || (approval if approval.is_a?(String)))
      return if request.blank?
      raise ArgumentError, "A replay must keep its authorized variant" if replay && delivery.variant_key != variant

      now = @clock.call
      if (reason = elapsed_deadline(delivery, now))
        finish(delivery, now, reason)
        return
      end
      return unless window_open?(delivery, now, quiet_window)

      raise ActiveRecord::Rollback unless pass_time?(remaining)

      if admit
        # A successful budget read registers a charge on this savepoint.
        # Discard it if time advances past a gate during admission.
        admitted = nil
        CohortEmailRecipientDelivery.transaction(requires_new: true) do
          admitted = admit.call(delivery, locks, now)
          now = @clock.call
          raise ActiveRecord::Rollback unless pass_time?(remaining)

          if admitted && (elapsed_deadline(delivery, now) ||
            !WindowCalculator.eligible_at?(delivery, instant: now, quiet_window:))
            raise ActiveRecord::Rollback
          end
        end
        raise ActiveRecord::Rollback unless pass_time?(remaining)

        return unless admitted
        if (reason = elapsed_deadline(delivery, now))
          finish(delivery, now, reason)
          return
        end
        return unless window_open?(delivery, now, quiet_window)
      end

      unless replay
        approval_digest = approval_digest(occurrence, delivery)
        required = required_by_snapshot?(occurrence, delivery)
      end

      raise ActiveRecord::Rollback unless pass_time?(remaining)

      deadline = delivery.replay_deadline_at || now + 23.hours
      delivery.update!(state: "authorized", reason_code: nil, attempt_token: SecureRandom.uuid,
        attempt_number: delivery.attempt_number + 1, first_attempted_at: delivery.first_attempted_at || now,
        replay_body: request, replay_deadline_at: deadline, attempt_lease_expires_at: [ now + 2.minutes, deadline ].min,
        attempt_approval_digest: approval_digest, attempt_required_logistics: required,
        queue_lease_token: nil, queue_lease_expires_at: nil)
      raise ActiveRecord::Rollback unless pass_time?(remaining)

      [ delivery, quiet_window ]
    end

    # Acquire the dispatcher's earlier fences inside Tx Auth, before reading
    # the final occurrence/delivery state. This phase never calls the predicate.
    def lock_authorization(candidate, signer_ids:, approved_signer_ids:)
      school = School.lock("FOR SHARE").find(candidate.school_id) # L1
      setting = SchoolSetting.lock("FOR SHARE").find_by(school_id: school.id) # L2
      user_ids = [ candidate.recipient_user_id, *signer_ids.values, *approved_signer_ids ].compact.uniq
      users = User.where(id: user_ids).order(:id).lock("FOR SHARE").to_a # L4
      memberships = SchoolMembership.where(school_id: school.id, user_id: users.map(&:id)).order(:id).lock("FOR SHARE").to_a # L5
      cohort = Cohort.lock("FOR SHARE").find(candidate.occurrence.cohort_id) # L6
      scope = { school_id: school.id, cohort_id: cohort.id }
      control = CohortEmailDispatchControl.lock("FOR SHARE").find_by(scope) # L7
      configuration = CohortEmailConfiguration.lock("FOR SHARE").find_by(scope) # L8
      role_assignments = CohortEmailRoleAssignment.where(**scope, role_key: signer_ids.keys)
        .order(:id).lock("FOR SHARE").index_by(&:role_key) # L8
      revision = CohortEmailScheduleRevision.active.lock("FOR SHARE").find_by(scope) # L9

      Authorization.new(school:, setting:, users:, memberships:, cohort:, control:, configuration:, role_assignments:, revision:, occurrence: nil)
    end

    def pass_time?(remaining)
      !remaining || (remaining.call * 1000).floor.positive?
    end

    def current_approval?(locks, occurrence)
      return false unless Gate.new(locks.school, locks.setting).enabled? && locks.cohort.status != "archived"

      version = locks.setting.cohort_email_activation_version
      return false unless occurrence.activation_version == version && occurrence.state.in?(%w[planned active])
      return true unless occurrence.schedule_revision_id || occurrence.source_kind.in?(%w[fixed_schedule event_trigger])

      locks.revision&.id == occurrence.schedule_revision_id && locks.revision&.current_activation?(version)
    end

    def release_queue_lease(delivery)
      delivery.update!(queue_lease_token: nil, queue_lease_expires_at: nil) if delivery.queue_lease_token
    end

    def window_open?(delivery, now, quiet_window)
      return true if WindowCalculator.eligible_at?(delivery, instant: now, quiet_window:)

      if (next_tick = next_tick_before_deadlines(delivery, now, quiet_window))
        delivery.update!(next_eligible_at: next_tick, queue_lease_token: nil, queue_lease_expires_at: nil)
      else
        finish(delivery, now, "no_eligible_tick")
      end
      false
    end

    def next_tick_before_deadlines(delivery, from, quiet_window)
      tick = WindowCalculator.next_eligible_tick(delivery, from:, quiet_window:)
      tick if tick && (!delivery.replay_deadline_at || tick < delivery.replay_deadline_at)
    end

    def settle_interrupted(attempt, ambiguous:)
      return unless attempt

      CohortEmailRecipientDelivery.transaction do
        User.lock("FOR SHARE").find_by(id: attempt.recipient_user_id) if attempt.recipient_user_id
        cohort = Cohort.lock("FOR SHARE").find(attempt.occurrence.cohort_id)
        delivery = CohortEmailRecipientDelivery.lock("FOR NO KEY UPDATE").find(attempt.id)
        next unless delivery.state == "authorized" && delivery.attempt_token == attempt.attempt_token

        delivery.occurrence.association(:cohort).target = cohort

        now = @clock.call
        delivery.ever_ambiguous = true if ambiguous
        if delivery.recipient_user_id.nil? || excluded?(delivery)
          settle_excluded(delivery, now)
          next
        end

        reason = elapsed_deadline(delivery, now)
        if reason
          finish(delivery, now, reason)
          return
        end

        from = ambiguous ? now + 5.minutes : now
        if (next_tick = next_tick_before_deadlines(delivery, from, cohort.quiet_window))
          delivery.update!(state: delivery.ever_ambiguous? ? "retryable_uncertain" : "planned",
            reason_code: nil, attempt_token: nil, attempt_lease_expires_at: nil, next_eligible_at: next_tick)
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

    def settle_excluded(delivery, now)
      settle(delivery, now, delivery.ever_ambiguous? ? "uncertain" : "skipped", "not_eligible_for_email")
      CohortEmailAttentionItem.open.where(recipient_delivery_id: delivery.id).order(:id).lock("FOR NO KEY UPDATE").each do |item|
        item.update!(resolved_at: now, resolution_code: "no_longer_applicable")
      end
    end

    def settle(delivery, now, state, reason)
      delivery.update!(state:, reason_code: reason, replay_body: nil, settled_at: now, next_eligible_at: nil,
        queue_lease_token: nil, queue_lease_expires_at: nil, attempt_token: nil, attempt_lease_expires_at: nil)
    end

    def finish(delivery, now, reason, state: delivery.ever_ambiguous? ? "uncertain" : "expired")
      settle(delivery, now, state, reason)
      return unless required?(delivery)

      code = state == "uncertain" ? "required_mail_uncertain" : "required_mail_at_cutoff"
      record_attention(delivery, code)
    end

    def record_attention(delivery, code)
      occurrence = delivery.occurrence
      CohortEmailAttentionItem.create_or_find_open!(cohort: occurrence.cohort, dedupe_key: "#{code}:delivery:#{delivery.id}",
        reason_code: code, schedule_revision_id: occurrence.schedule_revision_id, occurrence_id: occurrence.id,
        recipient_delivery_id: delivery.id, cohort_locked: true)
    end

    def approved_message_digest(occurrence)
      return unless occurrence.schedule_revision_id && occurrence.source_kind.in?(%w[fixed_schedule event_trigger])

      digest = occurrence.message_snapshot["message_digest"]
      digest if digest.is_a?(String) && digest.match?(/\A[0-9a-f]{64}\z/)
    end

    def approval_digest(occurrence, delivery)
      message = approved_message_digest(occurrence)
      identity = if message
        [ "approved-message", message ]
      else
        # Manual and older snapshots may not attest to the rendered copy. Bind
        # their exact snapshot and require the current caller to supply the same bytes.
        [ "snapshot", occurrence.schedule_revision_id, occurrence.template_version_id, occurrence.message_snapshot ]
      end
      Digest::SHA256.hexdigest(JSON.generate([ occurrence.activation_version, delivery.variant_key, identity ]))
    end

    def replay_allowed?(delivery, occurrence, approval_digest, required, body)
      delivery.first_attempted_at && delivery.replay_body.present? &&
        delivery.attempt_approval_digest == approval_digest && delivery.attempt_required_logistics == required &&
        (approved_message_digest(occurrence) || delivery.replay_body.b == body&.b)
    end

    def reject_replay(delivery, now, current_required:)
      if delivery.ever_ambiguous?
        finish(delivery, now, "reapproval_after_ambiguous_attempt")
      else
        delivery.update!(state: "review_required", reason_code: "reapproval_required", replay_body: nil,
          next_eligible_at: nil, queue_lease_token: nil, queue_lease_expires_at: nil,
          attempt_token: nil, attempt_lease_expires_at: nil)
        record_attention(delivery, "reapproval_required") if required?(delivery) || current_required
      end
    end

    def required?(delivery)
      # Legacy attempts have no trustworthy category. Treat them conservatively
      # as potentially required, independent of any replacement rules.
      if delivery.first_attempted_at || delivery.attempt_number.positive? || delivery.ever_ambiguous?
        delivery.attempt_required_logistics != false
      else
        required_by_snapshot?(delivery.occurrence, delivery)
      end
    end

    def required_by_snapshot?(occurrence, delivery)
      rules = occurrence.message_snapshot["rules"]
      variant = rules&.fetch("variants", [])&.find { |item| item["key"] == delivery.variant_key }
      (variant || rules)&.fetch("category") == "required_logistics"
    end

    def excluded?(delivery)
      DataDeletionRequest.excluding_from_grade_exports.exists?(user_id: delivery.recipient_user_id)
    end
  end
end
