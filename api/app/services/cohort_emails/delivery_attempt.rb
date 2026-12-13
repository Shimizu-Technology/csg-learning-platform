module CohortEmails
  # The dispatcher supplies an approved request and settles provider receipts.
  # This service owns deadline-related transitions for a single attempt.
  class DeliveryAttempt
    CLAIMABLE = %w[planned held retryable_uncertain authorized].freeze
    Result = Data.define(:attempt, :response)
    Authorization = Data.define(:school, :setting, :users, :memberships, :cohort, :control,
      :configuration, :role_assignments, :revision, :occurrence)

    def initialize(transport:, clock: -> { Time.current }, live_clock: clock)
      @transport, @clock, @live_clock = transport, clock, live_clock
      @settlement = Settlement.new(clock:, live_clock:)
    end

    # Prefetch every referenced people-role assignment before calling. A changed assignment
    # rejects this claim so the caller can retry with fresh inputs in a new transaction.
    # The final predicate consumes these locked records and the fresh delivery.
    # It may return the serialized first-attempt body. It must not perform
    # external work or change a replay variant. The optional admission callback
    # may register post-commit charging once preparation and timing pass.
    def call(delivery, body: nil, queue_token: nil, signer_ids: {}, approved_signer_ids: [],
      admit: nil, remaining: nil, on_handled: nil, on_transport_error: nil, &authorize)
      raise ArgumentError, "Attempt authorization is required" unless authorize

      attempt, quiet_window = claim(delivery, body:, queue_token:, signer_ids:, approved_signer_ids:, authorize:,
        admit:, remaining:, on_handled:)
      return unless attempt

      options = { quiet_window: }
      options[:remaining] = remaining if remaining
      response = @transport.post!(attempt, **options)
      Result.new(attempt:, response:)
    rescue Transport::NotStarted
      @settlement.call(attempt, :not_started) if attempt
      nil
    rescue Transport::DefinitelyUnsent
      if attempt
        @settlement.call(attempt, :transient)
        on_transport_error&.call(:transient)
      end
      nil
    rescue Transport::Uncertain
      if attempt
        @settlement.call(attempt, :ambiguous)
        on_transport_error&.call(:ambiguous)
      end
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
          now = @clock.call
          delivery = lock_delivery(candidate.id, locks:, now:) # L11

          occurrence.association(:cohort).target = locks.cohort
          delivery.association(:occurrence).target = occurrence
          locks = locks.with(occurrence:)
          live_now = @live_clock.call
          next if delivery.scrubbed? || !CLAIMABLE.include?(delivery.state)
          # A stale candidate must never authorize for a recipient we did not prelock.
          next if delivery.recipient_user_id && delivery.recipient_user_id != candidate.recipient_user_id
          next unless signer_ids == signer_ids.keys.index_with { |key| locks.role_assignments[key]&.staff_user_id }
          if queue_token
            next unless delivery.queue_lease_token == queue_token && delivery.queue_lease_expires_at && delivery.queue_lease_expires_at > live_now
          else
            next if delivery.queue_lease_expires_at && delivery.queue_lease_expires_at > live_now
          end
          next if delivery.state == "authorized" && delivery.attempt_lease_expires_at && delivery.attempt_lease_expires_at > live_now

          next unless pass_time?(remaining)

          result = authorize_locked(delivery, locks, now, live_now, body:, authorize:, admit:, remaining:)
          if on_handled && queue_token && delivery.queue_lease_token.nil?
            transaction.after_commit(&on_handled)
          end
          result
        end
      end
    rescue ActiveRecord::LockWaitTimeout
      nil
    end

    def authorize_locked(delivery, locks, now, live_now, body:, authorize:, admit:, remaining:)
      occurrence = locks.occurrence
      reclaim = delivery.state == "authorized"
      delivery.ever_ambiguous = true if reclaim || delivery.state == "retryable_uncertain"
      if delivery.recipient_user_id.nil? || excluded?(delivery) || delivery.reason_code == "not_eligible_for_email"
        settle_excluded(delivery, now, remaining:)
        return
      end

      if delivery.retry_invalidated?
        if signer_invalidated_ineligible?(delivery, locks, now)
          settle_excluded(delivery, now, remaining:)
        else
          finish(delivery, now, delivery.reason_code, state: "uncertain", locks:, remaining:)
        end
        return
      end

      unless current_approval?(locks, occurrence)
        if delivery.ever_ambiguous?
          finish(delivery, now, nil, state: "uncertain", locks:, remaining:)
        else
          release_queue_lease(delivery)
        end
        return
      end

      if (reason = elapsed_deadline(delivery, now, live_now))
        settle_elapsed_deadline(delivery, now, reason, locks:, remaining:)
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
      return unless window_open?(delivery, now, live_now, quiet_window, locks:, remaining:)

      replay = delivery.first_attempted_at || delivery.attempt_number.positive? ||
        delivery.ever_ambiguous? || delivery.replay_body.present?
      if replay
        approval_digest = approval_digest(occurrence, delivery)
        required = required_by_snapshot?(occurrence, delivery)
        unless replay_allowed?(delivery, occurrence, approval_digest, required, body)
          reject_replay(delivery, now, current_required: required, locks:, remaining:)
          return
        end
      end

      variant = delivery.variant_key
      approval = authorize.call(delivery, locks)
      return unless approval

      disposition = approval if approval.is_a?(Proc)
      unless disposition
        request = replay ? delivery.replay_body : (body || (approval if approval.is_a?(String)))
        return if request.blank?
        raise ArgumentError, "A replay must keep its authorized variant" if replay && delivery.variant_key != variant
      end

      now = @clock.call
      live_now = @live_clock.call
      if (reason = elapsed_deadline(delivery, now, live_now))
        settle_elapsed_deadline(delivery, now, reason, locks:, remaining:)
        return
      end
      if pending_past_start?(delivery, locks, now) || enrollment_access_expired?(delivery, locks, now)
        settle_excluded(delivery, now, remaining:)
        return
      end
      return unless window_open?(delivery, now, live_now, quiet_window, locks:, remaining:)

      raise ActiveRecord::Rollback unless pass_time?(remaining)
      if disposition
        disposition.call(now)
        return
      end

      if admit
        # A successful budget read registers a charge on this savepoint.
        # Discard it if a hold lands or time advances past a gate during admission.
        admitted = nil
        deferred_denied = nil
        CohortEmailRecipientDelivery.transaction(requires_new: true) do
          outcome = admit.call(delivery, locks, now)
          if outcome.is_a?(Proc)
            deferred_denied = outcome
            raise ActiveRecord::Rollback
          end

          admitted = outcome
          now = @clock.call
          live_now = @live_clock.call
          raise ActiveRecord::Rollback unless pass_time?(remaining)

          if admitted && (elapsed_deadline(delivery, now, live_now) ||
            pending_past_start?(delivery, locks, now) ||
            enrollment_access_expired?(delivery, locks, now) ||
            !WindowCalculator.eligible_at?(delivery, instant: now, quiet_window:))
            raise ActiveRecord::Rollback
          end
        end
        raise ActiveRecord::Rollback unless pass_time?(remaining)

        return unless admitted || deferred_denied
        if deferred_denied
          now = @clock.call
          live_now = @live_clock.call
        end
        if (reason = elapsed_deadline(delivery, now, live_now))
          settle_elapsed_deadline(delivery, now, reason, locks:, remaining:)
          return
        end
        if pending_past_start?(delivery, locks, now) || enrollment_access_expired?(delivery, locks, now)
          settle_excluded(delivery, now, remaining:)
          return
        end
        return unless window_open?(delivery, now, live_now, quiet_window, locks:, remaining:)
        if deferred_denied
          deferred_denied.call(now)
          return
        end
      end

      unless replay
        approval_digest = approval_digest(occurrence, delivery)
        required = required_by_snapshot?(occurrence, delivery)
      end

      raise ActiveRecord::Rollback unless pass_time?(remaining)

      deadline = delivery.replay_deadline_at || live_now + 23.hours
      auth_attrs = { state: "authorized", reason_code: nil, attempt_token: SecureRandom.uuid,
        attempt_number: delivery.attempt_number + 1, first_attempted_at: delivery.first_attempted_at || live_now,
        replay_body: request, replay_deadline_at: deadline, attempt_lease_expires_at: [ live_now + 2.minutes, deadline ].min,
        attempt_approval_digest: approval_digest, attempt_required_logistics: required,
        queue_lease_token: nil, queue_lease_expires_at: nil }
      if delivery.dispatch_timing.is_a?(Hash) &&
          DeletionHandler::SIGNER_TIMING_KEYS.any? { |key| delivery.dispatch_timing.key?(key) }
        auth_attrs[:dispatch_timing] = delivery.dispatch_timing.except(*DeletionHandler::SIGNER_TIMING_KEYS)
      end
      delivery.update!(auth_attrs)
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

    def lock_timeout_ms(remaining)
      return nil unless remaining

      ms = (remaining.call * 1000).floor
      raise ActiveRecord::LockWaitTimeout, "Pass deadline exhausted before attention lock" unless ms.positive?

      [ ms, 100 ].min
    end

    def current_approval?(locks, occurrence)
      return false unless Gate.new(locks.school, locks.setting).enabled? && locks.cohort.status != "archived"

      version = locks.setting.cohort_email_activation_version
      return false if occurrence.resolved_separately?
      return false unless occurrence.activation_version == version && occurrence.state.in?(%w[planned active])
      return true unless occurrence.schedule_revision_id || occurrence.source_kind.in?(%w[fixed_schedule event_trigger])

      locks.revision&.id == occurrence.schedule_revision_id && locks.revision&.current_activation?(version)
    end

    def release_queue_lease(delivery)
      delivery.update!(queue_lease_token: nil, queue_lease_expires_at: nil) if delivery.queue_lease_token
    end

    def lock_delivery(id, locks:, now:)
      excluded_statuses = DataDeletionRequest.statuses.values_at("pending", "processing", "completed")
      active_status = Enrollment.statuses.fetch("active")
      enrollment_filter = <<~SQL.squish
        WHERE e.school_id = :school_id
          AND e.cohort_id = :cohort_id
          AND e.curriculum_id = :curriculum_id
          AND e.user_id = cohort_email_recipient_deliveries.recipient_user_id
          AND e.status = :active_status
          AND (e.access_expires_at IS NULL OR e.access_expires_at > :now)
        ORDER BY e.id ASC
        LIMIT 1
      SQL
      binds = {
        excluded_statuses:,
        school_id: locks.school.id,
        cohort_id: locks.cohort.id,
        curriculum_id: locks.cohort.curriculum_id,
        active_status:,
        now:
      }
      select_sql = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, binds ])
        "cohort_email_recipient_deliveries".*,
        EXISTS (
          SELECT 1 FROM data_deletion_requests ddr
          WHERE ddr.status IN (:excluded_statuses)
            AND ddr.user_id = cohort_email_recipient_deliveries.recipient_user_id
        ) AS recipient_excluded,
        (SELECT e.id FROM enrollments e #{enrollment_filter}) AS active_enrollment_id,
        (SELECT e.access_expires_at FROM enrollments e #{enrollment_filter}) AS active_enrollment_access_expires_at
      SQL
      CohortEmailRecipientDelivery.select(Arel.sql(select_sql)).lock("FOR NO KEY UPDATE").find(id)
    end

    def window_open?(delivery, now, live_now, quiet_window, locks:, remaining: nil)
      return true if WindowCalculator.eligible_at?(delivery, instant: now, quiet_window:)

      if (next_tick = next_tick_before_deadlines(delivery, now, live_now, quiet_window))
        delivery.update!(next_eligible_at: next_tick, queue_lease_token: nil, queue_lease_expires_at: nil)
      elsif pending_past_start?(delivery, locks, now) ||
          enrollment_access_expired?(delivery, locks, now) ||
          signer_review_ineligible?(delivery, locks, now)
        settle_excluded(delivery, now, remaining:)
      else
        finish(delivery, now, "no_eligible_tick", locks:, remaining:)
      end
      false
    end

    def next_tick_before_deadlines(delivery, from, live_now, quiet_window)
      replay_limit = delivery.replay_deadline_at ? from + (delivery.replay_deadline_at - live_now) : nil
      WindowCalculator.next_eligible_tick(delivery, from:, quiet_window:, deadline: replay_limit)
    end

    def elapsed_deadline(delivery, now, live_now = now)
      return "replay_deadline_expired" if delivery.replay_deadline_at && live_now >= delivery.replay_deadline_at
      return unless delivery.resolved_cutoff_at && now >= delivery.resolved_cutoff_at

      delivery.first_attempted_at ? "cutoff_expired_after_attempt" : "cutoff_expired"
    end

    def settle_elapsed_deadline(delivery, now, reason, locks:, remaining: nil)
      if pending_past_start?(delivery, locks, now) ||
          enrollment_access_expired?(delivery, locks, now) ||
          signer_review_ineligible?(delivery, locks, now)
        settle_excluded(delivery, now, remaining:)
      else
        finish(delivery, now, reason, locks:, remaining:)
      end
    end

    def settle_excluded(delivery, now, remaining: nil)
      mark_signer_ineligible = DeletionHandler.signer_attributed?(delivery) &&
        !AttentionManager.signer_review_ineligible_hidden?(delivery)
      settle(delivery, now, delivery.ever_ambiguous? ? "uncertain" : "skipped", "not_eligible_for_email",
        mark_signer_ineligible:)
      AdHocIntent.resolve_delivery_attention_and_summary!(delivery, now, lock_timeout_ms: lock_timeout_ms(remaining))
    end

    def settle(delivery, now, state, reason, clear_signer_flags: false, mark_signer_ineligible: false)
      attrs = { state:, reason_code: reason, replay_body: nil, settled_at: now, next_eligible_at: nil,
        queue_lease_token: nil, queue_lease_expires_at: nil, attempt_token: nil, attempt_lease_expires_at: nil }
      if mark_signer_ineligible
        attrs[:dispatch_timing] = (delivery.dispatch_timing || {}).except(*DeletionHandler::EPHEMERAL_SIGNER_TIMING_KEYS)
          .merge("signer_review_ineligible" => true)
      elsif clear_signer_flags && delivery.dispatch_timing.is_a?(Hash) &&
          DeletionHandler::SIGNER_TIMING_KEYS.any? { |key| delivery.dispatch_timing.key?(key) }
        attrs[:dispatch_timing] = delivery.dispatch_timing.except(*DeletionHandler::SIGNER_TIMING_KEYS)
      elsif delivery.dispatch_timing.is_a?(Hash) &&
          DeletionHandler::EPHEMERAL_SIGNER_TIMING_KEYS.any? { |key| delivery.dispatch_timing.key?(key) }
        attrs[:dispatch_timing] = delivery.dispatch_timing.except(*DeletionHandler::EPHEMERAL_SIGNER_TIMING_KEYS)
      end
      delivery.update!(attrs)
    end

    def finish(delivery, now, reason, locks:, remaining: nil, state: delivery.ever_ambiguous? ? "uncertain" : "expired")
      # Classify before settle clears signer flags/reason_code.
      required = required?(delivery)
      clear_signer_flags = !AttentionManager.signer_review_ineligible_hidden?(delivery) ||
        !recipient_ineligible_under_locks?(delivery, locks, now, check_optional_opt_out: check_optional_opt_out?(delivery))
      settle(delivery, now, state, reason, clear_signer_flags:)
      AdHocIntent.close_exhausted_signer_summary!(delivery.occurrence, now, lock_timeout_ms: lock_timeout_ms(remaining))
      return if reason == "resolved_separately" || delivery.occurrence.resolved_separately?
      return unless required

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
      return unless (occurrence.schedule_revision_id && DueWorkSelector.scheduled?(occurrence)) || AdHocIntent.occurrence?(occurrence)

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

    def reject_replay(delivery, now, current_required:, locks:, remaining: nil)
      if delivery.ever_ambiguous?
        finish(delivery, now, "reapproval_after_ambiguous_attempt", locks:, remaining:)
      elsif AdHocIntent.occurrence?(delivery.occurrence) && ScheduleReconciler.attempted?(delivery)
        was_required = required?(delivery)
        settle(delivery, now, "failed", "reapproval_required")
        record_attention(delivery, "required_mail_failed") if was_required || current_required
      else
        was_required = required?(delivery)
        delivery.update!(state: "review_required", reason_code: "reapproval_required", replay_body: nil,
          next_eligible_at: nil, queue_lease_token: nil, queue_lease_expires_at: nil,
          attempt_token: nil, attempt_lease_expires_at: nil)
        record_attention(delivery, "reapproval_required") if was_required || current_required
      end
    end

    def required?(delivery)
      return delivery.attempt_required_logistics != false if ScheduleReconciler.attempted?(delivery)

      if DeletionHandler.unattempted_signer_review?(delivery)
        if delivery.dispatch_timing.is_a?(Hash) && delivery.dispatch_timing.key?("signer_cutoff_required")
          return delivery.dispatch_timing["signer_cutoff_required"] == true
        end
        return DeletionHandler.definite_required_unattempted?(delivery.occurrence)
      end

      required_by_snapshot?(delivery.occurrence, delivery)
    end

    def check_optional_opt_out?(delivery)
      !ScheduleReconciler.attempted?(delivery) &&
        !(delivery.dispatch_timing.is_a?(Hash) && delivery.dispatch_timing["signer_cutoff_required"] == true)
    end

    def signer_invalidated_ineligible?(delivery, locks, now)
      return false unless DeletionHandler.signer_invalidated_in_flight?(delivery)

      recipient_ineligible_under_locks?(delivery, locks, now)
    end

    def signer_review_ineligible?(delivery, locks, now)
      return false unless DeletionHandler.signer_invalidated_in_flight?(delivery) ||
        DeletionHandler.unattempted_signer_review?(delivery)

      recipient_ineligible_under_locks?(delivery, locks, now, check_optional_opt_out: check_optional_opt_out?(delivery))
    end

    def recipient_ineligible_under_locks?(delivery, locks, now, check_optional_opt_out: false)
      user = locks.users.find { |record| record.id == delivery.recipient_user_id }
      membership = locks.memberships.find { |record| record.user_id == delivery.recipient_user_id }
      active_enrollment = if delivery.has_attribute?(:active_enrollment_id)
        expires_at = if delivery.has_attribute?(:active_enrollment_access_expires_at)
          Enrollment.type_for_attribute(:access_expires_at).cast(delivery[:active_enrollment_access_expires_at])
        end
        delivery[:active_enrollment_id].present? && (expires_at.nil? || expires_at > now)
      end
      DeletionHandler.recipient_ineligible?(
        delivery:, occurrence: locks.occurrence, cohort: locks.cohort, user:, membership:, now:,
        active_enrollment:, excluded: excluded?(delivery), check_optional_opt_out:
      )
    end

    def required_by_snapshot?(occurrence, delivery)
      rules = occurrence.message_snapshot["rules"]
      variant = rules&.fetch("variants", [])&.find { |item| item["key"] == delivery.variant_key }
      (variant || rules)&.fetch("category", nil) == "required_logistics"
    end

    def excluded?(delivery)
      if delivery.has_attribute?(:recipient_excluded)
        ActiveModel::Type::Boolean.new.cast(delivery[:recipient_excluded])
      else
        DataDeletionRequest.excluding_from_grade_exports.exists?(user_id: delivery.recipient_user_id)
      end
    end

    def enrollment_access_expired?(delivery, locks, now)
      return false unless delivery.has_attribute?(:active_enrollment_access_expires_at)

      membership = locks.memberships.find { |record| record.user_id == delivery.recipient_user_id }
      return false unless membership&.student?

      expires_at = Enrollment.type_for_attribute(:access_expires_at).cast(delivery[:active_enrollment_access_expires_at])
      expires_at.present? && expires_at <= now
    end

    def pending_past_start?(delivery, locks, now)
      cohort = locks.cohort
      return false unless cohort.start_date

      user = locks.users.find { |record| record.id == delivery.recipient_user_id }
      membership = locks.memberships.find { |record| record.user_id == delivery.recipient_user_id }
      return false unless membership&.student? && (membership.pending? || user&.invite_pending?)

      zone = SchoolContext.enabled? ? locks.school.time_zone : LearningCalendar.time_zone(school_id: nil)
      now.in_time_zone(zone).to_date >= cohort.start_date
    end
  end
end
