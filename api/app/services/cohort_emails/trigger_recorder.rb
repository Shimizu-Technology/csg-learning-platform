module CohortEmails
  class TriggerRecorder
    ONE_TIME_KINDS = %w[first_enrollment purchase_fulfilled first_course_open].freeze

    def self.capture_enabled?(school_id)
      active_slugs = SchoolContext.active_slugs
      return false unless active_slugs.any? && school_id && CohortEmailTriggerEvent.table_exists?
      return false unless School.uncached { School.where(id: school_id, slug: active_slugs).exists? }

      features = SchoolSetting.uncached { SchoolSetting.where(school_id:).pick(:features) }
      features&.[](Gate::SWITCH) == true
    end

    def self.record_first_enrollment!(enrollment:, cohort:, user:, clock: -> { Time.current }, key_ring: nil)
      record_one_time!(kind: "first_enrollment", enrollment:, cohort:, user:, clock:, key_ring:)
    end

    def self.record_purchase_fulfilled!(enrollment:, cohort:, user:, clock: -> { Time.current }, key_ring: nil)
      record_one_time!(kind: "purchase_fulfilled", enrollment:, cohort:, user:, clock:, key_ring:)
    end

    def self.record_first_course_open!(enrollment:, cohort:, user:, clock: -> { Time.current }, key_ring: nil)
      record_one_time!(kind: "first_course_open", enrollment:, cohort:, user:, clock:, key_ring:)
    end

    # Each issued certificate, including an explicit reissue, is its own fact.
    # The caller holds the learner and actor Users and the Cohort FOR SHARE.
    def self.record_certificate_issued!(certificate:, enrollment:, cohort:, user:, key_ring: nil)
      unless Enrollment.with_connection(&:transaction_open?)
        raise ArgumentError, "Record the trigger inside the certificate transaction"
      end

      unless certificate.persisted? && certificate.enrollment_id == enrollment.id && enrollment.cohort_id == cohort.id &&
        enrollment.user_id == user.id && enrollment.school_id == cohort.school_id
        raise ArgumentError, "The certificate must belong to the locked enrollment, cohort and user"
      end

      return if cohort.archived? || !cohort.school_id || user.archived?
      return if DataDeletionRequest.uncached { DataDeletionRequest.excluding_from_grade_exports.exists?(user_id: user.id) }

      key_ring ||= RecipientKey.from_env
      kind = "certificate_issued"
      scope = CohortEmailTriggerEvent.where(school_id: cohort.school_id, cohort_id: cohort.id, kind:)
      existing = scope.where(source_key: key_ring.source_key_all_for(school_id: cohort.school_id, kind:, raw_id: certificate.id))
      CohortEmailTriggerEvent.uncached do
        existing.first || begin
          inserted = CohortEmailTriggerEvent.insert(scope.scope_for_create.merge(recipient_user_id: user.id,
            recipient_key: key_ring.current_for(school_id: cohort.school_id, user_id: user.id),
            source_key: key_ring.source_key_for(school_id: cohort.school_id, kind:, raw_id: certificate.id),
            occurred_at: certificate.issued_at, capture_seq: OrderSequence.next_value, created_at: certificate.issued_at),
            returning: %w[id])
          inserted.any? ? scope.find(inserted.rows.sole.sole) : existing.first!
        end
      end
    end

    def self.record_one_time!(kind:, enrollment:, cohort:, user:, clock:, key_ring:)
      raise ArgumentError, "Unsupported one-time trigger kind" unless ONE_TIME_KINDS.include?(kind)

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
      scope = CohortEmailTriggerEvent.where(school_id: cohort.school_id, cohort_id: cohort.id, kind:)
      existing = scope.where(recipient_key: key_ring.all_for(**identity)).or(scope.where(recipient_user_id: user.id))
      CohortEmailTriggerEvent.uncached do
        existing.first || begin
          inserted = CohortEmailTriggerEvent.insert(scope.scope_for_create.merge(recipient_user_id: user.id,
            recipient_key: key_ring.current_for(**identity),
            source_key: key_ring.source_key_for(school_id: cohort.school_id, kind:, raw_id: enrollment.id),
            occurred_at:, capture_seq: OrderSequence.next_value, created_at: occurred_at), returning: %w[id])
          inserted.any? ? scope.find(inserted.rows.sole.sole) : existing.first!
        end
      end
    end
    private_class_method :record_one_time!
  end
end
