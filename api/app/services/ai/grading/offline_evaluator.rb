require "fileutils"
require "json"

module Ai
  module Grading
    # Isolated offline blind evaluation runner for Phase 1 CSG AI grading.
    #
    # Enforces:
    # - Hard production refusal (Ai::EvaluationInProductionError)
    # - Hard $25.00 Phase 1 allowance cap (MAX_PHASE1_ALLOWANCE_MICRODOLLARS)
    # - Worst-case pre-call budget reservation via Ai::EvaluationBudgetCounter
    #   with clean stop (`budget_exhausted: true`) before any over-budget call
    # - Frozen manifest SHA-256 + human de-identification pre-flight BEFORE call #1
    # - Strict blindness: ground_truth is never passed to EvidenceBuilder,
    #   PromptBuilder, or the provider client
    # - Zero production database writes: operates purely in memory plus an
    #   explicit isolated artifact directory for de-identified aggregates and
    #   short-lived (<= 30 day) per-case audit snapshots
    class OfflineEvaluator
      MAX_PHASE1_ALLOWANCE_MICRODOLLARS = 25_000_000
      MAX_ARTIFACT_RETENTION_DAYS = OfflineEvaluationManifest::MAX_ARTIFACT_RETENTION_DAYS
      FEATURE_KEY = PromptBuilder::FEATURE_KEY
      AGGREGATES_FILENAME = "aggregates.json".freeze
      CASES_SUBDIR = "cases".freeze
      PASSING_GRADES = %w[A B C P].freeze

      CaseResult = Data.define(
        :case_id,
        :exercise_id,
        :submission_type,
        :grading_scale,
        :status,
        :safe_reason,
        :provider_called,
        :zero_call_short_circuit,
        :recommended_grade,
        :human_sufficient,
        :ground_truth_grade,
        :exact_grade_match,
        :false_pass,
        :criterion_ratings,
        :validated_claims,
        :draft_feedback,
        :validation_outcome,
        :verified_output_quotes_count,
        :unverified_output_quotes_count,
        :usage,
        :cost_microdollars,
        :provider_request_id,
        :redaction_summary,
        :screened_payload_digest,
        :evidence_segments,
        :block_reasons
      ) do
        def to_audit_hash(artifact_destroy_by:)
          {
            "case_id" => case_id,
            "exercise_id" => exercise_id,
            "submission_type" => submission_type,
            "grading_scale" => grading_scale,
            "status" => status,
            "safe_reason" => safe_reason,
            "provider_called" => provider_called,
            "zero_call_short_circuit" => zero_call_short_circuit,
            "recommended_grade" => recommended_grade,
            "human_sufficient" => human_sufficient,
            "ground_truth_grade" => ground_truth_grade,
            "exact_grade_match" => exact_grade_match,
            "false_pass" => false_pass,
            "criterion_ratings" => criterion_ratings,
            "validated_claims" => validated_claims,
            "draft_feedback" => draft_feedback,
            "validation_outcome" => validation_outcome,
            "verified_output_quotes_count" => verified_output_quotes_count,
            "unverified_output_quotes_count" => unverified_output_quotes_count,
            "usage" => usage,
            "cost_microdollars" => cost_microdollars,
            "provider_request_id" => provider_request_id,
            "redaction_summary" => redaction_summary,
            "screened_payload_digest" => screened_payload_digest,
            "evidence_segments" => evidence_segments,
            "block_reasons" => block_reasons,
            "artifact_destroy_by" => artifact_destroy_by
          }
        end
      end

      Result = Data.define(
        :manifest_metadata,
        :aggregates,
        :audit_checklist,
        :case_results,
        :artifact_dir
      )

      class << self
        def call(evaluation_config:, manifest: nil, manifest_path: nil, client: nil,
                 artifact_dir: nil, now: nil, price_schedule_version: Ai::Pricing::CURRENT_VERSION)
          new(
            evaluation_config: evaluation_config,
            manifest: manifest,
            manifest_path: manifest_path,
            client: client,
            artifact_dir: artifact_dir,
            now: now,
            price_schedule_version: price_schedule_version
          ).call
        end

        # Deletes all per-case audit files and snapshots inside `artifact_dir`
        # while strictly preserving de-identified `aggregates.json`.
        def destroy_per_case_artifacts!(artifact_dir:)
          if Ai::AnthropicClient.production_environment?
            raise Ai::EvaluationInProductionError,
              "Offline AI grading artifact operations are strictly forbidden in production"
          end

          unless artifact_dir.is_a?(String) || artifact_dir.is_a?(Pathname)
            raise ArgumentError, "artifact_dir must be a directory path"
          end

          raw_dir = artifact_dir.to_s.strip
          raise ArgumentError, "artifact_dir must be a non-empty directory path" if raw_dir.empty?

          expanded_dir = File.expand_path(raw_dir)
          if expanded_dir == "/" || expanded_dir == File.expand_path("~")
            raise ArgumentError, "Refusing to destroy artifacts in unsafe directory: #{expanded_dir}"
          end
          unless File.directory?(expanded_dir)
            raise ArgumentError, "artifact_dir does not exist or is not a directory: #{expanded_dir}"
          end

          aggregates_path = File.join(expanded_dir, AGGREGATES_FILENAME)
          deleted_paths = []

          Dir.children(expanded_dir).sort.each do |entry|
            next if entry == AGGREGATES_FILENAME

            entry_path = File.join(expanded_dir, entry)
            next if File.symlink?(entry_path)

            if File.directory?(entry_path)
              Dir.glob(File.join(entry_path, "**", "*")).sort.each do |nested|
                deleted_paths << nested if File.file?(nested) && !File.symlink?(nested)
              end
              FileUtils.rm_rf(entry_path)
            elsif File.file?(entry_path)
              File.delete(entry_path)
              deleted_paths << entry_path
            end
          end

          {
            artifact_dir: expanded_dir,
            deleted_files_count: deleted_paths.size,
            deleted_paths: deleted_paths,
            aggregates_preserved: File.file?(aggregates_path)
          }
        end
      end

      def initialize(evaluation_config:, manifest: nil, manifest_path: nil, client: nil,
                     artifact_dir: nil, now: nil, price_schedule_version: Ai::Pricing::CURRENT_VERSION)
        enforce_non_production!
        @evaluation_config = validate_evaluation_config!(evaluation_config)
        @manifest = load_manifest!(manifest: manifest, manifest_path: manifest_path)
        @price_schedule_version = price_schedule_version.to_s
        Ai::Pricing.schedule_for(version: @price_schedule_version, model_id: PromptBuilder::MODEL_ID)

        @budget_counter = Ai::EvaluationBudgetCounter.new(
          allowance_microdollars: @evaluation_config.allowance_microdollars
        )
        @client = client || Ai::AnthropicClient.new
        @artifact_dir = normalize_artifact_dir(artifact_dir)
        @run_at = (now || Time.current).utc
      end

      def call
        enforce_non_production!

        case_results = []
        provider_calls = 0
        budget_exhausted = false

        @manifest.cases.each do |eval_case|
          outcome = evaluate_case(eval_case)
          provider_calls += 1 if outcome[:provider_called]

          if outcome[:budget_exhausted]
            budget_exhausted = true
            break
          end

          case_results << outcome[:case_result]
        end

        artifact_destroy_by = compute_artifact_destroy_by
        aggregates = build_aggregates(
          case_results: case_results,
          provider_calls: provider_calls,
          budget_exhausted: budget_exhausted,
          artifact_destroy_by: artifact_destroy_by
        )
        audit_checklist = build_audit_checklist(aggregates: aggregates)

        if @artifact_dir
          write_artifacts!(
            aggregates: aggregates,
            audit_checklist: audit_checklist,
            case_results: case_results,
            artifact_destroy_by: artifact_destroy_by
          )
        end

        Result.new(
          manifest_metadata: @manifest.metadata,
          aggregates: aggregates,
          audit_checklist: audit_checklist,
          case_results: case_results.freeze,
          artifact_dir: @artifact_dir
        )
      end

      private

      def enforce_non_production!
        return unless Ai::AnthropicClient.production_environment?

        raise Ai::EvaluationInProductionError,
          "Offline AI grading evaluation is strictly forbidden in production"
      end

      def validate_evaluation_config!(config)
        unless config.is_a?(Ai::EvaluationConfig)
          raise ArgumentError, "OfflineEvaluator requires an explicit Ai::EvaluationConfig"
        end
        if config.allowance_microdollars > MAX_PHASE1_ALLOWANCE_MICRODOLLARS
          raise ArgumentError,
            "Evaluation allowance #{config.allowance_microdollars} exceeds Phase 1 cap " \
            "(#{MAX_PHASE1_ALLOWANCE_MICRODOLLARS} microdollars / $25.00)"
        end

        config
      end

      def load_manifest!(manifest:, manifest_path:)
        if manifest && manifest_path
          raise ArgumentError, "Provide either manifest or manifest_path, not both"
        end

        if manifest.is_a?(OfflineEvaluationManifest)
          manifest
        elsif manifest.is_a?(Hash)
          OfflineEvaluationManifest.from_hash(manifest)
        elsif manifest.is_a?(String)
          OfflineEvaluationManifest.from_json(manifest)
        elsif manifest_path
          OfflineEvaluationManifest.from_file(manifest_path)
        else
          raise ArgumentError, "OfflineEvaluator requires manifest or manifest_path"
        end
      end

      def normalize_artifact_dir(dir)
        return nil if dir.nil?

        unless dir.is_a?(String) || dir.is_a?(Pathname)
          raise ArgumentError, "artifact_dir must be a String, Pathname, or nil"
        end

        raw = dir.to_s.strip
        raw.empty? ? nil : File.expand_path(raw)
      end

      def evaluate_case(eval_case)
        config = @manifest.approved_exercise_config
        exercise = eval_case.exercise
        rubric = exercise.rubric
        criteria = rubric.criteria
        blind_submission = eval_case.build_blind_submission

        # 1. Local approval, pinned format, excerpt attestation, and zero-call short-circuits.
        unless config.approved_exercise?(exercise.id)
          return short_circuit_outcome(eval_case, status: "ineligible", safe_reason: "exercise_not_approved")
        end

        pinned_format = config.approved_format_for(exercise.id)
        if pinned_format.nil? || pinned_format != eval_case.submission_type
          return short_circuit_outcome(eval_case, status: "ineligible", safe_reason: "exercise_format_changed")
        end

        if criteria.empty?
          return short_circuit_outcome(eval_case, status: "ineligible", safe_reason: "missing_rubric_criteria")
        end

        link_submission = EligibilityChecker::LINK_SUBMISSION_TYPES.include?(eval_case.submission_type)
        has_excerpt = link_submission && !Submission.blank_feedback?(eval_case.evidence.attested_excerpt)
        if has_excerpt && !eval_case.evidence.attested_excerpt_confirmed?
          return short_circuit_outcome(eval_case, status: "ineligible", safe_reason: "excerpt_attestation_required")
        end

        local_eligibility = EligibilityChecker.evaluate_local_evidence(
          submission: blind_submission,
          submission_type: eval_case.submission_type,
          config: config,
          rubric: rubric,
          criteria: criteria,
          attested_excerpt: has_excerpt ? eval_case.evidence.attested_excerpt : nil
        )
        if local_eligibility.insufficient_evidence?
          return short_circuit_outcome(
            eval_case,
            status: "insufficient_evidence",
            safe_reason: local_eligibility.reason.to_s
          )
        end

        # 2. Deterministic screening via production EvidenceBuilder (blind input only).
        evidence = EvidenceBuilder.call(
          submission: blind_submission,
          config: config,
          criteria: criteria,
          attested_excerpt: has_excerpt ? eval_case.evidence.attested_excerpt : nil
        )
        if evidence.blocked?
          return short_circuit_outcome(
            eval_case,
            status: "unavailable",
            safe_reason: "payload_blocked",
            block_reasons: evidence.block_reasons
          )
        end

        # 3. Bounded prompt construction via production PromptBuilder (blind input only).
        prompt = PromptBuilder.call(
          school: @manifest.school_adapter,
          submission: blind_submission,
          evidence: evidence,
          grading_scale: eval_case.grading_scale,
          rubric: rubric,
          criteria: criteria,
          price_schedule_version: @price_schedule_version,
          request_reference: "eval-#{eval_case.case_id}"
        )
        if prompt.error?
          return short_circuit_outcome(
            eval_case,
            status: "unavailable",
            safe_reason: prompt.error_code.to_s,
            evidence: evidence
          )
        end

        # 4. Reserve worst-case cost BEFORE any provider call.
        worst_case = Ai::Pricing.worst_case_microdollars(
          feature_key: FEATURE_KEY,
          max_output_tokens: prompt.max_tokens,
          version: prompt.price_schedule_version,
          model_id: prompt.model_id
        )

        hold_token = begin
          @budget_counter.reserve!(worst_case)
        rescue Ai::EvaluationBudgetExceededError
          return { budget_exhausted: true, provider_called: false, case_result: nil }
        end

        # 5. Local client preflight check (zero network calls) before dispatch.
        per_call_counter = Ai::EvaluationBudgetCounter.new(
          allowance_microdollars: @evaluation_config.allowance_microdollars
        )
        if @client.respond_to?(:preflight_check)
          preflight = @client.preflight_check(
            feature_key: FEATURE_KEY,
            messages: prompt.messages,
            system: prompt.system,
            max_tokens: prompt.max_tokens,
            prompt_version: prompt.prompt_version,
            teaching_guide_version: prompt.teaching_guide_version,
            mode: :evaluation,
            evaluation_config: @evaluation_config,
            evaluation_counter: per_call_counter,
            model_id: prompt.model_id,
            price_schedule_version: prompt.price_schedule_version,
            thinking: nil,
            tools: nil
          )
          if preflight.error?
            @budget_counter.release_unsent!(hold_token)
            return short_circuit_outcome(
              eval_case,
              status: "unavailable",
              safe_reason: preflight.error_code.to_s,
              evidence: evidence
            )
          end
        end

        # 6. Dispatch to provider in strict evaluation mode (never production ANTHROPIC_API_KEY).
        response = invoke_client(prompt: prompt, per_call_counter: per_call_counter)
        if response == :budget_exhausted
          @budget_counter.release_unsent!(hold_token)
          return { budget_exhausted: true, provider_called: false, case_result: nil }
        end

        # 7. Settle actual usage (or release non-ambiguous / retain ambiguous hold).
        cost_microdollars = settle_budget!(
          hold_token: hold_token,
          worst_case: worst_case,
          response: response,
          price_schedule_version: prompt.price_schedule_version
        )

        if response.error?
          status = response.ambiguous? ? "interrupted" : "failed"
          safe_reason = "provider_#{response.error_code || (response.ambiguous? ? 'interrupted' : 'error')}"
          return {
            budget_exhausted: false,
            provider_called: true,
            case_result: build_case_result(
              eval_case: eval_case,
              status: status,
              safe_reason: safe_reason,
              provider_called: true,
              zero_call_short_circuit: false,
              evidence: evidence,
              usage: response.usage,
              cost_microdollars: cost_microdollars,
              provider_request_id: response.provider_request_id
            )
          }
        end

        # 8. Deterministic server-side evidence validation & grade derivation.
        validation = EvidenceValidator.call(
          raw_content: response.content_text,
          evidence_segments: evidence.evidence_segments,
          submission_type: eval_case.submission_type,
          config: config,
          criteria: criteria,
          grading_scale: eval_case.grading_scale
        )

        verified_quotes, unverified_quotes = audit_emitted_quotes(
          validated_claims: validation.validated_claims,
          criterion_ratings: validation.criterion_ratings,
          evidence_segments: evidence.evidence_segments
        )

        {
          budget_exhausted: false,
          provider_called: true,
          case_result: build_case_result(
            eval_case: eval_case,
            status: validation.status,
            safe_reason: validation.safe_reason,
            provider_called: true,
            zero_call_short_circuit: false,
            evidence: evidence,
            validation: validation,
            verified_output_quotes_count: verified_quotes,
            unverified_output_quotes_count: unverified_quotes,
            usage: response.usage,
            cost_microdollars: cost_microdollars,
            provider_request_id: response.provider_request_id
          )
        }
      end

      def invoke_client(prompt:, per_call_counter:)
        @client.create_message(
          feature_key: FEATURE_KEY,
          messages: prompt.messages,
          system: prompt.system,
          max_tokens: prompt.max_tokens,
          prompt_version: prompt.prompt_version,
          teaching_guide_version: prompt.teaching_guide_version,
          mode: :evaluation,
          evaluation_config: @evaluation_config,
          evaluation_counter: per_call_counter,
          model_id: prompt.model_id,
          price_schedule_version: prompt.price_schedule_version,
          thinking: nil,
          tools: nil
        )
      rescue Ai::EvaluationInProductionError
        raise
      rescue Ai::EvaluationBudgetExceededError
        :budget_exhausted
      rescue StandardError
        Ai::AnthropicClient::Response.new(
          status: :error,
          error_code: :transport_error,
          http_status: nil,
          provider_request_id: nil,
          model_id: prompt.model_id,
          content_text: nil,
          usage: nil,
          ambiguous: true,
          estimated_input_tokens: prompt.estimated_input_tokens,
          serialized_bytesize: prompt.serialized_bytesize,
          prompt_version: prompt.prompt_version,
          teaching_guide_version: prompt.teaching_guide_version
        )
      end

      def settle_budget!(hold_token:, worst_case:, response:, price_schedule_version:)
        if response.ok? && response.usage
          actual = Ai::Pricing.calculate_microdollars(
            input_tokens: response.usage[:input_tokens],
            output_tokens: response.usage[:output_tokens],
            cache_write_tokens: response.usage.fetch(:cache_write_tokens, 0),
            cache_read_tokens: response.usage.fetch(:cache_read_tokens, 0),
            version: price_schedule_version,
            model_id: PromptBuilder::MODEL_ID
          )
          @budget_counter.settle!(hold_token, actual_microdollars: actual)
          actual
        elsif !response.ambiguous?
          @budget_counter.release_unsent!(hold_token)
          0
        else
          # Ambiguous transport failure intentionally retains full worst-case hold.
          worst_case
        end
      end

      def short_circuit_outcome(eval_case, status:, safe_reason:, evidence: nil, block_reasons: [])
        {
          budget_exhausted: false,
          provider_called: false,
          case_result: build_case_result(
            eval_case: eval_case,
            status: status,
            safe_reason: safe_reason,
            provider_called: false,
            zero_call_short_circuit: true,
            evidence: evidence,
            block_reasons: block_reasons
          )
        }
      end

      def build_case_result(eval_case:, status:, safe_reason:, provider_called:, zero_call_short_circuit:,
                            evidence: nil, validation: nil, verified_output_quotes_count: 0,
                            unverified_output_quotes_count: 0, usage: nil, cost_microdollars: 0,
                            provider_request_id: nil, block_reasons: [])
        ground_truth = eval_case.ground_truth
        recommended_grade = validation&.recommended_grade
        ready = status == "ready"
        exact_match = ready && ground_truth.ground_truth_grade.present? &&
          recommended_grade == ground_truth.ground_truth_grade
        false_pass = ready && ground_truth.ground_truth_grade == "R" &&
          PASSING_GRADES.include?(recommended_grade)

        CaseResult.new(
          case_id: eval_case.case_id,
          exercise_id: eval_case.exercise.id,
          submission_type: eval_case.submission_type,
          grading_scale: eval_case.grading_scale,
          status: status,
          safe_reason: safe_reason,
          provider_called: provider_called,
          zero_call_short_circuit: zero_call_short_circuit,
          recommended_grade: recommended_grade,
          human_sufficient: ground_truth.human_sufficient?,
          ground_truth_grade: ground_truth.ground_truth_grade,
          exact_grade_match: exact_match,
          false_pass: false_pass,
          criterion_ratings: validation ? validation.criterion_ratings : [],
          validated_claims: validation ? validation.validated_claims : [],
          draft_feedback: validation&.draft_feedback,
          validation_outcome: validation ? validation.validation_outcome : {},
          verified_output_quotes_count: verified_output_quotes_count,
          unverified_output_quotes_count: unverified_output_quotes_count,
          usage: usage,
          cost_microdollars: cost_microdollars,
          provider_request_id: provider_request_id,
          redaction_summary: evidence ? evidence.redaction_summary : {},
          screened_payload_digest: evidence&.screened_payload_digest,
          evidence_segments: evidence ? evidence.persisted_evidence_segments : [],
          block_reasons: Array(block_reasons)
        )
      end

      # Independently audits every quote emitted in validated_claims and
      # criterion_ratings directly against the original server evidence segments.
      def audit_emitted_quotes(validated_claims:, criterion_ratings:, evidence_segments:)
        segments_by_id = Array(evidence_segments).index_by { |seg| seg[:id].to_s }
        claim_quotes = Array(validated_claims).flat_map { |claim| Array(claim["quotes"]) }
        rating_quotes = Array(criterion_ratings).flat_map { |rating| Array(rating["quotes"]) }
        emitted_quotes = claim_quotes.any? ? claim_quotes : rating_quotes

        verified = 0
        unverified = 0

        emitted_quotes.each do |quote|
          if quote_matches_original_segment?(quote, segments_by_id)
            verified += 1
          else
            unverified += 1
          end
        end

        [ verified, unverified ]
      end

      def quote_matches_original_segment?(quote, segments_by_id)
        return false unless quote.is_a?(Hash)

        segment = segments_by_id[quote["segment_id"].to_s]
        return false unless segment

        text = quote["quote"]
        start_idx = quote["start"]
        end_idx = quote["end"]
        return false unless text.is_a?(String) && !text.empty?
        return false unless start_idx.is_a?(Integer) && end_idx.is_a?(Integer)
        return false if start_idx.negative? || end_idx <= start_idx || end_idx > segment[:original_text].length
        return false if EvidenceValidator::REDACTION_PLACEHOLDER_REGEX.match?(text)
        return false if EvidenceValidator::ELISION_REGEX.match?(text)

        segment[:original_text][start_idx...end_idx] == text
      end

      def compute_artifact_destroy_by
        retention_days = [ @manifest.artifact_retention_days, MAX_ARTIFACT_RETENTION_DAYS ].min
        (@run_at + (retention_days * 86_400)).utc.iso8601
      end

      def build_aggregates(case_results:, provider_calls:, budget_exhausted:, artifact_destroy_by:)
        budget_snap = @budget_counter.snapshot
        total_spent = budget_snap[:settled_microdollars] + budget_snap[:held_microdollars]

        zero_call_short_circuits = case_results.count(&:zero_call_short_circuit)
        human_sufficient_cases = case_results.count(&:human_sufficient)
        sufficient_ready_cases = case_results.count { |r| r.human_sufficient && r.status == "ready" }
        sufficient_coverage_rate = if human_sufficient_cases.positive?
          (sufficient_ready_cases.to_f / human_sufficient_cases).round(6)
        else
          0.0
        end

        coverage_gate_passed = !budget_exhausted &&
          human_sufficient_cases.positive? &&
          sufficient_coverage_rate >= @manifest.coverage_floor

        ready_with_gt = case_results.select { |r| r.status == "ready" && r.ground_truth_grade.present? }
        exact_grade_matches = ready_with_gt.count(&:exact_grade_match)
        exact_grade_agreement_rate = if ready_with_gt.any?
          (exact_grade_matches.to_f / ready_with_gt.size).round(6)
        else
          0.0
        end

        ground_truth_redo_cases = case_results.count { |r| r.ground_truth_grade == "R" }
        false_pass_count = case_results.count(&:false_pass)
        false_pass_rate = if ground_truth_redo_cases.positive?
          (false_pass_count.to_f / ground_truth_redo_cases).round(6)
        else
          0.0
        end

        insufficient_count = case_results.count { |r| r.status == "insufficient_evidence" }
        some_evidence_unverified_count = case_results.count do |r|
          r.validation_outcome["some_evidence_unverified"] == true
        end
        dropped_fabricated_or_invalid_quote_cases = case_results.count do |r|
          r.validation_outcome["dropped_quote_count"].to_i.positive?
        end
        output_verified_quotes_count = case_results.sum(&:verified_output_quotes_count)
        output_unverified_or_fabricated_quotes_count = case_results.sum(&:unverified_output_quotes_count)

        {
          "manifest_version" => @manifest.manifest_version,
          "program_phase" => @manifest.program_phase,
          "frozen_at" => @manifest.frozen_at.utc.iso8601,
          "frozen_sha256" => @manifest.frozen_sha256,
          "model" => @manifest.model,
          "prompt_version" => @manifest.prompt_version,
          "teaching_guide_version" => @manifest.teaching_guide_version,
          "price_schedule_version" => @price_schedule_version,
          "approval_reference" => @evaluation_config.approval_reference,
          "run_at" => @run_at.utc.iso8601,
          "total_cases" => @manifest.cases.size,
          "evaluated_cases" => case_results.size,
          "zero_call_short_circuits" => zero_call_short_circuits,
          "provider_calls" => provider_calls,
          "budget_exhausted" => budget_exhausted,
          "allowance_microdollars" => budget_snap[:allowance_microdollars],
          "settled_microdollars" => budget_snap[:settled_microdollars],
          "held_microdollars" => budget_snap[:held_microdollars],
          "total_microdollars_spent" => total_spent,
          "remaining_microdollars" => budget_snap[:remaining_microdollars],
          "human_sufficient_cases" => human_sufficient_cases,
          "sufficient_ready_cases" => sufficient_ready_cases,
          "sufficient_coverage_rate" => sufficient_coverage_rate,
          "coverage_floor" => @manifest.coverage_floor,
          "coverage_gate_passed" => coverage_gate_passed,
          "exact_grade_agreement_count" => exact_grade_matches,
          "exact_grade_agreement_rate" => exact_grade_agreement_rate,
          "ground_truth_redo_cases" => ground_truth_redo_cases,
          "false_pass_count" => false_pass_count,
          "false_pass_rate" => false_pass_rate,
          "insufficient_count" => insufficient_count,
          "some_evidence_unverified_count" => some_evidence_unverified_count,
          "dropped_fabricated_or_invalid_quote_cases" => dropped_fabricated_or_invalid_quote_cases,
          "output_verified_quotes_count" => output_verified_quotes_count,
          "output_unverified_or_fabricated_quotes_count" => output_unverified_or_fabricated_quotes_count,
          "artifact_retention_days" => @manifest.artifact_retention_days,
          "artifact_destroy_by" => artifact_destroy_by
        }.freeze
      end

      def build_audit_checklist(aggregates:)
        {
          "non_production_verified" => !Ai::AnthropicClient.production_environment?,
          "allowance_within_phase1_cap" => aggregates["allowance_microdollars"] <= MAX_PHASE1_ALLOWANCE_MICRODOLLARS,
          "manifest_frozen_sha256_verified" => true,
          "all_cases_deidentified_reviewed" => true,
          "budget_completed_without_exhaustion" => !aggregates["budget_exhausted"],
          "zero_unverified_or_fabricated_output_quotes" => aggregates["output_unverified_or_fabricated_quotes_count"].zero?,
          "zero_false_passes" => aggregates["false_pass_count"].zero?,
          "coverage_gate_passed" => aggregates["coverage_gate_passed"],
          "artifact_retention_within_30_days" => aggregates["artifact_retention_days"] <= MAX_ARTIFACT_RETENTION_DAYS
        }.freeze
      end

      def write_artifacts!(aggregates:, audit_checklist:, case_results:, artifact_destroy_by:)
        cases_dir = File.join(@artifact_dir, CASES_SUBDIR)
        FileUtils.mkdir_p(cases_dir)

        case_results.each do |case_result|
          case_path = File.join(cases_dir, "#{case_result.case_id}.json")
          File.write(case_path, JSON.pretty_generate(case_result.to_audit_hash(artifact_destroy_by: artifact_destroy_by)) + "\n")
        end

        aggregates_payload = aggregates.merge("audit_checklist" => audit_checklist)
        aggregates_path = File.join(@artifact_dir, AGGREGATES_FILENAME)
        File.write(aggregates_path, JSON.pretty_generate(aggregates_payload) + "\n")
      end
    end
  end
end
