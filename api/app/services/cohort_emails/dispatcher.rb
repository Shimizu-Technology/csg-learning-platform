module CohortEmails
  # One pass over preplanned dated deliveries. The caller owns
  # schedule and invocation-wide limits.
  class Dispatcher
    PASS_SECONDS = 30
    PACE_SECONDS = 0.6
    ROLE = SignerResolver::SCHOOL_ROLE

    def initialize(transport:, clock: -> { Time.current }, live_clock: clock,
      monotonic: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }, sleeper: Kernel.method(:sleep))
      @attempt = DeliveryAttempt.new(transport:, clock:, live_clock:)
      @settlement = Settlement.new(clock:, live_clock:)
      @maintenance = MaintenancePass.new(clock:, live_clock:, monotonic:)
      @clock, @live_clock, @monotonic, @sleeper = clock, live_clock, monotonic, sleeper
    end

    # Settle each response before notifying observers or starting another attempt.
    def call(school_id:, handled_ids: Set.new, remaining: nil, run_maintenance: true, stats: nil)
      token = SecureRandom.uuid
      selector = DueWorkSelector.new(school_id:, clock: @clock, live_clock: @live_clock)
      budget = remaining ? [ PASS_SECONDS, [ remaining.call, 0.0 ].max ].min : PASS_SECONDS
      deadline = @monotonic.call + budget
      @maintenance.call(school_id:, remaining: -> { deadline - @monotonic.call }) if run_maintenance
      if @monotonic.call >= deadline
        stats&.merge!(claimed: 0, processed: 0, sends: 0, sent: 0, failed: 0, settled: 0, stopped_early: true, batch_full: false)
        return []
      end

      candidates = selector.claim(token:, handled_ids:)
      if candidates.empty?
        stats&.merge!(claimed: 0, processed: 0, sends: 0, sent: 0, failed: 0, settled: 0, stopped_early: false, batch_full: false)
        return []
      end

      ActiveRecord::Associations::Preloader.new(records: candidates, associations: { occurrence: :template_version }).call
      @preloaded_templates = candidates.each_with_object({}) do |candidate, map|
        version = candidate.occurrence&.template_version
        map[version.id] = version if version
      end

      assignments = prefetch_signers(candidates, school_id)
      receipts = []
      accepted_provider_ids = []
      processed = 0
      handled_in_pass = 0
      transport_failures = 0
      stopped_early = false
      # After the counters, so a failed read still releases this pass's claims.
      @progress = prefetch_progress(candidates, school_id)
      on_transport_error = ->(_outcome) { transport_failures += 1 }
      candidates.each_with_index do |candidate, index|
        if @monotonic.call + (index.zero? ? 0 : PACE_SECONDS) >= deadline
          stopped_early = true
          break
        end

        @sleeper.call(PACE_SECONDS) unless index.zero?
        if @monotonic.call >= deadline
          stopped_early = true
          break
        end

        processed += 1
        handled_before = handled_in_pass
        on_handled = -> { handled_ids.add(candidate.id); handled_in_pass += 1 }
        receipt = dispatch(candidate, token, deadline, assignments, on_handled:, on_transport_error:)
        unless receipt
          if handled_in_pass == handled_before && ((deadline - @monotonic.call) * 1000).floor <= 0
            stopped_early = true
            break
          end
          next
        end

        accepted_id = @settlement.call(receipt.attempt, receipt.response, drain_acceptance: false)
        accepted_provider_ids << accepted_id if accepted_id
        receipts << receipt
        yield receipt if block_given?
      end
      stopped_early ||= @monotonic.call >= deadline
      drain_acceptances(accepted_provider_ids)
      drained = true
      sends = receipts.size + transport_failures
      sent = accepted_provider_ids.size
      stats&.merge!(
        claimed: candidates.size,
        processed: processed,
        sends: sends,
        sent: sent,
        failed: sends - sent,
        settled: sends,
        stopped_early: stopped_early,
        batch_full: candidates.size >= DueWorkSelector::LIMIT
      )
      receipts
    ensure
      @preloaded_templates = @progress = nil
      begin
        drain_acceptances(accepted_provider_ids) if !drained && accepted_provider_ids&.any?
      ensure
        selector&.release(token:) if candidates&.any? && (stopped_early || handled_in_pass < candidates.size)
      end
    end

    private

    # First attempts that choose copy from progress read it for the whole
    # pass at once. Authorization still decides with its own locked rows.
    def prefetch_progress(candidates, school_id)
      pairs = candidates.filter_map do |candidate|
        occurrence = candidate.occurrence
        rules = occurrence&.message_snapshot&.fetch("rules", nil)
        next unless candidate.recipient_user_id && candidate.first_attempted_at.nil? && rules.is_a?(Hash) &&
          needs_full_enrollment?(occurrence.template_version, rules, replay: false)

        [ occurrence.cohort_id, candidate.recipient_user_id ]
      end
      AudienceEvaluator::Prefetch.new(school_id, pairs.uniq, now: @clock.call)
    end

    def dispatch(candidate, token, deadline, assignments, on_handled:, on_transport_error: nil)
      ids = signer_ids(candidate.occurrence, assignments)
      result = authorize(candidate, token, deadline, ids, on_handled:, on_transport_error:)
      return result if result || @monotonic.call >= deadline

      # A remap may have won before Tx Auth acquired its fences.
      # Only retry if the row still belongs to this pass.
      fresh, current_ids = CohortEmailRecipientDelivery.uncached do
        row = CohortEmailRecipientDelivery.includes(:occurrence).find_by(id: candidate.id, queue_lease_token: token)
        next unless row

        [ row, signer_ids(row.occurrence, prefetch_signers([ row ], row.school_id)) ]
      end
      return unless fresh

      if current_ids != ids || signer_inputs(fresh.occurrence) != signer_inputs(candidate.occurrence) ||
          confirmer(fresh.occurrence) != confirmer(candidate.occurrence)
        authorize(fresh, token, deadline, current_ids, on_handled:, on_transport_error:)
      end
    end

    def prefetch_signers(candidates, school_id)
      pairs = candidates.flat_map do |candidate|
        occurrence = candidate.occurrence
        people_role_keys(occurrence).map { |key| [ occurrence.cohort_id, key ] }
      end.uniq
      return {} if pairs.empty?

      CohortEmailRoleAssignment.where(school_id:).where([ :cohort_id, :role_key ] => pairs)
        .pluck(:cohort_id, :role_key, :staff_user_id).to_h { |cohort_id, key, user_id| [ [ cohort_id, key ], user_id ] }
    end

    def signer_inputs(occurrence)
      inputs = occurrence.message_snapshot["signer_inputs"]
      return [] unless inputs.is_a?(Array)

      inputs.select do |input|
        input.is_a?(Hash) && PhaseBindingValidator.key?(input["role_key"]) &&
          (input["staff_user_id"].nil? || PhaseBindingValidator.id?(input["staff_user_id"]))
      end
    end

    def people_role_keys(occurrence)
      primary = occurrence.message_snapshot.dig("rules", "signer_role_key")
      ([ primary ] + signer_inputs(occurrence).pluck("role_key")).compact.uniq - [ ROLE ]
    end

    def signer_ids(occurrence, assignments)
      people_role_keys(occurrence).index_with { |key| assignments[[ occurrence.cohort_id, key ]] }
    end

    # Ad hoc mail also rechecks the admin who confirmed it.
    def confirmer(occurrence)
      occurrence.created_by_id if AdHocIntent.occurrence?(occurrence)
    end

    def authorize(candidate, token, deadline, ids, on_handled:, on_transport_error: nil)
      approved_signers = signer_inputs(candidate.occurrence)
      confirmed_by = confirmer(candidate.occurrence)
      remaining = -> { deadline - @monotonic.call }
      @attempt.call(candidate, queue_token: token, signer_ids: ids,
        approved_signer_ids: [ *approved_signers.pluck("staff_user_id"), confirmed_by ].compact.uniq,
        remaining:, admit: method(:admit), on_handled:, on_transport_error:) do |delivery, locks|
        if people_role_keys(locks.occurrence).to_set == ids.keys.to_set && signer_inputs(locks.occurrence) == approved_signers &&
            confirmer(locks.occurrence) == confirmed_by
          prepare(delivery, locks, approved_signers, remaining:)
        end
      end
    end

    def prepare(delivery, locks, approved_signers, remaining: nil)
      occurrence = locks.occurrence
      ad_hoc = AdHocIntent.occurrence?(occurrence)
      return unless ad_hoc || (DueWorkSelector.scheduled?(occurrence) && occurrence.schedule_revision_id)

      now = @clock.call
      user = locks.users.find { |record| record.id == delivery.recipient_user_id }
      membership = locks.memberships.find { |record| record.user_id == delivery.recipient_user_id }
      return exclude(delivery, now, remaining:) unless user && !user.archived? && SchoolSetting.valid_cohort_email_address?(user.email) && membership

      membership.association(:school).target = locks.school
      context = SchoolContext.from_membership(membership)
      snapshot = occurrence.message_snapshot
      if @preloaded_templates && occurrence.template_version_id && @preloaded_templates.key?(occurrence.template_version_id)
        occurrence.association(:template_version).target = @preloaded_templates[occurrence.template_version_id]
      end
      template = ad_hoc ? AdHocIntent.template_for(snapshot) : occurrence.template_version
      rules = snapshot["rules"]
      replay = delivery.first_attempted_at.present?
      learner = if membership.student?
        resolve_learner(delivery, locks, user, membership, context, now, template:, rules:, replay:)
      end
      staff = !membership.student? && SignerResolver.staff_for(locks.cohort).exists?(id: user.id)
      return exclude(delivery, now, remaining:) unless learner || staff

      unless rules.is_a?(Hash) && TemplateRules.new(rules).errors.empty? && template
        return review(delivery, now, "missing_required_field")
      end

      inputs = ApprovedInputs.new(locks.cohort, school: locks.school, setting: locks.setting,
        configuration: locks.configuration, context:, now:)
      if learner&.pending && !(membership.pending? &&
        EnrollmentPolicy.pending_allowed?(locks.cohort, rules, target: occurrence.anchor_date, template:) &&
        now.in_time_zone(inputs.school_zone).to_date < locks.cohort.start_date)
        return exclude(delivery, now, remaining:)
      end
      fields = inputs.field_names(template, rules)
      keys = inputs.role_keys(fields, rules)
      resolver = SignerResolver.new(locks.cohort, school: locks.school, setting: locks.setting,
        assignments: locks.role_assignments, locked_users: locks.users)
      signers = resolver.resolve((keys + approved_signers.pluck("role_key")).uniq).index_by { |signer| signer.fetch(:role_key) }
      current_signers = keys.map { |key| signers.fetch(key).except(:issue) }
      if signer_changed?(rules, approved_signers, signers) || (ad_hoc && AdHocIntent.authority_lost?(occurrence,
        users: locks.users, memberships: locks.memberships, role_assignments: locks.role_assignments))
        return review(delivery, now, "signer_needs_reassignment")
      end

      if ad_hoc
        return review(delivery, now, "reapproval_required") unless AdHocIntent.intact?(snapshot)
      elsif !(approved_binding?(locks, snapshot, template) &&
          (replay || inputs.matches_snapshot?(snapshot, template, current_signers, fields, source_kind: occurrence.source_kind)))
        return review(delivery, now, "reapproval_required")
      end

      preview = Preview.new(locks.cohort, school: locks.school, context:, setting: locks.setting,
        template_key: nil, entry_key: nil, now:, approved_occurrence: occurrence, approved_inputs: inputs, approved_signers: signers)
      projection = @progress&.projection(learner.enrollment.id, now:, school_features: inputs.school_features) if learner && !replay
      copy = preview.dispatch(recipient: learner, user:, variant_key: delivery.variant_key, replay:,
        dispatch_timing: delivery.dispatch_timing, projection:)
      return exclude(delivery, now, remaining:) unless copy
      return exclude(delivery, now, reason: "optional_opt_out", remaining:) if copy[:category] == "optional" && !membership.effective_optional_cohort_email_enabled?(user)

      if replay
        original = JSON.parse(delivery.replay_body)
        return review(delivery, now, "reapproval_required") unless original.is_a?(Hash) && original["to"] == user.email
      end
      digest = SchoolMailDelivery.recipient_digest(user.email)
      if SchoolMailDelivery.suppressed_for_cohort_email?(delivery.school_id, digest)
        delivery.variant_key = copy[:variant_key] unless replay
        return ->(decided_at) { suppress(delivery, decided_at) }
      end
      return true if replay

      delivery.variant_key = copy[:variant_key]
      payload(user, locks, copy)
    rescue Preview::Unavailable => error
      reason = case error.code
      when "reapproval_required", "progress_unavailable" then error.code
      else error.field == "progress_scope" ? "progress_unavailable" : "missing_required_field"
      end
      review(delivery, now, reason)
    rescue JSON::ParserError
      review(delivery, now, "reapproval_required")
    end

    def signer_changed?(rules, approved_signers, current_signers)
      return true if current_signers.fetch(rules.fetch("signer_role_key"))[:issue]

      approved_signers.any? do |approved|
        current = current_signers.fetch(approved.fetch("role_key"))
        (approved["staff_user_id"] && current[:issue]) || approved != current.except(:issue).deep_stringify_keys
      end
    end

    def approved_binding?(locks, snapshot, template)
      occurrence = locks.occurrence
      entry = locks.revision.schedule_snapshot.fetch("entries", []).find do |item|
        item["sequence_entry_key"] == occurrence.sequence_entry_key
      end
      return false unless entry && !entry["review_required"] && entry["template_version_id"] == template.id && entry["template_key"] == occurrence.template_key

      signers = signer_inputs(occurrence)
      role_keys = signers.pluck("role_key")
      return false unless signers == snapshot["signer_inputs"] && role_keys == role_keys.uniq &&
        role_keys.include?(snapshot.dig("rules", "signer_role_key")) && snapshot.key?("progress_modules")

      # Revision-only edits can leave the occurrence snapshot in place.
      keys = %w[template_version_id template_key rules signer_inputs progress_modules message_digest material_digest]
      entry.slice(*keys) == snapshot.slice(*keys)
    end

    def payload(user, locks, copy)
      signature = copy.fetch(:signature).values_at(:name, :title).compact_blank
        .map { |value| CGI.escapeHTML(value) }.join("<br>")
      signature_html = "<p>#{signature}</p>" if signature.present?
      footer = PreferenceFooter.html(copy.fetch(:category), copy[:preferences_url])
      body = copy.fetch(:body).gsub(/\r\n|\r|\n/, "<br>\n")
      JSON.generate(to: user.email, from: SchoolBranding.for_school(locks.school).email_sender,
        reply_to: locks.setting.cohort_email_reply_to, subject: CGI.unescapeHTML(copy.fetch(:subject)),
        html: "<div>#{body}</div>#{signature_html}#{footer}")
    end

    def resolve_learner(delivery, locks, user, membership, context, now, template:, rules:, replay:)
      full = delivery.has_attribute?(:active_enrollment_id) && needs_full_enrollment?(template, rules, replay:)
      prefetched = @progress&.enrollment(delivery[:active_enrollment_id]) if full
      if delivery.has_attribute?(:active_enrollment_id) && (!full || prefetched)
        enrollment_id = delivery[:active_enrollment_id]
        return nil unless enrollment_id

        expires_at = if delivery.has_attribute?(:active_enrollment_access_expires_at)
          Enrollment.type_for_attribute(:access_expires_at).cast(delivery[:active_enrollment_access_expires_at])
        end
        return nil unless expires_at.nil? || expires_at > now

        eligible_membership = membership.active? || (
          membership.pending? &&
          membership.invitation_sent_at.present? &&
          membership.invitation_sent_at >= membership.updated_at &&
          membership.invitation_sent_at > now - User::INVITE_LINK_LIFETIME
        )
        return nil unless eligible_membership

        enrollment = prefetched || Enrollment.new(
          id: enrollment_id, school_id: locks.school.id, cohort_id: locks.cohort.id,
          curriculum_id: locks.cohort.curriculum_id, user_id: user.id, status: :active,
          access_expires_at: expires_at
        )
        enrollment.association(:user).target = user
        return PreviewRecipients::Recipient.new(enrollment:, pending: membership.pending? || user.invite_pending?)
      end

      PreviewRecipients.new(locks.cohort, context:, now:).find(user.id)
    end

    def needs_full_enrollment?(template, rules, replay:)
      return false unless rules.is_a?(Hash) && template
      return true if !replay && AudienceEvaluator.progress_rules?(rules)

      texts = [ template.subject, template.body ]
      enrollment_fields = MergeFieldCatalog::PROGRESS_FIELDS.keys + [ "first_lesson_link" ]
      enrollment_fields += [ "start_date" ] if rules.dig("trigger", "kind") == "personal_start"
      texts.any? { |text| (text.scan(TemplateValidator::MERGE_FIELD).flatten & enrollment_fields).any? }
    end

    def drain_acceptances(provider_ids)
      return if provider_ids.empty?

      if provider_ids.size == 1
        SchoolMailAcceptanceRecorder.drain_one!(provider_ids.first)
      else
        drain_acceptances_batch(provider_ids)
      end
    rescue ActiveRecord::ActiveRecordError => error
      Rails.logger.warn("[SchoolMailAcceptance] tracking_deferred error_class=#{error.class.name}")
    end

    def drain_acceptances_batch(provider_ids)
      pending = PendingSchoolMailAcceptance.where(provider_id: provider_ids).to_a
      return if pending.empty?

      PendingSchoolMailAcceptance.transaction do
        scope = CohortEmailRecipientDelivery.where(
          provider_id: pending.map(&:provider_id), state: "accepted", scrubbed: false, school_mail_delivery_id: nil
        ).where.not(recipient_user_id: nil)
        candidates = scope.joins(:occurrence).pluck(:id, "occurrence.cohort_id")
        Cohort.where(id: candidates.map(&:last)).order(:id).lock("FOR SHARE").load if candidates.any? # L6
        deliveries = scope.where(id: candidates.map(&:first)).order(:id).lock("FOR NO KEY UPDATE").to_a # L11
        SchoolMailDelivery.insert_all(
          pending.sort_by(&:provider_id).map { |row| row.slice(:school_id, :provider_id, :recipient_digest) },
          unique_by: :provider_id
        )
        if deliveries.any?
          tracked = SchoolMailDelivery.where(provider_id: deliveries.map(&:provider_id)).index_by(&:provider_id)
          intents = pending.index_by(&:provider_id)
          pairs = deliveries.filter_map do |delivery|
            mail = tracked[delivery.provider_id]
            intent = intents.fetch(delivery.provider_id)
            next unless mail && mail.school_id == delivery.school_id && intent.school_id == delivery.school_id &&
              mail.recipient_digest == intent.recipient_digest

            [ delivery.id, mail.id ]
          end
          if pairs.any?
            placeholders = Array.new(pairs.size, "(?::bigint, ?::bigint)").join(", ")
            now = Time.current
            sql = ApplicationRecord.sanitize_sql_array([
              "UPDATE cohort_email_recipient_deliveries AS d SET school_mail_delivery_id = v.mail_id, updated_at = ? " \
              "FROM (VALUES #{placeholders}) AS v(id, mail_id) WHERE d.id = v.id",
              now, *pairs.flatten
            ])
            CohortEmailRecipientDelivery.connection.exec_update(sql, "CohortEmailRecipientDelivery BulkTrack")
          end
        end
        PendingSchoolMailAcceptance.where(id: pending.map(&:id)).delete_all
      end
    end

    def admit(delivery, locks, now)
      budget = SendBudget.consume(delivery.school_id, :email, by: 1, now:, charge_on: :commit)
      if budget.allowed?
        # A hold can land after the budget read. Returning a proc asks DeliveryAttempt
        # to roll back its savepoint (dropping the charge) before recording the hold outcome.
        reason = active_hold_reason(delivery.school_id)
        return ->(decided_at) { apply_admission_denial(delivery, locks, decided_at, reason) } if reason

        return true
      end

      reason = budget.hold&.reason || "budget_exceeded"
      ->(decided_at) { apply_admission_denial(delivery, locks, decided_at, reason) }
    end

    def apply_admission_denial(delivery, locks, now, reason)
      unless required?(delivery)
        return close(delivery, now, delivery.ever_ambiguous? ? "uncertain" : "skipped", reason)
      end

      tick = WindowCalculator.next_eligible_tick(delivery, from: now + 1.second, quiet_window: locks.cohort.quiet_window)
      # Leave held work due by its cutoff so it can settle even when no
      # further send window fits.
      next_check = [ tick, delivery.resolved_cutoff_at, delivery.replay_deadline_at ].compact.min || now + 1.hour
      attrs = { state: "held", reason_code: reason, next_eligible_at: next_check, queue_lease_token: nil, queue_lease_expires_at: nil }
      if AttentionManager.signer_review_ineligible_hidden?(delivery)
        attrs[:dispatch_timing] = delivery.dispatch_timing.except("signer_review_ineligible")
      end
      delivery.update!(attrs)
      attention(delivery, "required_mail_held")
      false
    end

    def active_hold_reason(school_id)
      DeliveryCounter.isolated { SchoolSendHold.active.where(school_id:).pick(:reason) }
    rescue ActiveRecord::ActiveRecordError => error
      Rails.logger.error("[SendBudget] check_failed school_id=#{school_id} channel=email error_class=#{error.class.name}")
      nil
    end

    def required?(delivery)
      if delivery.first_attempted_at || delivery.attempt_number.positive? || delivery.ever_ambiguous?
        return delivery.attempt_required_logistics != false
      end

      rules = delivery.occurrence.message_snapshot.fetch("rules", {})
      variant = rules.fetch("variants", []).find { |item| item["key"] == delivery.variant_key }
      (variant || rules)["category"] == "required_logistics"
    end

    def exclude(delivery, now, reason: "not_eligible_for_email", remaining: nil)
      close(delivery, now, delivery.ever_ambiguous? ? "uncertain" : "skipped", reason)
      AdHocIntent.resolve_delivery_attention_and_summary!(delivery, now, lock_timeout_ms: lock_timeout_ms(remaining))
      false
    end

    def lock_timeout_ms(remaining)
      return nil unless remaining

      ms = (remaining.call * 1000).floor
      raise ActiveRecord::LockWaitTimeout, "Pass deadline exhausted before attention lock" unless ms.positive?

      [ ms, 100 ].min
    end

    def review(delivery, now, reason)
      if delivery.ever_ambiguous?
        close(delivery, now, "uncertain", reason)
        attention(delivery, "required_mail_uncertain") if required?(delivery)
      elsif ScheduleReconciler.attempted?(delivery) && AdHocIntent.occurrence?(delivery.occurrence)
        close(delivery, now, "failed", reason)
        attention(delivery, "required_mail_failed") if required?(delivery)
      else
        close(delivery, now, "review_required", reason)
        code = reason == "signer_needs_reassignment" ? reason : "reapproval_required"
        attention(delivery, code)
      end
      false
    end

    def suppress(delivery, now)
      required = required?(delivery)
      state = if delivery.ever_ambiguous?
        "uncertain"
      else
        required ? "failed" : "skipped"
      end
      close(delivery, now, state, "suppressed", clear_signer_flags: required)
      attention(delivery, state == "uncertain" ? "required_mail_uncertain" : "required_mail_suppressed") if required
      false
    end

    def close(delivery, now, state, reason = nil, clear_signer_flags: false)
      attrs = { state:, reason_code: reason, replay_body: nil, settled_at: (now unless state == "review_required"), next_eligible_at: nil,
        queue_lease_token: nil, queue_lease_expires_at: nil, attempt_token: nil, attempt_lease_expires_at: nil }
      if clear_signer_flags && delivery.dispatch_timing.is_a?(Hash) &&
          DeletionHandler::SIGNER_TIMING_KEYS.any? { |key| delivery.dispatch_timing.key?(key) }
        timing = DeletionHandler.cleared_signer_timing(delivery, state)
        attrs[:dispatch_timing] = timing unless timing == delivery.dispatch_timing
      elsif state != "review_required" && delivery.dispatch_timing.is_a?(Hash) &&
          DeletionHandler::EPHEMERAL_SIGNER_TIMING_KEYS.any? { |key| delivery.dispatch_timing.key?(key) }
        attrs[:dispatch_timing] = delivery.dispatch_timing.except(*DeletionHandler::EPHEMERAL_SIGNER_TIMING_KEYS)
      end
      delivery.update!(attrs)
      false
    end

    def attention(delivery, code)
      occurrence = delivery.occurrence
      CohortEmailAttentionItem.create_or_find_open!(cohort: occurrence.cohort, dedupe_key: "#{code}:delivery:#{delivery.id}",
        reason_code: code, schedule_revision_id: occurrence.schedule_revision_id, occurrence_id: occurrence.id,
        recipient_delivery_id: delivery.id, cohort_locked: true)
    end
  end
end
