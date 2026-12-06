module Ai
  # Derives learner-facing privacy notice booleans without exposing raw
  # server-only AI feature switches to client payloads.
  class LearnerNotices
    class << self
      def grading_notice_active?(school:, cohort:, school_features: nil)
        active_for?(feature_key: "grading", school: school, cohort: cohort, school_features: school_features)
      end

      def active_for?(feature_key:, school:, cohort:, school_features: nil)
        return false unless Ai::Features.valid?(feature_key)
        return false unless school.is_a?(School) && school.persisted?
        return false unless cohort.is_a?(Cohort) && cohort.persisted?
        return false unless cohort.school_id == school.id
        return false unless SchoolContext.enabled? && SchoolContext.active_slugs.include?(school.slug)
        return false unless Ai::PublicDisclosures.active_disclosure_for?(school: school, feature_key: feature_key)

        switch_key = Ai::Features.switch_key_for(feature_key)
        resolved_school_features = school_features || FeatureSwitches.for_school_id(school.id)
        FeatureSwitches.enabled?(switch_key, cohort: cohort, school: resolved_school_features)
      end
    end
  end
end
