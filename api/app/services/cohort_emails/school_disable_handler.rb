module CohortEmails
  class SchoolDisableHandler
    # The caller locks School and SchoolSetting before saving. SchoolSetting
    # owns the activation increment and the feature-change audit.
    def self.after_settings_write!(setting, actor:)
      before, after = setting.saved_change_to_features
      return unless before&.[](Gate::SWITCH) == true && after&.[](Gate::SWITCH) != true

      User.lock("FOR SHARE").find(actor.id)
      cohorts = Cohort.where(school_id: setting.school_id).order(:id).lock("FOR NO KEY UPDATE").to_a
      CohortLifecycleHandler.new(cohorts).stop!("school_disabled")
    end
  end
end
