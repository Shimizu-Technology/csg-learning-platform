module StudyHelper
  # The helper's cohort opt-in gate, registered at boot
  # (config/initializers/study_helper.rb). FeatureSettingsController runs it
  # inside the cohort row lock when a cohort's ai_study_helper goes from off or
  # inherit to on. It passes only when the cohort's course is ready
  # (CourseReadiness: a gate record for the running version set and complete
  # protection), and otherwise raises RejectedError with the reasons and the
  # named blocks, which the controller renders as a 422.
  module CohortOptIn
    FEATURE_KEY = "study_helper".freeze

    module_function

    def check(cohort:, **)
      curriculum = cohort.curriculum
      unless curriculum
        raise Ai::CohortOptInGate::RejectedError.new("This cohort has no course for the study helper.",
          reasons: [ CourseReadiness::NO_GATE_RECORD ], blocks: [])
      end

      readiness = CourseReadiness.check(curriculum)
      return true if readiness.ok?

      raise Ai::CohortOptInGate::RejectedError.new(readiness.message, reasons: readiness.reasons, blocks: readiness.blocks)
    end

    def register!
      Ai::CohortOptInGate.register(FEATURE_KEY, method(:check))
    end
  end
end
