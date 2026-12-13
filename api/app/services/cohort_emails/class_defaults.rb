module CohortEmails
  # Email defaults a class template supplied when the cohort was created. They
  # are read from the cohort's own setup snapshot, so a later template version
  # never changes an existing cohort's draft or approved schedule.
  module ClassDefaults
    def self.for(cohort)
      defaults = if cohort.respond_to?(:has_attribute?)
        cohort[:class_setup_snapshot] if cohort.has_attribute?(:class_setup_snapshot)
      elsif cohort.respond_to?(:class_setup_snapshot)
        cohort.class_setup_snapshot
      end
      defaults = defaults.dig("applied_defaults", "cohort_email") if defaults.is_a?(Hash)
      defaults.is_a?(Hash) ? defaults : {}
    end
  end
end
