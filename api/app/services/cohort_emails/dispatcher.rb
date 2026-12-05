module CohortEmails
  # One pass over preplanned dated deliveries. The caller owns
  # schedule and invocation-wide limits.
  class Dispatcher
    PASS_SECONDS = 30
    PACE_SECONDS = 0.6
    ROLE = SignerResolver::SCHOOL_ROLE

    def initialize(transport:, clock: -> { Time.current },
      monotonic: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }, sleeper: Kernel.method(:sleep))
      @attempt = DeliveryAttempt.new(transport:, clock:)
      @settlement = Settlement.new(clock:)
      @maintenance = MaintenancePass.new(clock:, monotonic:)
      @clock, @monotonic, @sleeper = clock, monotonic, sleeper
    end

    # Settle each response before notifying observers or starting another attempt.
    def call(school_id:, handled_ids: Set.new)
      token = SecureRandom.uuid
      selector = DueWorkSelector.new(school_id:, clock: @clock)
      deadline = @monotonic.call + PASS_SECONDS
      @maintenance.call(school_id:, remaining: -> { deadline - @monotonic.call })
      candidates = selector.claim(token:, handled_ids:)
      ActiveRecord::Associations::Preloader.new(records: candidates, associations: :occurrence).call

      assignments = prefetch_signers(candidates, school_id)
      receipts = []
      candidates.each_with_index do |candidate, index|
        break if @monotonic.call + (index.zero? ? 0 : PACE_SECONDS) >= deadline

        @sleeper.call(PACE_SECONDS) unless index.zero?
        break if @monotonic.call >= deadline

        on_handled = -> { handled_ids.add(candidate.id) }
        receipt = dispatch(candidate, token, deadline, assignments, on_handled:)
        next unless receipt

        @settlement.call(receipt.attempt, receipt.response)
        receipts << receipt
        yield receipt if block_given?
      end
      receipts
    ensure
      selector&.release(token:) if candidates
    end

    private

    def dispatch(candidate, token, deadline, assignments, on_handled:)
      ids = signer_ids(candidate.occurrence, assignments)
      result = authorize(candidate, token, deadline, ids, on_handled:)
      return result if result || @monotonic.call >= deadline

      # A remap may have won before Tx Auth acquired its fences.
      # Only retry if the row still belongs to this pass.
      fresh, current_ids = CohortEmailRecipientDelivery.uncached do
        row = CohortEmailRecipientDelivery.includes(:occurrence).find_by(id: candidate.id, queue_lease_token: token)
        next unless row

        [ row, signer_ids(row.occurrence, prefetch_signers([ row ], row.school_id)) ]
      end
      return unless fresh

      if current_ids != ids || signer_inputs(fresh.occurrence) != signer_inputs(candidate.occurrence)
        authorize(fresh, token, deadline, current_ids, on_handled:)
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

    def authorize(candidate, token, deadline, ids, on_handled:)
      approved_signers = signer_inputs(candidate.occurrence)
      @attempt.call(candidate, queue_token: token, signer_ids: ids, approved_signer_ids: approved_signers.pluck("staff_user_id"),
        remaining: -> { deadline - @monotonic.call }, admit: method(:admit), on_handled:) do |delivery, locks|
        if people_role_keys(locks.occurrence).to_set == ids.keys.to_set && signer_inputs(locks.occurrence) == approved_signers
          prepare(delivery, locks, approved_signers)
        end
      end
    end

    def prepare(delivery, locks, approved_signers)
      occurrence = locks.occurrence
      return unless occurrence.source_kind == "fixed_schedule" && occurrence.schedule_revision_id

      now = @clock.call
      user = locks.users.find { |record| record.id == delivery.recipient_user_id }
      membership = locks.memberships.find { |record| record.user_id == delivery.recipient_user_id }
      return exclude(delivery, now) unless user && !user.archived? && SchoolSetting.valid_cohort_email_address?(user.email) && membership

      context = SchoolContext.from_membership(membership)
      learner = PreviewRecipients.new(locks.cohort, context:, now:).find(user.id) if membership.student?
      staff = !membership.student? && SignerResolver.staff_for(locks.cohort).exists?(id: user.id)
      return exclude(delivery, now) unless learner || staff

      snapshot = occurrence.message_snapshot
      template = occurrence.template_version
      rules = snapshot["rules"]
      unless rules.is_a?(Hash) && TemplateRules.new(rules).errors.empty? && template
        return review(delivery, now, "missing_required_field")
      end

      inputs = ApprovedInputs.new(locks.cohort, school: locks.school, setting: locks.setting,
        configuration: locks.configuration, context:, now:)
      fields = inputs.field_names(template, rules)
      keys = inputs.role_keys(fields, rules)
      resolver = SignerResolver.new(locks.cohort, school: locks.school, setting: locks.setting,
        assignments: locks.role_assignments, locked_users: locks.users)
      signers = resolver.resolve((keys + approved_signers.pluck("role_key")).uniq).index_by { |signer| signer.fetch(:role_key) }
      current_signers = keys.map { |key| signers.fetch(key).except(:issue) }
      if signer_changed?(rules, approved_signers, signers)
        return review(delivery, now, "signer_needs_reassignment")
      end

      replay = delivery.first_attempted_at.present?
      unless approved_binding?(locks, snapshot, template) && (replay || inputs.matches_snapshot?(snapshot, template, current_signers, fields))
        return review(delivery, now, "reapproval_required")
      end

      preview = Preview.new(locks.cohort, school: locks.school, context:, setting: locks.setting,
        template_key: nil, entry_key: nil, now:, approved_occurrence: occurrence, approved_inputs: inputs, approved_signers: signers)
      copy = preview.dispatch(recipient: learner, user:, variant_key: delivery.variant_key, replay:)
      return exclude(delivery, now) unless copy
      return exclude(delivery, now, reason: "optional_opt_out") if copy[:category] == "optional" && !optional_enabled?(membership, user)

      if replay
        original = JSON.parse(delivery.replay_body)
        return review(delivery, now, "reapproval_required") unless original.is_a?(Hash) && original["to"] == user.email
      end
      digest = SchoolMailDelivery.recipient_digest(user.email)
      if SchoolMailDelivery.suppressed_for_cohort_email?(delivery.school_id, digest)
        delivery.variant_key = copy[:variant_key] unless replay
        return suppress(delivery, now)
      end
      return true if replay

      delivery.variant_key = copy[:variant_key]
      payload(user, locks, copy)
    rescue Preview::Unavailable => error
      review(delivery, now, error.code == "reapproval_required" ? error.code : "missing_required_field")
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
      return false unless entry && entry["template_version_id"] == template.id && entry["template_key"] == occurrence.template_key

      signers = signer_inputs(occurrence)
      role_keys = signers.pluck("role_key")
      return false unless signers == snapshot["signer_inputs"] && role_keys == role_keys.uniq &&
        role_keys.include?(snapshot.dig("rules", "signer_role_key")) && snapshot.key?("progress_modules")

      # Revision-only edits can leave the occurrence snapshot in place.
      keys = %w[template_version_id template_key rules signer_inputs progress_modules message_digest material_digest]
      entry.slice(*keys) == snapshot.slice(*keys)
    end

    def optional_enabled?(membership, user)
      preference = membership.optional_cohort_email_enabled
      preference.nil? ? (!membership.student? || user.learner_nudges_enabled?) : preference
    end

    def payload(user, locks, copy)
      signature = copy.fetch(:signature).values_at(:name, :title).compact_blank
        .map { |value| CGI.escapeHTML(value) }.join("<br>")
      signature_html = "<p>#{signature}</p>" if signature.present?
      footer = if copy[:category] == "optional"
        preferences_url = copy.fetch(:preferences_url)
        raise Preview::Unavailable, "Configure a secure school profile URL for optional email." if preferences_url.blank?

        %(<p><a href="#{CGI.escapeHTML(preferences_url)}">Manage school email preferences</a></p>)
      else
        "<p>This is essential class information. You receive it even if optional email is off.</p>"
      end
      body = copy.fetch(:body).gsub(/\r\n|\r|\n/, "<br>\n")
      JSON.generate(to: user.email, from: SchoolBranding.for_school(locks.school).email_sender,
        reply_to: locks.setting.cohort_email_reply_to, subject: CGI.unescapeHTML(copy.fetch(:subject)),
        html: "<div>#{body}</div>#{signature_html}#{footer}")
    end

    def admit(delivery, locks, now)
      reason = nil
      CohortEmailRecipientDelivery.transaction(requires_new: true) do
        budget = SendBudget.consume(delivery.school_id, :email, by: 1, now:, charge_on: :commit)
        if budget.allowed?
          # A hold can land after the budget read. Drop the registered charge
          # before committing the hold outcome in the enclosing authorization.
          reason = active_hold_reason(delivery.school_id)
          raise ActiveRecord::Rollback if reason
        else
          reason = budget.hold&.reason || "budget_exceeded"
        end
      end
      return true unless reason

      unless required?(delivery)
        return close(delivery, now, delivery.ever_ambiguous? ? "uncertain" : "skipped", reason)
      end

      tick = WindowCalculator.next_eligible_tick(delivery, from: now + 1.second, quiet_window: locks.cohort.quiet_window)
      # Leave held work due by its cutoff so it can settle even when no
      # further send window fits.
      next_check = [ tick, delivery.resolved_cutoff_at, delivery.replay_deadline_at ].compact.min || now + 1.hour
      delivery.update!(state: "held", reason_code: reason, next_eligible_at: next_check, queue_lease_token: nil, queue_lease_expires_at: nil)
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

    def exclude(delivery, now, reason: "not_eligible_for_email")
      close(delivery, now, delivery.ever_ambiguous? ? "uncertain" : "skipped", reason)
      CohortEmailAttentionItem.open.where(recipient_delivery_id: delivery.id).order(:id).lock("FOR NO KEY UPDATE").each do |item|
        item.update!(resolved_at: now, resolution_code: "no_longer_applicable")
      end
      false
    end

    def review(delivery, now, reason)
      if delivery.ever_ambiguous?
        close(delivery, now, "uncertain", reason)
        attention(delivery, "required_mail_uncertain") if required?(delivery)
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
      close(delivery, now, state, "suppressed")
      attention(delivery, state == "uncertain" ? "required_mail_uncertain" : "required_mail_suppressed") if required
      false
    end

    def close(delivery, now, state, reason = nil)
      delivery.update!(state:, reason_code: reason, replay_body: nil, settled_at: (now unless state == "review_required"), next_eligible_at: nil,
        queue_lease_token: nil, queue_lease_expires_at: nil, attempt_token: nil, attempt_lease_expires_at: nil)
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
