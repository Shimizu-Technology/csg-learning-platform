module Ai
  module Grading
    # Hard Phase 1 scope guard for AI grading assistance.
    #
    # Fails closed for any school or cohort outside the designated CSG pilot
    # cohort even when the school feature switch, cohort opt-in, and active
    # AiFeatureApproval are all enabled.
    class Phase1ScopeGuard
      FEATURE_KEY = "grading".freeze
      SWITCH_KEY = Ai::Features.switch_key_for(FEATURE_KEY)

      Result = Data.define(:allowed, :reason, :school, :cohort, :enrollment, :config) do
        def allowed? = allowed == true
        def denied? = !allowed?
      end

      class << self
        def call(school_context:, actor:, submission:)
          new.call(school_context: school_context, actor: actor, submission: submission)
        end

        def check_cohort_opt_in(cohort:, school_id:, actor: nil)
          _ = actor
          school = School.find_by(id: school_id)
          unless school&.csg? && school.slug == School::CSG_SLUG
            return {
              ok: false,
              error: "AI grading assistant is limited to the designated Phase 1 pilot school and cohort.",
              reasons: [ "non_csg_school_outside_phase1_scope" ]
            }
          end

          config = AiGradingExerciseConfig.find_by(school_id: school.id)
          unless config&.pilot_cohort_id.present? && cohort && config.pilot_cohort_id == cohort.id
            return {
              ok: false,
              error: "Only the designated Phase 1 pilot cohort may opt in to AI grading assistant.",
              reasons: [ "cohort_outside_phase1_pilot_scope" ]
            }
          end

          { ok: true }
        end

        def register_cohort_opt_in_gate!
          Ai::CohortOptInGate.register(FEATURE_KEY, method(:check_cohort_opt_in))
        end
      end

      def call(school_context:, actor:, submission:)
        unless active_school_context?(school_context)
          return deny(:inactive_school_context)
        end
        if school_context.observer?
          return deny(:observer_not_allowed)
        end
        unless school_context.for_user?(actor)
          return deny(:actor_school_context_mismatch)
        end

        school = School.find_by(id: school_context.school_id)
        return deny(:school_not_found) unless school

        return deny(:missing_submission, school: school) unless submission&.persisted?

        enrollment = submission.enrollment
        cohort = enrollment&.cohort
        return deny(:missing_enrollment_or_cohort, school: school) unless enrollment && cohort

        unless same_school_records?(school_context: school_context, submission: submission, enrollment: enrollment, cohort: cohort)
          return deny(:school_scope_mismatch, school: school, cohort: cohort, enrollment: enrollment)
        end

        unless school.csg? && school.slug == School::CSG_SLUG && school_context.csg?
          return deny(:non_csg_school_outside_phase1_scope, school: school, cohort: cohort, enrollment: enrollment)
        end

        config = AiGradingExerciseConfig.find_by(school_id: school.id)
        unless config&.pilot_cohort_id.present? && config.pilot_cohort_id == cohort.id
          return deny(:cohort_outside_phase1_pilot_scope, school: school, cohort: cohort, enrollment: enrollment, config: config)
        end

        unless AiFeatureApproval.for_school_feature(school.id, FEATURE_KEY).active.exists?
          return deny(:missing_feature_approval, school: school, cohort: cohort, enrollment: enrollment, config: config)
        end

        school_features = FeatureSwitches.for_school_id(school.id)
        unless school_features[SWITCH_KEY] == true
          return deny(:school_switch_disabled, school: school, cohort: cohort, enrollment: enrollment, config: config)
        end

        unless FeatureSwitches.enabled?(SWITCH_KEY, cohort: cohort, school: school_features)
          return deny(:cohort_not_opted_in, school: school, cohort: cohort, enrollment: enrollment, config: config)
        end

        if AiLearnerExclusion.for_school_feature(school.id, FEATURE_KEY).active.exists?(user_id: submission.user_id)
          return deny(:learner_excluded, school: school, cohort: cohort, enrollment: enrollment, config: config)
        end

        unless actor.can_teach_cohort?(cohort, context: school_context)
          return deny(:grader_not_authorized, school: school, cohort: cohort, enrollment: enrollment, config: config)
        end

        Result.new(
          allowed: true,
          reason: :allowed,
          school: school,
          cohort: cohort,
          enrollment: enrollment,
          config: config
        )
      end

      private

      def active_school_context?(school_context)
        school_context.present? &&
          SchoolContext.enabled? &&
          SchoolContext.active_slugs.include?(school_context.school_slug)
      end

      def same_school_records?(school_context:, submission:, enrollment:, cohort:)
        school_context.owns?(submission) &&
          school_context.owns?(enrollment) &&
          school_context.owns?(cohort) &&
          enrollment.user_id == submission.user_id
      end

      def deny(reason, school: nil, cohort: nil, enrollment: nil, config: nil)
        Result.new(
          allowed: false,
          reason: reason,
          school: school,
          cohort: cohort,
          enrollment: enrollment,
          config: config
        )
      end
    end
  end
end
