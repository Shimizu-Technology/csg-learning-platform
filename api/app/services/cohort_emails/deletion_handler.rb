module CohortEmails
  # Completing an account deletion request removes the person from cohort email
  # records in every school. It runs inside the request's transaction, after the
  # request has locked the person's users row, so no cohort email writer can add
  # a reference while it runs. Any failure rolls the request back to processing.
  #
  # After the users row, it locks the affected cohorts, then dispatch controls,
  # schedule revisions, occurrences, trigger events, deliveries and attention
  # items, each in ascending id order, and clears skip-date attribution last.
  # A person with no cohort email or skip-date rows costs one read: no locks and
  # no writes.
  class DeletionHandler
    LOCK = "FOR NO KEY UPDATE"
    TERMINAL = %w[accepted skipped failed uncertain cancelled expired].freeze
    IN_FLIGHT = %w[authorized retryable_uncertain].freeze
    SCRUBBED_DELIVERY = {
      scrubbed: true, recipient_user_id: nil, variant_key: nil, reason_code: nil, provider_id: nil,
      school_mail_delivery_id: nil, replay_body: nil, dispatch_timing: {}, next_eligible_at: nil,
      resolved_cutoff_at: nil, queue_lease_token: nil, queue_lease_expires_at: nil, attempt_token: nil,
      attempt_lease_expires_at: nil, attempt_number: 0, ever_ambiguous: false, first_attempted_at: nil,
      replay_deadline_at: nil, settled_at: nil, attempt_approval_digest: nil, attempt_required_logistics: nil,
      created_at: nil, updated_at: nil
    }.freeze

    def self.complete!(user_id) = new(user_id).complete!

    def initialize(user_id)
      @user_id = user_id
      @now = Time.current
    end

    def complete!
      unless ApplicationRecord.connection_pool.active_connection?&.transaction_open?
        raise ArgumentError, "Deletion cleanup requires the request's locked transaction"
      end

      cohort_ids, skip_dates = references
      return if cohort_ids.empty? && !skip_dates

      Cohort.where(id: cohort_ids).order(:id).lock(LOCK).load # L6
      clear(CohortEmailDispatchControl, :paused_by_id) # L7
      clear(CohortEmailScheduleRevision, :approved_by_id) # L9
      clear(CohortEmailOccurrence, :created_by_id) # L10
      scrub_triggers # L10b
      delivery_ids = scrub_deliveries # L11
      close_attention(delivery_ids) # L12
      clear(LearningSkipDate, :created_by_id)
    end

    private

    # Every cohort with a row that names the person, read before any of them is
    # locked. NULL marks skip dates they created, which have no cohort lock.
    def references
      sql = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, { user_id: @user_id } ])
        SELECT occurrence.cohort_id FROM cohort_email_recipient_deliveries delivery
          JOIN cohort_email_occurrences occurrence
            ON occurrence.school_id = delivery.school_id AND occurrence.id = delivery.occurrence_id
          WHERE delivery.recipient_user_id = :user_id
        UNION SELECT cohort_id FROM cohort_email_trigger_events WHERE recipient_user_id = :user_id
        UNION SELECT cohort_id FROM cohort_email_dispatch_controls WHERE paused_by_id = :user_id
        UNION SELECT cohort_id FROM cohort_email_schedule_revisions WHERE approved_by_id = :user_id
        UNION SELECT cohort_id FROM cohort_email_occurrences WHERE created_by_id = :user_id
        UNION SELECT cohort_id FROM cohort_email_attention_items WHERE resolved_by_id = :user_id
        UNION SELECT NULL FROM learning_skip_dates WHERE created_by_id = :user_id
      SQL
      ids = ApplicationRecord.with_connection { |connection| connection.select_values(sql, "CohortEmailDeletion References") }
      [ ids.compact.map(&:to_i).sort, ids.include?(nil) ]
    end

    # Staff attribution only. The paused cohort stays paused, the approved
    # revision stays approved and the occurrence or skip date keeps its effect.
    def clear(model, column)
      ids = model.where(column => @user_id).order(:id).lock(LOCK).ids
      model.where(id: ids).update_all(column => nil)
    end

    def scrub_triggers
      ids = CohortEmailTriggerEvent.where(recipient_user_id: @user_id).order(:id).lock(LOCK).ids
      CohortEmailTriggerEvent.where(id: ids).update_all(recipient_user_id: nil, occurred_at: nil, capture_seq: nil,
        planned: true, planned_revision: nil, planned_through_entry_key: nil, scrubbed: true, created_at: nil)
    end

    # Unsent mail is cancelled. A send that may have reached the provider stays
    # uncertain and never replays; only its delivery id can match a late receipt.
    # One UPDATE keeps the opaque key and coarse outcome and clears the rest.
    def scrub_deliveries
      ids = CohortEmailRecipientDelivery.where(recipient_user_id: @user_id).order(:id).lock(LOCK).ids
      # Every SET expression reads the row as it was before this update.
      outcome = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, { terminal: TERMINAL, in_flight: IN_FLIGHT } ])
        CASE
          WHEN state IN (:terminal) THEN state
          WHEN ever_ambiguous OR state IN (:in_flight) THEN 'uncertain'
          ELSE 'cancelled'
        END
      SQL
      CohortEmailRecipientDelivery.where(id: ids).update_all(state: Arel.sql(outcome), **SCRUBBED_DELIVERY)
      ids
    end

    # Open items about the person's own mail close with the generic outcome
    # used for any recipient who is no longer eligible.
    def close_attention(delivery_ids)
      items = CohortEmailAttentionItem.open.where(recipient_delivery_id: delivery_ids)
        .or(CohortEmailAttentionItem.where(resolved_by_id: @user_id))
      ids = items.order(:id).lock(LOCK).ids
      CohortEmailAttentionItem.where(id: ids, resolved_at: nil)
        .update_all(resolved_at: @now, resolution_code: "no_longer_applicable", updated_at: @now)
      CohortEmailAttentionItem.where(id: ids, resolved_by_id: @user_id).update_all(resolved_by_id: nil)
    end
  end
end
