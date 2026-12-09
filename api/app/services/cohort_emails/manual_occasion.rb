module CohortEmails
  # A school admin's explicit confirmation of one approved manual entry. The
  # client request id is the occasion identity, so repeating a confirmation
  # (a retry or a lost response) reuses the queued occasion. The occasion is
  # planned like a dated entry: the next tick addresses every eligible person
  # in the audience, including learners already enrolled.
  class ManualOccasion
    REQUEST_ID = /\A[A-Za-z0-9_-]{16,64}\z/
    RECENT = 10

    # The caller has already authorized the cohort. Rows stay within the request's school.
    def self.recent(cohort_id, context:)
      # One-off sends outside an approved schedule have no entry to list under.
      rows = context.scope(CohortEmailOccurrence).where(cohort_id:, source_kind: "manual")
        .where.not(schedule_revision_id: nil).where.not(sequence_entry_key: nil)
        .order(created_at: :desc, id: :desc).limit(RECENT).to_a
      return [] if rows.empty?

      counts = context.scope(CohortEmailRecipientDelivery).where(occurrence_id: rows.map(&:id))
        .group(:occurrence_id, :state).count
      rows.map do |row|
        by_state = counts.select { |(id, _state), _count| id == row.id }.transform_keys(&:last)
        as_json(row, recipients: by_state.values.sum, skipped: by_state.fetch("skipped", 0))
      end
    end

    # Skipped recipients were addressed but not sent (for example, not
    # eligible), so the timeline can say so in step with the send history.
    def self.as_json(row, recipients:, skipped: 0)
      { id: row.id, entry_key: row.sequence_entry_key, name: row.message_snapshot["name"], state: row.state,
        confirmed_at: row.created_at, recipients: recipients, skipped_recipients: skipped }
    end

    # A signed 64-bit key for pg_advisory_xact_lock, namespaced to this use.
    def self.request_lock_key(school_id, cohort_id, client_request_id)
      Digest::SHA256.digest("cohort-email-manual-send:#{school_id}:#{cohort_id.to_i}:#{client_request_id}").unpack1("q>")
    end

    def initialize(cohort_id, actor:, context:, clock: -> { Time.current })
      @cohort_id, @actor, @context, @clock = cohort_id, actor, context, clock
    end

    def confirm!(entry_key:, client_request_id:, revision:, activation_version:)
      unless entry_key.is_a?(String) && client_request_id.is_a?(String) && REQUEST_ID.match?(client_request_id) && revision.is_a?(Integer)
        raise ScheduleApprover::Unavailable.new("invalid_request", "Choose an approved manual email and confirm it again.")
      end

      occurrence_key = "manual:#{client_request_id}"
      School.transaction do
        # Before any row lock: one confirmation per request id at a time, so the
        # existing-occasion check and the insert cannot interleave (the identity
        # index also includes the template key). Transaction scoped.
        key = self.class.request_lock_key(@context.school_id, @cohort_id, client_request_id)
        School.connection.execute(School.sanitize_sql_array([ "SELECT pg_advisory_xact_lock(?)", key ]))
        school = School.lock("FOR SHARE").find(@context.school_id) # L1
        setting = SchoolSetting.for_context(@context)
        setting&.lock!("FOR SHARE") # L2
        unless setting && Gate.new(school, setting).enabled?
          raise ScheduleApprover::Unavailable.new("cohort_email_unavailable", "Cohort email is off or unavailable.")
        end

        cohort = @context.cohorts.find(@cohort_id)
        signer_ids = SignerResolver.assignments_for(cohort).pluck(:staff_user_id)
        users = User.where(id: (signer_ids + [ @actor.id ]).uniq).order(:id).lock("FOR SHARE").to_a # L4
        memberships = @context.memberships.where(user_id: users.map(&:id)).order(:id).lock("FOR SHARE").to_a # L5
        actor = memberships.find { |member| member.user_id == @actor.id && member.id == @context.membership_id }
        # Under the actor's users row lock, which account deletion completion takes first.
        raise SchoolContext::Denied unless actor&.active? && actor.admin? && users.find { |user| user.id == @actor.id }&.archived_at.nil? &&
          !DataDeletionRequest.status_completed.exists?(user_id: @actor.id)

        cohort.lock!("FOR SHARE") # L6
        @context.scope(CohortEmailDispatchControl).where(cohort_id: cohort.id).lock("FOR SHARE").load # L7
        configuration = @context.scope(CohortEmailConfiguration).where(cohort_id: cohort.id).lock("FOR SHARE").first # L8
        assignments = SignerResolver.assignments_for(cohort).order(:id).lock("FOR SHARE").to_a # L8
        approved = @context.scope(CohortEmailScheduleRevision).active.where(cohort_id: cohort.id).lock("FOR SHARE").first # L9

        # A retried confirmation (for example after a lost response) replays its
        # occasion even if the schedule was reapproved since. The checks below
        # apply only to creating a new one.
        scope = @context.scope(CohortEmailOccurrence).where(cohort_id: cohort.id)
        existing = scope.find_by(occurrence_key:)
        next replay(existing, entry_key) if existing

        raise ScheduleApprover::Unavailable.new("archived_cohort", "Archived cohorts cannot send email.") if cohort.archived?
        if activation_version != setting.cohort_email_activation_version
          raise ScheduleApprover::Conflict.new("activation_changed", "Cohort email activation changed. Review the timeline before continuing.")
        end
        if (assignments.map(&:staff_user_id) - signer_ids).any?
          raise ScheduleApprover::Conflict.new("draft_changed", "The schedule changed. Review the current timeline before continuing.")
        end
        unless approved&.revision == revision && approved.current_activation?(setting.cohort_email_activation_version)
          raise ScheduleApprover::Conflict.new("draft_changed", "The approved schedule changed. Review the current timeline before continuing.")
        end

        entry = approved.schedule_snapshot.fetch("entries", []).find { |item| item["sequence_entry_key"] == entry_key }
        unless entry && entry.dig("rules", "trigger", "kind") == "manual" && !entry["review_required"]
          raise ScheduleApprover::Unavailable.new("manual_entry_unavailable", "Choose an approved manual email in this cohort's schedule.")
        end

        now = @clock.call
        verify_approved_copy!(cohort, school, setting, configuration, assignments, users, entry, now)
        cutoff = EnrollmentPolicy.new(entry, cohort:, now:).cutoff_at
        raise ScheduleApprover::Unavailable.new("cutoff_passed", "This email's cutoff has passed.") if cutoff && cutoff <= now

        inserted = CohortEmailOccurrence.insert({ school_id: cohort.school_id, cohort_id: cohort.id,
          template_key: entry.fetch("template_key"), occurrence_key:, schedule_revision_id: approved.id,
          template_version_id: entry.fetch("template_version_id"), sequence_entry_key: entry_key, source_kind: "manual",
          source_key: occurrence_key, activation_version: approved.activation_version, created_by_id: @actor.id,
          scheduled_at: now, expires_at: cutoff, message_snapshot: entry, state: "active" }, returning: %w[id])
        # A concurrent confirmation of the same request won. Return its occasion.
        next replay(scope.find_by!(occurrence_key:), entry_key) if inserted.empty?

        occurrence = scope.find(inserted.rows.sole.sole)
        SchoolAuditLedger::Current.set(actor: @actor) do
          SchoolAuditLedger.record!(school_id: cohort.school_id, action: "cohort_email.manual_send_confirmed",
            subject_type: occurrence.class.name, subject_id: occurrence.id, details: { revision: approved.revision, entry_key: })
        end
        { manual_send: self.class.as_json(occurrence, recipients: 0), replayed: false }
      end
    end

    private

    def replay(occurrence, entry_key)
      unless occurrence.source_kind == "manual" && occurrence.sequence_entry_key == entry_key
        raise ScheduleApprover::Conflict.new("request_reused", "This confirmation was already used for another email. Confirm again.")
      end

      states = CohortEmailRecipientDelivery.where(school_id: occurrence.school_id, occurrence_id: occurrence.id).group(:state).count
      { manual_send: self.class.as_json(occurrence, recipients: states.values.sum, skipped: states.fetch("skipped", 0)), replayed: true }
    end

    # The approved copy is what goes out. A signer who is no longer mapped or
    # authorized, or any other change to the approved inputs, blocks the send.
    def verify_approved_copy!(cohort, school, setting, configuration, assignments, users, entry, now)
      template = CohortEmailTemplateVersion.find_by(school_id: cohort.school_id, id: entry.fetch("template_version_id"))
      rules = entry.fetch("rules")
      unless template && TemplateRules.new(rules).errors.empty?
        raise ScheduleApprover::Unavailable.new("reapproval_required", "Approve this email again before sending it.")
      end

      inputs = ApprovedInputs.new(cohort, school:, setting:, configuration:, context: @context, now:)
      fields = inputs.field_names(template, rules)
      resolver = SignerResolver.new(cohort, school:, setting:, assignments: assignments.index_by(&:role_key), locked_users: users)
      signers = resolver.resolve(inputs.role_keys(fields, rules))
      if (issue = signers.find { |signer| signer[:role_key] == rules.fetch("signer_role_key") }&.dig(:issue))
        raise ScheduleApprover::Unavailable.new(issue.fetch(:code), issue.fetch(:message))
      end
      return if inputs.matches_snapshot?(entry, template, signers.map { |signer| signer.except(:issue) }, fields, source_kind: "manual")

      raise ScheduleApprover::Unavailable.new("reapproval_required", "This email changed since it was approved. Approve the schedule again before sending it.")
    end
  end
end
