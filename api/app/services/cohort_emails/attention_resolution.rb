module CohortEmails
  class AttentionResolution
    class Conflict < StandardError; end

    OUTCOMES = %w[resolved_separately replaced_with_one_off].freeze
    REPLACEABLE_STATES = %w[failed expired uncertain].freeze

    def self.payload(item, actionable:)
      delivery = item.recipient_delivery
      cutoff = delivery&.resolved_cutoff_at || item.occurrence&.expires_at
      ad_hoc = item.occurrence.present? && AdHocIntent.occurrence?(item.occurrence)
      review_actionable = actionable && item.resolved_at.nil? &&
        item.reason_code.in?(%w[reapproval_required signer_needs_reassignment]) &&
        (cutoff.nil? || cutoff > Time.current)
      update_id = announcement_id_for(item.occurrence) if ad_hoc
      can_reconfirm_update = review_actionable && update_id.present?
      {
        id: item.id, reason_code: item.reason_code, resolved_at: item.resolved_at, resolution_code: item.resolution_code,
        cutoff_at: cutoff,
        delivery_id: delivery&.id, prior_state: delivery&.state,
        recipient_name: delivery&.recipient_user&.full_name, template_name: item.occurrence&.message_snapshot&.fetch("name", nil) ||
          item.occurrence&.template_key,
        requires_duplicate_ack: delivery.present? && (delivery.state == "uncertain" || delivery.ever_ambiguous?),
        can_reapprove: review_actionable && !ad_hoc,
        can_reconfirm_one_off: review_actionable && ad_hoc && item.occurrence.source_kind == "manual",
        can_reconfirm_update:,
        announcement_id: (update_id if can_reconfirm_update),
        can_resolve_separately: actionable && item.resolved_at.nil? &&
          !AdHocIntent.signer_review_summary?(item) &&
          (delivery ? delivery.state != "authorized" : item.occurrence_id.present?),
        can_record_replacement: actionable && item.resolved_at.nil? && delivery&.state.in?(REPLACEABLE_STATES),
        outcome_version: outcome_version(delivery),
        update_email: update_email(item.occurrence, delivery)
      }
    end

    def self.announcement_id_for(occurrence)
      return nil unless occurrence.source_kind == UpdateEmail::SOURCE_KIND

      match = occurrence.occurrence_key.to_s.match(/\Aannouncement:([1-9]\d*)\z/)
      match[1].to_i if match
    end
    private_class_method :announcement_id_for

    # An Update's email is confirmed again from the Update, not the schedule.
    # School-signed email lost only its confirming admin.
    def self.update_email(occurrence, delivery = nil)
      return unless occurrence&.source_kind == UpdateEmail::SOURCE_KIND

      id = announcement_id_for(occurrence)
      return unless id

      {
        update_id: id,
        school_signed: occurrence.message_snapshot&.dig("rules", "signer_role_key") == SignerResolver::SCHOOL_ROLE,
        no_eligible_tick: delivery&.reason_code == "no_eligible_tick"
      }
    end

    def self.outcome_version(delivery)
      ApprovedInputs.digest([ delivery.id, delivery.state, delivery.updated_at.iso8601(6) ]) if delivery
    end

    # A separately arranged one-off is audit-only. An outside resolution
    # retires the covered work while preserving committed attempts.
    def self.call(cohort:, item_id:, actor:, school:, setting:, outcome:, reviewed_outcome:, reconciled:, acknowledge:)
      raise ArgumentError, "Choose a resolution" unless OUTCOMES.include?(outcome)

      scope = AttentionManager.visible_scope(cohort)
      candidate = scope.find(item_id)
      recipient_id = candidate.recipient_delivery&.recipient_user_id
      User.where(id: [ actor.id, recipient_id ]).order(:id).lock("FOR SHARE").load # L4
      # Under that lock, which account deletion completion takes first, so a
      # completed deletion can't write the person back as resolved_by_id.
      raise SchoolContext::Denied if DataDeletionRequest.status_completed.exists?(user_id: actor.id)
      cohort.lock!("FOR NO KEY UPDATE")
      unless Gate.new(school, setting).enabled? && !cohort.archived?
        raise SchoolContext::Denied.new("Cohort email review is read-only", code: "cohort_email_unavailable")
      end

      lock = "FOR NO KEY UPDATE"
      occurrence = CohortEmailOccurrence.where(school_id: cohort.school_id, cohort_id: cohort.id).lock(lock).find(candidate.occurrence_id) if candidate.occurrence_id
      deliveries = CohortEmailRecipientDelivery.where(school_id: cohort.school_id)
      delivery = deliveries.lock(lock).find(candidate.recipient_delivery_id) if candidate.recipient_delivery_id
      covered = if occurrence && !candidate.recipient_delivery_id && outcome == "resolved_separately" &&
          !AdHocIntent.signer_review_summary?(candidate, occurrence)
        pending = deliveries.where(occurrence_id: occurrence.id, state: ScheduleReconciler::PENDING_DELIVERIES + %w[authorized])
        pending.order(:id).lock(lock).to_a
      end
      # Acquire all L12 attention rows for this transaction in one ascending id query.
      all_items = CohortEmailAttentionItem.where(school_id: cohort.school_id, cohort_id: cohort.id)
      lock_scope = all_items.where(id: candidate.id)
      ad_hoc_summary_key = if delivery && outcome == "resolved_separately" && occurrence && AdHocIntent.occurrence?(occurrence)
        "#{AdHocIntent::REVIEW}:occurrence:#{occurrence.id}"
      end
      if delivery
        lock_scope = lock_scope.or(all_items.open.where(recipient_delivery_id: delivery.id))
        if ad_hoc_summary_key
          lock_scope = lock_scope.or(all_items.open.where(
            occurrence_id: occurrence.id,
            recipient_delivery_id: nil,
            dedupe_key: ad_hoc_summary_key
          ))
        end
      elsif covered
        lock_scope = lock_scope.or(all_items.open.where(occurrence_id: occurrence.id))
      end
      locked_items = lock_scope.order(:id).lock(lock).to_a
      item = locked_items.find { |row| row.id == candidate.id }
      raise ActiveRecord::RecordNotFound unless item && scope.exists?(id: item.id)
      raise ActiveRecord::RecordNotFound if AttentionManager.private_skip?(delivery)

      if item.resolved_at
        raise Conflict, "This item has already been resolved" if item.resolution_code != outcome

        return item
      end
      if outcome == "replaced_with_one_off"
        unless delivery&.state.in?(REPLACEABLE_STATES) && reviewed_outcome == outcome_version(delivery)
          raise Conflict, "Review the current prior delivery outcome before recording a replacement"
        end
        if (delivery.state == "uncertain" || delivery.ever_ambiguous?) && reconciled != true && acknowledge != true
          raise ArgumentError, "Confirm reconciliation or acknowledge the risk of duplicate delivery"
        end
      end

      now = Time.current
      if outcome == "resolved_separately"
        raise Conflict, "Review the schedule for this cohort" unless delivery || occurrence
        raise Conflict, "Reconfirm this email from its review controls" if AdHocIntent.signer_review_summary?(item, occurrence)
        raise Conflict, "Review the delivery again after the in-progress send settles" if delivery&.state == "authorized"

        if covered
          occurrence.update!(state: "cancelled", message_snapshot: occurrence.message_snapshot.merge("resolved_separately" => true))
          private_ids = AttentionManager.private_deliveries(cohort.school_id).where(id: covered.map(&:id)).ids.to_set
          covered.each { |row| retire(row, now, private_skip: private_ids.include?(row.id)) }
        elsif ScheduleReconciler::PENDING_DELIVERIES.include?(delivery.state)
          retire(delivery, now)
        end
      end

      item.update!(resolved_at: now, resolved_by: actor, resolution_code: outcome)
      hidden_delivery_ids = if covered
        sibling_ids = locked_items.filter_map(&:recipient_delivery_id).uniq
        if sibling_ids.any?
          AttentionManager.hidden_deliveries(cohort.school_id).where(id: sibling_ids).ids.to_set
        else
          Set.new
        end
      end
      summary = nil
      locked_items.each do |issue|
        next if issue.id == item.id || issue.resolved_at.present?

        if ad_hoc_summary_key && issue.recipient_delivery_id.nil? && issue.dedupe_key == ad_hoc_summary_key
          summary = issue
        elsif delivery && issue.recipient_delivery_id == delivery.id
          issue.update!(resolved_at: now, resolved_by: actor, resolution_code: outcome)
        elsif covered
          if issue.recipient_delivery_id && hidden_delivery_ids.include?(issue.recipient_delivery_id)
            issue.update!(resolved_at: now, resolution_code: "no_longer_applicable")
          else
            issue.update!(resolved_at: now, resolved_by: actor, resolution_code: outcome)
          end
        end
      end
      if summary && !AdHocIntent.has_actionable_signer_review_work?(occurrence.school_id, occurrence.id, exclude_private: true)
        summary.update!(resolved_at: now, resolution_code: "no_longer_applicable")
      end
      details = { resolution: outcome }
      if outcome == "replaced_with_one_off"
        details.merge!(prior_outcome_reconciled: reconciled == true, duplicate_risk_acknowledged: acknowledge == true)
      end
      SchoolAuditLedger::Current.set(actor:) do
        SchoolAuditLedger.record!(school_id: cohort.school_id, action: "cohort_email.attention_resolved",
          subject_type: item.class.name, subject_id: item.id, details:)
      end
      item
    end

    def self.retire(delivery, now, private_skip: false)
      if delivery.state == "authorized"
        reason = private_skip || delivery.reason_code == "not_eligible_for_email" ? "not_eligible_for_email" : "resolved_separately"
        delivery.update!(reason_code: reason) unless delivery.reason_code == reason
      else
        state = if ScheduleReconciler.ambiguous_attempt?(delivery)
          "uncertain"
        else
          private_skip ? "skipped" : "cancelled"
        end
        reason = private_skip ? "not_eligible_for_email" : "resolved_separately"
        delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state:, reason_code: reason, settled_at: now)
      end
    end
    private_class_method :retire
  end
end
