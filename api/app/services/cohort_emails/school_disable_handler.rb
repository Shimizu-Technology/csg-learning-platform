module CohortEmails
  class SchoolDisableHandler
    # The caller locks School and SchoolSetting before saving. SchoolSetting
    # owns the activation increment and the feature-change audit.
    #
    # Lock order after the setting: the actor and any signer-reviewed
    # recipients (L4), those recipients' memberships (L5), then the school's
    # cohorts (L6). With no signer-reviewed recipient this takes only the
    # actor's users row, as before. A recipient added after the unlocked read
    # rolls back this savepoint (releasing L4-L6) and retries, bounded.
    def self.after_settings_write!(setting, actor:)
      before, after = setting.saved_change_to_features
      return unless before&.[](Gate::SWITCH) == true && after&.[](Gate::SWITCH) != true

      school_id = setting.school_id
      cohort_ids = Cohort.where(school_id:).ids
      extra_recipient_ids = []
      attempts = 0
      begin
        attempts += 1
        ApplicationRecord.transaction(requires_new: true) do
          fence = CohortLifecycleHandler.lock_signer_review_recipients!(
            school_id:, cohort_ids:, extra_recipient_ids:, extra_user_ids: [ actor.id ]
          )
          raise ActiveRecord::RecordNotFound, "Couldn't find User with 'id'=#{actor.id}" unless fence[:locked_users].key?(actor.id)

          cohorts = Cohort.where(school_id:).order(:id).lock("FOR NO KEY UPDATE").to_a
          CohortLifecycleHandler.new(cohorts, **fence).stop!("school_disabled")
        end
      rescue ScheduleApprover::MissingRecipientLocks => error
        if attempts >= ScheduleApprover::MAX_LOCK_RETRIES
          raise Enrollment::StaleLearningWrite.new("Cohort email review changed while turning cohort email off. Try again.",
            code: "draft_changed")
        end

        extra_recipient_ids |= error.user_ids
        retry
      end
    end
  end
end
