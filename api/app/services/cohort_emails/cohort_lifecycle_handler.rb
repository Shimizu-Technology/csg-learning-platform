module CohortEmails
  class CohortLifecycleHandler
    LOCK = "FOR NO KEY UPDATE"
    OPEN_STATES = %w[planned active review_required].freeze
    UNSENT_STATES = %w[planned held review_required].freeze
    REVIEW_REASONS = %w[reapproval_required signer_needs_reassignment required_mail_held].freeze
    CLEAR_QUEUE = { replay_body: nil, next_eligible_at: nil, queue_lease_token: nil, queue_lease_expires_at: nil }.freeze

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
      revision = CohortEmailScheduleRevision.active.find_by(school_id: @school_id, cohort_id: @cohorts.keys)
      return unless revision

      review!
      CohortEmailAttentionItem.create_or_find_open!(cohort: @cohorts.fetch(revision.cohort_id),
        dedupe_key: "reapproval_required:cohort", reason_code: "reapproval_required",
        schedule_revision_id: revision.id, cohort_locked: true)
    end

    private

    def transition(reason:)
      scope = CohortEmailOccurrence.where(school_id: @school_id, cohort_id: @cohorts.keys)
      pending = CohortEmailRecipientDelivery.where(school_id: @school_id, state: UNSENT_STATES + [ "retryable_uncertain" ])
      scope = scope.where(state: OPEN_STATES).or(scope.where(id: pending.select(:occurrence_id)))
      scope = scope.includes(:schedule_revision).order(:id).lock(LOCK)
      occurrences = scope.to_a
      occurrences.select! { |occurrence| yield occurrence } if block_given?
      occurrences = occurrences.index_by(&:id)
      deliveries = CohortEmailRecipientDelivery.where(school_id: @school_id, occurrence_id: occurrences.keys, scrubbed: false)
        .where(state: UNSENT_STATES + [ "retryable_uncertain" ]).order(:id).lock(LOCK).to_a
      excluded = DataDeletionRequest.excluding_from_grade_exports.where(user_id: deliveries.map(&:recipient_user_id))
        .distinct.pluck(:user_id).to_set
      issues = []
      changed_ids = []
      occurrences.each_value do |occurrence|
        next unless occurrence.state.in?(OPEN_STATES)
        next if !reason && occurrence.expires_at && occurrence.expires_at <= @now

        occurrence.update!(state: reason ? "cancelled" : "review_required")
        if !reason && required?(occurrence)
          issues << [ occurrence, nil, "reapproval_required" ]
        end
      end
      deliveries.each do |delivery|
        occurrence = occurrences.fetch(delivery.occurrence_id)
        private_skip = delivery.recipient_user_id.nil? || excluded.include?(delivery.recipient_user_id)
        if delivery.state == "retryable_uncertain"
          delivery.update!(**CLEAR_QUEUE, state: "uncertain", settled_at: @now,
            reason_code: private_skip ? "not_eligible_for_email" : (reason || "reapproval_after_ambiguous_attempt"))
          if !private_skip && (delivery.attempt_required_logistics.nil? ? required?(occurrence, delivery.variant_key) : delivery.attempt_required_logistics)
            issues << [ occurrence, delivery, "required_mail_uncertain" ]
          end
        elsif delivery.first_attempted_at.nil?
          if reason || private_skip
            delivery.update!(**CLEAR_QUEUE, state: private_skip ? "skipped" : "cancelled", settled_at: @now,
              reason_code: private_skip ? "not_eligible_for_email" : reason)
          elsif delivery.resolved_cutoff_at && delivery.resolved_cutoff_at <= @now
            next
          else
            delivery.update!(**CLEAR_QUEUE, state: "review_required", reason_code: "reapproval_required")
            issues << [ occurrence, delivery, "reapproval_required" ] if required?(occurrence, delivery.variant_key)
          end
        else
          next
        end
        changed_ids << delivery.id
      end

      attention = CohortEmailAttentionItem.open.where(school_id: @school_id, cohort_id: @cohorts.keys, reason_code: REVIEW_REASONS)
      attention = if reason
        attention
      else
        attention.where(recipient_delivery_id: changed_ids).where.not(reason_code: "reapproval_required")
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
