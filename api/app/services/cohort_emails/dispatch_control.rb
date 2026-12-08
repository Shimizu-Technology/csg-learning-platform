module CohortEmails
  class DispatchControl
    def initialize(cohort, actor:, school:)
      @cohort, @actor, @school = cohort, actor, school
    end

    def change!(pause:, setting:)
      User.not_archived.lock("FOR SHARE").find(@actor.id) # L4
      # Under that lock, which account deletion completion takes first, so a
      # completed deletion can't write the person back as paused_by_id.
      raise SchoolContext::Denied if DataDeletionRequest.status_completed.exists?(user_id: @actor.id)
      @cohort.lock!("FOR NO KEY UPDATE")
      unless Gate.new(@school, setting).enabled? && !@cohort.archived?
        raise SchoolContext::Denied.new("Cohort email is unavailable", code: "cohort_email_unavailable")
      end

      control = CohortEmailDispatchControl.where(school_id: @school.id, cohort_id: @cohort.id)
        .lock("FOR NO KEY UPDATE").first_or_initialize
      now = Time.current
      if pause != control.paused_at.present?
        control.update!(paused_at: pause ? now : nil, paused_by: pause ? @actor : nil)
        SchoolAuditLedger::Current.set(actor: @actor) do
          SchoolAuditLedger.record!(school_id: @school.id, action: pause ? "cohort_email.paused" : "cohort_email.resumed",
            subject_type: "Cohort", subject_id: @cohort.id)
        end
      end
      occurrences = CohortEmailOccurrence.where(school_id: @school.id, cohort_id: @cohort.id)
      deliveries = CohortEmailRecipientDelivery.where(school_id: @school.id, occurrence_id: occurrences.select(:id))
      active = occurrences.where(activation_version: setting.cohort_email_activation_version, state: %w[planned active])
        .where(schedule_revision_id: CohortEmailScheduleRevision.active.where(school_id: @school.id, cohort_id: @cohort.id).select(:id))
      {
        paused_at: control.paused_at,
        in_flight_count: deliveries.where(state: "authorized").count,
        current_queued_count: deliveries.where(occurrence_id: active.select(:id), state: %w[planned held retryable_uncertain],
          scrubbed: false).where("resolved_cutoff_at > ?", now).count
      }
    end
  end
end
