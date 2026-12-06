require "digest"
require "json"

module Ai
  module Grading
    # Builds immutable, labeled evidence segments and screened instructional
    # context for AI grading assistance via Ai::PayloadScreener.
    #
    # Explicitly excludes content_block.solution, reference solutions, project
    # URLs (repo_url, live_url, pr_url, github_*), learner identity fields,
    # rosters, class recordings, messages, and grade history.
    class EvidenceBuilder
      EVIDENCE_SEGMENT_LABELS = {
        "written_answer" => "Written Answer",
        "reflection_notes" => "Reflection Notes",
        "attested_excerpt" => "Attested Excerpt"
      }.freeze

      Result = Data.define(
        :status,
        :submission_type,
        :evidence_segments,
        :instructional_context,
        :redactions,
        :redaction_summary,
        :block_reasons,
        :preview_payload,
        :persisted_evidence_segments,
        :screened_payload_digest
      ) do
        def ok? = status == :ok
        def blocked? = status == :blocked
      end

      class << self
        def call(submission:, config:, criteria:, attested_excerpt: nil)
          new(
            submission: submission,
            config: config,
            criteria: criteria,
            attested_excerpt: attested_excerpt
          ).call
        end
      end

      def initialize(submission:, config:, criteria:, attested_excerpt: nil)
        @submission = submission
        @config = config
        @criteria = Array(criteria)
        @attested_excerpt = attested_excerpt
      end

      def call
        submission_type = @submission.effective_submission_type.to_s
        identifier_context = build_identifier_context(@submission.user)

        raw_evidence_segments = build_raw_evidence_segments(submission_type)
        raw_instructional_segments, objective_ids, criteria_meta = build_raw_instructional_segments

        evidence_screen = Ai::PayloadScreener.screen(
          segments: raw_evidence_segments.map { |seg| { id: seg[:id], label: seg[:label], text: seg[:original_text] } },
          identifier_context: identifier_context
        )
        instructional_screen = Ai::PayloadScreener.screen(
          segments: raw_instructional_segments,
          identifier_context: identifier_context
        )

        block_reasons = (Array(evidence_screen.block_reasons) + Array(instructional_screen.block_reasons)).uniq
        if evidence_screen.blocked? || instructional_screen.blocked?
          return blocked_result(submission_type: submission_type, block_reasons: block_reasons)
        end

        originals_by_id = raw_evidence_segments.index_by { |seg| seg[:id] }
        evidence_redactions_by_seg = evidence_screen.redactions.group_by { |entry| entry[:segment_id].to_s }

        built_evidence = evidence_screen.segments.map do |screened|
          seg_id = screened[:id].to_s
          orig_entry = originals_by_id.fetch(seg_id)
          seg_redactions = evidence_redactions_by_seg.fetch(seg_id, [])
          categories = count_categories(seg_redactions)

          {
            id: seg_id,
            label: screened[:label].to_s,
            original_text: orig_entry[:original_text].dup.freeze,
            redacted_text: screened[:redacted_text].dup.freeze,
            position_map: screened[:position_map].map(&:freeze).freeze,
            redaction_count: seg_redactions.size,
            redaction_categories: categories.freeze
          }.freeze
        end.freeze

        screened_instructional_by_id = instructional_screen.segments.index_by { |seg| seg[:id].to_s }
        instructional_context = assemble_instructional_context(
          screened_by_id: screened_instructional_by_id,
          objective_ids: objective_ids,
          criteria_meta: criteria_meta
        )

        all_redactions = (evidence_screen.redactions + instructional_screen.redactions).map(&:freeze).freeze
        redaction_summary = build_redaction_summary(
          evidence_redactions: evidence_screen.redactions,
          instructional_redactions: instructional_screen.redactions
        )
        screened_payload_digest = compute_screened_payload_digest(
          submission_type: submission_type,
          evidence_segments: built_evidence,
          instructional_context: instructional_context
        )

        preview_payload = build_preview_payload(
          evidence_segments: built_evidence,
          redaction_summary: redaction_summary,
          screened_payload_digest: screened_payload_digest,
          blocked: false,
          block_reasons: []
        )

        persisted_segments = built_evidence.map do |seg|
          {
            "id" => seg[:id],
            "label" => seg[:label],
            "text" => seg[:original_text],
            "screened_text" => seg[:redacted_text],
            "redaction_count" => seg[:redaction_count],
            "redaction_categories" => seg[:redaction_categories]
          }
        end

        Result.new(
          status: :ok,
          submission_type: submission_type,
          evidence_segments: built_evidence,
          instructional_context: instructional_context,
          redactions: all_redactions,
          redaction_summary: redaction_summary,
          block_reasons: [].freeze,
          preview_payload: preview_payload,
          persisted_evidence_segments: persisted_segments,
          screened_payload_digest: screened_payload_digest
        )
      end

      private

      def build_identifier_context(learner)
        return {} unless learner

        full_name = learner.respond_to?(:full_name) ? learner.full_name : [ learner.first_name, learner.last_name ].compact.join(" ")
        {
          full_names: [ full_name ].compact.map(&:to_s).reject(&:blank?),
          emails: [ learner.email ].compact.map(&:to_s).reject(&:blank?),
          handles: [
            learner.try(:handle),
            learner.try(:github_username),
            learner.try(:github_verified_login)
          ].compact.map(&:to_s).reject(&:blank?).uniq,
          raw_ids: [ learner.try(:clerk_id) ].compact.map(&:to_s).reject(&:blank?).uniq
        }
      end

      def build_raw_evidence_segments(submission_type)
        segments = []

        if submission_type == "text_submission"
          if present_evidence_text?(@submission.text)
            segments << {
              id: "written_answer",
              label: EVIDENCE_SEGMENT_LABELS.fetch("written_answer"),
              original_text: @submission.text
            }
          end
          if present_evidence_text?(@submission.notes)
            segments << {
              id: "reflection_notes",
              label: EVIDENCE_SEGMENT_LABELS.fetch("reflection_notes"),
              original_text: @submission.notes
            }
          end
        elsif EligibilityChecker::LINK_SUBMISSION_TYPES.include?(submission_type)
          if present_evidence_text?(@submission.notes)
            segments << {
              id: "reflection_notes",
              label: EVIDENCE_SEGMENT_LABELS.fetch("reflection_notes"),
              original_text: @submission.notes
            }
          end
          if present_evidence_text?(@attested_excerpt)
            segments << {
              id: "attested_excerpt",
              label: EVIDENCE_SEGMENT_LABELS.fetch("attested_excerpt"),
              original_text: @attested_excerpt
            }
          end
        end

        segments
      end

      def build_raw_instructional_segments
        block = @submission.content_block
        lesson = block&.lesson
        rubric = block&.rubric
        objectives = aligned_objectives(block: block, lesson: lesson)

        # Explicitly EXCLUDES content_block.solution and any reference solutions.
        segments = [
          { id: "exercise_title", label: "Exercise Title", text: block&.title.to_s },
          { id: "exercise_instructions", label: "Exercise Instructions", text: block&.body.to_s },
          { id: "lesson_title", label: "Lesson Title", text: lesson&.title.to_s },
          { id: "rubric_title", label: "Rubric Title", text: rubric&.title.to_s },
          { id: "rubric_description", label: "Rubric Description", text: rubric&.description.to_s }
        ]

        objective_ids = []
        objectives.each do |objective|
          objective_ids << objective.id
          segments << { id: "objective_#{objective.id}_code", label: "Objective Code", text: objective.code.to_s }
          segments << { id: "objective_#{objective.id}_title", label: "Objective Title", text: objective.title.to_s }
          segments << { id: "objective_#{objective.id}_description", label: "Objective Description", text: objective.description.to_s }
          segments << { id: "objective_#{objective.id}_success_criteria", label: "Objective Success Criteria", text: objective.success_criteria.to_s }
        end

        criteria_meta = @criteria.map do |criterion|
          segments << { id: "criterion_#{criterion.id}_title", label: "Criterion Title", text: criterion.title.to_s }
          segments << { id: "criterion_#{criterion.id}_description", label: "Criterion Description", text: criterion.description.to_s }
          {
            id: criterion.id,
            position: criterion.position,
            evidence_kind: @config ? @config.evidence_kind_for(criterion.id) : AiGradingExerciseConfig::DEFAULT_EVIDENCE_KIND
          }
        end

        [ segments, objective_ids, criteria_meta ]
      end

      def assemble_instructional_context(screened_by_id:, objective_ids:, criteria_meta:)
        objectives = objective_ids.map do |obj_id|
          {
            id: obj_id,
            code: screened_text(screened_by_id, "objective_#{obj_id}_code"),
            title: screened_text(screened_by_id, "objective_#{obj_id}_title"),
            description: screened_text(screened_by_id, "objective_#{obj_id}_description"),
            success_criteria: screened_text(screened_by_id, "objective_#{obj_id}_success_criteria")
          }.freeze
        end.freeze

        criteria = criteria_meta.map do |meta|
          {
            id: meta[:id],
            position: meta[:position],
            title: screened_text(screened_by_id, "criterion_#{meta[:id]}_title"),
            description: screened_text(screened_by_id, "criterion_#{meta[:id]}_description"),
            evidence_kind: meta[:evidence_kind]
          }.freeze
        end.freeze

        {
          exercise_title: screened_text(screened_by_id, "exercise_title"),
          exercise_instructions: screened_text(screened_by_id, "exercise_instructions"),
          lesson_title: screened_text(screened_by_id, "lesson_title"),
          lesson_objectives: objectives,
          rubric_title: screened_text(screened_by_id, "rubric_title"),
          rubric_description: screened_text(screened_by_id, "rubric_description"),
          criteria: criteria
        }.freeze
      end

      def aligned_objectives(block:, lesson:)
        if !block&.persisted? && !lesson&.persisted? && block.respond_to?(:learning_objectives)
          return Array(block.learning_objectives)
        end

        objective_ids = []
        if block&.persisted?
          objective_ids.concat(ObjectiveAlignment.where(content_block_id: block.id).pluck(:learning_objective_id))
        end
        if lesson&.persisted?
          objective_ids.concat(ObjectiveAlignment.where(lesson_id: lesson.id).pluck(:learning_objective_id))
        end
        unique_ids = objective_ids.compact.uniq
        return [] if unique_ids.empty?

        LearningObjective.where(id: unique_ids).order(:position, :id).to_a
      end

      def screened_text(screened_by_id, key)
        screened_by_id[key]&.[](:redacted_text).to_s
      end

      def present_evidence_text?(value)
        return false unless value.is_a?(String)
        return true unless value.valid_encoding?

        !Submission.blank_feedback?(value)
      end

      def count_categories(entries)
        entries.each_with_object(Hash.new(0)) do |entry, counts|
          counts[entry[:category].to_s] += 1
        end.sort.to_h
      end

      def build_redaction_summary(evidence_redactions:, instructional_redactions:)
        all = evidence_redactions + instructional_redactions
        by_segment = evidence_redactions.each_with_object(Hash.new(0)) do |entry, counts|
          counts[entry[:segment_id].to_s] += 1
        end.sort.to_h

        {
          "total_count" => all.size,
          "evidence_count" => evidence_redactions.size,
          "instructional_context_count" => instructional_redactions.size,
          "by_category" => count_categories(all),
          "by_segment" => by_segment
        }.freeze
      end

      def compute_screened_payload_digest(submission_type:, evidence_segments:, instructional_context:)
        canonical = {
          "version" => 1,
          "submission_type" => submission_type.to_s,
          "evidence_segments" => evidence_segments.map do |seg|
            {
              "id" => seg[:id].to_s,
              "label" => seg[:label].to_s,
              "screened_text" => seg[:redacted_text].to_s
            }
          end,
          "instructional_context" => {
            "exercise_title" => instructional_context[:exercise_title].to_s,
            "exercise_instructions" => instructional_context[:exercise_instructions].to_s,
            "lesson_title" => instructional_context[:lesson_title].to_s,
            "lesson_objectives" => Array(instructional_context[:lesson_objectives]).map do |obj|
              {
                "id" => obj[:id],
                "code" => obj[:code].to_s,
                "title" => obj[:title].to_s,
                "description" => obj[:description].to_s,
                "success_criteria" => obj[:success_criteria].to_s
              }
            end,
            "rubric_title" => instructional_context[:rubric_title].to_s,
            "rubric_description" => instructional_context[:rubric_description].to_s,
            "criteria" => Array(instructional_context[:criteria]).map do |crit|
              {
                "id" => crit[:id],
                "position" => crit[:position],
                "title" => crit[:title].to_s,
                "description" => crit[:description].to_s,
                "evidence_kind" => crit[:evidence_kind].to_s
              }
            end
          }
        }
        Digest::SHA256.hexdigest(JSON.generate(canonical)).freeze
      end

      def build_preview_payload(evidence_segments:, redaction_summary:, screened_payload_digest:, blocked:, block_reasons:)
        {
          "blocked" => blocked,
          "block_reasons" => block_reasons,
          "screened_payload_digest" => screened_payload_digest,
          "segments" => evidence_segments.map do |seg|
            {
              "id" => seg[:id],
              "label" => seg[:label],
              "screened_text" => seg[:redacted_text],
              "redaction_count" => seg[:redaction_count],
              "redaction_categories" => seg[:redaction_categories]
            }
          end,
          "redaction_summary" => redaction_summary
        }
      end

      def blocked_result(submission_type:, block_reasons:)
        empty_summary = {
          "total_count" => 0,
          "evidence_count" => 0,
          "instructional_context_count" => 0,
          "by_category" => {},
          "by_segment" => {}
        }.freeze

        Result.new(
          status: :blocked,
          submission_type: submission_type,
          evidence_segments: [].freeze,
          instructional_context: {}.freeze,
          redactions: [].freeze,
          redaction_summary: empty_summary,
          block_reasons: block_reasons.freeze,
          preview_payload: build_preview_payload(
            evidence_segments: [],
            redaction_summary: empty_summary,
            screened_payload_digest: nil,
            blocked: true,
            block_reasons: block_reasons
          ),
          persisted_evidence_segments: [],
          screened_payload_digest: nil
        )
      end
    end
  end
end
