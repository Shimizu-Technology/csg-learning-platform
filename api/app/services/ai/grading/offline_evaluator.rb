require "digest"
require "fileutils"
require "json"
require "securerandom"

module Ai
  module Grading
    # Isolated offline blind evaluation runner for Phase 1 CSG AI grading.
    #
    # Enforces:
    # - Hard production refusal (Ai::EvaluationInProductionError)
    # - Hard $25.00 Phase 1 allowance cap (MAX_PHASE1_ALLOWANCE_MICRODOLLARS)
    # - Durable cumulative spend tracking across runs keyed by approval_reference
    #   via OfflineEvaluationSpendLedger (plus in-process Ai::EvaluationBudgetCounter)
    # - Worst-case pre-call budget reservation with clean stop (`budget_exhausted: true`)
    #   before any over-budget call
    # - Frozen manifest SHA-256 (+ external expected digest for confirmation sets)
    #   and human de-identification pre-flight BEFORE call #1
    # - Refusal of evaluation API keys matching production ANTHROPIC_API_KEY
    # - Strict blindness: ground_truth is never passed to EvidenceBuilder,
    #   PromptBuilder, or the provider client
    # - Zero production database writes: operates purely in memory plus an
    #   explicit isolated artifact directory (0700/0600) for de-identified
    #   aggregates and short-lived (<= 30 day) per-case audit snapshots
    class OfflineEvaluator
      MAX_PHASE1_ALLOWANCE_MICRODOLLARS = 25_000_000
      MAX_ARTIFACT_RETENTION_DAYS = OfflineEvaluationManifest::MAX_ARTIFACT_RETENTION_DAYS
      FEATURE_KEY = PromptBuilder::FEATURE_KEY
      AGGREGATES_FILENAME = "aggregates.json".freeze
      ARTIFACT_SENTINEL_FILENAME = ".ai_grading_eval_artifacts".freeze
      CASES_SUBDIR = "cases".freeze
      DIR_MODE = 0o700
      FILE_MODE = 0o600
      PENDING_HUMAN_AUDIT = "pending_human_audit".freeze
      PASSING_GRADES = (Curriculum::GRADES_BY_SCALE.values.flatten.uniq - [ "R" ]).freeze
      LETTER_GRADE_SCORES = { "A" => 3, "B" => 2, "C" => 1, "R" => 0 }.freeze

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
        :raw_response_text,
        :raw_claims_count,
        :raw_quotes_count,
        :displayed_claims_count,
        :displayed_quotes_count,
        :validator_consistency_unmatched_displayed_quotes,
        :usage,
        :cost_microdollars,
        :provider_request_id,
        :redaction_summary,
        :screened_payload_digest,
        :evidence_segments,
        :block_reasons,
        :screened_payload,
        :prompt_preview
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
            "raw_response_text" => raw_response_text,
            "raw_claims_count" => raw_claims_count,
            "raw_quotes_count" => raw_quotes_count,
            "displayed_claims_count" => displayed_claims_count,
            "displayed_quotes_count" => displayed_quotes_count,
            "validator_consistency_unmatched_displayed_quotes" => validator_consistency_unmatched_displayed_quotes,
            "usage" => usage,
            "cost_microdollars" => cost_microdollars,
            "provider_request_id" => provider_request_id,
            "redaction_summary" => redaction_summary,
            "screened_payload_digest" => screened_payload_digest,
            "evidence_segments" => evidence_segments,
            "block_reasons" => block_reasons,
            "screened_payload" => screened_payload,
            "prompt_preview" => prompt_preview,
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
                 artifact_dir: nil, spend_ledger_path: nil, expected_manifest_sha256: nil,
                 dry_run: false, now: nil, price_schedule_version: Ai::Pricing::CURRENT_VERSION)
          new(
            evaluation_config: evaluation_config,
            manifest: manifest,
            manifest_path: manifest_path,
            client: client,
            artifact_dir: artifact_dir,
            spend_ledger_path: spend_ledger_path,
            expected_manifest_sha256: expected_manifest_sha256,
            dry_run: dry_run,
            now: now,
            price_schedule_version: price_schedule_version
          ).call
        end

        def opaque_request_reference(case_id)
          "eval-#{Digest::SHA256.hexdigest(case_id.to_s)[0, 16]}"
        end

        # Deletes ONLY regular non-symlink per-case `<case_id>.json` files listed
        # in the run-owned sentinel inventory inside `<artifact_dir>/cases/` while
        # strictly preserving de-identified `aggregates.json` (when present) and
        # any unrelated files/directories.
        #
        # Authenticates cleanup from a valid `.ai_grading_eval_artifacts` sentinel
        # so crashed partial runs (written before `aggregates.json`) can still be
        # cleaned up at the retention deadline.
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
          if File.symlink?(expanded_dir) || !File.directory?(expanded_dir)
            raise ArgumentError, "artifact_dir does not exist or is not a regular directory: #{expanded_dir}"
          end

          sentinel_path = File.join(expanded_dir, ARTIFACT_SENTINEL_FILENAME)
          sentinel = load_valid_sentinel(sentinel_path)
          unless sentinel
            raise ArgumentError,
              "Refusing to destroy artifacts: missing or invalid #{ARTIFACT_SENTINEL_FILENAME} sentinel in #{expanded_dir}"
          end

          aggregates_path = File.join(expanded_dir, AGGREGATES_FILENAME)
          if File.exist?(aggregates_path) || File.symlink?(aggregates_path)
            unless valid_aggregates_file?(aggregates_path, expected_frozen_sha256: sentinel["frozen_sha256"])
              raise ArgumentError,
                "Refusing to destroy artifacts: invalid #{AGGREGATES_FILENAME} " \
                "(valid matching frozen_sha256 required) in #{expanded_dir}"
            end
          end

          cases_dir = File.join(expanded_dir, CASES_SUBDIR)
          deleted_paths = []

          if File.exist?(cases_dir) && !File.symlink?(cases_dir) && File.directory?(cases_dir)
            sentinel["case_artifact_files"].uniq.sort.each do |entry|
              entry_path = File.join(cases_dir, entry)
              next unless File.file?(entry_path) && !File.symlink?(entry_path)

              File.delete(entry_path)
              deleted_paths << entry_path
            end

            Dir.rmdir(cases_dir) if Dir.empty?(cases_dir)
          end

          {
            artifact_dir: expanded_dir,
            deleted_files_count: deleted_paths.size,
            deleted_paths: deleted_paths,
            aggregates_preserved: File.file?(aggregates_path) && !File.symlink?(aggregates_path)
          }
        end

        private

        def load_valid_sentinel(path)
          return nil unless File.file?(path) && !File.symlink?(path)

          raw = File.open(path, File::RDONLY | File::NOFOLLOW, encoding: Encoding::UTF_8) do |file|
            return nil unless file.stat.file?

            file.read
          end

          parsed = JSON.parse(raw)
          return nil unless parsed.is_a?(Hash)
          return nil unless parsed["artifact_format"] == "ai_grading_offline_eval_v1"
          return nil unless parsed["frozen_sha256"].is_a?(String) &&
            OfflineEvaluationManifest::SHA256_HEX_FORMAT.match?(parsed["frozen_sha256"])

          case_files = parsed["case_artifact_files"]
          return nil unless case_files.is_a?(Array)
          return nil unless case_files.all? { |entry| valid_case_artifact_filename?(entry) }

          parsed
        rescue JSON::ParserError, SystemCallError
          nil
        end

        def valid_case_artifact_filename?(entry)
          return false unless entry.is_a?(String) && entry.end_with?(".json")
          return false unless File.basename(entry) == entry

          case_id = entry.delete_suffix(".json")
          OfflineEvaluationManifest::CASE_ID_FORMAT.match?(case_id) && !case_id.include?("..")
        end

        def valid_aggregates_file?(path, expected_frozen_sha256: nil)
          return false unless File.file?(path) && !File.symlink?(path)

          raw = File.open(path, File::RDONLY | File::NOFOLLOW, encoding: Encoding::UTF_8) do |file|
            return false unless file.stat.file?

            file.read
          end

          parsed = JSON.parse(raw)
          return false unless parsed.is_a?(Hash)

          sha = parsed["frozen_sha256"]
          return false unless sha.is_a?(String) && OfflineEvaluationManifest::SHA256_HEX_FORMAT.match?(sha)
          return false if expected_frozen_sha256 && !ActiveSupport::SecurityUtils.secure_compare(sha, expected_frozen_sha256)

          true
        rescue JSON::ParserError, SystemCallError
          false
        end
      end

      def initialize(evaluation_config:, manifest: nil, manifest_path: nil, client: nil,
                     artifact_dir: nil, spend_ledger_path: nil, expected_manifest_sha256: nil,
                     dry_run: false, now: nil, price_schedule_version: Ai::Pricing::CURRENT_VERSION)
        enforce_non_production!
        @dry_run = dry_run == true
        @evaluation_config = validate_evaluation_config!(evaluation_config)
        @manifest = load_manifest!(manifest: manifest, manifest_path: manifest_path)
        @expected_manifest_sha256 = verify_expected_manifest_sha256!(expected_manifest_sha256)
        @price_schedule_version = price_schedule_version.to_s
        Ai::Pricing.schedule_for(version: @price_schedule_version, model_id: PromptBuilder::MODEL_ID)

        normalized_ledger_path = validate_spend_ledger_path!(spend_ledger_path)
        @artifact_dir = normalize_artifact_dir(artifact_dir)
        validate_artifact_dir_requirement!

        @spend_ledger, @prior_settled_microdollars, @prior_held_microdollars =
          initialize_spend_ledger!(normalized_ledger_path)
        @budget_counter = Ai::EvaluationBudgetCounter.new(
          allowance_microdollars: @evaluation_config.allowance_microdollars,
          prior_settled_microdollars: @prior_settled_microdollars,
          prior_held_microdollars: @prior_held_microdollars
        )
        @client = client || Ai::AnthropicClient.new
        @run_at = (now || Time.current).utc
        @run_spent_microdollars = 0
      end

      def call
        enforce_non_production!

        case_results = []
        @provider_calls = 0
        @run_spent_microdollars = 0
        budget_exhausted = false
        any_work_ran = false
        aggregates_written = false
        run_completed = false
        artifact_destroy_by = compute_artifact_destroy_by

        prepare_artifact_dir! if @artifact_dir

        begin
          @manifest.cases.each do |eval_case|
            any_work_ran = true
            outcome = evaluate_case(eval_case)

            if outcome[:budget_exhausted]
              budget_exhausted = true
              break
            end

            case_result = outcome[:case_result]
            case_results << case_result
            write_case_artifact!(case_result: case_result, artifact_destroy_by: artifact_destroy_by) if @artifact_dir
          end

          run_completed = !budget_exhausted && case_results.size == @manifest.cases.size

          aggregates = build_aggregates(
            case_results: case_results,
            provider_calls: @provider_calls,
            budget_exhausted: budget_exhausted,
            run_completed: run_completed,
            artifact_destroy_by: artifact_destroy_by
          )
          audit_checklist = build_audit_checklist(aggregates: aggregates)

          if @artifact_dir
            write_aggregates_artifact!(aggregates: aggregates, audit_checklist: audit_checklist)
            aggregates_written = true
          end

          Result.new(
            manifest_metadata: @manifest.metadata,
            aggregates: aggregates,
            audit_checklist: audit_checklist,
            case_results: case_results.freeze,
            artifact_dir: @artifact_dir
          )
        ensure
          if @artifact_dir && any_work_ran && !aggregates_written
            partial_aggregates = build_aggregates(
              case_results: case_results,
              provider_calls: @provider_calls,
              budget_exhausted: budget_exhausted,
              run_completed: false,
              artifact_destroy_by: artifact_destroy_by
            )
            partial_checklist = build_audit_checklist(aggregates: partial_aggregates)
            write_aggregates_artifact!(aggregates: partial_aggregates, audit_checklist: partial_checklist)
          end
        end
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

        prod_key = ENV["ANTHROPIC_API_KEY"].to_s
        if !prod_key.strip.empty? && (
          ActiveSupport::SecurityUtils.secure_compare(config.api_key, prod_key) ||
          ActiveSupport::SecurityUtils.secure_compare(config.api_key.strip, prod_key.strip)
        )
          raise ArgumentError,
            "Evaluation API key must not match production ANTHROPIC_API_KEY"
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

      def verify_expected_manifest_sha256!(raw_expected)
        expected = raw_expected.is_a?(String) ? raw_expected.strip : raw_expected
        expected = nil if expected.is_a?(String) && expected.empty?

        if expected.nil?
          if @manifest.set_kind == "confirmation"
            raise OfflineEvaluationManifest::ManifestError,
              "expected_manifest_sha256 is required for confirmation evaluation manifests"
          end

          return nil
        end

        unless expected.is_a?(String) && OfflineEvaluationManifest::SHA256_HEX_FORMAT.match?(expected)
          raise OfflineEvaluationManifest::ManifestError,
            "expected_manifest_sha256 must be a 64-character lowercase hex SHA-256 digest"
        end

        unless ActiveSupport::SecurityUtils.secure_compare(expected, @manifest.frozen_sha256)
          raise OfflineEvaluationManifest::ManifestError,
            "Manifest frozen_sha256 #{@manifest.frozen_sha256} does not match expected_manifest_sha256 #{expected}"
        end

        expected.freeze
      end

      def validate_spend_ledger_path!(raw_path)
        return nil if @dry_run

        normalized = raw_path.is_a?(String) || raw_path.is_a?(Pathname) ? raw_path.to_s.strip : nil
        normalized = nil if normalized && normalized.empty?

        if normalized.nil?
          raise ArgumentError, "spend_ledger_path is required for non-dry evaluation runs"
        end

        normalized
      end

      def validate_artifact_dir_requirement!
        return if @dry_run
        return unless @manifest.set_kind == "confirmation"
        return unless @artifact_dir.nil?

        raise ArgumentError, "artifact_dir is required for live confirmation evaluation runs"
      end

      def initialize_spend_ledger!(normalized_path)
        return [ nil, 0, 0 ] if @dry_run

        ledger = OfflineEvaluationSpendLedger.new(
          path: normalized_path,
          approval_reference: @evaluation_config.approval_reference,
          allowance_microdollars: @evaluation_config.allowance_microdollars
        )
        prior = ledger.summary
        [ ledger, prior[:settled_microdollars], prior[:held_microdollars] ]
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
            evidence: evidence,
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
          request_reference: self.class.opaque_request_reference(eval_case.case_id)
        )
        if prompt.error?
          return short_circuit_outcome(
            eval_case,
            status: "unavailable",
            safe_reason: prompt.error_code.to_s,
            evidence: evidence
          )
        end

        # 3b. Dry-run mode exports screened payload + prompt preview with 0 calls and 0 spend reservations.
        if @dry_run
          return {
            budget_exhausted: false,
            provider_called: false,
            case_result: build_case_result(
              eval_case: eval_case,
              status: "dry_run",
              safe_reason: "dry_run_no_provider_call",
              provider_called: false,
              zero_call_short_circuit: false,
              evidence: evidence,
              screened_payload: evidence.preview_payload,
              prompt_preview: build_prompt_preview(prompt)
            )
          }
        end

        # 4. Reserve worst-case cost atomically under the spend ledger's exclusive lock
        #    BEFORE any provider call, then synchronize the in-memory counter.
        worst_case = Ai::Pricing.worst_case_microdollars(
          feature_key: FEATURE_KEY,
          max_output_tokens: prompt.max_tokens,
          version: prompt.price_schedule_version,
          model_id: prompt.model_id
        )

        hold_token = SecureRandom.uuid
        begin
          @spend_ledger.record_reserve!(
            hold_token: hold_token,
            reserved_microdollars: worst_case,
            allowance_microdollars: @evaluation_config.allowance_microdollars,
            case_id: eval_case.case_id
          )
        rescue Ai::EvaluationBudgetExceededError
          sync_budget_counter_from_ledger!(refresh: false)
          return { budget_exhausted: true, provider_called: false, case_result: nil }
        end
        sync_budget_counter_from_ledger!(refresh: false)

        # 5. Local client preflight check (zero network calls) before dispatch.
        #    `@budget_counter` (backed by `@spend_ledger`) enforces the cumulative
        #    Phase 1 allowance across calls and runs. `per_call_counter` is an
        #    isolated single-call counter passed into `AnthropicClient` purely to
        #    satisfy its evaluation-mode contract without double-charging the
        #    cumulative `@budget_counter` for the same call.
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
            release_budget_hold!(hold_token: hold_token, case_id: eval_case.case_id)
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
          release_budget_hold!(hold_token: hold_token, case_id: eval_case.case_id)
          return { budget_exhausted: true, provider_called: false, case_result: nil }
        end

        @provider_calls += 1

        # 7. Settle actual usage (or release non-ambiguous / retain ambiguous hold) durably.
        cost_microdollars = settle_budget!(
          hold_token: hold_token,
          worst_case: worst_case,
          response: response,
          price_schedule_version: prompt.price_schedule_version,
          case_id: eval_case.case_id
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
              raw_response_text: response.content_text,
              usage: response.usage,
              cost_microdollars: cost_microdollars,
              provider_request_id: response.provider_request_id
            )
          }
        end

        # 8. Deterministic server-side evidence validation & grade derivation.
        raw_claims_count, raw_quotes_count = count_raw_model_output(response.content_text)
        validation = EvidenceValidator.call(
          raw_content: response.content_text,
          evidence_segments: evidence.evidence_segments,
          submission_type: eval_case.submission_type,
          config: config,
          criteria: criteria,
          grading_scale: eval_case.grading_scale
        )

        displayed_quotes_count, unmatched_displayed_quotes = audit_emitted_quotes(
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
            raw_response_text: response.content_text,
            raw_claims_count: raw_claims_count,
            raw_quotes_count: raw_quotes_count,
            displayed_claims_count: validation.validated_claims.size,
            displayed_quotes_count: displayed_quotes_count,
            validator_consistency_unmatched_displayed_quotes: unmatched_displayed_quotes,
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

      def release_budget_hold!(hold_token:, case_id:)
        @spend_ledger.record_release!(hold_token: hold_token, case_id: case_id)
        sync_budget_counter_from_ledger!(refresh: false)
      end

      def settle_budget!(hold_token:, worst_case:, response:, price_schedule_version:, case_id:)
        if response.ok? && response.usage
          actual = Ai::Pricing.calculate_microdollars(
            input_tokens: response.usage[:input_tokens],
            output_tokens: response.usage[:output_tokens],
            cache_write_tokens: response.usage.fetch(:cache_write_tokens, 0),
            cache_read_tokens: response.usage.fetch(:cache_read_tokens, 0),
            version: price_schedule_version,
            model_id: PromptBuilder::MODEL_ID
          )
          @spend_ledger.record_settle!(
            hold_token: hold_token,
            actual_microdollars: actual,
            case_id: case_id
          )
          sync_budget_counter_from_ledger!(refresh: false)
          @run_spent_microdollars += actual
          actual
        elsif !response.ambiguous?
          release_budget_hold!(hold_token: hold_token, case_id: case_id)
          0
        else
          # Ambiguous transport failure intentionally retains full worst-case hold.
          @spend_ledger.record_ambiguous_hold!(
            hold_token: hold_token,
            held_microdollars: worst_case,
            case_id: case_id
          )
          sync_budget_counter_from_ledger!(refresh: false)
          @run_spent_microdollars += worst_case
          worst_case
        end
      end

      def sync_budget_counter_from_ledger!(refresh: false)
        return unless @spend_ledger

        snap = refresh ? @spend_ledger.summary : (@spend_ledger.last_summary || @spend_ledger.summary)
        @budget_counter.sync!(
          settled_microdollars: snap[:settled_microdollars],
          held_microdollars: snap[:held_microdollars]
        )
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
            screened_payload: @dry_run ? evidence&.preview_payload : nil,
            block_reasons: block_reasons
          )
        }
      end

      def build_prompt_preview(prompt)
        {
          "request_reference" => prompt.request_reference,
          "model_id" => prompt.model_id,
          "prompt_version" => prompt.prompt_version,
          "teaching_guide_version" => prompt.teaching_guide_version,
          "max_tokens" => prompt.max_tokens,
          "estimated_input_tokens" => prompt.estimated_input_tokens,
          "serialized_bytesize" => prompt.serialized_bytesize,
          "system" => prompt.system,
          "messages" => prompt.messages
        }
      end

      def build_case_result(eval_case:, status:, safe_reason:, provider_called:, zero_call_short_circuit:,
                            evidence: nil, validation: nil, raw_response_text: nil,
                            raw_claims_count: 0, raw_quotes_count: 0,
                            displayed_claims_count: 0, displayed_quotes_count: 0,
                            validator_consistency_unmatched_displayed_quotes: 0,
                            usage: nil, cost_microdollars: 0, provider_request_id: nil,
                            block_reasons: [], screened_payload: nil, prompt_preview: nil)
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
          raw_response_text: raw_response_text,
          raw_claims_count: raw_claims_count,
          raw_quotes_count: raw_quotes_count,
          displayed_claims_count: displayed_claims_count,
          displayed_quotes_count: displayed_quotes_count,
          validator_consistency_unmatched_displayed_quotes: validator_consistency_unmatched_displayed_quotes,
          usage: usage,
          cost_microdollars: cost_microdollars,
          provider_request_id: provider_request_id,
          redaction_summary: evidence ? evidence.redaction_summary : {},
          screened_payload_digest: evidence&.screened_payload_digest,
          evidence_segments: evidence ? evidence.persisted_evidence_segments : [],
          block_reasons: Array(block_reasons),
          screened_payload: screened_payload,
          prompt_preview: prompt_preview
        )
      end

      def count_raw_model_output(raw_content)
        return [ 0, 0 ] unless raw_content.is_a?(String) && raw_content.valid_encoding?

        trimmed = raw_content.strip
        return [ 0, 0 ] if trimmed.empty?

        candidate = if (match = EvidenceValidator::FENCED_JSON_REGEX.match(trimmed))
          match[1].strip
        else
          trimmed
        end

        parsed = JSON.parse(candidate)
        return [ 0, 0 ] unless parsed.is_a?(Hash)

        raw_claims = 0
        raw_quotes = 0

        if parsed["criterion_ratings"].is_a?(Array)
          parsed["criterion_ratings"].each do |entry|
            next unless entry.is_a?(Hash) && entry["claims"].is_a?(Array)

            raw_claims += entry["claims"].size
            entry["claims"].each do |claim|
              next unless claim.is_a?(Hash) && claim["quotes"].is_a?(Array)

              raw_quotes += claim["quotes"].size
            end
          end
        end

        if parsed["draft_feedback_sentences"].is_a?(Array)
          parsed["draft_feedback_sentences"].each do |item|
            next unless item.is_a?(Hash) && item["quotes"].is_a?(Array)

            raw_quotes += item["quotes"].size
          end
        end

        [ raw_claims, raw_quotes ]
      rescue JSON::ParserError
        [ 0, 0 ]
      end

      # Independently checks validator consistency: every displayed quote emitted
      # in validated_claims/criterion_ratings must match the original server
      # evidence segment span without placeholders or elisions.
      def audit_emitted_quotes(validated_claims:, criterion_ratings:, evidence_segments:)
        segments_by_id = Array(evidence_segments).index_by { |seg| seg[:id].to_s }
        claim_quotes = Array(validated_claims).flat_map { |claim| Array(claim["quotes"]) }
        rating_quotes = Array(criterion_ratings).flat_map { |rating| Array(rating["quotes"]) }
        emitted_quotes = claim_quotes.any? ? claim_quotes : rating_quotes

        unmatched = 0
        emitted_quotes.each do |quote|
          unmatched += 1 unless quote_matches_original_segment?(quote, segments_by_id)
        end

        [ emitted_quotes.size, unmatched ]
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

      def build_aggregates(case_results:, provider_calls:, budget_exhausted:, run_completed:, artifact_destroy_by:)
        begin
          sync_budget_counter_from_ledger!(refresh: true)
        rescue OfflineEvaluationSpendLedger::LedgerError
          # Preserve the last synchronized snapshot if aggregate emission is running
          # inside ensure after a ledger failure.
        end

        budget_snap = @budget_counter.snapshot
        prior_total = @prior_settled_microdollars + @prior_held_microdollars
        total_spent = budget_snap[:settled_microdollars] + budget_snap[:held_microdollars]
        run_spent = @run_spent_microdollars
        completed = run_completed == true

        zero_call_short_circuits = case_results.count(&:zero_call_short_circuit)
        human_sufficient_cases = case_results.count(&:human_sufficient)
        sufficient_ready_cases = case_results.count { |r| r.human_sufficient && r.status == "ready" }
        sufficient_coverage_rate = if human_sufficient_cases.positive?
          (sufficient_ready_cases.to_f / human_sufficient_cases).round(6)
        else
          0.0
        end

        by_format = build_by_format(case_results: case_results)
        overall_denominator_met = human_sufficient_cases >= @manifest.min_sufficient_cases
        format_denominators_met = @manifest.min_sufficient_cases_by_format.all? do |format, min_required|
          by_format.dig(format, "human_sufficient_cases").to_i >= min_required
        end

        coverage_gate_passed = !@dry_run &&
          completed &&
          !budget_exhausted &&
          overall_denominator_met &&
          format_denominators_met &&
          human_sufficient_cases.positive? &&
          sufficient_coverage_rate >= @manifest.coverage_floor

        ready_with_gt = case_results.select { |r| r.human_sufficient && r.status == "ready" && r.ground_truth_grade.present? }
        exact_grade_matches = ready_with_gt.count(&:exact_grade_match)
        exact_grade_agreement_rate = if ready_with_gt.any?
          (exact_grade_matches.to_f / ready_with_gt.size).round(6)
        else
          0.0
        end

        agreement_by_scale = build_agreement_by_scale(case_results: case_results)
        letter_grade_weighted_kappa = compute_letter_grade_weighted_kappa(case_results: case_results)

        ground_truth_redo_cases = case_results.count { |r| r.ground_truth_grade == "R" }
        false_pass_results = case_results.select(&:false_pass)
        false_pass_count = false_pass_results.size
        false_pass_rate = if ground_truth_redo_cases.positive?
          (false_pass_count.to_f / ground_truth_redo_cases).round(6)
        else
          0.0
        end
        false_pass_cases = false_pass_results.map do |r|
          {
            "case_id" => r.case_id,
            "submission_type" => r.submission_type,
            "grading_scale" => r.grading_scale,
            "predicted_grade" => r.recommended_grade,
            "ground_truth_grade" => r.ground_truth_grade,
            "reason" => r.safe_reason || "redo_predicted_as_passing"
          }
        end

        abstentions = case_results.reject { |r| r.status == "ready" }
        abstentions_by_status = abstentions.map(&:status).tally.sort.to_h
        abstentions_by_reason = abstentions.map do |r|
          reason = r.safe_reason.to_s
          reason.empty? ? "unspecified" : reason
        end.tally.sort.to_h

        insufficient_count = case_results.count { |r| r.status == "insufficient_evidence" }
        some_evidence_unverified_count = case_results.count do |r|
          r.validation_outcome["some_evidence_unverified"] == true
        end
        dropped_fabricated_or_invalid_quote_cases = case_results.count do |r|
          r.validation_outcome["dropped_quote_count"].to_i.positive?
        end

        raw_claims_total = case_results.sum(&:raw_claims_count)
        raw_quotes_total = case_results.sum(&:raw_quotes_count)
        validator_dropped_quotes_total = case_results.sum { |r| r.validation_outcome["dropped_quote_count"].to_i }
        rejection_reason_counts = aggregate_rejection_reason_counts(case_results)
        displayed_claims_total = case_results.sum(&:displayed_claims_count)
        displayed_quotes_total = case_results.sum(&:displayed_quotes_count)
        validator_consistency_unmatched_displayed_quotes =
          case_results.sum(&:validator_consistency_unmatched_displayed_quotes)

        {
          "manifest_version" => @manifest.manifest_version,
          "program_phase" => @manifest.program_phase,
          "set_kind" => @manifest.set_kind,
          "frozen_at" => @manifest.frozen_at.utc.iso8601,
          "frozen_sha256" => @manifest.frozen_sha256,
          "expected_manifest_sha256_verified" => !@expected_manifest_sha256.nil?,
          "dry_run" => @dry_run,
          "run_completed" => completed,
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
          "prior_settled_microdollars" => @prior_settled_microdollars,
          "prior_held_microdollars" => @prior_held_microdollars,
          "prior_total_microdollars_spent" => prior_total,
          "run_microdollars_spent" => run_spent,
          "settled_microdollars" => budget_snap[:settled_microdollars],
          "held_microdollars" => budget_snap[:held_microdollars],
          "total_microdollars_spent" => total_spent,
          "remaining_microdollars" => budget_snap[:remaining_microdollars],
          "human_sufficient_cases" => human_sufficient_cases,
          "sufficient_ready_cases" => sufficient_ready_cases,
          "sufficient_coverage_rate" => sufficient_coverage_rate,
          "coverage_floor" => @manifest.coverage_floor,
          "min_sufficient_cases" => @manifest.min_sufficient_cases,
          "min_sufficient_cases_by_format" => @manifest.min_sufficient_cases_by_format,
          "overall_denominator_met" => overall_denominator_met,
          "format_denominators_met" => format_denominators_met,
          "by_format" => by_format,
          "coverage_gate_passed" => coverage_gate_passed,
          "exact_grade_agreement_count" => exact_grade_matches,
          "exact_grade_agreement_rate" => exact_grade_agreement_rate,
          "agreement_by_scale" => agreement_by_scale,
          "letter_grade_weighted_kappa" => letter_grade_weighted_kappa,
          "ground_truth_redo_cases" => ground_truth_redo_cases,
          "false_pass_count" => false_pass_count,
          "false_pass_rate" => false_pass_rate,
          "false_pass_cases" => false_pass_cases,
          "abstentions_by_status" => abstentions_by_status,
          "abstentions_by_reason" => abstentions_by_reason,
          "insufficient_count" => insufficient_count,
          "some_evidence_unverified_count" => some_evidence_unverified_count,
          "dropped_fabricated_or_invalid_quote_cases" => dropped_fabricated_or_invalid_quote_cases,
          "raw_claims_total" => raw_claims_total,
          "raw_quotes_total" => raw_quotes_total,
          "validator_dropped_quotes_total" => validator_dropped_quotes_total,
          "rejection_reason_counts" => rejection_reason_counts,
          "displayed_claims_total" => displayed_claims_total,
          "displayed_quotes_total" => displayed_quotes_total,
          "validator_consistency_unmatched_displayed_quotes" => validator_consistency_unmatched_displayed_quotes,
          "artifact_retention_days" => @manifest.artifact_retention_days,
          "artifact_destroy_by" => artifact_destroy_by
        }.freeze
      end

      def build_by_format(case_results:)
        formats = (case_results.map(&:submission_type) + @manifest.min_sufficient_cases_by_format.keys).uniq.sort
        formats.each_with_object({}) do |format, out|
          format_cases = case_results.select { |r| r.submission_type == format }
          sufficient = format_cases.count(&:human_sufficient)
          ready = format_cases.count { |r| r.human_sufficient && r.status == "ready" }
          rate = sufficient.positive? ? (ready.to_f / sufficient).round(6) : 0.0
          min_required = @manifest.min_sufficient_cases_by_format[format]
          denominator_met = min_required.nil? ? true : sufficient >= min_required

          out[format] = {
            "human_sufficient_cases" => sufficient,
            "sufficient_ready_cases" => ready,
            "sufficient_coverage_rate" => rate,
            "min_sufficient_cases" => min_required,
            "denominator_met" => denominator_met
          }
        end.freeze
      end

      def build_agreement_by_scale(case_results:)
        Curriculum::GRADING_SCALES.each_with_object({}) do |scale, out|
          scale_sufficient = case_results.select do |r|
            r.grading_scale == scale && r.human_sufficient && r.ground_truth_grade.present?
          end
          denom = scale_sufficient.size
          exact_matches = scale_sufficient.count(&:exact_grade_match)
          ready_count = scale_sufficient.count { |r| r.status == "ready" }

          out[scale] = {
            "exact_agreement_count" => exact_matches,
            "denominator" => denom,
            "ready_cases" => ready_count,
            "rate" => denom.positive? ? (exact_matches.to_f / denom).round(6) : nil
          }
        end.freeze
      end

      def compute_letter_grade_weighted_kappa(case_results:)
        pairs = case_results.filter_map do |r|
          next unless r.grading_scale == "letter_abc_redo" && r.human_sufficient && r.status == "ready"

          gt_score = LETTER_GRADE_SCORES[r.ground_truth_grade]
          pred_score = LETTER_GRADE_SCORES[r.recommended_grade]
          next if gt_score.nil? || pred_score.nil?

          [ gt_score, pred_score ]
        end

        n = pairs.size
        return nil if n.zero?

        k = LETTER_GRADE_SCORES.size
        max_diff_sq = ((k - 1)**2).to_f
        observed = Array.new(k) { Array.new(k, 0) }
        row_sums = Array.new(k, 0)
        col_sums = Array.new(k, 0)

        pairs.each do |gt_idx, pred_idx|
          observed[gt_idx][pred_idx] += 1
          row_sums[gt_idx] += 1
          col_sums[pred_idx] += 1
        end

        obs_weighted = 0.0
        exp_weighted = 0.0
        k.times do |i|
          k.times do |j|
            weight = ((i - j)**2) / max_diff_sq
            obs_weighted += weight * observed[i][j]
            exp_weighted += weight * (row_sums[i].to_f * col_sums[j].to_f / n)
          end
        end

        return nil if exp_weighted.zero?

        (1.0 - (obs_weighted / exp_weighted)).round(6)
      end

      def aggregate_rejection_reason_counts(case_results)
        counts = Hash.new(0)
        case_results.each do |r|
          per_case = r.validation_outcome["rejection_reason_counts"]
          if per_case.is_a?(Hash)
            per_case.each { |reason, count| counts[reason.to_s] += count.to_i }
          else
            Array(r.validation_outcome["rejection_reasons"]).each { |reason| counts[reason.to_s] += 1 }
          end
        end
        counts.sort.to_h
      end

      def build_audit_checklist(aggregates:)
        checklist = {
          "non_production_verified" => !Ai::AnthropicClient.production_environment?,
          "allowance_within_phase1_cap" => aggregates["allowance_microdollars"] <= MAX_PHASE1_ALLOWANCE_MICRODOLLARS,
          "manifest_frozen_sha256_verified" => true,
          "expected_manifest_sha256_verified" => aggregates["expected_manifest_sha256_verified"],
          "all_cases_deidentified_reviewed" => true,
          "budget_completed_without_exhaustion" => !aggregates["budget_exhausted"],
          "validator_consistency_zero_unmatched_displayed_quotes" =>
            aggregates["validator_consistency_unmatched_displayed_quotes"].zero?,
          "zero_false_passes" => aggregates["false_pass_count"].zero?,
          "coverage_gate_passed" => aggregates["coverage_gate_passed"],
          "artifact_retention_within_30_days" => aggregates["artifact_retention_days"] <= MAX_ARTIFACT_RETENTION_DAYS,
          "human_audit_zero_fabricated_raw_claims" => PENDING_HUMAN_AUDIT,
          "human_audit_zero_fabricated_displayed_claims" => PENDING_HUMAN_AUDIT,
          "human_audit_zero_invented_requirements" => PENDING_HUMAN_AUDIT
        }

        if @manifest.set_kind == "confirmation"
          checklist["human_helpfulness_audit"] = {
            "required" => true,
            "status" => "pending_human_review",
            "note" => "Human blind audit of per-case artifacts against the frozen helpfulness criteria is required before pilot enablement per #667."
          }.freeze
        end

        checklist.freeze
      end

      def prepare_artifact_dir!
        if @artifact_dir == "/" || @artifact_dir == File.expand_path("~")
          raise ArgumentError, "Refusing to write artifacts to unsafe directory: #{@artifact_dir}"
        end
        if File.symlink?(@artifact_dir)
          raise ArgumentError, "Refusing to use symlinked artifact_dir: #{@artifact_dir}"
        end
        if File.exist?(@artifact_dir) && !File.directory?(@artifact_dir)
          raise ArgumentError, "artifact_dir exists and is not a directory: #{@artifact_dir}"
        end

        sentinel_path = File.join(@artifact_dir, ARTIFACT_SENTINEL_FILENAME)
        aggregates_path = File.join(@artifact_dir, AGGREGATES_FILENAME)
        cases_dir = File.join(@artifact_dir, CASES_SUBDIR)

        [ sentinel_path, aggregates_path, cases_dir ].each do |path|
          if File.symlink?(path)
            raise ArgumentError, "Refusing to use symlinked artifact path: #{path}"
          end
        end

        if File.exist?(sentinel_path)
          raise ArgumentError,
            "Refusing to reuse populated artifact_dir (#{@artifact_dir}): #{ARTIFACT_SENTINEL_FILENAME} already exists"
        end
        if File.exist?(aggregates_path)
          raise ArgumentError,
            "Refusing to reuse populated artifact_dir (#{@artifact_dir}): #{AGGREGATES_FILENAME} already exists"
        end
        if File.exist?(cases_dir)
          unless File.directory?(cases_dir)
            raise ArgumentError, "Refusing to use non-directory cases path: #{cases_dir}"
          end
          Dir.children(cases_dir).each do |entry|
            entry_path = File.join(cases_dir, entry)
            if File.symlink?(entry_path)
              raise ArgumentError, "Refusing to use symlinked artifact path: #{entry_path}"
            end
          end
          unless Dir.empty?(cases_dir)
            raise ArgumentError,
              "Refusing to reuse populated artifact_dir (#{@artifact_dir}): #{CASES_SUBDIR}/ is not empty"
          end
        end

        FileUtils.mkdir_p(@artifact_dir, mode: DIR_MODE) unless File.exist?(@artifact_dir)
        if File.symlink?(@artifact_dir) || !File.directory?(@artifact_dir)
          raise ArgumentError, "Refusing to use symlinked or non-directory artifact_dir: #{@artifact_dir}"
        end
        File.chmod(DIR_MODE, @artifact_dir)

        Dir.mkdir(cases_dir, DIR_MODE) unless File.exist?(cases_dir)
        if File.symlink?(cases_dir) || !File.directory?(cases_dir)
          raise ArgumentError, "Refusing to use symlinked or non-directory cases path: #{cases_dir}"
        end
        File.chmod(DIR_MODE, cases_dir)

        case_artifact_files = @manifest.cases.map { |eval_case| "#{eval_case.case_id}.json" }.sort
        case_artifact_files.each do |filename|
          target_path = File.join(cases_dir, filename)
          if File.symlink?(target_path)
            raise ArgumentError, "Refusing to use symlinked case artifact path: #{target_path}"
          end
        end

        sentinel_payload = JSON.generate(
          "artifact_format" => "ai_grading_offline_eval_v1",
          "program_phase" => @manifest.program_phase,
          "set_kind" => @manifest.set_kind,
          "frozen_sha256" => @manifest.frozen_sha256,
          "created_at" => @run_at.utc.iso8601,
          "case_artifact_files" => case_artifact_files
        ) + "\n"
        write_atomic_private_file!(sentinel_path, sentinel_payload)
      end

      def write_case_artifact!(case_result:, artifact_destroy_by:)
        cases_dir = File.join(@artifact_dir, CASES_SUBDIR)
        if File.symlink?(@artifact_dir) || File.symlink?(cases_dir)
          raise ArgumentError, "Refusing to write case artifact through symlinked directory: #{cases_dir}"
        end

        case_path = File.join(cases_dir, "#{case_result.case_id}.json")
        payload = JSON.pretty_generate(case_result.to_audit_hash(artifact_destroy_by: artifact_destroy_by)) + "\n"
        write_exclusive_private_file!(case_path, payload)
      end

      def write_aggregates_artifact!(aggregates:, audit_checklist:)
        if File.symlink?(@artifact_dir)
          raise ArgumentError, "Refusing to write aggregates through symlinked directory: #{@artifact_dir}"
        end

        aggregates_payload = aggregates.merge("audit_checklist" => audit_checklist)
        aggregates_path = File.join(@artifact_dir, AGGREGATES_FILENAME)
        write_atomic_private_file!(aggregates_path, JSON.pretty_generate(aggregates_payload) + "\n")
      end

      def write_exclusive_private_file!(path, content)
        if File.symlink?(path) || File.symlink?(File.dirname(path))
          raise ArgumentError, "Refusing to follow symlinked artifact path: #{path}"
        end

        File.open(path, File::WRONLY | File::CREAT | File::EXCL | File::NOFOLLOW, FILE_MODE, encoding: Encoding::UTF_8) do |file|
          file.chmod(FILE_MODE)
          file.write(content)
          file.flush
          file.fsync
        end
      rescue Errno::ELOOP
        raise ArgumentError, "Refusing to follow symlinked artifact path: #{path}"
      rescue Errno::EEXIST
        raise ArgumentError, "Refusing to overwrite existing artifact path: #{path}"
      end

      def write_atomic_private_file!(path, content)
        parent_dir = File.dirname(path)
        if File.symlink?(path) || File.symlink?(parent_dir)
          raise ArgumentError, "Refusing to follow symlinked artifact path: #{path}"
        end

        tmp_path = File.join(parent_dir, ".#{File.basename(path)}.tmp.#{Process.pid}.#{SecureRandom.hex(8)}")
        begin
          File.open(tmp_path, File::WRONLY | File::CREAT | File::EXCL | File::NOFOLLOW, FILE_MODE, encoding: Encoding::UTF_8) do |file|
            file.chmod(FILE_MODE)
            file.write(content)
            file.flush
            file.fsync
          end

          if File.symlink?(path) || File.symlink?(parent_dir)
            raise ArgumentError, "Refusing to overwrite symlinked artifact path: #{path}"
          end

          File.rename(tmp_path, path)
        rescue StandardError
          File.unlink(tmp_path) if File.exist?(tmp_path) || File.symlink?(tmp_path)
          raise
        end
      end
    end
  end
end
