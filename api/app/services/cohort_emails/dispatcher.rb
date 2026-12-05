module CohortEmails
  # One pass over preplanned dated deliveries. The caller owns receipt
  # settlement (#543) and the schedule/invocation-wide limits (#547).
  class Dispatcher
    PASS_SECONDS = 30
    PACE_SECONDS = 0.6
    ROLE = SignerResolver::SCHOOL_ROLE

    def initialize(transport:, clock: -> { Time.current },
      monotonic: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }, sleeper: Kernel.method(:sleep))
      @attempt = DeliveryAttempt.new(transport:, clock:)
      @clock, @monotonic, @sleeper = clock, monotonic, sleeper
    end

    # Results are DeliveryAttempt::Result receipts for the next settlement
    # layer. Without that layer the committed attempt remains reclaimable.
    def call(school_id:, handled_ids: Set.new)
      token = SecureRandom.uuid
      selector = DueWorkSelector.new(school_id:, clock: @clock)
      deadline = @monotonic.call + PASS_SECONDS
      candidates = selector.claim(token:, handled_ids:)
      ActiveRecord::Associations::Preloader.new(records: candidates, associations: :occurrence).call

      assignments = prefetch_signers(candidates, school_id)
      receipts = []
      candidates.each_with_index do |candidate, index|
        break if @monotonic.call + (index.zero? ? 0 : PACE_SECONDS) >= deadline

        @sleeper.call(PACE_SECONDS) unless index.zero?
        break if @monotonic.call >= deadline

        handled_ids.add(candidate.id)
        receipt = dispatch(candidate, token, deadline, assignments)
        receipts << receipt if receipt
      end
      receipts
    ensure
      selector&.release(token:) if candidates
    end

    private

    def dispatch(candidate, token, deadline, assignments)
      inputs = signer_input(candidate.occurrence, assignments:)
      result = authorize(candidate, token, deadline, inputs)
      return result if result || @monotonic.call >= deadline

      # A remap may have won before Tx Auth acquired its fences.
      # Only retry if the row still belongs to this pass.
      fresh = CohortEmailRecipientDelivery.find_by(id: candidate.id, queue_lease_token: token)
      return unless fresh

      current_inputs = signer_input(fresh.occurrence)
      authorize(fresh, token, deadline, current_inputs) if current_inputs != inputs
    end

    def prefetch_signers(candidates, school_id)
      pairs = candidates.filter_map do |candidate|
        key = candidate.occurrence.message_snapshot.dig("rules", "signer_role_key")
        [ candidate.occurrence.cohort_id, key ] if key.present? && key != ROLE
      end.uniq
      return {} if pairs.empty?

      CohortEmailRoleAssignment.where(school_id:).where([ :cohort_id, :role_key ] => pairs)
        .pluck(:cohort_id, :role_key, :staff_user_id).to_h { |cohort_id, key, user_id| [ [ cohort_id, key ], user_id ] }
    end

    def signer_input(occurrence, assignments: nil)
      key = occurrence.message_snapshot.dig("rules", "signer_role_key")
      return [ nil, nil ] if key.blank? || key == ROLE

      return [ key, assignments[[ occurrence.cohort_id, key ]] ] if assignments

      signer = CohortEmailRoleAssignment.where(school_id: occurrence.school_id, cohort_id: occurrence.cohort_id, role_key: key)
        .pick(:staff_user_id)
      [ key, signer ]
    end

    def authorize(candidate, token, deadline, inputs)
      signer_role_key, signer_user_id = inputs
      @attempt.call(candidate, queue_token: token, signer_role_key:, signer_user_id:,
        remaining: -> { deadline - @monotonic.call },
        admit: ->(delivery, locks, now) { @monotonic.call < deadline && admit(delivery, locks, now) }) do |delivery, locks|
        prepare(delivery, locks, signer_role_key)
      end
    end

    def prepare(delivery, locks, role_key)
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

      rules = occurrence.message_snapshot["rules"]
      return review(delivery, now, "missing_required_field") unless rules && occurrence.template_version

      signer_key = rules["signer_role_key"]
      # In case the approved role changed between prefetch and locking, leave
      # the token in place for the retry with the correct User prelock.
      return unless (signer_key == ROLE ? nil : signer_key) == role_key
      signer = SignerResolver.new(locks.cohort, school: locks.school, setting: locks.setting).resolve([ signer_key ]).sole
      approved = occurrence.message_snapshot.fetch("signer_inputs", []).find { |input| input["role_key"] == signer_key }
      if signer[:issue] || (approved && approved != signer.except(:issue).deep_stringify_keys)
        return review(delivery, now, "signer_needs_reassignment")
      end

      replay = delivery.first_attempted_at.present?
      preview = Preview.new(locks.cohort, school: locks.school, context:, setting: locks.setting,
        template_key: nil, entry_key: nil, now:, approved_occurrence: occurrence)
      copy = preview.dispatch(recipient: learner, user:, variant_key: delivery.variant_key, replay:)
      return exclude(delivery, now) unless copy
      return exclude(delivery, now) if copy[:category] == "optional" && !optional_enabled?(membership, user)

      if replay
        original = JSON.parse(delivery.replay_body)
        return exclude(delivery, now) unless original["to"] == user.email
      end
      digest = SchoolMailDelivery.recipient_digest(user.email)
      if SchoolMailDelivery.suppressed_for_cohort_email?(delivery.school_id, digest)
        delivery.variant_key = copy[:variant_key] unless replay
        return suppress(delivery, now)
      end
      return true if replay

      delivery.variant_key = copy[:variant_key]
      payload(user, locks, copy)
    rescue Preview::Unavailable
      review(delivery, now, "missing_required_field")
    rescue JSON::ParserError
      review(delivery, now, "reapproval_required")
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
        %(<p><a href="#{CGI.escapeHTML(copy.fetch(:preferences_url))}">Manage school email preferences</a></p>)
      else
        "<p>This is essential class information. You receive it even if optional email is off.</p>"
      end
      body = copy.fetch(:body).gsub(/\r\n|\r|\n/, "<br>\n")
      JSON.generate(to: user.email, from: SchoolBranding.for_school(locks.school).email_sender,
        reply_to: locks.setting.cohort_email_reply_to, subject: CGI.unescapeHTML(copy.fetch(:subject)),
        html: "<div>#{body}</div>#{signature_html}#{footer}")
    end

    def admit(delivery, locks, now)
      allowed = CohortEmailRecipientDelivery.transaction(requires_new: true) do
        budget = SendBudget.consume(delivery.school_id, :email, by: 1, now:, charge_on: :commit)
        # A hold can land after the budget read. Drop any registered charge
        # before committing the hold outcome in the enclosing authorization.
        if budget.allowed? && budget.limit && active_hold?(delivery.school_id)
          raise ActiveRecord::Rollback
        end
        budget.allowed?
      end
      return true if allowed

      unless required?(delivery)
        return close(delivery, now, delivery.ever_ambiguous? ? "uncertain" : "skipped")
      end

      tick = WindowCalculator.next_eligible_tick(delivery, from: now + 1.second, quiet_window: locks.cohort.quiet_window)
      # Leave held work due by its cutoff so it can settle even when no
      # further send window fits.
      next_check = [ tick, delivery.resolved_cutoff_at, delivery.replay_deadline_at ].compact.min || now + 1.hour
      delivery.update!(state: "held", next_eligible_at: next_check, queue_lease_token: nil, queue_lease_expires_at: nil)
      false
    end

    def active_hold?(school_id)
      DeliveryCounter.isolated { SchoolSendHold.active.exists?(school_id:) }
    rescue ActiveRecord::ActiveRecordError => error
      Rails.logger.error("[SendBudget] check_failed school_id=#{school_id} channel=email error_class=#{error.class.name}")
      false
    end

    def required?(delivery)
      return delivery.attempt_required_logistics != false if delivery.first_attempted_at

      rules = delivery.occurrence.message_snapshot.fetch("rules", {})
      variant = rules.fetch("variants", []).find { |item| item["key"] == delivery.variant_key }
      (variant || rules)["category"] == "required_logistics"
    end

    def exclude(delivery, now)
      close(delivery, now, delivery.first_attempted_at ? "uncertain" : "skipped", "not_eligible_for_email")
      CohortEmailAttentionItem.open.where(recipient_delivery_id: delivery.id).order(:id).lock("FOR NO KEY UPDATE").each do |item|
        item.update!(resolved_at: now, resolution_code: "no_longer_applicable")
      end
      false
    end

    def review(delivery, now, reason)
      if delivery.ever_ambiguous?
        close(delivery, now, "uncertain")
        attention(delivery, "required_mail_uncertain") if required?(delivery)
      else
        close(delivery, now, "review_required", reason)
        attention(delivery, "reapproval_required") if required?(delivery)
      end
      false
    end

    def suppress(delivery, now)
      state = if delivery.ever_ambiguous?
        "uncertain"
      else
        required?(delivery) ? "failed" : "skipped"
      end
      close(delivery, now, state)
      attention(delivery, "required_mail_uncertain") if state == "uncertain" && required?(delivery)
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
        recipient_delivery_id: delivery.id)
    end
  end
end
