module CohortEmails
  class CohortLifecycleHandler
    LOCK = "FOR NO KEY UPDATE"
    OPEN_STATES = %w[planned active review_required].freeze
    PENDING_STATES = ScheduleReconciler::PENDING_DELIVERIES
    REVIEW_REASONS = %w[reapproval_required signer_needs_reassignment required_mail_held].freeze

    # The caller holds the school or cohort write fence, in the same transaction
    # as the input change. Lock revisions, occurrences, deliveries, then attention.
    def initialize(cohorts, now: Time.current)
      unless ApplicationRecord.connection_pool.active_connection?&.transaction_open?
        raise ArgumentError, "Cohort email lifecycle changes require the caller's locked transaction"
      end

      @cohorts = Array(cohorts).index_by(&:id)
      @school_id = @cohorts.values.first&.school_id
      raise ArgumentError, "Expected a single school" unless @cohorts.values.all? { |cohort| cohort.school_id == @school_id }

      @now = now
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
      excluded = DataDeletionRequest.excluding_from_grade_exports.where(user_id: deliveries.map(&:recipient_user_id))
        .distinct.pluck(:user_id).to_set
      private_occurrence_ids = AttentionManager.private_only_occurrences(@school_id).where(id: occurrences.keys).ids.to_set
      issues = []
      changed_ids = []
      retired_ids = []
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
        required = if attempted
          delivery.attempt_required_logistics != false
        elsif signer_review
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
          delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state: private_skip ? "skipped" : "cancelled", settled_at: @now,
            reason_code: private_skip ? "not_eligible_for_email" : reason)
        elsif delivery.resolved_cutoff_at && delivery.resolved_cutoff_at <= @now
          next unless attempted

          delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state: "expired", settled_at: @now,
            reason_code: "cutoff_expired_after_attempt")
          issues << [ occurrence, delivery, "required_mail_at_cutoff" ] if required
        elsif attempted
          delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state: "failed", settled_at: @now, reason_code: "reapproval_required")
          issues << [ occurrence, delivery, "required_mail_failed" ] if required
        else
          delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state: "review_required", reason_code: "reapproval_required")
          issues << [ occurrence, delivery, "reapproval_required" ] if required && !hidden_ineligible
        end
        changed_ids << delivery.id
        retired_ids << delivery.id unless delivery.state == "review_required"
      end

      attention = CohortEmailAttentionItem.open.where(school_id: @school_id, cohort_id: @cohorts.keys, reason_code: REVIEW_REASONS)
      unless reason
        attention = attention.where(recipient_delivery_id: changed_ids).where.not(reason_code: "reapproval_required")
          .or(attention.where(recipient_delivery_id: retired_ids))
      end
      attention.order(:id).lock(LOCK).each { |item| item.update!(resolved_at: @now, resolution_code: "no_longer_applicable") }
      issues.each do |occurrence, delivery, code|
        target = delivery ? "delivery:#{delivery.id}" : "occurrence:#{occurrence.id}"
        CohortEmailAttentionItem.create_or_find_open!(cohort: @cohorts.fetch(occurrence.cohort_id),
          dedupe_key: "#{code}:#{target}", reason_code: code, schedule_revision_id: occurrence.schedule_revision_id,
          occurrence_id: occurrence.id, recipient_delivery_id: delivery&.id, cohort_locked: true)
      end
    end

    def required?(occurrence, variant_key = nil)
      rules = occurrence.message_snapshot["rules"] || {}
      variant = Array(rules["variants"]).find { |item| item["key"] == variant_key }
      (variant || rules)["category"] == "required_logistics"
    end
  end
end
