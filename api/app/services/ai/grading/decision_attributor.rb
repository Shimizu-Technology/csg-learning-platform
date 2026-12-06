module Ai
  module Grading
    # Validates and records minimized AiGradingDecisionEvent attribution inside
    # the SubmissionsController#grade save transaction.
    #
    # Enforces:
    # - Strict disposition enum validation (adopted, edited, overridden,
    #   dismissed, unused)
    # - Revalidation of scope, can_teach_cohort?, approval, switches, opt-in,
    #   non-excluded learner, suggestion ownership/attempt, expiry, suppression,
    #   and freshness
    # - Stale, expired, suppressed, or access-blocked suggestions can NEVER be
    #   credited as adopted/edited
    # - Access-blocked/expired/suppressed attribution is rejected cleanly
    #   without dropping the instructor's manual grade save
    # - Stale visible suggestions require stale_confirmed: true to record
    #   manual review without crediting fresh adoption
    class DecisionAttributor
      class InvalidAttributionError < StandardError; end

      ADOPTION_DISPOSITIONS = %w[adopted edited].freeze
      CREDITABLE_STATUSES = %w[ready insufficient_evidence].freeze

      class << self
        def parse_params!(raw)
          hash = if raw.is_a?(ActionController::Parameters)
            raw.permit(:suggestion_id, :grade_disposition, :feedback_disposition, :stale_confirmed).to_h
          elsif raw.is_a?(Hash)
            raw.stringify_keys
          else
            raise InvalidAttributionError, "ai_grading_attribution must be an object"
          end

          suggestion_id = parse_positive_integer(hash["suggestion_id"])
          raise InvalidAttributionError, "ai_grading_attribution.suggestion_id must be a positive integer" unless suggestion_id

          grade_disposition = hash["grade_disposition"]
          unless grade_disposition.is_a?(String) && AiGradingDecisionEvent::DISPOSITIONS.include?(grade_disposition)
            raise InvalidAttributionError,
              "ai_grading_attribution.grade_disposition must be one of #{AiGradingDecisionEvent::DISPOSITIONS.join(', ')}"
          end

          feedback_disposition = hash["feedback_disposition"]
          unless feedback_disposition.is_a?(String) && AiGradingDecisionEvent::DISPOSITIONS.include?(feedback_disposition)
            raise InvalidAttributionError,
              "ai_grading_attribution.feedback_disposition must be one of #{AiGradingDecisionEvent::DISPOSITIONS.join(', ')}"
          end

          stale_confirmed = parse_optional_boolean!(hash["stale_confirmed"])

          {
            suggestion_id: suggestion_id,
            grade_disposition: grade_disposition,
            feedback_disposition: feedback_disposition,
            stale_confirmed: stale_confirmed
          }
        end

        def record!(school_context:, actor:, submission:, grade:, attribution:, now: Time.current)
          new(
            school_context: school_context,
            actor: actor,
            submission: submission,
            grade: grade,
            attribution: attribution,
            now: now
          ).record!
        end

        private

        def parse_positive_integer(value)
          return value if value.is_a?(Integer) && value.positive?
          return value.to_i if value.is_a?(String) && value.match?(/\A[1-9]\d*\z/)

          nil
        end

        def parse_optional_boolean!(value)
          return false if value.nil?
          return true if value == true || value == "true"
          return false if value == false || value == "false"

          raise InvalidAttributionError, "ai_grading_attribution.stale_confirmed must be a boolean"
        end
      end

      def initialize(school_context:, actor:, submission:, grade:, attribution:, now: Time.current)
        @school_context = school_context
        @actor = actor
        @submission = submission
        @grade = grade
        @attribution = attribution
        @now = now
      end

      def record!
        scope = Phase1ScopeGuard.call(
          school_context: @school_context,
          actor: @actor,
          submission: @submission
        )
        return rejected(scope.reason.to_s) if scope.denied?

        suggestion = AiGradingSuggestion.find_by(
          id: @attribution[:suggestion_id],
          school_id: scope.school.id,
          submission_id: @submission.id,
          attempt_number: @submission.num_submissions
        )
        return rejected("suggestion_not_found") unless suggestion
        return rejected("suggestion_suppressed") if suggestion.suppressed?
        return rejected("suggestion_expired") if suggestion.content_purged? || suggestion.content_expired?(now: @now)

        fresh = suggestion_fresh?(suggestion: suggestion, config: scope.config)

        if !fresh
          return handle_stale_attribution!(scope: scope, suggestion: suggestion)
        end

        fresh_adoption_credited = ADOPTION_DISPOSITIONS.include?(@attribution[:grade_disposition]) ||
          ADOPTION_DISPOSITIONS.include?(@attribution[:feedback_disposition])

        if fresh_adoption_credited && !CREDITABLE_STATUSES.include?(suggestion.status)
          return rejected("suggestion_not_creditable")
        end

        grade_mismatch_reason = verify_grade_disposition(suggestion)
        return rejected(grade_mismatch_reason) if grade_mismatch_reason

        if ADOPTION_DISPOSITIONS.include?(@attribution[:feedback_disposition]) && suggestion.draft_feedback.blank?
          return rejected("no_draft_feedback")
        end

        event = AiGradingDecisionEvent.create!(
          school_id: scope.school.id,
          cohort_id: scope.cohort.id,
          submission_id: @submission.id,
          learner_user_id: @submission.user_id,
          actor_user_id: @actor.id,
          ai_grading_suggestion_id: suggestion.id,
          attempt_number: @submission.num_submissions,
          grade_disposition: @attribution[:grade_disposition],
          feedback_disposition: @attribution[:feedback_disposition],
          metadata: {
            "source" => "submission_grade",
            "stale" => false,
            "stale_confirmed" => false,
            "fresh_adoption_credited" => fresh_adoption_credited,
            "final_grade" => @grade,
            "recommended_grade" => suggestion.recommended_grade,
            "suggestion_status" => suggestion.status,
            "exercise_config_version" => suggestion.exercise_config_version,
            "model" => suggestion.model,
            "prompt_version" => suggestion.prompt_version,
            "teaching_guide_version" => suggestion.teaching_guide_version
          },
          metadata_expires_at: @now + AiGradingDecisionEvent::DEFAULT_METADATA_RETENTION
        )

        {
          recorded: true,
          status: "recorded",
          event_id: event.id,
          suggestion_id: suggestion.id,
          grade_disposition: event.grade_disposition,
          feedback_disposition: event.feedback_disposition,
          stale: false,
          fresh_adoption_credited: fresh_adoption_credited
        }
      end

      private

      def handle_stale_attribution!(scope:, suggestion:)
        unless @attribution[:stale_confirmed]
          return rejected("stale_confirmation_required", stale: true)
        end

        # Stale suggestions can NEVER be credited as adopted or edited.
        grade_disp = coerce_stale_disposition(@attribution[:grade_disposition])
        feedback_disp = coerce_stale_disposition(@attribution[:feedback_disposition])

        event = AiGradingDecisionEvent.create!(
          school_id: scope.school.id,
          cohort_id: scope.cohort.id,
          submission_id: @submission.id,
          learner_user_id: @submission.user_id,
          actor_user_id: @actor.id,
          ai_grading_suggestion_id: suggestion.id,
          attempt_number: @submission.num_submissions,
          grade_disposition: grade_disp,
          feedback_disposition: feedback_disp,
          metadata: {
            "source" => "submission_grade",
            "stale" => true,
            "stale_confirmed" => true,
            "fresh_adoption_credited" => false,
            "final_grade" => @grade,
            "recommended_grade" => suggestion.recommended_grade,
            "suggestion_status" => suggestion.status,
            "exercise_config_version" => suggestion.exercise_config_version,
            "model" => suggestion.model,
            "prompt_version" => suggestion.prompt_version,
            "teaching_guide_version" => suggestion.teaching_guide_version
          },
          metadata_expires_at: @now + AiGradingDecisionEvent::DEFAULT_METADATA_RETENTION
        )

        {
          recorded: true,
          status: "recorded_stale_manual_review",
          event_id: event.id,
          suggestion_id: suggestion.id,
          grade_disposition: event.grade_disposition,
          feedback_disposition: event.feedback_disposition,
          stale: true,
          fresh_adoption_credited: false
        }
      end

      def verify_grade_disposition(suggestion)
        case @attribution[:grade_disposition]
        when "adopted"
          return "no_recommended_grade" if suggestion.recommended_grade.blank?
          return "grade_disposition_mismatch" if @grade != suggestion.recommended_grade
        when "overridden"
          return "no_recommended_grade" if suggestion.recommended_grade.blank?
          return "grade_disposition_mismatch" if @grade == suggestion.recommended_grade
        when "edited"
          return "no_recommended_grade" if suggestion.recommended_grade.blank?
        end

        nil
      end

      def coerce_stale_disposition(disposition)
        ADOPTION_DISPOSITIONS.include?(disposition) ? "unused" : disposition
      end

      def suggestion_fresh?(suggestion:, config:)
        ActiveRecord::Base.uncached do
          fresh_submission = Submission
            .includes(:enrollment, content_block: [ :rubric, { lesson: { curriculum_module: :curriculum } } ])
            .find_by(id: @submission.id, school_id: @submission.school_id)
          return false unless fresh_submission
          return false unless fresh_submission.latest_attempt&.id == fresh_submission.id

          fresh_config = AiGradingExerciseConfig.find_by(school_id: config.school_id)
          return false unless fresh_config&.approved_exercise?(fresh_submission.content_block_id)

          block = fresh_submission.content_block
          return false unless block&.gradable_work_block?
          return false if block.runner_config["enabled"] == true

          pinned_format = fresh_config.approved_format_for(block.id)
          return false if pinned_format.blank? || block.submission_type.to_s != pinned_format

          FreshnessFingerprint.fresh?(
            suggestion,
            submission: fresh_submission,
            config: fresh_config,
            attested_excerpt: suggestion.attested_excerpt
          )
        end
      end

      def rejected(reason, stale: false)
        {
          recorded: false,
          status: "rejected",
          reason: reason,
          stale: stale,
          fresh_adoption_credited: false
        }
      end
    end
  end
end
