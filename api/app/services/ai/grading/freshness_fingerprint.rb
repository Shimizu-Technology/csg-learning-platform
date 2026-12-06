require "digest"
require "json"

module Ai
  module Grading
    # Deterministic SHA-256 freshness fingerprint for AI grading suggestions.
    #
    # Covers attempt identity, evidence digest, exercise config (version,
    # approved exercise list, exercise-relevant criterion overrides),
    # instructional context (explicitly EXCLUDING content_block.solution),
    # active grading scale, and rubric + ordered criteria and rating rules.
    class FreshnessFingerprint
      SCHEMA_VERSION = "v1".freeze

      class << self
        def compute(submission:, config:, attested_excerpt: nil)
          new(submission: submission, config: config, attested_excerpt: attested_excerpt).digest
        end

        def fresh?(suggestion, submission:, config:, attested_excerpt: nil)
          new(submission: submission, config: config, attested_excerpt: attested_excerpt).fresh?(suggestion)
        end
      end

      def initialize(submission:, config:, attested_excerpt: nil)
        @submission = submission
        @config = config
        @attested_excerpt = attested_excerpt
      end

      def digest
        @digest ||= Digest::SHA256.hexdigest(JSON.generate(canonicalize(payload)))
      end

      def fresh?(suggestion)
        return false unless suggestion && @submission && @config
        return false if suggestion.content_purged? || suggestion.suppressed?
        return false unless suggestion.submission_id == @submission.id
        return false unless suggestion.attempt_number == @submission.num_submissions
        return false unless suggestion.exercise_config_version == @config.config_version

        stored = suggestion.input_fingerprint.to_s
        expected = digest
        return false unless stored.bytesize == expected.bytesize

        ActiveSupport::SecurityUtils.secure_compare(stored, expected)
      end

      private

      def payload
        block = @submission.content_block
        lesson = block&.lesson
        curriculum = lesson&.curriculum_module&.curriculum
        rubric = block&.rubric
        criteria = rubric ? RubricCriterion.where(rubric_id: rubric.id).ordered.to_a : []
        grading_scale = curriculum&.grading_scale

        {
          schema_version: SCHEMA_VERSION,
          attempt: {
            submission_id: @submission.id,
            attempt_number: @submission.num_submissions,
            submission_type: @submission.effective_submission_type
          },
          evidence_digest: evidence_digest,
          exercise_config: {
            id: @config&.id,
            config_version: @config&.config_version,
            pilot_cohort_id: @config&.pilot_cohort_id,
            approved_exercise_ids: Array(@config&.approved_exercise_ids).map(&:to_i).sort,
            approved_exercise_formats: @config ? @config.approved_exercise_formats : {},
            criterion_overrides: @config ? @config.overrides_for_criteria(criteria) : {}
          },
          # Instructional context intentionally excludes content_block.solution.
          instructional_context: {
            content_block_id: block&.id,
            title: block&.title.to_s,
            body: block&.body.to_s,
            lesson_id: lesson&.id,
            lesson_title: lesson&.title.to_s,
            lesson_objectives: serialized_objectives(block: block, lesson: lesson)
          },
          grading_scale: {
            scale: grading_scale,
            allowed_grades: grading_scale ? Curriculum.grades_for_scale(grading_scale) : []
          },
          rubric: {
            id: rubric&.id,
            title: rubric&.title.to_s,
            description: rubric&.description.to_s,
            rating_rules: SubmissionCriterionResult.ratings.keys,
            criteria: criteria.map do |criterion|
              {
                id: criterion.id,
                position: criterion.position,
                title: criterion.title.to_s,
                description: criterion.description.to_s,
                learning_objective_id: criterion.learning_objective_id,
                evidence_kind: @config ? @config.evidence_kind_for(criterion.id) : AiGradingExerciseConfig::DEFAULT_EVIDENCE_KIND
              }
            end
          }
        }
      end

      def evidence_digest
        evidence = {
          text: @submission.text.to_s,
          notes: @submission.notes.to_s,
          repo_url: @submission.repo_url.to_s,
          live_url: @submission.live_url.to_s,
          attested_excerpt: @attested_excerpt.to_s
        }
        Digest::SHA256.hexdigest(JSON.generate(canonicalize(evidence)))
      end

      def serialized_objectives(block:, lesson:)
        objective_ids = []
        if block&.persisted?
          objective_ids.concat(ObjectiveAlignment.where(content_block_id: block.id).pluck(:learning_objective_id))
        end
        if lesson&.persisted?
          objective_ids.concat(ObjectiveAlignment.where(lesson_id: lesson.id).pluck(:learning_objective_id))
        end
        unique_ids = objective_ids.compact.uniq
        return [] if unique_ids.empty?

        LearningObjective.where(id: unique_ids).order(:position, :id).map do |objective|
          {
            id: objective.id,
            position: objective.position,
            code: objective.code.to_s,
            title: objective.title.to_s,
            description: objective.description.to_s,
            success_criteria: objective.success_criteria.to_s
          }
        end
      end

      def canonicalize(value)
        case value
        when Hash
          value.keys.map(&:to_s).sort.each_with_object({}) do |key, out|
            raw_val = value.key?(key) ? value[key] : value[key.to_sym]
            out[key] = canonicalize(raw_val)
          end
        when Array
          value.map { |item| canonicalize(item) }
        else
          value
        end
      end
    end
  end
end
