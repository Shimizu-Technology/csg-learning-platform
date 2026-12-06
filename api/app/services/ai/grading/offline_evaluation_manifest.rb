require "digest"
require "json"
require "set"
require "time"

module Ai
  module Grading
    # Parses, canonicalizes, and fail-closed validates a frozen, human
    # de-identified Phase 1 offline evaluation manifest before any provider
    # call can occur.
    class OfflineEvaluationManifest
      class ManifestError < ArgumentError; end

      PHASE_1_CSG = "phase_1_csg".freeze
      SET_KINDS = %w[synthetic tuning confirmation].freeze
      CONFIRMATION_MIN_SUFFICIENT_CASES = 30
      CONFIRMATION_MIN_COVERAGE_FLOOR = 0.80
      DEFAULT_ARTIFACT_RETENTION_DAYS = 30
      MAX_ARTIFACT_RETENTION_DAYS = 30
      CASE_ID_FORMAT = /\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z/
      SHA256_HEX_FORMAT = /\A[0-9a-f]{64}\z/

      ExerciseConfig = Data.define(:approved_exercise_ids, :approved_exercise_formats, :criterion_overrides) do
        def approved_exercise?(exercise_id)
          return false unless exercise_id.is_a?(Integer) && exercise_id.positive?

          approved_exercise_ids.include?(exercise_id)
        end

        def approved_format_for(exercise_id)
          return nil if exercise_id.nil?

          approved_exercise_formats[exercise_id.to_s]
        end

        def evidence_kind_for(criterion_id)
          return AiGradingExerciseConfig::DEFAULT_EVIDENCE_KIND if criterion_id.nil?

          criterion_overrides[criterion_id.to_s] == "reflection" ? "reflection" : AiGradingExerciseConfig::DEFAULT_EVIDENCE_KIND
        end
      end

      LearningObjective = Data.define(:id, :code, :title, :description, :success_criteria)
      Criterion = Data.define(:id, :position, :title, :description)
      Rubric = Data.define(:id, :title, :description, :rating_rules, :criteria)
      Lesson = Data.define(:title) do
        def persisted? = false
      end
      ContentBlock = Data.define(:id, :title, :body, :lesson, :rubric, :learning_objectives) do
        def persisted? = false
      end
      SchoolAdapter = Data.define(:csg_flag) do
        def csg? = csg_flag == true
      end
      Evidence = Data.define(:text, :notes, :attested_excerpt, :attested_excerpt_confirmed) do
        def attested_excerpt_confirmed? = attested_excerpt_confirmed == true
      end
      GroundTruth = Data.define(:human_sufficient, :ground_truth_grade) do
        def human_sufficient? = human_sufficient == true
      end
      BlindSubmission = Data.define(:effective_submission_type, :text, :notes, :content_block, :grading_scale) do
        def user = nil
      end

      EvaluationCase = Data.define(
        :case_id,
        :deidentified_reviewed,
        :deidentified_by,
        :deidentified_at,
        :submission_type,
        :grading_scale,
        :exercise,
        :evidence,
        :ground_truth
      ) do
        # Constructs strictly blind adapter inputs for EvidenceBuilder and
        # PromptBuilder. Ground-truth fields are never attached or referenced.
        def build_blind_submission
          BlindSubmission.new(
            effective_submission_type: submission_type,
            text: evidence.text,
            notes: evidence.notes,
            content_block: exercise,
            grading_scale: grading_scale
          )
        end
      end

      attr_reader :manifest_version,
        :program_phase,
        :set_kind,
        :frozen_at,
        :frozen_sha256,
        :model,
        :prompt_version,
        :teaching_guide_version,
        :approved_exercise_config,
        :coverage_floor,
        :min_sufficient_cases,
        :min_sufficient_cases_by_format,
        :artifact_retention_days,
        :cases

      class << self
        def from_file(path)
          unless path.is_a?(String) || path.is_a?(Pathname)
            raise ManifestError, "manifest_path must be a file path"
          end

          expanded = File.expand_path(path.to_s)
          unless File.file?(expanded)
            raise ManifestError, "Evaluation manifest file not found: #{expanded}"
          end

          from_json(File.read(expanded, encoding: Encoding::UTF_8))
        end

        def from_json(json_string)
          unless json_string.is_a?(String) && !json_string.strip.empty?
            raise ManifestError, "Evaluation manifest JSON must be a non-empty string"
          end

          parsed = JSON.parse(json_string)
          from_hash(parsed)
        rescue JSON::ParserError
          raise ManifestError.new("Evaluation manifest is not valid JSON"), cause: nil
        end

        def from_hash(raw_hash)
          unless raw_hash.is_a?(Hash)
            raise ManifestError, "Evaluation manifest must be a JSON object"
          end

          new(deep_freeze_copy(raw_hash))
        end

        # Computes deterministic SHA-256 digest over canonicalized manifest
        # configuration and cases (excluding the `frozen_sha256` field itself).
        def compute_frozen_sha256(raw_hash)
          unless raw_hash.is_a?(Hash)
            raise ManifestError, "Manifest must be a Hash to compute frozen_sha256"
          end

          normalized = deep_stringify_keys(raw_hash).reject { |key, _| key == "frozen_sha256" }
          canonical = canonicalize_value(normalized)
          Digest::SHA256.hexdigest(JSON.generate(canonical))
        end

        def deep_stringify_keys(value)
          case value
          when Hash
            value.each_with_object({}) do |(k, v), out|
              out[k.to_s] = deep_stringify_keys(v)
            end
          when Array
            value.map { |item| deep_stringify_keys(item) }
          else
            value
          end
        end

        def deep_freeze_copy(value)
          case value
          when Hash
            value.each_with_object({}) do |(k, v), out|
              out[k.to_s.dup.freeze] = deep_freeze_copy(v)
            end.freeze
          when Array
            value.map { |item| deep_freeze_copy(item) }.freeze
          when String
            value.dup.freeze
          else
            value
          end
        end

        def canonicalize_value(value)
          case value
          when Hash
            value.keys.sort.each_with_object({}) do |key, out|
              out[key] = canonicalize_value(value[key])
            end
          when Array
            value.map { |item| canonicalize_value(item) }
          else
            value
          end
        end
      end

      def initialize(raw)
        @raw = self.class.deep_freeze_copy(raw)
        validate_and_load!
        freeze
      end

      def school_adapter
        SchoolAdapter.new(csg_flag: program_phase == PHASE_1_CSG)
      end

      def metadata
        {
          "manifest_version" => manifest_version,
          "program_phase" => program_phase,
          "set_kind" => set_kind,
          "frozen_at" => frozen_at.utc.iso8601,
          "frozen_sha256" => frozen_sha256,
          "model" => model,
          "prompt_version" => prompt_version,
          "teaching_guide_version" => teaching_guide_version,
          "coverage_floor" => coverage_floor,
          "min_sufficient_cases" => min_sufficient_cases,
          "min_sufficient_cases_by_format" => min_sufficient_cases_by_format,
          "artifact_retention_days" => artifact_retention_days,
          "total_cases" => cases.size
        }.freeze
      end

      private

      def validate_and_load!
        @manifest_version = validate_manifest_version(@raw["manifest_version"])
        @program_phase = validate_program_phase(@raw["program_phase"])
        @set_kind = validate_set_kind(@raw["set_kind"])
        @frozen_at = parse_iso8601!(@raw["frozen_at"], field: "frozen_at")
        @model = validate_model(@raw["model"])
        @prompt_version = validate_prompt_version(@raw["prompt_version"])
        @teaching_guide_version = validate_teaching_guide_version(@raw["teaching_guide_version"])
        @coverage_floor = validate_coverage_floor(@raw["coverage_floor"])
        @min_sufficient_cases = validate_min_sufficient_cases(@raw["min_sufficient_cases"])
        @min_sufficient_cases_by_format = validate_min_sufficient_cases_by_format(@raw["min_sufficient_cases_by_format"])
        @artifact_retention_days = validate_artifact_retention_days(@raw["artifact_retention_days"])
        @approved_exercise_config = parse_exercise_config(@raw["approved_exercise_config"])
        @cases = parse_cases(@raw["cases"])
        validate_represented_formats_declared!(@cases, @min_sufficient_cases_by_format)
        @frozen_sha256 = verify_frozen_sha256!(@raw["frozen_sha256"])
      end

      def validate_manifest_version(value)
        if value.is_a?(String) && !value.strip.empty?
          value.strip.freeze
        elsif value.is_a?(Integer) && value.positive?
          value.to_s.freeze
        else
          raise ManifestError, "manifest_version must be a non-empty string or positive integer"
        end
      end

      def validate_program_phase(value)
        phase = value.to_s.strip
        unless phase == PHASE_1_CSG
          raise ManifestError, "program_phase must be #{PHASE_1_CSG.inspect} (got #{value.inspect})"
        end

        phase.freeze
      end

      def validate_set_kind(value)
        kind = value.is_a?(String) ? value.strip : ""
        unless SET_KINDS.include?(kind)
          raise ManifestError, "set_kind must be one of #{SET_KINDS.inspect} (got #{value.inspect})"
        end

        kind.freeze
      end

      def validate_model(value)
        model_id = value.to_s.strip
        unless model_id == PromptBuilder::MODEL_ID
          raise ManifestError, "Manifest model #{value.inspect} does not match pinned model #{PromptBuilder::MODEL_ID.inspect}"
        end

        model_id.freeze
      end

      def validate_prompt_version(value)
        version = value.to_s.strip
        unless version == PromptBuilder::PROMPT_VERSION
          raise ManifestError, "Manifest prompt_version #{value.inspect} does not match active #{PromptBuilder::PROMPT_VERSION.inspect}"
        end

        version.freeze
      end

      def validate_teaching_guide_version(value)
        expected = PromptBuilder.teaching_guide_for(SchoolAdapter.new(csg_flag: @program_phase == PHASE_1_CSG))[:version]
        version = value.to_s.strip
        unless version == expected
          raise ManifestError, "Manifest teaching_guide_version #{value.inspect} does not match expected #{expected.inspect}"
        end

        version.freeze
      end

      def validate_coverage_floor(value)
        unless value.is_a?(Numeric) && !value.is_a?(Complex) && value.to_f > 0.0 && value.to_f <= 1.0
          raise ManifestError, "coverage_floor must be a number greater than 0.0 and at most 1.0"
        end

        floor = value.to_f
        if @set_kind == "confirmation" && floor < CONFIRMATION_MIN_COVERAGE_FLOOR
          raise ManifestError,
            "coverage_floor must be >= #{CONFIRMATION_MIN_COVERAGE_FLOOR} for confirmation manifests (got #{floor})"
        end

        floor
      end

      def validate_min_sufficient_cases(value)
        unless value.is_a?(Integer) && value.positive?
          raise ManifestError, "min_sufficient_cases must be a positive integer"
        end

        if @set_kind == "confirmation" && value < CONFIRMATION_MIN_SUFFICIENT_CASES
          raise ManifestError,
            "min_sufficient_cases must be >= #{CONFIRMATION_MIN_SUFFICIENT_CASES} for confirmation manifests (got #{value})"
        end

        value
      end

      def validate_min_sufficient_cases_by_format(raw_map)
        unless raw_map.is_a?(Hash) && raw_map.any?
          raise ManifestError, "min_sufficient_cases_by_format must be a non-empty object"
        end

        raw_map.each_with_object({}) do |(format, min_count), out|
          format_str = format.to_s
          unless AiGradingExerciseConfig::ALLOWED_SUBMISSION_TYPES.include?(format_str)
            raise ManifestError,
              "Invalid Phase 1 submission format in min_sufficient_cases_by_format: #{format.inspect}"
          end
          unless min_count.is_a?(Integer) && min_count.positive?
            raise ManifestError,
              "min_sufficient_cases_by_format[#{format_str.inspect}] must be a positive integer"
          end

          out[format_str.freeze] = min_count
        end.freeze
      end

      def validate_represented_formats_declared!(parsed_cases, format_minimums)
        represented = parsed_cases.select { |c| c.ground_truth.human_sufficient? }.map(&:submission_type).uniq
        missing = represented - format_minimums.keys
        return if missing.empty?

        raise ManifestError,
          "min_sufficient_cases_by_format must declare positive minimums for every represented sufficient format (missing: #{missing.sort.inspect})"
      end

      def validate_artifact_retention_days(value)
        return DEFAULT_ARTIFACT_RETENTION_DAYS if value.nil?

        unless value.is_a?(Integer) && value >= 1 && value <= MAX_ARTIFACT_RETENTION_DAYS
          raise ManifestError, "artifact_retention_days must be an integer between 1 and #{MAX_ARTIFACT_RETENTION_DAYS}"
        end

        value
      end

      def parse_exercise_config(raw_cfg)
        unless raw_cfg.is_a?(Hash)
          raise ManifestError, "approved_exercise_config must be an object"
        end

        raw_ids = raw_cfg["approved_exercise_ids"]
        unless raw_ids.is_a?(Array) && raw_ids.all? { |id| id.is_a?(Integer) && id.positive? }
          raise ManifestError, "approved_exercise_config.approved_exercise_ids must be an array of positive integers"
        end

        raw_formats = raw_cfg["approved_exercise_formats"]
        unless raw_formats.is_a?(Hash)
          raise ManifestError, "approved_exercise_config.approved_exercise_formats must be an object"
        end

        formats = raw_formats.each_with_object({}) do |(key, val), out|
          key_str = key.to_s
          val_str = val.to_s
          unless AiGradingExerciseConfig::CRITERION_KEY_FORMAT.match?(key_str)
            raise ManifestError, "Invalid exercise ID key in approved_exercise_formats: #{key.inspect}"
          end
          unless AiGradingExerciseConfig::ALLOWED_SUBMISSION_TYPES.include?(val_str)
            raise ManifestError, "Invalid submission type #{val.inspect} for exercise #{key_str}"
          end

          out[key_str] = val_str.freeze
        end.freeze

        raw_overrides = raw_cfg.fetch("criterion_overrides", {})
        unless raw_overrides.is_a?(Hash)
          raise ManifestError, "approved_exercise_config.criterion_overrides must be an object"
        end

        overrides = raw_overrides.each_with_object({}) do |(key, val), out|
          key_str = key.to_s
          val_str = val.to_s
          unless AiGradingExerciseConfig::CRITERION_KEY_FORMAT.match?(key_str)
            raise ManifestError, "Invalid criterion ID key in criterion_overrides: #{key.inspect}"
          end
          unless AiGradingExerciseConfig::EVIDENCE_KINDS.include?(val_str)
            raise ManifestError, "Invalid evidence_kind #{val.inspect} for criterion #{key_str}"
          end

          out[key_str] = val_str.freeze
        end.freeze

        ExerciseConfig.new(
          approved_exercise_ids: raw_ids.uniq.sort.freeze,
          approved_exercise_formats: formats,
          criterion_overrides: overrides
        )
      end

      def parse_cases(raw_cases)
        unless raw_cases.is_a?(Array) && raw_cases.any?
          raise ManifestError, "Manifest cases must be a non-empty array"
        end

        seen_ids = Set.new
        raw_cases.each_with_index.map do |raw_case, idx|
          parse_single_case(raw_case, index: idx, seen_ids: seen_ids)
        end.freeze
      end

      def parse_single_case(raw_case, index:, seen_ids:)
        unless raw_case.is_a?(Hash)
          raise ManifestError, "Case at index #{index} must be an object"
        end

        case_id = raw_case["case_id"]
        unless case_id.is_a?(String) && CASE_ID_FORMAT.match?(case_id) && !case_id.include?("..")
          raise ManifestError, "Case at index #{index} has invalid opaque case_id: #{case_id.inspect}"
        end
        unless seen_ids.add?(case_id)
          raise ManifestError, "Duplicate case_id in manifest: #{case_id.inspect}"
        end

        unless raw_case["deidentified_reviewed"] == true
          raise ManifestError, "Case #{case_id} has not completed human de-identification review (deidentified_reviewed must be true)"
        end

        deidentified_by = raw_case["deidentified_by"]
        unless deidentified_by.is_a?(String) && !deidentified_by.strip.empty?
          raise ManifestError, "Case #{case_id} requires non-empty deidentified_by"
        end

        deidentified_at = parse_iso8601!(raw_case["deidentified_at"], field: "cases[#{case_id}].deidentified_at")
        if deidentified_at > @frozen_at
          raise ManifestError,
            "Case #{case_id} deidentified_at (#{deidentified_at.utc.iso8601}) must be <= frozen_at (#{@frozen_at.utc.iso8601})"
        end

        submission_type = raw_case["submission_type"].to_s
        unless AiGradingExerciseConfig::ALLOWED_SUBMISSION_TYPES.include?(submission_type)
          raise ManifestError, "Case #{case_id} has unsupported submission_type: #{raw_case['submission_type'].inspect}"
        end

        grading_scale = raw_case["grading_scale"].to_s
        unless Curriculum::GRADING_SCALES.include?(grading_scale)
          raise ManifestError, "Case #{case_id} has unsupported grading_scale: #{raw_case['grading_scale'].inspect}"
        end

        exercise = parse_exercise(raw_case["exercise"], case_id: case_id)
        evidence = parse_evidence(raw_case["evidence"], case_id: case_id)
        ground_truth = parse_ground_truth(raw_case, case_id: case_id, grading_scale: grading_scale)

        EvaluationCase.new(
          case_id: case_id.freeze,
          deidentified_reviewed: true,
          deidentified_by: deidentified_by.strip.freeze,
          deidentified_at: deidentified_at,
          submission_type: submission_type.freeze,
          grading_scale: grading_scale.freeze,
          exercise: exercise,
          evidence: evidence,
          ground_truth: ground_truth
        )
      end

      def parse_exercise(raw_ex, case_id:)
        unless raw_ex.is_a?(Hash)
          raise ManifestError, "Case #{case_id} requires an exercise object"
        end

        ex_id = raw_ex["id"]
        unless ex_id.is_a?(Integer) && ex_id.positive?
          raise ManifestError, "Case #{case_id} exercise.id must be a positive integer"
        end

        title = require_string(raw_ex["title"], field: "cases[#{case_id}].exercise.title")
        body = require_string(raw_ex["body"], field: "cases[#{case_id}].exercise.body", allow_empty: true)
        lesson_title = optional_string(raw_ex["lesson_title"]) || "".freeze

        raw_objectives = raw_ex.fetch("learning_objectives", [])
        unless raw_objectives.is_a?(Array)
          raise ManifestError, "Case #{case_id} exercise.learning_objectives must be an array"
        end

        seen_obj_ids = Set.new
        objectives = raw_objectives.each_with_index.map do |obj, idx|
          unless obj.is_a?(Hash)
            raise ManifestError, "Case #{case_id} learning_objective at index #{idx} must be an object"
          end

          obj_id = obj["id"]
          unless obj_id.is_a?(Integer) && obj_id.positive?
            raise ManifestError, "Case #{case_id} learning_objective at index #{idx} requires an explicit positive integer id"
          end
          unless seen_obj_ids.add?(obj_id)
            raise ManifestError, "Case #{case_id} has duplicate learning_objective id: #{obj_id}"
          end

          LearningObjective.new(
            id: obj_id,
            code: optional_string(obj["code"]) || "".freeze,
            title: optional_string(obj["title"]) || "".freeze,
            description: optional_string(obj["description"]) || "".freeze,
            success_criteria: optional_string(obj["success_criteria"]) || "".freeze
          )
        end.freeze

        rubric = parse_rubric(raw_ex["rubric"], case_id: case_id)

        ContentBlock.new(
          id: ex_id,
          title: title,
          body: body,
          lesson: Lesson.new(title: lesson_title),
          rubric: rubric,
          learning_objectives: objectives
        )
      end

      def parse_rubric(raw_rubric, case_id:)
        unless raw_rubric.is_a?(Hash)
          raise ManifestError, "Case #{case_id} exercise.rubric must be an object"
        end

        rubric_id = raw_rubric["id"]
        if !rubric_id.nil? && !(rubric_id.is_a?(Integer) && rubric_id.positive?)
          raise ManifestError, "Case #{case_id} exercise.rubric.id must be a positive integer when present"
        end

        raw_criteria = raw_rubric["criteria"]
        unless raw_criteria.is_a?(Array) && raw_criteria.any?
          raise ManifestError, "Case #{case_id} exercise.rubric.criteria must be a non-empty array"
        end

        seen_crit_ids = Set.new
        criteria = raw_criteria.each_with_index.map do |crit, idx|
          unless crit.is_a?(Hash)
            raise ManifestError, "Case #{case_id} rubric criterion at index #{idx} must be an object"
          end

          crit_id = crit["id"]
          unless crit_id.is_a?(Integer) && crit_id.positive?
            raise ManifestError, "Case #{case_id} rubric criterion id must be a positive integer"
          end
          unless seen_crit_ids.add?(crit_id)
            raise ManifestError, "Case #{case_id} has duplicate rubric criterion id: #{crit_id}"
          end

          position = crit["position"].is_a?(Integer) ? crit["position"] : idx
          Criterion.new(
            id: crit_id,
            position: position,
            title: require_string(crit["title"], field: "cases[#{case_id}].rubric.criteria[#{crit_id}].title").freeze,
            description: (optional_string(crit["description"]) || "").freeze
          )
        end.sort_by { |c| [ c.position, c.id ] }.freeze

        active_rating_rules = SubmissionCriterionResult.ratings.keys.map { |rule| copy_frozen_string(rule) }.freeze
        rating_rules = if raw_rubric.key?("rating_rules") && !raw_rubric["rating_rules"].nil?
          raw_rules = raw_rubric["rating_rules"]
          unless raw_rules.is_a?(Array) && raw_rules.all? { |rule| rule.is_a?(String) }
            raise ManifestError,
              "Case #{case_id} exercise.rubric.rating_rules must be an array of strings matching active production rating rules #{active_rating_rules.inspect}"
          end

          normalized_rules = raw_rules.map { |rule| copy_frozen_string(rule.strip) }
          if normalized_rules.uniq.size != normalized_rules.size || normalized_rules.to_set != active_rating_rules.to_set
            raise ManifestError,
              "Case #{case_id} exercise.rubric.rating_rules #{normalized_rules.inspect} does not match active production rating rules #{active_rating_rules.inspect}"
          end

          normalized_rules.freeze
        else
          active_rating_rules
        end

        Rubric.new(
          id: rubric_id,
          title: optional_string(raw_rubric["title"]) || "".freeze,
          description: optional_string(raw_rubric["description"]) || "".freeze,
          rating_rules: rating_rules,
          criteria: criteria
        )
      end

      def parse_evidence(raw_ev, case_id:)
        unless raw_ev.is_a?(Hash)
          raise ManifestError, "Case #{case_id} requires an evidence object"
        end

        confirmed = raw_ev.fetch("attested_excerpt_confirmed", false)
        unless [ true, false ].include?(confirmed)
          raise ManifestError, "Case #{case_id} evidence.attested_excerpt_confirmed must be a boolean"
        end

        Evidence.new(
          text: optional_string(raw_ev["text"]),
          notes: optional_string(raw_ev["notes"]),
          attested_excerpt: optional_string(raw_ev["attested_excerpt"]),
          attested_excerpt_confirmed: confirmed
        )
      end

      def parse_ground_truth(raw_case, case_id:, grading_scale:)
        block = raw_case["ground_truth"].is_a?(Hash) ? raw_case["ground_truth"] : raw_case
        human_sufficient = block["human_sufficient"]
        unless [ true, false ].include?(human_sufficient)
          raise ManifestError, "Case #{case_id} requires boolean ground_truth.human_sufficient"
        end

        allowed_grades = Curriculum.grades_for_scale(grading_scale)
        raw_grade = block["ground_truth_grade"]
        if human_sufficient
          unless raw_grade.is_a?(String) && allowed_grades.include?(raw_grade)
            raise ManifestError,
              "Case #{case_id} with human_sufficient=true requires ground_truth_grade in #{allowed_grades.inspect}"
          end
          grade = raw_grade.freeze
        else
          if !raw_grade.nil? && !(raw_grade.is_a?(String) && allowed_grades.include?(raw_grade))
            raise ManifestError,
              "Case #{case_id} ground_truth_grade must be nil or in #{allowed_grades.inspect}"
          end
          grade = raw_grade&.freeze
        end

        GroundTruth.new(
          human_sufficient: human_sufficient,
          ground_truth_grade: grade
        )
      end

      def verify_frozen_sha256!(raw_sha)
        unless raw_sha.is_a?(String) && SHA256_HEX_FORMAT.match?(raw_sha)
          raise ManifestError, "frozen_sha256 must be a 64-character lowercase hex SHA-256 digest"
        end

        computed = self.class.compute_frozen_sha256(@raw)
        unless ActiveSupport::SecurityUtils.secure_compare(computed, raw_sha)
          raise ManifestError, "Manifest frozen_sha256 mismatch (expected #{computed}, got #{raw_sha})"
        end

        raw_sha.freeze
      end

      def parse_iso8601!(value, field:)
        unless value.is_a?(String) && !value.strip.empty?
          raise ManifestError, "#{field} must be an ISO-8601 timestamp string"
        end

        begin
          Time.iso8601(value.strip).freeze
        rescue ArgumentError => e
          raise ManifestError, "Invalid ISO-8601 timestamp for #{field}: #{e.message}"
        end
      end

      def require_string(value, field:, allow_empty: false)
        unless value.is_a?(String)
          raise ManifestError, "#{field} must be a string"
        end
        if !allow_empty && value.strip.empty?
          raise ManifestError, "#{field} must be a non-empty string"
        end

        copy_frozen_string(value)
      end

      def optional_string(value)
        return nil if value.nil?
        unless value.is_a?(String)
          raise ManifestError, "Expected string or nil, got #{value.class}"
        end

        copy_frozen_string(value)
      end

      def copy_frozen_string(value)
        value.dup.freeze
      end
    end
  end
end
