module CohortEmails
  class TriggerRecorder
    def self.record_first_enrollment!(enrollment:, cohort:, user:, clock: -> { Time.current }, key_ring: nil)
      unless Enrollment.with_connection(&:transaction_open?)
        raise ArgumentError, "Record the trigger inside the enrollment transaction"
      end

      unless enrollment.persisted? && enrollment.cohort_id == cohort.id && enrollment.user_id == user.id &&
        enrollment.school_id == cohort.school_id
        raise ArgumentError, "The enrollment must belong to the locked cohort and user"
      end

      return if cohort.archived? || !cohort.school_id || user.archived? || !enrollment.active?
      return if DataDeletionRequest.uncached { DataDeletionRequest.excluding_from_grade_exports.exists?(user_id: user.id) }

      occurred_at = clock.call
      return if enrollment.access_expires_at && enrollment.access_expires_at <= occurred_at

      key_ring ||= RecipientKey.from_env
      identity = { school_id: cohort.school_id, user_id: user.id }
      scope = CohortEmailTriggerEvent.where(school_id: cohort.school_id, cohort_id: cohort.id, kind: "first_enrollment")
      existing = scope.where(recipient_key: key_ring.all_for(**identity)).or(scope.where(recipient_user_id: user.id))
      CohortEmailTriggerEvent.uncached do
        existing.first || begin
          inserted = CohortEmailTriggerEvent.insert(scope.scope_for_create.merge(recipient_user_id: user.id,
            recipient_key: key_ring.current_for(**identity),
            source_key: key_ring.source_key_for(school_id: cohort.school_id, kind: "first_enrollment", raw_id: enrollment.id),
            occurred_at:, capture_seq: OrderSequence.next_value, created_at: occurred_at), returning: %w[id])
          inserted.any? ? scope.find(inserted.rows.sole.sole) : existing.first!
        end
      end
    end
  end
end
