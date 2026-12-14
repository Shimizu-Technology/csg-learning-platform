module CohortEmails
  # Completing an account deletion request removes the person from cohort email
  # records in every school. It runs inside the request's transaction, after the
  # request has locked the person's users row, so no cohort email writer can add
  # a reference while it runs. Any failure rolls the request back to processing.
  #
  # The same pass handles lost signing or approval authority. Completion loses
  # it in every school. A revoked or changed membership, or a removed cohort
  # assignment, loses it only where the person no longer qualifies
  # (revoke_authority!). Their role mappings are detached, approvals they gave
  # are withdrawn, and unsent mail that relied on either returns to the same
  # "Signer needs reassignment" review as an unmapped role.
  #
  # Confirmations stored on cohort Updates ("Also email") that the person gave
  # or signs are withdrawn too, and their id leaves the stored options.
  #
  # After the users row, it locks the affected cohorts, then the Updates whose
  # email options name the person (L6a), then dispatch controls,
  # role mappings, schedule revisions, occurrences, trigger events, deliveries
  # and attention items, each in ascending id order, and clears skip-date
  # attribution last. A person with no cohort email or skip-date rows costs one
  # read: no locks and no writes.
  class DeletionHandler
    LOCK = "FOR NO KEY UPDATE"
    TERMINAL = %w[accepted skipped failed uncertain cancelled expired].freeze
    IN_FLIGHT = %w[authorized retryable_uncertain].freeze
    OPEN_OCCURRENCES = %w[planned active].freeze
    # Sends a school admin confirmed: one-offs and manual sends, and Update email.
    CONFIRMED_SOURCES = %w[manual announcement].freeze
    # Updates whose "Also email" options name the person (the partial GIN index).
    UPDATE_OPTIONS = "cohort_email_options <> '{}'::jsonb".freeze
    UPDATE_ACTOR = "cohort_email_options @> CAST(:update_actor AS jsonb)".freeze
    UPDATE_SIGNER = "cohort_email_options @> CAST(:update_signer AS jsonb)".freeze
    UNSENT = (ScheduleReconciler::PENDING_DELIVERIES + %w[authorized]).freeze
    STILL_RELEVANT_OCCURRENCE = <<~SQL.squish.freeze
      COALESCE(cohort_email_occurrences.message_snapshot ->> 'resolved_separately', 'false') <> 'true'
      AND ((cohort_email_occurrences.state IN (:open) AND (cohort_email_occurrences.expires_at IS NULL OR cohort_email_occurrences.expires_at > :now)) OR EXISTS (
        SELECT 1 FROM cohort_email_recipient_deliveries d
        WHERE d.school_id = cohort_email_occurrences.school_id AND d.occurrence_id = cohort_email_occurrences.id
          AND d.scrubbed = FALSE AND d.state IN (:unsent)
      ))
    SQL
    REVIEW = "signer_needs_reassignment".freeze
    UNATTEMPTED_SIGNER_REVIEW_SQL = "reason_code = ? OR dispatch_timing ->> 'signer_invalidated' = 'true' OR dispatch_timing ->> 'signer_review_ineligible' = 'true'".freeze
    EPHEMERAL_SIGNER_TIMING_KEYS = %w[signer_cutoff_revision_id signer_cutoff_required signer_review_recheck].freeze
    SIGNER_TIMING_KEYS = (%w[signer_invalidated signer_review_ineligible] + EPHEMERAL_SIGNER_TIMING_KEYS).freeze
    SCRUBBED_DELIVERY = {
      scrubbed: true, recipient_user_id: nil, variant_key: nil, reason_code: nil, provider_id: nil,
      school_mail_delivery_id: nil, replay_body: nil, dispatch_timing: {}, next_eligible_at: nil,
      resolved_cutoff_at: nil, queue_lease_token: nil, queue_lease_expires_at: nil, attempt_token: nil,
      attempt_lease_expires_at: nil, attempt_number: 0, ever_ambiguous: false, first_attempted_at: nil,
      replay_deadline_at: nil, settled_at: nil, attempt_approval_digest: nil, attempt_required_logistics: nil,
      created_at: nil, updated_at: nil
    }.freeze

    def self.complete!(user_id) = new(user_id, completed: true).complete!

    # A membership revoked or changed, or a cohort assignment removed, in one
    # school. The caller has saved the change and holds the school, users row
    # and membership locks. With scrub (revocation), the person's name and
    # title also leave that school's stored schedule and message copies.
    def self.revoke_authority!(user_id, school_id:, cohort_id: nil, scrub: false)
      new(user_id, school_id:, cohort_id:, scrub:).revoke_authority!
    end

    def self.signer_attributed?(delivery)
      delivery.dispatch_timing.is_a?(Hash) && delivery.dispatch_timing["signer_invalidated"] == true
    end

    def self.signer_invalidated_in_flight?(delivery)
      delivery.state == "authorized" && signer_attributed?(delivery)
    end

    def self.unattempted_signer_review?(delivery)
      !ScheduleReconciler.attempted?(delivery) && (
        (delivery.state == "review_required" && delivery.reason_code == REVIEW) ||
        signer_attributed?(delivery)
      )
    end

    def self.unattempted_signer_tracked?(delivery)
      !ScheduleReconciler.attempted?(delivery) &&
        (unattempted_signer_review?(delivery) || AttentionManager.signer_review_ineligible_hidden?(delivery))
    end

    def self.preserve_signer_timing(delivery, dispatch_timing, keep_cutoff_marker: false)
      base = dispatch_timing.is_a?(Hash) ? dispatch_timing.except(*EPHEMERAL_SIGNER_TIMING_KEYS) : {}
      if keep_cutoff_marker && dispatch_timing.is_a?(Hash) && dispatch_timing.key?("signer_cutoff_revision_id")
        base = base.merge("signer_cutoff_revision_id" => dispatch_timing["signer_cutoff_revision_id"])
      end
      extras = {}
      extras["signer_invalidated"] = true if unattempted_signer_review?(delivery)
      extras["signer_review_ineligible"] = true if AttentionManager.signer_review_ineligible_hidden?(delivery)
      extras.empty? ? base : base.merge(extras)
    end

    # States a late provider receipt can still accept (Settlement#accept_fast).
    RECEIPT_CAPABLE_STATES = %w[uncertain].freeze

    # Timing for a settled row whose signer review flags no longer apply. A
    # row that a late 2xx can still accept keeps its durable signer
    # provenance, so the receipt settles under the recipient fence
    # (Settlement#accept_signer_attributed) rather than the fast path.
    def self.cleared_signer_timing(delivery, state)
      timing = delivery.dispatch_timing.is_a?(Hash) ? delivery.dispatch_timing.except(*SIGNER_TIMING_KEYS) : {}
      return timing unless RECEIPT_CAPABLE_STATES.include?(state) && signer_attributed?(delivery)

      timing.merge("signer_invalidated" => true)
    end

    def self.definite_required_unattempted?(occurrence_or_entry)
      snapshot = occurrence_or_entry.respond_to?(:message_snapshot) ? occurrence_or_entry.message_snapshot : occurrence_or_entry
      rules = snapshot.is_a?(Hash) ? snapshot["rules"] : nil
      return false unless rules.is_a?(Hash)
      return false if AudienceEvaluator.progress_rules?(rules)

      rules["category"] == "required_logistics"
    end

    # Resolves the validated approval entry governing an unattempted deferred
    # signer-review cutoff decision without mutating the frozen occurrence copy.
    # Enforces school, cohort, sequence entry, and template boundaries on any
    # persisted deciding revision reference.
    def self.deciding_approval(delivery, occurrence = delivery.occurrence, revision_id: :stored)
      default = {
        snapshot: occurrence.message_snapshot,
        anchor_date: occurrence.anchor_date,
        template_version_id: occurrence.template_version_id,
        from_deciding_revision: false
      }
      return default unless unattempted_signer_tracked?(delivery) &&
        DueWorkSelector.scheduled?(occurrence) &&
        occurrence.sequence_entry_key.present?

      rev_id = if revision_id == :stored
        delivery.dispatch_timing["signer_cutoff_revision_id"] if delivery.dispatch_timing.is_a?(Hash)
      else
        revision_id
      end
      return default unless PhaseBindingValidator.id?(rev_id) && rev_id != occurrence.schedule_revision_id

      revision = CohortEmailScheduleRevision.find_by(
        id: rev_id,
        school_id: occurrence.school_id,
        cohort_id: occurrence.cohort_id
      )
      entries = revision&.schedule_snapshot&.fetch("entries", nil)
      return default unless entries.is_a?(Array)

      entry = entries.find do |item|
        item.is_a?(Hash) &&
          item["sequence_entry_key"] == occurrence.sequence_entry_key &&
          item["template_key"] == occurrence.template_key &&
          item["rules"].is_a?(Hash)
      end
      return default unless entry

      anchor_date = begin
        Date.iso8601(entry["target_date"]) if entry["target_date"].is_a?(String) && entry["target_date"].present?
      rescue ArgumentError
        nil
      end
      {
        snapshot: entry,
        anchor_date:,
        template_version_id: entry["template_version_id"],
        from_deciding_revision: true
      }
    end

    def self.required_for_signer_review?(delivery, occurrence = delivery.occurrence)
      return delivery.attempt_required_logistics != false if ScheduleReconciler.attempted?(delivery)

      definite_required_unattempted?(deciding_approval(delivery, occurrence).fetch(:snapshot))
    end

    # Read-only eligibility check shared by fenced (L4->L5->L6->L11) and
    # advisory (L11) callers. Never acquires row locks.
    def self.recipient_ineligible?(delivery:, occurrence:, cohort:, user:, membership:, now:,
      active_enrollment: nil, assigned_instructor: nil, excluded: nil, template: :unset, school_zone: nil,
      check_optional_opt_out: false, approval: nil)
      user_id = delivery.recipient_user_id
      return true if user_id.nil? || delivery.reason_code == "not_eligible_for_email"
      return true if excluded.nil? ? DataDeletionRequest.excluding_from_grade_exports.exists?(user_id:) : excluded
      return true unless user && !user.archived? && SchoolSetting.valid_cohort_email_address?(user.email) && membership

      approval ||= deciding_approval(delivery, occurrence)
      snapshot = approval.fetch(:snapshot)
      anchor_date = approval.fetch(:anchor_date)
      template_version_id = approval.fetch(:template_version_id)
      from_deciding_revision = approval.fetch(:from_deciding_revision)
      rules = snapshot.is_a?(Hash) && snapshot["rules"].is_a?(Hash) ? snapshot["rules"] : {}
      audience = rules["audience"].is_a?(Hash) ? rules["audience"] : TemplateRules::DEFAULTS["audience"]

      if check_optional_opt_out && !AudienceEvaluator.progress_rules?(rules) && rules["category"] == "optional" &&
          !membership.effective_optional_cohort_email_enabled?(user)
        return true
      end

      if membership.student?
        return true unless audience["students"]

        enrolled = if active_enrollment.nil?
          Enrollment.active(at: now).where(
            school_id: cohort.school_id, cohort_id: cohort.id, curriculum_id: cohort.curriculum_id, user_id: user.id
          ).exists?
        else
          active_enrollment
        end
        return true unless enrolled

        eligible_membership = membership.active? || (
          membership.pending? &&
          membership.invitation_sent_at.present? &&
          membership.invitation_sent_at >= membership.updated_at &&
          membership.invitation_sent_at > now - User::INVITE_LINK_LIFETIME
        )
        return true unless eligible_membership
        return false unless membership.pending? || user.invite_pending?
        return true unless membership.pending?

        resolved_template = if from_deciding_revision
          if PhaseBindingValidator.id?(template_version_id)
            CohortEmailTemplateVersion.find_by(
              id: template_version_id,
              school_id: occurrence.school_id,
              cohort_id: [ nil, occurrence.cohort_id ]
            )
          end
        elsif template != :unset
          template
        elsif AdHocIntent.occurrence?(occurrence)
          AdHocIntent.template_for(snapshot)
        elsif occurrence.template_version_id
          occurrence.template_version
        end
        resolved_zone = if from_deciding_revision
          snapshot["school_time_zone"] || school_zone || School.where(id: cohort.school_id).pick(:time_zone) || "UTC"
        else
          school_zone || snapshot["school_time_zone"] || School.where(id: cohort.school_id).pick(:time_zone) || "UTC"
        end
        !(EnrollmentPolicy.pending_allowed?(cohort, rules.merge("audience" => audience), target: anchor_date, template: resolved_template) &&
          cohort.start_date && now.in_time_zone(resolved_zone).to_date < cohort.start_date)
      else
        return true unless audience["staff"] && membership.active? && !user.invite_pending?
        return false if membership.admin?
        return true unless membership.instructor?

        assigned = if assigned_instructor.nil?
          CohortInstructorAssignment.where(school_id: cohort.school_id, cohort_id: cohort.id, user_id: user.id).exists?
        else
          assigned_instructor
        end
        !assigned
      end
    end

    def initialize(user_id, completed: false, school_id: nil, cohort_id: nil, scrub: completed)
      @user_id = user_id
      @completed = completed
      @school_id = school_id
      @cohort_id = cohort_id
      @scrub = scrub
      @now = Time.current
    end

    def complete!
      require_transaction!
      cohort_ids, uncohorted = references
      return if cohort_ids.empty? && !uncohorted

      # No school keeps their authority, so every referenced cohort is checked.
      @lost_cohort_ids = cohort_ids
      lock_cohorts(cohort_ids) # L6
      update_email_options # L6a
      clear(CohortEmailDispatchControl, :paused_by_id) # L7
      detach_roles # L8
      revisions # L9
      occurrences # L10
      scrub_triggers # L10b
      closed_delivery_ids = deliveries # L11
      attention(closed_delivery_ids) # L12
      clear(LearningSkipDate, :created_by_id)
    end

    def revoke_authority!
      require_transaction!
      named, approved, uncohorted = authority_references
      return if named.empty? && approved.empty? && uncohorted.empty?

      # Unchanged authority (for example a promotion) needs no locks or writes.
      @lost_cohort_ids = Cohort.where(id: named).reject { |cohort| SignerResolver.staff_for(cohort).exists?(id: @user_id) }.map(&:id)
      @approver = approver?(@school_id)
      approved = [] if @approver
      # Updates without one cohort: a confirmation the person can no longer
      # give, or (on revocation) any that names them.
      @uncohorted = uncohorted.any? && (!@approver || @scrub)
      return if @lost_cohort_ids.empty? && approved.empty? && !@uncohorted

      lock_cohorts(@lost_cohort_ids | approved) # L6
      update_email_options # L6a
      detach_roles # L8
      revisions # L9
      occurrences # L10
      closed_delivery_ids = deliveries # L11
      attention(closed_delivery_ids) # L12
    end

    private

    def require_transaction!
      return if ApplicationRecord.connection_pool.active_connection?&.transaction_open?

      raise ArgumentError, "Cohort email cleanup requires the caller's locked transaction"
    end

    # Every cohort with a row that names the person, read before any of them is
    # locked. NULL marks rows with no cohort to lock: skip dates they created,
    # and Updates whose stored email options name them but whose audience is
    # no longer one cohort.
    def references
      updates = <<~SQL.squish if UpdateEmail.storage_ready?
        UNION SELECT cohort_id FROM announcements
          WHERE #{UPDATE_OPTIONS} AND (#{UPDATE_ACTOR} OR #{UPDATE_SIGNER})
      SQL
      sql = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, { user_id: @user_id, **patterns } ])
        SELECT occurrence.cohort_id FROM cohort_email_recipient_deliveries delivery
          JOIN cohort_email_occurrences occurrence
            ON occurrence.school_id = delivery.school_id AND occurrence.id = delivery.occurrence_id
          WHERE delivery.recipient_user_id = :user_id
        UNION SELECT cohort_id FROM cohort_email_trigger_events WHERE recipient_user_id = :user_id
        UNION SELECT cohort_id FROM cohort_email_dispatch_controls WHERE paused_by_id = :user_id
        UNION SELECT cohort_id FROM cohort_email_role_assignments WHERE staff_user_id = :user_id
        UNION SELECT cohort_id FROM cohort_email_schedule_revisions
          WHERE approved_by_id = :user_id OR schedule_snapshot -> 'entries' @> CAST(:entries AS jsonb)
        UNION SELECT cohort_id FROM cohort_email_occurrences
          WHERE created_by_id = :user_id OR message_snapshot -> 'signer_inputs' @> CAST(:signers AS jsonb)
        UNION SELECT cohort_id FROM cohort_email_attention_items WHERE resolved_by_id = :user_id
        #{updates}
        UNION SELECT NULL FROM learning_skip_dates WHERE created_by_id = :user_id
      SQL
      ids = ApplicationRecord.with_connection { |connection| connection.select_values(sql, "CohortEmailDeletion References") }
      [ ids.compact.map(&:to_i).sort, ids.include?(nil) ]
    end

    # Cohorts in this school (or cohort) where the person is mapped or named in
    # still-relevant stored copy (or any stored copy on revocation), and cohorts
    # where they gave the current approval or confirmed an open send. One read,
    # no locks.
    def authority_references
      scope = "school_id = :school_id#{' AND cohort_id = :cohort_id' if @cohort_id}"
      occ_scope = "cohort_email_occurrences.school_id = :school_id#{' AND cohort_email_occurrences.cohort_id = :cohort_id' if @cohort_id}"
      named = if @scrub
        <<~SQL.squish
          UNION SELECT 'named', cohort_id FROM cohort_email_schedule_revisions
            WHERE #{scope} AND schedule_snapshot -> 'entries' @> CAST(:entries AS jsonb)
          UNION SELECT 'named', cohort_id FROM cohort_email_occurrences
            WHERE #{scope} AND message_snapshot -> 'signer_inputs' @> CAST(:signers AS jsonb)
        SQL
      else
        <<~SQL.squish
          UNION SELECT 'named', cohort_id FROM cohort_email_schedule_revisions
            WHERE #{scope} AND superseded_at IS NULL AND schedule_snapshot -> 'entries' @> CAST(:entries AS jsonb)
          UNION SELECT 'named', cohort_id FROM cohort_email_occurrences
            WHERE #{scope} AND message_snapshot -> 'signer_inputs' @> CAST(:signers AS jsonb)
              AND #{STILL_RELEVANT_OCCURRENCE}
        SQL
      end
      # Updates whose audience is no longer one cohort keep the person's id
      # until it goes; a cohort-scoped change (an assignment) leaves them.
      update_storage = UpdateEmail.storage_ready?
      updates = <<~SQL.squish if update_storage
        UNION SELECT 'named', cohort_id FROM announcements
          WHERE #{scope} AND cohort_id IS NOT NULL AND #{UPDATE_OPTIONS} AND #{UPDATE_SIGNER}
        UNION SELECT 'approved', cohort_id FROM announcements
          WHERE #{scope} AND cohort_id IS NOT NULL AND #{UPDATE_OPTIONS} AND #{UPDATE_ACTOR}
      SQL
      uncohorted = <<~SQL.squish if update_storage && !@cohort_id
        UNION SELECT 'uncohorted', NULL FROM announcements
          WHERE school_id = :school_id AND cohort_id IS NULL AND #{UPDATE_OPTIONS} AND (#{UPDATE_ACTOR} OR #{UPDATE_SIGNER})
      SQL
      binds = { user_id: @user_id, school_id: @school_id, cohort_id: @cohort_id, open: OPEN_OCCURRENCES,
        confirmed: CONFIRMED_SOURCES, unsent: UNSENT, now: @now, **patterns }
      sql = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, binds ])
        SELECT 'named', cohort_id FROM cohort_email_role_assignments WHERE #{scope} AND staff_user_id = :user_id
        UNION SELECT 'approved', cohort_id FROM cohort_email_schedule_revisions
          WHERE #{scope} AND approved_by_id = :user_id AND superseded_at IS NULL
        UNION SELECT 'approved', cohort_email_occurrences.cohort_id FROM cohort_email_occurrences
          JOIN cohort_email_schedule_revisions r
            ON r.school_id = cohort_email_occurrences.school_id
              AND r.cohort_id = cohort_email_occurrences.cohort_id
              AND r.id = cohort_email_occurrences.schedule_revision_id
          WHERE #{occ_scope} AND r.approved_by_id = :user_id
            AND #{STILL_RELEVANT_OCCURRENCE}
        UNION SELECT 'approved', cohort_id FROM cohort_email_occurrences
          WHERE #{scope} AND created_by_id = :user_id AND source_kind IN (:confirmed)
            AND #{STILL_RELEVANT_OCCURRENCE}
        #{updates}
        #{uncohorted}
        #{named}
      SQL
      rows = ApplicationRecord.with_connection { |connection| connection.select_rows(sql, "CohortEmailAuthority References") }
      named_ids, approved_ids = %w[named approved].map { |kind| rows.filter_map { |row_kind, id| id.to_i if row_kind == kind }.uniq.sort }
      [ named_ids, approved_ids, rows.filter_map { |row_kind, _| row_kind if row_kind == "uncohorted" }.uniq ]
    end

    def patterns
      signer = [ { staff_user_id: @user_id.to_i } ]
      { signers: signer.to_json, entries: [ { signer_inputs: signer } ].to_json,
        update_actor: { actor_id: @user_id.to_i }.to_json, update_signer: { signer_user_id: @user_id.to_i }.to_json }
    end

    def scoped(relation)
      relation = relation.where(school_id: @school_id) if @school_id
      relation = relation.where(cohort_id: @cohort_id) if @cohort_id
      relation
    end

    # Approval and manual confirmation need a current, active school admin
    # whose account deletion has not completed.
    def approver?(school_id)
      !@completed && SchoolMembership.active.admin.where(school_id:, user_id: @user_id).joins(:user).merge(User.not_archived).exists? &&
        !DataDeletionRequest.status_completed.exists?(user_id: @user_id)
    end

    def lock_cohorts(ids)
      @cohorts = Cohort.where(id: ids).order(:id).lock(LOCK).index_by(&:id)
      @withdrawn_school_ids = if @completed
        @cohorts.values.map(&:school_id).uniq
      else
        @approver ? [] : [ @school_id ]
      end
    end

    # "Also email" confirmations on Updates, whatever their audience now (one
    # confirmed for a cohort can move to everyone while cohort email is off).
    # On completion every one that names the person is withdrawn. On
    # revocation, one they gave is withdrawn where they can no longer confirm,
    # one they sign where they lost the role, and on an Update without one
    # cohort, any that names them once their membership is revoked. Their id
    # leaves the options either way. Email an Update already queued is handled
    # with the other occurrences below.
    def update_email_options
      return unless UpdateEmail.storage_ready?

      named = Announcement.where(UPDATE_OPTIONS)
      binds = patterns.slice(:update_actor, :update_signer)
      actor = named.where(UPDATE_ACTOR, binds)
      signer = named.where(UPDATE_SIGNER, binds)
      rows = if @completed
        actor.or(signer)
      else
        lost = scoped(signer.where(cohort_id: @lost_cohort_ids))
        lost = lost.or(scoped(actor.where.not(cohort_id: nil))) unless @approver
        if !@cohort_id && (!@approver || @scrub)
          # Evaluate uncohorted rows under the lock so an Update moved to no
          # cohort after the unlocked authority_references read is still cleared.
          lost = lost.or(scoped(actor.or(signer).where(cohort_id: nil)))
        end
        lost
      end
      now = @now.utc.iso8601(6)
      rows.order(:id).lock(LOCK).each do |announcement|
        options = announcement.cohort_email_options.merge("consent" => false, "actor_id" => nil, "signer_user_id" => nil,
          "cleared_reason" => "authority_lost", "cleared_at" => now)
        announcement.update_columns(cohort_email_options: options)
      end
    end

    # Staff attribution only. The paused cohort stays paused, the occurrence or
    # skip date keeps its effect.
    def clear(model, column)
      ids = model.where(column => @user_id).order(:id).lock(LOCK).ids
      model.where(id: ids).update_all(column => nil)
    end

    # The membership row can stay, so the mapping goes explicitly. An admin
    # remaps the role before approving again.
    def detach_roles
      return if @lost_cohort_ids.empty?

      mappings = scoped(CohortEmailRoleAssignment.where(staff_user_id: @user_id, cohort_id: @lost_cohort_ids))
      ids = mappings.order(:id).lock("FOR UPDATE").ids
      CohortEmailRoleAssignment.where(id: ids).delete_all if ids.any?
    end

    # Approvals the person gave where they can no longer approve are
    # withdrawn. An approval still in force holds the entries they signed for
    # review, and the manual entries of open sends they confirmed, and
    # revocation or completion removes them from stored copy.
    def revisions
      if @cohorts.empty?
        @revisions = []
        @withdrawn_ids = []
        @approved_revision_ids = []
        @named_revision_ids = []
        return
      end

      locked_cohort_ids = @cohorts.keys
      approved_by_user = scoped(CohortEmailScheduleRevision.where(
        approved_by_id: @user_id, school_id: @withdrawn_school_ids, cohort_id: locked_cohort_ids
      ))
      @approved_revision_ids = @withdrawn_school_ids.empty? ? [] : approved_by_user.pluck(:id)
      withdrawn = approved_by_user.active
      named = scoped(CohortEmailScheduleRevision.where(cohort_id: @lost_cohort_ids))
        .where("schedule_snapshot -> 'entries' @> CAST(? AS jsonb)", patterns[:entries])
      named = named.active unless @scrub
      @manual_holds = confirmed_manual_entries
      rows = withdrawn.or(named)
      rows = rows.or(CohortEmailScheduleRevision.active.where(id: @manual_holds.keys, cohort_id: locked_cohort_ids)) if @manual_holds.any?
      rows = rows.or(CohortEmailScheduleRevision.where(approved_by_id: @user_id, cohort_id: locked_cohort_ids)) if @completed
      @revisions = rows.order(:id).lock(LOCK).to_a
      ids = @revisions.map(&:id)
      @withdrawn_ids = ids.empty? ? [] : withdrawn.where(id: ids).ids
      @named_revision_ids = ids.empty? ? [] : named.where(id: ids).ids
      @revisions.each do |revision|
        changes = {}
        changes[:superseded_at] = @now if @withdrawn_ids.include?(revision.id)
        live = revision.superseded_at.nil? && !@withdrawn_ids.include?(revision.id)
        hold = live && @named_revision_ids.include?(revision.id)
        manual_keys = live ? @manual_holds.fetch(revision.id, []) : []
        changes[:schedule_snapshot] = revise_entries(revision.schedule_snapshot, hold:, manual_keys:)
        changes[:approved_by_id] = nil if @completed && revision.approved_by_id == @user_id
        save_columns(revision, changes)
      end
    end

    # Manual entries, by revision, of open, unexpired sends the person confirmed
    # where they can no longer confirm. Scoped to locked cohorts; expired manual
    # confirmations settle their own lingering copies without putting the active
    # schedule entry in review.
    def confirmed_manual_entries
      return {} if @withdrawn_school_ids.empty? || @cohorts.empty?

      scoped(CohortEmailOccurrence.where(
        source_kind: "manual",
        created_by_id: @user_id,
        school_id: @withdrawn_school_ids,
        cohort_id: @cohorts.keys,
        state: OPEN_OCCURRENCES
      )).where("COALESCE(cohort_email_occurrences.message_snapshot ->> 'resolved_separately', 'false') <> 'true'")
        .where("cohort_email_occurrences.expires_at IS NULL OR cohort_email_occurrences.expires_at > ?", @now)
        .where.not(schedule_revision_id: nil).where.not(sequence_entry_key: nil)
        .distinct.pluck(:schedule_revision_id, :sequence_entry_key)
        .group_by(&:first).transform_values { |pairs| pairs.map(&:last) }
    end

    # Still-relevant mail signed by the person where they lost signing authority, or
    # under a withdrawn approval or confirmation, returns to review.
    def occurrences
      if @cohorts.empty?
        @reviewed = {}
        return
      end

      locked_cohort_ids = @cohorts.keys
      named = scoped(CohortEmailOccurrence.where(cohort_id: @lost_cohort_ids))
        .where("message_snapshot -> 'signer_inputs' @> CAST(? AS jsonb)", patterns[:signers])
      named = still_relevant_occurrences(named) unless @scrub
      consented = still_relevant_occurrences(
        scoped(CohortEmailOccurrence.where(schedule_revision_id: @approved_revision_ids, cohort_id: locked_cohort_ids))
          .or(scoped(CohortEmailOccurrence.where(
            source_kind: CONFIRMED_SOURCES, created_by_id: @user_id, school_id: @withdrawn_school_ids, cohort_id: locked_cohort_ids
          )))
      )
      rows = named.or(consented)
      rows = rows.or(CohortEmailOccurrence.where(created_by_id: @user_id, cohort_id: locked_cohort_ids)) if @completed
      occurrences = rows.order(:id).lock(LOCK).to_a
      ids = occurrences.map(&:id)
      relied = ids.empty? ? Set.new : named.or(consented).where(id: ids).ids.to_set
      @reviewed = occurrences.select { |row| relied.include?(row.id) && !row.resolved_separately? }.index_by(&:id)
      occurrences.each do |occurrence|
        changes = {}
        if @reviewed.key?(occurrence.id) && OPEN_OCCURRENCES.include?(occurrence.state) &&
            !(occurrence.expires_at && occurrence.expires_at <= @now)
          changes[:state] = "review_required"
        end
        changes[:message_snapshot] = scrub_snapshot(occurrence.message_snapshot) if @scrub
        changes[:created_by_id] = nil if @completed && occurrence.created_by_id == @user_id
        save_columns(occurrence, changes)
      end
    end

    def still_relevant_occurrences(relation)
      relation.where(STILL_RELEVANT_OCCURRENCE, open: OPEN_OCCURRENCES, unsent: UNSENT, now: @now)
    end

    def save_columns(record, changes)
      changes = changes.reject { |column, value| record[column] == value }
      record.update_columns(changes.merge(updated_at: @now)) if changes.any?
    end

    def revise_entries(snapshot, hold:, manual_keys: [])
      return snapshot unless (hold || @scrub || manual_keys.any?) && snapshot.is_a?(Hash) && snapshot["entries"].is_a?(Array)

      snapshot.merge("entries" => snapshot["entries"].map do |entry|
        next entry unless entry.is_a?(Hash)

        # A send they confirmed returns to review even when someone else signs it.
        entry = entry.merge("review_required" => true) if manual_keys.include?(entry["sequence_entry_key"])
        next entry unless Array(entry["signer_inputs"]).any? { |input| person?(input) }

        entry = entry.merge("review_required" => true) if hold
        @scrub ? scrub_snapshot(entry) : entry
      end)
    end

    def person?(input) = input.is_a?(Hash) && input["staff_user_id"].to_s == @user_id.to_s

    # Keeps the role key, so the copy still records which role signed.
    def scrub_snapshot(snapshot)
      return snapshot unless snapshot.is_a?(Hash) && snapshot["signer_inputs"].is_a?(Array)

      snapshot.merge("signer_inputs" => snapshot["signer_inputs"].map do |input|
        next input unless person?(input)

        { "role_key" => input["role_key"], "staff_user_id" => nil, "title_override" => nil, "signature" => nil }
      end)
    end

    def scrub_triggers
      ids = CohortEmailTriggerEvent.where(recipient_user_id: @user_id).order(:id).lock(LOCK).ids
      CohortEmailTriggerEvent.where(id: ids).update_all(recipient_user_id: nil, occurred_at: nil, capture_seq: nil,
        planned: true, planned_revision: nil, planned_through_entry_key: nil, scrubbed: true, created_at: nil)
    end

    # One sorted pass over the person's own rows and the unsent rows that
    # relied on their authority. Returns the delivery ids whose old alerts must close.
    def deliveries
      @issues = []
      @deferred_occurrence_ids = Set.new
      @scrubbed_occurrence_ids = []
      # The person's own rows are scrubbed on completion, or skipped by dispatch.
      if @reviewed.any?
        relied = CohortEmailRecipientDelivery.where(occurrence_id: @reviewed.keys, scrubbed: false, state: UNSENT)
        # On completion, the person's own rows are scrubbed below. On revocation,
        # demotion or assignment loss, review checks current recipient eligibility
        # so ineligible recipients (including a revoked person) raise no named
        # delivery-level reassignment alerts while recoverable unattempted rows
        # defer to fenced eligibility checks.
        relied = relied.where.not(recipient_user_id: @user_id) if @completed
      end
      return [] unless @completed || relied

      own = CohortEmailRecipientDelivery.where(recipient_user_id: @user_id) if @completed
      rows = [ own, relied ].compact.reduce(:or)
      rows = rows.order(:id).lock(LOCK).to_a
      own_ids = rows.filter_map { |row| row.id if @completed && row.recipient_user_id == @user_id }
      @scrubbed_occurrence_ids = rows.filter_map { |row| row.occurrence_id if own_ids.include?(row.id) }.uniq
      scrub_own(own_ids)
      own_ids + review(rows.reject { |row| own_ids.include?(row.id) })
    end

    # Unsent mail is cancelled. A send that may have reached the provider stays
    # uncertain and never replays; only its delivery id can match a late receipt.
    # One UPDATE keeps the opaque key and coarse outcome and clears the rest.
    def scrub_own(ids)
      return if ids.empty?

      # Every SET expression reads the row as it was before this update.
      outcome = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, { terminal: TERMINAL, in_flight: IN_FLIGHT } ])
        CASE
          WHEN state IN (:terminal) THEN state
          WHEN ever_ambiguous OR state IN (:in_flight) THEN 'uncertain'
          ELSE 'cancelled'
        END
      SQL
      CohortEmailRecipientDelivery.where(id: ids).update_all(state: Arel.sql(outcome), **SCRUBBED_DELIVERY)
    end

    # The outcomes dispatch gives an unmapped signer. A committed call still
    # settles, but a reclaim of it is quarantined, and an earlier attempt
    # never replays with the removed signer or approval. Recipients who are
    # no longer eligible are settled privately without opening delivery-level
    # reassignment items.
    def review(rows)
      return [] if rows.empty?

      decision_now = Time.current
      eligibility = prefetch_recipient_eligibility(rows, decision_now)
      closed_delivery_ids = []
      rows.each do |delivery|
        sticky = sticky_private?(delivery, eligibility)
        if delivery.state == "authorized"
          if sticky
            delivery.update!(reason_code: "not_eligible_for_email", dispatch_timing: private_signer_timing(delivery))
            closed_delivery_ids << delivery.id
          else
            ineligible = currently_ineligible?(delivery, eligibility, decision_now)
            changes = {}
            timing = (delivery.dispatch_timing || {}).merge("signer_invalidated" => true)
            changes[:reason_code] = "reapproval_required" unless delivery.retry_invalidated?
            if ineligible
              timing = timing.merge("signer_review_ineligible" => true)
              closed_delivery_ids << delivery.id
            end
            changes[:dispatch_timing] = timing unless timing == (delivery.dispatch_timing || {})
            delivery.update!(changes) if changes.any?
          end
          next
        end
        if sticky
          closed_delivery_ids << delivery.id
          state = ScheduleReconciler.ambiguous_attempt?(delivery) ? "uncertain" : "skipped"
          delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state:, reason_code: "not_eligible_for_email", settled_at: @now,
            dispatch_timing: private_signer_timing(delivery))
          next
        end

        ineligible = currently_ineligible?(delivery, eligibility, decision_now)
        if ScheduleReconciler.attempted?(delivery)
          timing = (delivery.dispatch_timing || {}).except(*EPHEMERAL_SIGNER_TIMING_KEYS).merge("signer_invalidated" => true)
        end
        if ScheduleReconciler.ambiguous_attempt?(delivery)
          if ineligible
            closed_delivery_ids << delivery.id
            delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state: "uncertain", reason_code: "not_eligible_for_email", settled_at: @now,
              dispatch_timing: private_signer_timing(delivery))
          else
            delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state: "uncertain", reason_code: REVIEW, settled_at: @now,
              dispatch_timing: timing)
            if required?(delivery)
              @issues << [ delivery, "required_mail_uncertain" ]
            else
              closed_delivery_ids << delivery.id
            end
          end
        elsif ScheduleReconciler.attempted?(delivery)
          if ineligible
            closed_delivery_ids << delivery.id
            delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state: "skipped", reason_code: "not_eligible_for_email", settled_at: @now,
              dispatch_timing: private_signer_timing(delivery))
          else
            delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state: "failed", reason_code: REVIEW, settled_at: @now,
              dispatch_timing: timing)
            if required?(delivery)
              @issues << [ delivery, "required_mail_failed" ]
            else
              closed_delivery_ids << delivery.id
            end
          end
        elsif delivery.resolved_cutoff_at && delivery.resolved_cutoff_at <= decision_now
          # Unstarted and past its cutoff inside the locked @reviewed scope:
          # Settlement#expire adjudicates under fenced L4->L5->L6->L11 checks.
          # Persist signer attribution regardless of prior generic row reason
          # and hide/close stale alerts if currently ineligible without clearing
          # existing hide flags on advisory L11 reads.
          timing = (delivery.dispatch_timing || {}).except("signer_review_recheck").merge("signer_invalidated" => true)
          if ineligible
            timing = timing.merge("signer_review_ineligible" => true)
            closed_delivery_ids << delivery.id
          end
          delivery.update!(dispatch_timing: timing) unless timing == delivery.dispatch_timing
          next
        else
          had_hidden = AttentionManager.signer_review_ineligible_hidden?(delivery)
          occurrence = @reviewed.fetch(delivery.occurrence_id)
          recheck = had_hidden && !ineligible && delivery.resolved_cutoff_at.present? &&
            occurrence.state.in?(%w[review_required completed])
          timing = (delivery.dispatch_timing || {}).except(*EPHEMERAL_SIGNER_TIMING_KEYS).merge("signer_invalidated" => true)
          timing = timing.merge("signer_review_ineligible" => true) if ineligible
          timing = timing.merge("signer_review_recheck" => true) if recheck
          delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state: "review_required", reason_code: REVIEW, settled_at: nil,
            dispatch_timing: timing)
          if ineligible || had_hidden
            closed_delivery_ids << delivery.id
          elsif definite_required_unattempted?(delivery)
            @issues << [ delivery, REVIEW ]
          else
            closed_delivery_ids << delivery.id
            @deferred_occurrence_ids << occurrence.id if occurrence.schedule_revision_id.nil?
          end
        end
      end
      closed_delivery_ids
    end

    def private_signer_timing(delivery)
      (delivery.dispatch_timing || {}).merge("signer_invalidated" => true, "signer_review_ineligible" => true)
    end

    # Read-only eligibility prefetch at L11 (no row locks, preserving lock order).
    def prefetch_recipient_eligibility(rows, now)
      user_ids = rows.filter_map(&:recipient_user_id).uniq
      school_ids = @reviewed.values.map(&:school_id).uniq
      cohort_ids = @reviewed.values.map(&:cohort_id).uniq
      {
        excluded: DataDeletionRequest.excluding_from_grade_exports.where(user_id: user_ids).distinct.pluck(:user_id).to_set,
        users: User.where(id: user_ids).index_by(&:id),
        memberships: SchoolMembership.where(school_id: school_ids, user_id: user_ids).index_by { |m| [ m.school_id, m.user_id ] },
        active_enrollments: Enrollment.active(at: now).where(school_id: school_ids, cohort_id: cohort_ids, user_id: user_ids)
          .pluck(:school_id, :cohort_id, :curriculum_id, :user_id).to_set,
        assigned_instructors: CohortInstructorAssignment.where(school_id: school_ids, cohort_id: cohort_ids, user_id: user_ids)
          .pluck(:cohort_id, :user_id).to_set,
        templates: {},
        school_zones: {}
      }
    end

    def sticky_private?(delivery, eligibility)
      user_id = delivery.recipient_user_id
      user_id.nil? || eligibility[:excluded].include?(user_id) ||
        delivery.reason_code == "not_eligible_for_email"
    end

    # Checks structural recipient eligibility via the shared predicate using
    # prefetched read-only inputs (no row locks at L11). Optional email
    # preferences and progress-based variant selection are deferred to
    # review_required so L11 never terminally drops on advisory preference reads.
    def currently_ineligible?(delivery, eligibility, now)
      return true if sticky_private?(delivery, eligibility)

      user_id = delivery.recipient_user_id
      occurrence = @reviewed.fetch(delivery.occurrence_id)
      cohort = @cohorts.fetch(occurrence.cohort_id)
      user = eligibility[:users][user_id]
      membership = eligibility[:memberships][[ occurrence.school_id, user_id ]]
      template = if membership&.student? && (membership.pending? || user&.invite_pending?)
        snapshot = occurrence.message_snapshot
        if AdHocIntent.occurrence?(occurrence)
          AdHocIntent.template_for(snapshot)
        elsif occurrence.template_version_id
          eligibility[:templates][occurrence.template_version_id] ||= occurrence.template_version
        end
      else
        :unset
      end
      school_zone = if membership&.student? && (membership.pending? || user&.invite_pending?)
        occurrence.message_snapshot["school_time_zone"] ||
          (eligibility[:school_zones][cohort.school_id] ||= School.where(id: cohort.school_id).pick(:time_zone) || "UTC")
      end

      self.class.recipient_ineligible?(
        delivery:,
        occurrence:,
        cohort:,
        user:,
        membership:,
        now:,
        active_enrollment: eligibility[:active_enrollments].include?([ cohort.school_id, cohort.id, cohort.curriculum_id, user_id ]),
        assigned_instructor: eligibility[:assigned_instructors].include?([ cohort.id, user_id ]),
        excluded: false,
        template:,
        school_zone:
      )
    end

    def definite_required_unattempted?(delivery)
      self.class.definite_required_unattempted?(@reviewed.fetch(delivery.occurrence_id))
    end

    def required?(delivery)
      self.class.required_for_signer_review?(delivery, @reviewed.fetch(delivery.occurrence_id))
    end

    # Open items for excluded or scrubbed deliveries close with the generic
    # no-longer-applicable outcome. Mail that relied on
    # their authority gets the same alert as an unmapped role, and the cohort
    # shows the review even before anything is planned.
    def attention(closed_delivery_ids)
      keys = @issues.map { |delivery, code| "#{code}:delivery:#{delivery.id}" }
      delivery_ids = closed_delivery_ids + @issues.map { |delivery, _| delivery.id }
      candidate_summary_occ_ids = (@scrubbed_occurrence_ids + @reviewed.keys).uniq
      summary_occ_ids = if candidate_summary_occ_ids.any?
        AdHocIntent.occurrences(CohortEmailOccurrence.where(id: candidate_summary_occ_ids)).pluck(:id)
      else
        []
      end

      scopes = []
      scopes << CohortEmailAttentionItem.open.where(recipient_delivery_id: delivery_ids) if delivery_ids.any?
      scopes << CohortEmailAttentionItem.where(resolved_by_id: @user_id) if @completed
      if summary_occ_ids.any?
        scopes << CohortEmailAttentionItem.open.where(
          occurrence_id: summary_occ_ids,
          recipient_delivery_id: nil,
          reason_code: REVIEW
        )
      end
      items = scopes.reduce(:or)
      locked_items = items ? items.order(:id).lock(LOCK).to_a : []
      if locked_items.any?
        summary_occ_set = summary_occ_ids.to_set
        summary_items, other_items = locked_items.partition do |item|
          item.recipient_delivery_id.nil? && item.resolved_at.nil? &&
            item.reason_code == REVIEW && summary_occ_set.include?(item.occurrence_id)
        end

        close_ids = other_items.filter_map { |item| item.id if item.resolved_at.nil? && !keys.include?(item.dedupe_key) }
        if close_ids.any?
          CohortEmailAttentionItem.where(id: close_ids)
            .update_all(resolved_at: @now, resolution_code: "no_longer_applicable", updated_at: @now)
        end

        summary_items.each do |summary|
          next if AdHocIntent.has_actionable_signer_review_work?(summary.school_id, summary.occurrence_id, exclude_private: true)

          summary.update!(resolved_at: @now, resolution_code: "no_longer_applicable")
        end

        if @completed
          clear_ids = locked_items.filter_map { |item| item.id if item.resolved_by_id == @user_id }
          CohortEmailAttentionItem.where(id: clear_ids).update_all(resolved_by_id: nil) if clear_ids.any?
        end
      end

      @issues.each do |delivery, code|
        occurrence = @reviewed.fetch(delivery.occurrence_id)
        CohortEmailAttentionItem.create_or_find_open!(cohort: @cohorts.fetch(occurrence.cohort_id),
          dedupe_key: "#{code}:delivery:#{delivery.id}", reason_code: code, schedule_revision_id: occurrence.schedule_revision_id,
          occurrence_id: occurrence.id, recipient_delivery_id: delivery.id, cohort_locked: true)
      end
      @deferred_occurrence_ids.each do |occurrence_id|
        occurrence = @reviewed.fetch(occurrence_id)
        CohortEmailAttentionItem.create_or_find_open!(cohort: @cohorts.fetch(occurrence.cohort_id),
          dedupe_key: "#{REVIEW}:occurrence:#{occurrence.id}", reason_code: REVIEW,
          occurrence_id: occurrence.id, cohort_locked: true)
      end
      reviewed_revision_ids = @reviewed.each_value.map(&:schedule_revision_id)
      @revisions.each do |revision|
        next unless @withdrawn_ids.include?(revision.id) || (revision.superseded_at.nil? &&
          (@named_revision_ids.include?(revision.id) || reviewed_revision_ids.include?(revision.id)))

        CohortEmailAttentionItem.create_or_find_open!(cohort: @cohorts.fetch(revision.cohort_id), dedupe_key: "#{REVIEW}:cohort",
          reason_code: REVIEW, schedule_revision_id: revision.id, cohort_locked: true)
      end
    end
  end
end
