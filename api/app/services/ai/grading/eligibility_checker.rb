module Ai
  module Grading
    # Evaluates whether a submission attempt is eligible for Phase 1 AI grading
    # assistance and performs local zero-call evidence short-circuits before any
    # model provider call can be attempted.
    class EligibilityChecker
      LINK_SUBMISSION_TYPES = %w[
        repo_url_submission
        repo_and_live_url_submission
      ].freeze

      Result = Data.define(:status, :reason, :eligible_for_provider, :config, :submission_type, :rubric, :criteria) do
        def eligible? = status == :eligible
        def insufficient_evidence? = status == :insufficient_evidence
        def ineligible? = status == :ineligible
        def eligible_for_provider? = eligible_for_provider == true
      end

      class << self
        def call(school_context:, actor:, submission:, attested_excerpt: nil)
          new.call(
            school_context: school_context,
            actor: actor,
            submission: submission,
            attested_excerpt: attested_excerpt
          )
        end

        def evaluate_local_evidence(submission:, submission_type:, config:, rubric:, criteria:, attested_excerpt: nil)
          new.send(
            :evaluate_local_evidence,
            submission: submission,
            submission_type: submission_type,
            config: config,
            rubric: rubric,
            criteria: criteria,
            attested_excerpt: attested_excerpt
          )
        end
      end

      def call(school_context:, actor:, submission:, attested_excerpt: nil)
        scope = Phase1ScopeGuard.call(school_context: school_context, actor: actor, submission: submission)
        return ineligible(scope.reason, config: scope.config) unless scope.allowed?

        latest = submission.latest_attempt
        return ineligible(:not_latest_attempt, config: scope.config) unless latest&.id == submission.id

        block = submission.content_block
        return ineligible(:missing_content_block, config: scope.config) unless block && block.school_id == scope.school.id

        curriculum = block.lesson&.curriculum_module&.curriculum
        unless curriculum && curriculum.id == scope.enrollment.curriculum_id && curriculum.school_id == scope.school.id
          return ineligible(:curriculum_mismatch, config: scope.config)
        end

        unless Curriculum::GRADING_SCALES.include?(curriculum.grading_scale)
          return ineligible(:invalid_grading_scale, config: scope.config)
        end

        rubric = block.rubric
        unless rubric&.active? && (rubric.school_id.nil? || rubric.school_id == scope.school.id)
          return ineligible(:missing_rubric, config: scope.config)
        end

        criteria = RubricCriterion.where(rubric_id: rubric.id).ordered.to_a
        return ineligible(:missing_rubric_criteria, config: scope.config, rubric: rubric) if criteria.empty?

        unless scope.config.approved_exercise?(block.id)
          return ineligible(:exercise_not_approved, config: scope.config, rubric: rubric, criteria: criteria)
        end

        unless block.gradable_work_block?
          return ineligible(:exercise_not_gradable, config: scope.config, rubric: rubric, criteria: criteria)
        end

        raw_block_type = block.submission_type.to_s
        block_submission_type = block.submission_type_for(scope.enrollment).to_s
        effective_type = submission.effective_submission_type.to_s
        unless AiGradingExerciseConfig::ALLOWED_SUBMISSION_TYPES.include?(raw_block_type) &&
            AiGradingExerciseConfig::ALLOWED_SUBMISSION_TYPES.include?(block_submission_type) &&
            AiGradingExerciseConfig::ALLOWED_SUBMISSION_TYPES.include?(effective_type)
          return ineligible(
            :disallowed_submission_type,
            config: scope.config,
            submission_type: raw_block_type.presence || effective_type,
            rubric: rubric,
            criteria: criteria
          )
        end

        pinned_format = scope.config.approved_format_for(block.id)
        if pinned_format.blank? ||
            raw_block_type != pinned_format ||
            block_submission_type != pinned_format ||
            effective_type != pinned_format
          return ineligible(
            :exercise_format_changed,
            config: scope.config,
            submission_type: effective_type,
            rubric: rubric,
            criteria: criteria
          )
        end

        # Recheck code runner dynamically even if the block was edited after approval.
        if block.runner_config["enabled"] == true
          return ineligible(
            :code_runner_enabled,
            config: scope.config,
            submission_type: effective_type,
            rubric: rubric,
            criteria: criteria
          )
        end

        evaluate_local_evidence(
          submission: submission,
          submission_type: effective_type,
          config: scope.config,
          rubric: rubric,
          criteria: criteria,
          attested_excerpt: attested_excerpt
        )
      end

      private

      def evaluate_local_evidence(submission:, submission_type:, config:, rubric:, criteria:, attested_excerpt:)
        if submission_type == "text_submission"
          if Submission.blank_feedback?(submission.text)
            return insufficient_evidence(
              :empty_written_submission,
              config: config,
              submission_type: submission_type,
              rubric: rubric,
              criteria: criteria
            )
          end

          return eligible(config: config, submission_type: submission_type, rubric: rubric, criteria: criteria)
        end

        # Link submissions (repo_url_submission, repo_and_live_url_submission):
        has_excerpt = !Submission.blank_feedback?(attested_excerpt)
        if has_excerpt
          return eligible(config: config, submission_type: submission_type, rubric: rubric, criteria: criteria)
        end

        has_notes = !Submission.blank_feedback?(submission.notes)
        unless has_notes
          return insufficient_evidence(
            :bare_link_insufficient_evidence,
            config: config,
            submission_type: submission_type,
            rubric: rubric,
            criteria: criteria
          )
        end

        all_reflection = criteria.all? { |criterion| config.evidence_kind_for(criterion.id) == "reflection" }
        if all_reflection
          eligible(config: config, submission_type: submission_type, rubric: rubric, criteria: criteria)
        else
          insufficient_evidence(
            :external_artifact_excerpt_required,
            config: config,
            submission_type: submission_type,
            rubric: rubric,
            criteria: criteria
          )
        end
      end

      def eligible(config:, submission_type:, rubric:, criteria:)
        Result.new(
          status: :eligible,
          reason: :eligible,
          eligible_for_provider: true,
          config: config,
          submission_type: submission_type,
          rubric: rubric,
          criteria: criteria
        )
      end

      def insufficient_evidence(reason, config:, submission_type:, rubric:, criteria:)
        Result.new(
          status: :insufficient_evidence,
          reason: reason,
          eligible_for_provider: false,
          config: config,
          submission_type: submission_type,
          rubric: rubric,
          criteria: criteria
        )
      end

      def ineligible(reason, config: nil, submission_type: nil, rubric: nil, criteria: [])
        Result.new(
          status: :ineligible,
          reason: reason,
          eligible_for_provider: false,
          config: config,
          submission_type: submission_type,
          rubric: rubric,
          criteria: criteria
        )
      end
    end
  end
end
