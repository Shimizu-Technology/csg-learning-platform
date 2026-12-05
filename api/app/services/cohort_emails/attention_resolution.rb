module CohortEmails
  class AttentionResolution
    class Conflict < StandardError; end

    OUTCOMES = %w[resolved_separately replaced_with_one_off].freeze
    REPLACEABLE_STATES = %w[failed expired uncertain].freeze

    def self.payload(item, actionable:)
      delivery = item.recipient_delivery
      cutoff = delivery&.resolved_cutoff_at || item.occurrence&.expires_at
      {
        id: item.id, reason_code: item.reason_code, resolved_at: item.resolved_at, resolution_code: item.resolution_code,
        cutoff_at: cutoff,
        delivery_id: delivery&.id, prior_state: delivery&.state,
        recipient_name: delivery&.recipient_user&.full_name, template_name: item.occurrence&.message_snapshot&.fetch("name", nil) ||
          item.occurrence&.template_key,
        requires_duplicate_ack: delivery.present? && (delivery.state == "uncertain" || delivery.ever_ambiguous?),
        can_reapprove: actionable && item.resolved_at.nil? && item.reason_code.in?(%w[reapproval_required signer_needs_reassignment]) &&
          (cutoff.nil? || cutoff > Time.current),
        can_record_replacement: actionable && item.resolved_at.nil? && delivery&.state.in?(REPLACEABLE_STATES),
        outcome_version: outcome_version(delivery)
      }
    end

    def self.outcome_version(delivery)
      ApprovedInputs.digest([ delivery.id, delivery.state, delivery.updated_at.iso8601(6) ]) if delivery
    end

    # The new one-off has its own identity. This records the admin's reviewed
    # resolution and never mutates or replays the original attempt.
    def self.call(cohort:, item_id:, actor:, school:, setting:, outcome:, reviewed_outcome:, reconciled:, acknowledge:)
      raise ArgumentError, "Choose a resolution" unless OUTCOMES.include?(outcome)

      scope = AttentionManager.visible_scope(cohort)
      candidate = scope.find(item_id)
      recipient_id = candidate.recipient_delivery&.recipient_user_id
      User.where(id: [ actor.id, recipient_id ]).order(:id).lock("FOR SHARE").load
      cohort.lock!("FOR NO KEY UPDATE")
      unless Gate.new(school, setting).enabled? && !cohort.archived?
        raise SchoolContext::Denied.new("Cohort email review is read-only", code: "cohort_email_unavailable")
      end

      delivery = CohortEmailRecipientDelivery.where(school_id: cohort.school_id).lock("FOR NO KEY UPDATE").find(candidate.recipient_delivery_id) if candidate.recipient_delivery_id
      item = scope.lock("FOR NO KEY UPDATE").find(candidate.id)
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
      if outcome == "resolved_separately" && delivery
        raise Conflict, "Review the delivery again after the in-progress send settles" if delivery.state == "authorized"

        if delivery.state.in?(ScheduleReconciler::PENDING_DELIVERIES)
          state = ScheduleReconciler.ambiguous_attempt?(delivery) ? "uncertain" : "cancelled"
          delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state:, reason_code: outcome, settled_at: now)
        end
      end

      item.update!(resolved_at: now, resolved_by: actor, resolution_code: outcome)
      if delivery
        scope.open.where(recipient_delivery_id: delivery.id).order(:id).lock("FOR NO KEY UPDATE").each do |related|
          related.update!(resolved_at: now, resolved_by: actor, resolution_code: outcome)
        end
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
  end
end
