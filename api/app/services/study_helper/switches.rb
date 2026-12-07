module StudyHelper
  # Availability conditions 1 and 2: the cohort's own school has the helper
  # enabled with an active approval of its own, and the cohort is opted in.
  # The switches alone aren't enough: a school without its own active approval
  # stays closed even with every switch on.
  module Switches
    FEATURE_KEY = "study_helper".freeze
    SWITCH_KEY = Ai::Features.switch_key_for(FEATURE_KEY)

    SCHOOL_NOT_APPROVED = "school_not_approved".freeze
    SCHOOL_NOT_ENABLED = "school_not_enabled".freeze
    COHORT_NOT_OPTED_IN = "cohort_not_opted_in".freeze

    module_function

    def open?(cohort)
      closed_reason(cohort).nil?
    end

    # nil when both switches are open for the cohort, otherwise the reason code.
    def closed_reason(cohort)
      school_id = cohort&.school_id
      return SCHOOL_NOT_APPROVED unless school_id && AiFeatureApproval.for_school_feature(school_id, FEATURE_KEY).active.exists?

      school_features = FeatureSwitches.for_school_id(school_id)
      return SCHOOL_NOT_ENABLED unless school_features[SWITCH_KEY] == true
      return COHORT_NOT_OPTED_IN unless FeatureSwitches.enabled?(SWITCH_KEY, cohort: cohort, school: school_features)

      nil
    end
  end
end
