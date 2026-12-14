module CohortEmails
  class CohortLifecycleHandler
    LOCK = "FOR NO KEY UPDATE"
    OPEN_STATES = %w[planned active review_required].freeze
    PENDING_STATES = ScheduleReconciler::PENDING_DELIVERIES
    REVIEW_REASONS = %w[reapproval_required signer_needs_reassignment required_mail_held].freeze

    def self.signer_review_recipient_ids(school_id:, cohort_ids:)
      cohort_ids = Array(cohort_ids).compact.uniq
      return [] if cohort_ids.empty? || !CohortEmailOccurrence.table_exists? || !CohortEmailRecipientDelivery.table_exists?

      CohortEmailRecipientDelivery.uncached do
        pending = CohortEmailRecipientDelivery.where(school_id:, state: PENDING_STATES + %w[authorized])
        occ_scope = CohortEmailOccurrence.where(school_id:, cohort_id: cohort_ids)
        occ_ids = occ_scope.where(state: OPEN_STATES).or(occ_scope.where(id: pending.select(:occurrence_id))).select(:id)
        CohortEmailRecipientDelivery.where(
          school_id:,
          occurrence_id: occ_ids,
          scrubbed: false,
          state: PENDING_STATES,
          first_attempted_at: nil,
          attempt_number: 0,
          ever_ambiguous: false
        ).where(DeletionHandler::UNATTEMPTED_SIGNER_REVIEW_SQL, DeletionHandler::REVIEW)
          .where.not(recipient_user_id: nil)
          .distinct.pluck(:recipient_user_id)
      end
    end

    # Locks L4 (users) then L5 (school_memberships) in ascending ID order before
    # outer cohort locks (L6). Fast path takes zero locks when no signer-reviewed
    # deliveries exist and no extra_user_ids are requested. extra_user_ids (an
    # actor the caller already fences at L4) join the users lock only.
    def self.lock_signer_review_recipients!(school_id:, cohort_ids:, extra_recipient_ids: [], extra_user_ids: [])
      recipient_ids = signer_review_recipient_ids(school_id:, cohort_ids:)
      target_recipient_ids = (recipient_ids + Array(extra_recipient_ids)).compact.map(&:to_i).uniq
      all_user_ids = (target_recipient_ids + Array(extra_user_ids)).compact.map(&:to_i).uniq
      if all_user_ids.empty?
        return { locked_users: {}, locked_memberships: {}, locked_user_ids: Set.new }
      end

      users = User.where(id: all_user_ids).order(:id).lock("FOR SHARE").to_a # L4
      memberships = if target_recipient_ids.empty?
        []
      else
        SchoolMembership.where(school_id:, user_id: target_recipient_ids).order(:id).lock("FOR SHARE").to_a # L5
      end
      {
        locked_users: users.index_by(&:id),
        locked_memberships: memberships.index_by(&:user_id),
        locked_user_ids: target_recipient_ids.to_set
      }
    end

    # The caller holds the school or cohort write fence, in the same transaction
    # as the input change. Lock revisions, occurrences, deliveries, then attention.
    def initialize(cohorts, now: Time.current, locked_users: nil, locked_memberships: nil, locked_user_ids: nil,
      clock: -> { Time.current })
      unless ApplicationRecord.connection_pool.active_connection?&.transaction_open?
        raise ArgumentError, "Cohort email lifecycle changes require the caller's locked transaction"
      end

      @cohorts = Array(cohorts).index_by(&:id)
      @school_id = @cohorts.values.first&.school_id
      raise ArgumentError, "Expected a single school" unless @cohorts.values.all? { |cohort| cohort.school_id == @school_id }

      @now = now
      @locked_users = locked_users
      @locked_memberships = locked_memberships
      @locked_user_ids = locked_user_ids
      @clock = clock
    end

    def stop!(reason)
      return if @cohorts.empty?

      revisions = CohortEmailScheduleRevision.active.where(school_id: @school_id, cohort_id: @cohorts.keys)
      revisions.order(:id).lock(LOCK).each { |revision| revision.update!(superseded_at: @now) }
      transition(reason:)
    end

    def review!(&affected)
      transition(reason: nil, &affected)
    end

    def review_schedule!
      revision = CohortEmailScheduleRevision.active.lock(LOCK).find_by(school_id: @school_id, cohort_id: @cohorts.keys)
      return unless revision

      revision.update!(superseded_at: @now)
      review!
      CohortEmailAttentionItem.create_or_find_open!(cohort: @cohorts.fetch(revision.cohort_id),
        dedupe_key: "reapproval_required:cohort", reason_code: "reapproval_required",
        schedule_revision_id: revision.id, cohort_locked: true)
    end

    private

    def transition(reason:)
      scope = CohortEmailOccurrence.where(school_id: @school_id, cohort_id: @cohorts.keys)
      pending = CohortEmailRecipientDelivery.where(school_id: @school_id, state: PENDING_STATES + %w[authorized])
      scope = scope.where(state: OPEN_STATES).or(scope.where(id: pending.select(:occurrence_id)))
      scope = scope.preload(:template_version) if block_given?
      scope = scope.order(:id).lock(LOCK)
      occurrences = scope.to_a
      occurrences.select! { |occurrence| yield occurrence } if block_given?
      occurrences = occurrences.index_by(&:id)
      deliveries = CohortEmailRecipientDelivery.where(school_id: @school_id, occurrence_id: occurrences.keys, scrubbed: false)
        .where(state: PENDING_STATES + %w[authorized]).order(:id).lock(LOCK).to_a
      verify_locked_signer_recipients!(deliveries)
      excluded = DataDeletionRequest.excluding_from_grade_exports.where(user_id: deliveries.map(&:recipient_user_id))
        .distinct.pluck(:user_id).to_set
      private_occurrence_ids = AttentionManager.private_only_occurrences(@school_id).where(id: occurrences.keys).ids.to_set
      issues = []
      changed_ids = []
      retired_ids = []
      private_delivery_ids = []
      occurrences.each_value do |occurrence|
        next unless occurrence.state.in?(OPEN_STATES)
        next if !reason && occurrence.expires_at && occurrence.expires_at <= @now

        occurrence.update!(state: reason ? "cancelled" : "review_required")
        if !reason && required?(occurrence) && !private_occurrence_ids.include?(occurrence.id)
          issues << [ occurrence, nil, "reapproval_required" ]
        end
      end
      deliveries.each do |delivery|
        occurrence = occurrences.fetch(delivery.occurrence_id)
        private_skip = delivery.recipient_user_id.nil? || excluded.include?(delivery.recipient_user_id) ||
          delivery.reason_code == "not_eligible_for_email"
        attempted = ScheduleReconciler.attempted?(delivery)
        signer_review = !attempted && DeletionHandler.unattempted_signer_review?(delivery)
        hidden_ineligible = AttentionManager.signer_review_ineligible_hidden?(delivery)
        signer_tracked = !attempted && (signer_review || hidden_ineligible)
        required = if attempted
          delivery.attempt_required_logistics != false
        elsif signer_tracked
          DeletionHandler.definite_required_unattempted?(occurrence)
        else
          required?(occurrence, delivery.variant_key)
        end
        if delivery.state == "authorized"
          # Keep the committed attempt intact for receipt settlement. Reapproval
          # can move the occurrence back to planned without clearing this fence.
          if !delivery.retry_invalidated? || (reason && delivery.reason_code == "reapproval_required")
            delivery.update!(reason_code: reason || "reapproval_required")
          end
          next
        end
        if ScheduleReconciler.ambiguous_attempt?(delivery)
          delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state: "uncertain", settled_at: @now,
            reason_code: private_skip ? "not_eligible_for_email" : (reason || "reapproval_after_ambiguous_attempt"))
          issues << [ occurrence, delivery, "required_mail_uncertain" ] if required && !private_skip
        elsif reason || private_skip
          attrs = { **ScheduleReconciler::CLEAR_RETRY, state: private_skip ? "skipped" : "cancelled", settled_at: @now,
            reason_code: private_skip ? "not_eligible_for_email" : reason }
          # A stop keeps its cancel disposition (and reactivation), but a
          # signer-reviewed learner who is no longer eligible under the
          # recipient fence closes their named review privately.
          if !private_skip && signer_tracked && fenced_signer_locks? && evaluate_fenced_signer_ineligible(delivery, occurrence)
            attrs[:dispatch_timing] = (delivery.dispatch_timing || {}).merge("signer_review_ineligible" => true)
            private_delivery_ids << delivery.id
          end
          delivery.update!(attrs)
        elsif delivery.resolved_cutoff_at && delivery.resolved_cutoff_at <= @now
          if !attempted && signer_tracked && fenced_signer_locks?
            fenced_ineligible = evaluate_fenced_signer_ineligible(delivery, occurrence)
            if fenced_ineligible
              # Keep the deciding approval marker for Settlement#expire.
              timing = DeletionHandler.preserve_signer_timing(delivery, delivery.dispatch_timing, keep_cutoff_marker: true)
                .merge("signer_review_ineligible" => true)
              delivery.update!(dispatch_timing: timing) unless timing == delivery.dispatch_timing
              private_delivery_ids << delivery.id
            end
          end
          next unless attempted

          delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state: "expired", settled_at: @now,
            reason_code: "cutoff_expired_after_attempt")
          issues << [ occurrence, delivery, "required_mail_at_cutoff" ] if required
        elsif attempted
          delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state: "failed", settled_at: @now, reason_code: "reapproval_required")
          issues << [ occurrence, delivery, "required_mail_failed" ] if required
        elsif signer_tracked
          if fenced_signer_locks?
            fenced_ineligible = evaluate_fenced_signer_ineligible(delivery, occurrence)
            timing = AdHocIntent.preserve_reconfirm_timing(delivery, delivery.dispatch_timing, fenced_ineligible:)
            attrs = { **ScheduleReconciler::CLEAR_RETRY, state: "review_required", reason_code: "reapproval_required" }
            attrs[:dispatch_timing] = timing unless timing == delivery.dispatch_timing
            delivery.update!(attrs)
            if fenced_ineligible
              private_delivery_ids << delivery.id
            elsif required
              issues << [ occurrence, delivery, "reapproval_required" ]
            end
          else
            # Defensive fallback when a direct caller holds L6/L9 without an
            # L4/L5 recipient prefix: never acquire L4/L5 backwards and never
            # open a public named alert without a fenced eligibility check.
            timing = DeletionHandler.preserve_signer_timing(delivery, delivery.dispatch_timing)
              .merge("signer_invalidated" => true, "signer_review_ineligible" => true)
            timing = timing.merge("signer_review_recheck" => true) if delivery.resolved_cutoff_at.present?
            attrs = { **ScheduleReconciler::CLEAR_RETRY, state: "review_required", reason_code: DeletionHandler::REVIEW }
            attrs[:dispatch_timing] = timing unless timing == delivery.dispatch_timing
            delivery.update!(attrs)
            private_delivery_ids << delivery.id
            if required && !private_occurrence_ids.include?(occurrence.id)
              issues << [ occurrence, nil, "reapproval_required" ]
            end
          end
        else
          delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state: "review_required", reason_code: "reapproval_required")
          issues << [ occurrence, delivery, "reapproval_required" ] if required && !hidden_ineligible
        end
        changed_ids << delivery.id
        retired_ids << delivery.id unless delivery.state == "review_required"
      end

      all_open = CohortEmailAttentionItem.open.where(school_id: @school_id, cohort_id: @cohorts.keys)
      attention = all_open.where(reason_code: REVIEW_REASONS)
      unless reason
        attention = attention.where(recipient_delivery_id: changed_ids).where.not(reason_code: "reapproval_required")
          .or(attention.where(recipient_delivery_id: retired_ids))
      end
      if private_delivery_ids.any?
        attention = attention.or(all_open.where(recipient_delivery_id: private_delivery_ids))
      end
      attention.order(:id).lock(LOCK).each { |item| item.update!(resolved_at: @now, resolved_by: nil, resolution_code: "no_longer_applicable") }
      issues.uniq { |occurrence, delivery, code| [ occurrence.id, delivery&.id, code ] }.each do |occurrence, delivery, code|
        target = delivery ? "delivery:#{delivery.id}" : "occurrence:#{occurrence.id}"
        CohortEmailAttentionItem.create_or_find_open!(cohort: @cohorts.fetch(occurrence.cohort_id),
          dedupe_key: "#{code}:#{target}", reason_code: code, schedule_revision_id: occurrence.schedule_revision_id,
          occurrence_id: occurrence.id, recipient_delivery_id: delivery&.id, cohort_locked: true)
      end
    end

    def fenced_signer_locks?
      !@locked_users.nil? && !@locked_memberships.nil? && !@locked_user_ids.nil?
    end

    def verify_locked_signer_recipients!(deliveries)
      return unless fenced_signer_locks?

      missing = deliveries.filter_map do |delivery|
        next unless DeletionHandler.unattempted_signer_tracked?(delivery)

        recipient_id = delivery.recipient_user_id
        recipient_id if recipient_id && !@locked_user_ids.include?(recipient_id)
      end.uniq
      raise ScheduleApprover::MissingRecipientLocks.new(missing) if missing.any?
    end

    def evaluate_fenced_signer_ineligible(delivery, occurrence)
      recipient_id = delivery.recipient_user_id
      if recipient_id && !@locked_user_ids.include?(recipient_id)
        raise ScheduleApprover::MissingRecipientLocks.new([ recipient_id ])
      end

      # Past its cutoff, the validated approval that decided expiry governs
      # (the stored signer_cutoff_revision_id); otherwise the occurrence's own.
      approval = if delivery.resolved_cutoff_at && delivery.resolved_cutoff_at <= @now
        DeletionHandler.deciding_approval(delivery, occurrence)
      else
        {
          snapshot: occurrence.message_snapshot,
          anchor_date: occurrence.anchor_date,
          template_version_id: occurrence.template_version_id,
          from_deciding_revision: false
        }
      end
      DeletionHandler.recipient_ineligible?(
        delivery:,
        occurrence:,
        cohort: @cohorts.fetch(occurrence.cohort_id),
        user: @locked_users[recipient_id],
        membership: @locked_memberships[recipient_id],
        now: @clock.call,
        excluded: false,
        check_optional_opt_out: false,
        approval:
      )
    end

    def required?(occurrence, variant_key = nil)
      rules = occurrence.message_snapshot["rules"] || {}
      variant = Array(rules["variants"]).find { |item| item["key"] == variant_key }
      (variant || rules)["category"] == "required_logistics"
    end
  end
end
