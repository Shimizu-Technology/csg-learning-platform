module CohortEmails
  class ScheduleApprover
    MAX_LOCK_RETRIES = 3

    class Conflict < StandardError
      attr_reader :code

      def initialize(code, message)
        @code = code
        super(message)
      end
    end

    class Unavailable < Conflict; end

    class MissingRecipientLocks < StandardError
      attr_reader :user_ids

      def initialize(user_ids)
        @user_ids = Array(user_ids).compact.uniq
        super("Missing L4/L5 recipient locks")
      end
    end

    def initialize(cohort_id, actor:, context:)
      @cohort_id, @actor, @context = cohort_id, actor, context
    end

    def approve!(fingerprint:, activation_version:, acknowledge:)
      with_locked_timeline(fingerprint, activation_version, reconciling: true) do |timeline, locked_users, locked_memberships, locked_user_ids|
        if timeline.errors.any?
          raise Unavailable.new("schedule_invalid", timeline.errors.map { |error| error[:message] }.uniq.join(" "))
        end
        if timeline.timing_warning? && acknowledge != true
          raise Unavailable.new("date_shift_acknowledgment_required", "Review and acknowledge the recipient time zone warnings to approve.")
        end
        unless timeline.call.fetch(:can_approve)
          raise Conflict.new("draft_changed", "This schedule is already approved. Review the current timeline.")
        end

        if timeline.configuration.new_record? || timeline.configuration.sequence_overrides != timeline.sequence
          timeline.pin!(timeline.sequence)
        end
        save_revision!(timeline, acknowledge: acknowledge == true, locked_users:, locked_memberships:, locked_user_ids:)
      end
    end

    def adopt_template!(fingerprint:, activation_version:, entry_key:, version_id:)
      SchoolAuditLedger::Current.set(actor: @actor) do
        with_locked_timeline(fingerprint, activation_version) do |timeline|
          timeline.adopt!(entry_key, version_id)
        end
      end
    end

    private

    def with_locked_timeline(fingerprint, activation_version, reconciling: false)
      extra_recipient_ids = []
      attempts = 0
      loop do
        attempts += 1
        begin
          return School.transaction do
            school = School.lock("FOR NO KEY UPDATE").find(@context.school_id)
            setting = SchoolSetting.for_context(@context)
            setting&.lock!("FOR SHARE")
            require_activation!(school, setting, activation_version)

            cohorts = @context.cohorts
            cohort = cohorts.find(@cohort_id)
            assignments = SignerResolver.assignments_for(cohort)
            signer_ids = assignments.pluck(:staff_user_id)
            review_recipient_ids = reconciling ? signer_review_recipient_ids(cohort) : []
            locked_user_ids = (signer_ids + [ @actor.id ] + review_recipient_ids + extra_recipient_ids).compact.uniq
            users = User.where(id: locked_user_ids).order(:id).lock("FOR SHARE").to_a
            memberships = @context.memberships.where(user_id: locked_user_ids).order(:id).lock("FOR SHARE").to_a
            actor_membership = memberships.find { |member| member.user_id == @actor.id && member.id == @context.membership_id }
            # Under the actor's users row lock, which account deletion completion takes first.
            unless actor_membership&.active? && actor_membership.admin? && users.any? { |user| user.id == @actor.id && user.archived_at.nil? } &&
                !DataDeletionRequest.status_completed.exists?(user_id: @actor.id)
              raise SchoolContext::Denied
            end

            cohort.lock!("FOR NO KEY UPDATE")
            @context.scope(CohortEmailDispatchControl).where(cohort_id: cohort.id).lock("FOR SHARE").load
            @context.scope(CohortEmailConfiguration).where(cohort_id: cohort.id).lock("FOR NO KEY UPDATE").load
            current_signer_ids = assignments.order(:id).lock("FOR SHARE").pluck(:staff_user_id)
            if (current_signer_ids - signer_ids).any?
              raise Conflict.new("draft_changed", "The schedule changed. Review the current timeline before continuing.")
            end

            timeline = TimelineBuilder.new(cohort, school:, setting:, context: @context, admin: true)
            unless fingerprint.is_a?(String) && ActiveSupport::SecurityUtils.secure_compare(fingerprint, timeline.fingerprint)
              raise Conflict.new("draft_changed", "The schedule changed. Review the current timeline before continuing.")
            end

            yield timeline, users.index_by(&:id), memberships.index_by(&:user_id), locked_user_ids.to_set
            # Build from the committed values within this same lock order.
            TimelineBuilder.new(cohort, school:, setting:, context: @context, admin: true).call
          end
        rescue MissingRecipientLocks => error
          raise Conflict.new("draft_changed", "The schedule changed. Review the current timeline before continuing.") if attempts >= MAX_LOCK_RETRIES

          extra_recipient_ids |= error.user_ids
        end
      end
    end

    def signer_review_recipient_ids(cohort)
      return [] unless CohortEmailScheduleRevision.where(school_id: cohort.school_id, cohort_id: cohort.id).exists?

      occ_ids = DueWorkSelector.scheduled_occurrences(
        CohortEmailOccurrence.where(school_id: cohort.school_id, cohort_id: cohort.id)
      ).where(state: ScheduleReconciler::OPEN_OCCURRENCES + %w[cancelled completed expired]).select(:id)
      CohortEmailRecipientDelivery.where(
        school_id: cohort.school_id,
        occurrence_id: occ_ids,
        scrubbed: false,
        state: ScheduleReconciler::PENDING_DELIVERIES + %w[cancelled],
        first_attempted_at: nil,
        attempt_number: 0,
        ever_ambiguous: false
      ).where("reason_code = ? OR dispatch_timing ->> 'signer_invalidated' = 'true'", DeletionHandler::REVIEW)
        .where.not(recipient_user_id: nil)
        .distinct.pluck(:recipient_user_id)
    end

    def require_activation!(school, setting, version)
      unless setting && Gate.new(school, setting).enabled?
        raise Unavailable.new("cohort_email_unavailable", "Cohort email is off or unavailable.")
      end
      if version != setting.cohort_email_activation_version
        raise Conflict.new("activation_changed", "Cohort email activation changed. Review the timeline before continuing.")
      end
    end

    def save_revision!(timeline, acknowledge:, locked_users: nil, locked_memberships: nil, locked_user_ids: nil)
      revisions = timeline.revision_scope
      latest = timeline.latest_revision
      epoch = latest if latest&.activation_version == timeline.activation_version
      next_seq = OrderSequence.next_value
      now = Time.current
      revisions.active.order(:id).lock("FOR NO KEY UPDATE").each { |item| item.update!(superseded_at: now) }
      previous_entries = epoch&.schedule_snapshot&.fetch("entries", [])&.index_by { |entry| entry["sequence_entry_key"] } || {}
      entries = timeline.snapshot_entries.map do |entry|
        entry.merge(first_approved_seq: previous_entries.dig(entry[:sequence_entry_key], "first_approved_seq") || next_seq)
      end
      revision = revisions.create!(
        revision: (latest&.revision || 0) + 1, activation_version: timeline.activation_version,
        approved_by_id: @actor.id, approved_at: now, draft_fingerprint: timeline.fingerprint,
        approval_seq: next_seq, epoch_first_approval_seq: epoch&.epoch_first_approval_seq || next_seq,
        schedule_snapshot: { entries: entries, date_shift_warnings_acknowledged: acknowledge && timeline.timing_warning? }
      )
      ScheduleReconciler.new(revision, actor: @actor, locked_users:, locked_memberships:, locked_user_ids:).call if latest
      SchoolAuditLedger::Current.set(actor: @actor) do
        SchoolAuditLedger.record!(school_id: revision.school_id, action: "cohort_email.schedule_approved",
          subject_type: revision.class.name, subject_id: revision.id, details: { revision: revision.revision })
      end
    end
  end
end
