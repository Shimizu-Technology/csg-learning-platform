module CohortEmails
  # A school admin's one-off email to a cohort, outside the approved schedule
  # and without publishing an Update. The admin previews the copy and audience,
  # picks required or optional and a signer, and confirms. The client request id
  # is the occasion's identity, so repeating a confirmation reuses it. Each
  # person in the audience gets their own copy at the next eligible hourly tick.
  class OneOffEmail
    REQUEST_ID = ManualOccasion::REQUEST_ID
    RECENT = 10
    OPEN = %w[planned active review_required].freeze
    REPLANNABLE = %w[planned held review_required].freeze
    REVIEW_ITEMS = %w[signer_needs_reassignment reapproval_required].freeze

    def self.request_lock_key(school_id, cohort_id, client_request_id)
      Digest::SHA256.digest("cohort-email-one-off:#{school_id}:#{cohort_id.to_i}:#{client_request_id}").unpack1("q>")
    end

    def initialize(cohort_id, actor:, context:, clock: -> { Time.current })
      @cohort_id, @actor, @context, @clock = cohort_id, actor, context, clock
    end

    # The composer: signer choices, audience size and recent one-offs. No writes.
    def options
      school, setting = enabled_school
      cohort = @context.cohorts.find(@cohort_id)
      now = @clock.call
      assignments = SignerResolver.assignments_for(cohort).order(:id).to_a
      signers = AdHocIntent.signer_options(cohort, admin_id: @actor.id, school:, setting:, assignments:)
      learners, staff = AdHocIntent.estimate(cohort, context: @context, now:, students: true, staff: true)
      inputs = inputs_for(cohort, school, setting, nil, now)
      {
        activation_version: setting.cohort_email_activation_version, archived: cohort.archived?,
        signers: signers.map { |signer| signer_json(signer) },
        audience: { students: learners.size, staff: staff.size },
        fields: AdHocIntent::FIELDS, send_window: send_window(inputs), validity_days: AdHocIntent::VALIDITY_DAYS,
        one_offs: recent(cohort, now)
      }
    end

    # The copy one learner would get, with the audience it would reach now.
    def preview(params)
      draft = AdHocIntent.draft(params)
      school, setting = enabled_school
      cohort = @context.cohorts.find(@cohort_id)
      raise ScheduleApprover::Unavailable.new("archived_cohort", "Archived cohorts cannot send email.") if cohort.archived?

      now = @clock.call
      assignments = SignerResolver.assignments_for(cohort).order(:id).to_a
      signer = choose_signer!(cohort, school, setting, assignments, draft.signer_role_key)
      inputs = inputs_for(cohort, school, setting, nil, now)
      snapshot = snapshot_for(draft, signer, inputs, now)
      next_send_timing!(EnrollmentPolicy.new(snapshot, cohort:, now:), now)
      copy = render!(cohort, school, setting, inputs, snapshot, signer, now)
      learners, staff = AdHocIntent.estimate(cohort, context: @context, now:, students: draft.students, staff: draft.staff,
        category: draft.category)
      {
        preview: copy.merge(category: draft.category, signer: signer_json(signer)),
        audience: { students: learners.size, staff: staff.size },
        send_window: send_window(inputs), preview_digest: AdHocIntent.content_digest(draft, signer)
      }
    end

    def confirm!(params, client_request_id:, activation_version:, preview_digest:)
      unless client_request_id.is_a?(String) && REQUEST_ID.match?(client_request_id) && activation_version.is_a?(Integer) &&
          preview_digest.is_a?(String)
        raise ScheduleApprover::Unavailable.new("invalid_request", "Preview the email and confirm it again.")
      end

      draft = AdHocIntent.draft(params)
      occurrence_key = "one_off:#{client_request_id}"
      School.transaction do
        # Before any row lock: one confirmation per request id at a time, so
        # the replay check and the insert cannot interleave. Transaction scoped.
        key = self.class.request_lock_key(@context.school_id, @cohort_id, client_request_id)
        School.connection.execute(School.sanitize_sql_array([ "SELECT pg_advisory_xact_lock(?)", key ]))
        school, setting = enabled_school(lock: true) # L1, L2

        cohort = @context.cohorts.find(@cohort_id)
        now = @clock.call
        learners, staff = AdHocIntent.candidate_ids(cohort, context: @context, now:, students: draft.students, staff: draft.staff)
        users, memberships = lock_people(learners | staff) # L4, L5
        cohort.lock!("FOR SHARE") # L6
        @context.scope(CohortEmailDispatchControl).where(cohort_id: cohort.id).lock("FOR SHARE").load # L7
        configuration = @context.scope(CohortEmailConfiguration).where(cohort_id: cohort.id).lock("FOR SHARE").first # L8
        assignments = SignerResolver.assignments_for(cohort).order(:id).lock("FOR SHARE").to_a # L8

        # A repeated confirmation (a retry or a lost response) returns its
        # occasion even if something changed since. The checks below apply
        # only to a new one.
        scope = @context.scope(CohortEmailOccurrence).where(cohort_id: cohort.id, template_key: AdHocIntent::TEMPLATE_KEY)
        existing = scope.find_by(occurrence_key:)
        next replay(existing, draft, now) if existing

        raise ScheduleApprover::Unavailable.new("archived_cohort", "Archived cohorts cannot send email.") if cohort.archived?
        if activation_version != setting.cohort_email_activation_version
          raise ScheduleApprover::Conflict.new("activation_changed", "Cohort email activation changed. Preview the email again.")
        end

        signer = choose_signer!(cohort, school, setting, assignments, draft.signer_role_key, locked_users: users)
        unless ActiveSupport::SecurityUtils.secure_compare(preview_digest, AdHocIntent.content_digest(draft, signer))
          raise ScheduleApprover::Conflict.new("preview_changed", "The email or its signer changed since the preview. Preview it again.")
        end

        inputs = inputs_for(cohort, school, setting, configuration, now)
        snapshot = snapshot_for(draft, signer, inputs, now)
        render!(cohort, school, setting, inputs, snapshot, signer, now)
        policy = EnrollmentPolicy.new(snapshot, cohort:, now:)
        timing = next_send_timing!(policy, now)
        inserted = CohortEmailOccurrence.insert({ school_id: cohort.school_id, cohort_id: cohort.id,
          template_key: AdHocIntent::TEMPLATE_KEY, occurrence_key:, schedule_revision_id: nil, template_version_id: nil,
          sequence_entry_key: nil, source_kind: "manual", source_key: occurrence_key,
          activation_version: setting.cohort_email_activation_version, created_by_id: @actor.id, scheduled_at: now,
          expires_at: policy.cutoff_at, message_snapshot: snapshot, state: "active" }, returning: %w[id])
        # The advisory lock makes this unreachable, but a lost race replays too.
        next replay(scope.find_by!(occurrence_key:), draft, now) if inserted.empty?

        occurrence = scope.find(inserted.rows.sole.sole)
        recipients = AdHocIntent.fan_out!(occurrence, cohort:, users:, memberships:, now:, timing:)
        if recipients.zero?
          raise ScheduleApprover::Unavailable.new("no_recipients", "Nobody in this audience can get this email.")
        end

        audit("cohort_email.one_off_confirmed", occurrence, details: { category: draft.category, signer_role_key: draft.signer_role_key,
          recipients: })
        { one_off: as_json(occurrence, now), replayed: false }
      end
    end

    # After a signer or confirming admin loses authority, a current admin
    # confirms the same copy again as the school or one of their own roles.
    # Unsent mail that was held then goes at the next eligible tick.
    def reconfirm!(occurrence_id, signer_role_key:, activation_version:, message_digest:)
      unless PhaseBindingValidator.key?(signer_role_key) && activation_version.is_a?(Integer) &&
          message_digest.is_a?(String) && message_digest.present?
        raise ScheduleApprover::Unavailable.new("invalid_request", "Choose who signs this email and confirm it again.")
      end

      extra_recipient_ids = []
      attempts = 0
      loop do
        attempts += 1
        begin
          return School.transaction do
            school, setting = enabled_school(lock: true) # L1, L2
            cohort = @context.cohorts.find(@cohort_id)
            candidate_ids = (signer_reconfirm_recipient_ids(cohort, occurrence_id) + extra_recipient_ids).uniq
            locked_user_ids = ([ @actor.id ] + candidate_ids).compact.map(&:to_i).uniq.to_set
            users, memberships = lock_people(candidate_ids) # L4, L5
            cohort.lock!("FOR SHARE") # L6
            @context.scope(CohortEmailDispatchControl).where(cohort_id: cohort.id).lock("FOR SHARE").load # L7
            configuration = @context.scope(CohortEmailConfiguration).where(cohort_id: cohort.id).lock("FOR SHARE").first # L8
            assignments = SignerResolver.assignments_for(cohort).order(:id).lock("FOR SHARE").to_a # L8
            scope = @context.scope(CohortEmailOccurrence).where(cohort_id: cohort.id, source_kind: "manual")
            occurrence = AdHocIntent.occurrences(scope).lock("FOR NO KEY UPDATE").find(occurrence_id) # L10
            now = @clock.call
            unless occurrence.state.in?(OPEN) && occurrence.activation_version == setting.cohort_email_activation_version &&
                !(occurrence.expires_at && occurrence.expires_at <= now) && !cohort.archived?
              raise ScheduleApprover::Unavailable.new("one_off_closed", "This email can no longer be sent. Write a new one.")
            end
            if activation_version != setting.cohort_email_activation_version
              raise ScheduleApprover::Conflict.new("activation_changed", "Cohort email activation changed. Review the email again.")
            end

            deliveries = replannable_deliveries(cohort.school_id, occurrence.id).order(:id).lock("FOR NO KEY UPDATE").to_a # L11
            held = occurrence.state == "review_required" || deliveries.any? { |delivery| delivery.state == "review_required" }
            next { one_off: as_json(occurrence, now), replayed: true } unless held
            if deliveries.empty?
              raise ScheduleApprover::Unavailable.new("one_off_closed", "There are no copies waiting for confirmation.")
            end

            signer = choose_signer!(cohort, school, setting, assignments, signer_role_key, locked_users: users)
            stored = occurrence.message_snapshot
            unless ActiveSupport::SecurityUtils.secure_compare(message_digest, stored["message_digest"].to_s)
              raise ScheduleApprover::Conflict.new("preview_changed", "This email changed since you opened it. Review it again.")
            end
            draft = stored_draft(stored).with(signer_role_key:)
            inputs = inputs_for(cohort, school, setting, configuration, now)
            snapshot = snapshot_for(draft, signer, inputs, now, original_draft_digest: original_draft_digest(stored))
            render!(cohort, school, setting, inputs, snapshot, signer, now)
            policy = EnrollmentPolicy.new(snapshot, cohort:, now:)
            timing = AdHocIntent.send_timing(policy, now:)
            unless timing
              raise ScheduleApprover::Unavailable.new("one_off_closed", "No waiting copy can go out before this email expires. Write a new one.")
            end

            missing_ids = deliveries.filter_map do |delivery|
              next unless DeletionHandler.unattempted_signer_tracked?(delivery)

              recipient_id = delivery.recipient_user_id
              recipient_id if recipient_id && !locked_user_ids.include?(recipient_id)
            end.uniq
            raise ScheduleApprover::MissingRecipientLocks.new(missing_ids) if missing_ids.any?

            occurrence.update!(message_snapshot: snapshot, created_by_id: @actor.id, state: "active", scheduled_at: now,
              expires_at: policy.cutoff_at)
            users_by_id = users.index_by(&:id)
            memberships_by_user_id = memberships.index_by(&:user_id)
            hidden_reviews = []
            replanned = deliveries.map do |delivery|
              fenced_ineligible = AdHocIntent.reconfirm_signer_ineligible(
                delivery:, occurrence:, cohort:, users: users_by_id, memberships: memberships_by_user_id, now: @clock.call
              )
              hidden_reviews << delivery if fenced_ineligible
              preserved = AdHocIntent.preserve_reconfirm_timing(delivery, timing[:dispatch_timing], fenced_ineligible:)
              row_timing = preserved == timing[:dispatch_timing] ? timing : timing.merge(dispatch_timing: preserved)
              delivery.update!(**ScheduleReconciler::CLEAR_RETRY, **row_timing, state: "planned", reason_code: nil, settled_at: nil)
              delivery.id
            end
            resolve_reviews(cohort, occurrence, replanned, now, private_deliveries: hidden_reviews) # L12
            audit("cohort_email.one_off_reconfirmed", occurrence, details: { signer_role_key:, recipients: replanned.size })
            { one_off: as_json(occurrence, now), replayed: false }
          end
        rescue ScheduleApprover::MissingRecipientLocks => error
          if attempts >= ScheduleApprover::MAX_LOCK_RETRIES
            raise ScheduleApprover::Conflict.new("preview_changed", "This email changed since you opened it. Review it again.")
          end

          extra_recipient_ids |= error.user_ids
        end
      end
    end

    private

    def enabled_school(lock: false)
      school = lock ? School.lock("FOR SHARE").find(@context.school_id) : School.find(@context.school_id)
      setting = SchoolSetting.for_context(@context)
      setting&.lock!("FOR SHARE") if lock
      unless setting && Gate.new(school, setting).enabled?
        raise SchoolContext::Denied.new("Cohort email is off or unavailable", code: "cohort_email_unavailable")
      end

      [ school, setting ]
    end

    # The admin and the people this send addresses, in id order, then their
    # memberships. The admin must still be an active admin of this school.
    def lock_people(recipient_ids)
      users = User.where(id: ([ @actor.id ] + recipient_ids).uniq).order(:id).lock("FOR SHARE").to_a # L4
      memberships = @context.memberships.where(user_id: users.map(&:id)).order(:id).lock("FOR SHARE").to_a # L5
      current = memberships.any? { |member| member.user_id == @actor.id && member.id == @context.membership_id }
      if !current || AdHocIntent.confirmer_lost?(@actor.id, users:, memberships:)
        raise SchoolContext::Denied.new("Admin access required", code: "forbidden")
      end

      [ users, memberships ]
    end

    def choose_signer!(cohort, school, setting, assignments, role_key, locked_users: nil)
      options = AdHocIntent.signer_options(cohort, admin_id: @actor.id, school:, setting:, assignments:, locked_users:)
      options.find { |signer| signer[:role_key] == role_key } ||
        raise(ScheduleApprover::Unavailable.new("signer_unavailable", "Sign as the school or as one of your own roles in this cohort."))
    end

    def inputs_for(cohort, school, setting, configuration, now)
      configuration ||= @context.scope(CohortEmailConfiguration).find_by(cohort_id: cohort.id)
      ApprovedInputs.new(cohort, school:, setting:, configuration:, context: @context, now:)
    end

    def send_window(inputs)
      inputs.configuration.send_window_override.presence || inputs.resolver.default_for("send_window_override") || WindowCalculator::DEFAULT
    end

    def snapshot_for(draft, signer, inputs, now, original_draft_digest: AdHocIntent.draft_digest(draft))
      AdHocIntent.snapshot(draft, signer:, school_zone: inputs.school_zone, send_window: send_window(inputs), now:, original_draft_digest:)
    end

    def next_send_timing!(policy, now)
      AdHocIntent.send_timing(policy, now:) ||
        raise(ScheduleApprover::Unavailable.new("send_window_unavailable", "There is no available send time in the next week. Check the send and quiet windows."))
    end

    def stored_draft(snapshot)
      rules = snapshot.fetch("rules")
      AdHocIntent::Draft.new(subject: snapshot["subject"], body: snapshot["body"], category: rules["category"],
        signer_role_key: rules["signer_role_key"], students: rules.dig("audience", "students") == true,
        staff: rules.dig("audience", "staff") == true)
    end

    def original_draft_digest(snapshot)
      snapshot["original_draft_digest"] || AdHocIntent.draft_digest(stored_draft(snapshot))
    end

    # Renders through the same path dispatch uses, with a sample learner, and
    # checks every link against the audience. Raises Unavailable on a problem.
    def render!(cohort, school, setting, inputs, snapshot, signer, now)
      occurrence = CohortEmailOccurrence.new(school_id: cohort.school_id, cohort_id: cohort.id, template_key: AdHocIntent::TEMPLATE_KEY,
        source_kind: "manual", message_snapshot: snapshot, scheduled_at: now)
      copy = Preview.new(cohort, school:, context: @context, setting:, template_key: nil, entry_key: nil, now:,
        approved_occurrence: occurrence, approved_inputs: inputs, approved_signers: { signer[:role_key] => signer }).synthetic
      copy.slice(:subject, :body, :signature, :footer)
    rescue Preview::Unavailable => error
      raise ScheduleApprover::Unavailable.new(error.code, error.message)
    end

    def replay(occurrence, draft, now)
      same = AdHocIntent.occurrence?(occurrence) && occurrence.source_kind == "manual" &&
        original_draft_digest(occurrence.message_snapshot) == AdHocIntent.draft_digest(draft)
      raise ScheduleApprover::Conflict.new("request_reused", "This confirmation was already used for another email. Preview it again.") unless same

      { one_off: as_json(occurrence, now), replayed: true }
    end

    def signer_reconfirm_recipient_ids(cohort, occurrence_id)
      occ_id = CohortEmailOccurrence.uncached do
        AdHocIntent.occurrences(@context.scope(CohortEmailOccurrence).where(cohort_id: cohort.id, source_kind: "manual"))
          .where(id: occurrence_id).pick(:id)
      end
      AdHocIntent.signer_reconfirm_recipient_ids(school_id: cohort.school_id, occurrence_id: occ_id)
    end

    def resolve_reviews(cohort, occurrence, delivery_ids, now, private_deliveries: [])
      private_ids = private_deliveries.map(&:id).to_set
      public_delivery_ids = delivery_ids.reject { |id| private_ids.include?(id) }
      all_private = private_ids.any? && public_delivery_ids.empty?
      items = CohortEmailAttentionItem.open.where(school_id: cohort.school_id, cohort_id: cohort.id, occurrence_id: occurrence.id)
      public_items = items.where(reason_code: REVIEW_ITEMS, recipient_delivery_id: [ nil, *public_delivery_ids ])
      lock_scope = private_ids.any? ? public_items.or(items.where(recipient_delivery_id: private_ids.to_a)) : public_items
      lock_scope.order(:id).lock("FOR NO KEY UPDATE").each do |item|
        if private_ids.include?(item.recipient_delivery_id) || (item.recipient_delivery_id.nil? && all_private)
          item.update!(resolved_at: now, resolved_by: nil, resolution_code: "no_longer_applicable")
        else
          item.update!(resolved_at: now, resolved_by: @actor, resolution_code: "reapproved")
        end
      end
    end

    def audit(action, occurrence, details:)
      SchoolAuditLedger::Current.set(actor: @actor) do
        SchoolAuditLedger.record!(school_id: occurrence.school_id, action:, subject_type: occurrence.class.name,
          subject_id: occurrence.id, details:)
      end
    end

    def replannable_deliveries(school_id, occurrence_id)
      CohortEmailRecipientDelivery.where(school_id:, occurrence_id:, scrubbed: false, state: REPLANNABLE,
        first_attempted_at: nil, attempt_number: 0, ever_ambiguous: false)
    end

    def awaiting_confirmation(occurrences, school_id, now)
      open = occurrences.where(state: OPEN).where("expires_at IS NULL OR expires_at > ?", now)
      waiting = replannable_deliveries(school_id, open.select(:id))
      open.where(state: "review_required", id: waiting.select(:occurrence_id))
        .or(open.where(id: waiting.where(state: "review_required").select(:occurrence_id)))
    end

    def recent(cohort, now)
      scope = AdHocIntent.occurrences(@context.scope(CohortEmailOccurrence).where(cohort_id: cohort.id, source_kind: "manual"))
      recent_rows = scope.order(created_at: :desc, id: :desc).limit(RECENT).to_a
      open_held = awaiting_confirmation(scope, cohort.school_id, now).order(created_at: :desc, id: :desc).to_a
      held_ids = open_held.map(&:id).to_set
      rows = (open_held + recent_rows).uniq(&:id)
      counts = AdHocIntent.counts(rows.map(&:id), school_id: cohort.school_id)
      rows.map { |row| as_json(row, now, counts: counts.fetch(row.id), needs_confirmation: held_ids.include?(row.id)) }
    end

    def as_json(occurrence, now, counts: nil, needs_confirmation: nil)
      counts ||= AdHocIntent.counts([ occurrence.id ], school_id: occurrence.school_id).fetch(occurrence.id)
      snapshot = occurrence.message_snapshot
      rules = snapshot["rules"] || {}
      input = Array(snapshot["signer_inputs"]).find { |item| item.is_a?(Hash) && item["role_key"] == rules["signer_role_key"] } || {}
      if needs_confirmation.nil?
        scope = @context.scope(CohortEmailOccurrence).where(id: occurrence.id)
        needs_confirmation = awaiting_confirmation(scope, occurrence.school_id, now).exists?
      end
      {
        id: occurrence.id, subject: snapshot["subject"], body: snapshot["body"],
        message_digest: snapshot["message_digest"], category: rules["category"],
        audience: { students: rules.dig("audience", "students") == true, staff: rules.dig("audience", "staff") == true },
        signer: { role_key: rules["signer_role_key"], name: input.dig("signature", "name"), title: input.dig("signature", "title") },
        state: occurrence.state, confirmed_at: snapshot["confirmed_at"] || occurrence.created_at.iso8601(6),
        expires_at: occurrence.expires_at, counts:,
        needs_confirmation:
      }
    end

    def signer_json(signer)
      { role_key: signer[:role_key], label: signer[:label], name: signer.dig(:signature, :name), title: signer.dig(:signature, :title) }
    end
  end
end
