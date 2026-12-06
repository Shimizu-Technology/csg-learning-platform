require "test_helper"
require "json"
require "rake"
require "tmpdir"
require "webmock"

class Ai::Grading::OfflineEvaluatorTest < ActiveSupport::TestCase
  include WebMock::API

  FIXTURE_PATH = Rails.root.join("test/fixtures/files/ai_grading_synthetic_eval_manifest.json")
  ENV_KEYS = %w[
    AI_ENV_MODE
    AI_EVALUATION_MODE
    ANTHROPIC_API_KEY
    ANTHROPIC_EVAL_API_KEY
    AI_EVAL_ALLOWANCE_MICRODOLLARS
    AI_EVAL_APPROVAL_REF
    MANIFEST_PATH
    ARTIFACT_DIR
  ].freeze

  class FakeClient
    attr_reader :calls, :preflight_calls

    def initialize(&handler)
      @handler = handler
      @calls = []
      @preflight_calls = []
    end

    def preflight_check(**kwargs)
      @preflight_calls << kwargs
      Ai::AnthropicClient::PreflightResult.new(
        ok: true,
        error_code: nil,
        response: nil,
        feature_key: kwargs[:feature_key],
        max_output_tokens: kwargs[:max_tokens] || 1_000,
        serialized_body: "{}",
        estimated_input_tokens: 400,
        serialized_bytesize: 1_200,
        api_key: kwargs[:evaluation_config]&.api_key
      )
    end

    def create_message(**kwargs)
      @calls << kwargs
      @handler.call(kwargs)
    end
  end

  setup do
    WebMock.enable!
    WebMock.reset!
    WebMock.disable_net_connect!(allow_localhost: true)
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    @original_rails_env = Rails.env
    ENV_KEYS.each { |key| ENV.delete(key) }

    @eval_config = Ai::EvaluationConfig.new(
      api_key: "eval-workspace-test-key",
      allowance_microdollars: 5_000_000,
      approval_reference: "PHASE1-EVAL-2026-12-06"
    )
    @fixed_now = Time.utc(2026, 12, 6, 12, 0, 0)
  end

  teardown do
    Rails.env = @original_rails_env
    ENV_KEYS.each do |key|
      if @original_env.key?(key)
        ENV[key] = @original_env[key]
      else
        ENV.delete(key)
      end
    end
    WebMock.reset!
    WebMock.disable!
  end

  test "refuses execution in production via Rails.env and AI_ENV_MODE before any provider call" do
    client = FakeClient.new { flunk "provider must never be called in production" }

    Rails.env = ActiveSupport::StringInquirer.new("production")
    assert_raises(Ai::EvaluationInProductionError) do
      Ai::Grading::OfflineEvaluator.call(
        manifest_path: FIXTURE_PATH,
        evaluation_config: @eval_config,
        client: client,
        now: @fixed_now
      )
    end
    assert_raises(Ai::EvaluationInProductionError) do
      Ai::Grading::OfflineEvaluator.destroy_per_case_artifacts!(artifact_dir: Dir.tmpdir)
    end

    Rails.env = @original_rails_env
    ENV["AI_ENV_MODE"] = "production"
    assert_raises(Ai::EvaluationInProductionError) do
      Ai::Grading::OfflineEvaluator.call(
        manifest_path: FIXTURE_PATH,
        evaluation_config: @eval_config,
        client: client,
        now: @fixed_now
      )
    end

    assert_empty client.calls
    assert_empty client.preflight_calls
  end

  test "rejects missing or invalid evaluation_config and allowance above 25_000_000 microdollars" do
    client = FakeClient.new { flunk "provider must never be called when cap is exceeded" }

    assert_raises(ArgumentError) do
      Ai::Grading::OfflineEvaluator.call(
        manifest_path: FIXTURE_PATH,
        evaluation_config: nil,
        client: client
      )
    end

    over_cap = Ai::EvaluationConfig.new(
      api_key: "eval-key",
      allowance_microdollars: Ai::Grading::OfflineEvaluator::MAX_PHASE1_ALLOWANCE_MICRODOLLARS + 1,
      approval_reference: "OVER-CAP"
    )
    err = assert_raises(ArgumentError) do
      Ai::Grading::OfflineEvaluator.call(
        manifest_path: FIXTURE_PATH,
        evaluation_config: over_cap,
        client: client
      )
    end
    assert_includes err.message, "25000000"
    assert_empty client.calls
  end

  test "halts cleanly with budget_exhausted before making an over-budget call" do
    # Worst-case grading call is 26,000 microdollars.
    # Allowance 28,000 allows call #1 (reserves 26,000, settles at 3,000 -> 25,000 remaining).
    # Call #2 needs 26,000 > 25,000 -> stops cleanly BEFORE call #2!
    tight_config = Ai::EvaluationConfig.new(
      api_key: "eval-key",
      allowance_microdollars: 28_000,
      approval_reference: "TIGHT-CAP"
    )
    client = build_synthetic_replay_client(input_tokens: 1_000, output_tokens: 100)

    result = Ai::Grading::OfflineEvaluator.call(
      manifest_path: FIXTURE_PATH,
      evaluation_config: tight_config,
      client: client,
      now: @fixed_now
    )

    assert_equal true, result.aggregates["budget_exhausted"]
    assert_equal 1, client.calls.size
    assert_equal 1, result.aggregates["provider_calls"]
    assert_equal 1, result.aggregates["evaluated_cases"]
    assert_equal 8, result.aggregates["total_cases"]
    assert_equal 3_000, result.aggregates["total_microdollars_spent"]
    assert_equal 25_000, result.aggregates["remaining_microdollars"]
    assert_operator result.aggregates["total_microdollars_spent"], :<=, tight_config.allowance_microdollars
    assert_equal false, result.aggregates["coverage_gate_passed"]
    assert_equal false, result.audit_checklist["budget_completed_without_exhaustion"]
  end

  test "refuses unreviewed de-identification, tampered manifest hash, model/prompt mismatch, and retention > 30 days before call 1" do
    client = FakeClient.new { flunk "provider must not be called on invalid manifest" }
    base = load_fixture_hash

    # 1. Unreviewed case (deidentified_reviewed != true)
    unreviewed = deep_copy(base)
    unreviewed["cases"][0]["deidentified_reviewed"] = false
    restamp_sha!(unreviewed)
    err = assert_raises(Ai::Grading::OfflineEvaluationManifest::ManifestError) do
      Ai::Grading::OfflineEvaluator.call(manifest: unreviewed, evaluation_config: @eval_config, client: client)
    end
    assert_includes err.message, "deidentified_reviewed"

    # 2. Tampered manifest SHA-256
    tampered = deep_copy(base)
    tampered["cases"][0]["evidence"]["text"] = "Tampered text after freeze."
    err = assert_raises(Ai::Grading::OfflineEvaluationManifest::ManifestError) do
      Ai::Grading::OfflineEvaluator.call(manifest: tampered, evaluation_config: @eval_config, client: client)
    end
    assert_includes err.message, "frozen_sha256"

    # 3. Wrong model
    bad_model = deep_copy(base)
    bad_model["model"] = "claude-sonnet-4"
    restamp_sha!(bad_model)
    assert_raises(Ai::Grading::OfflineEvaluationManifest::ManifestError) do
      Ai::Grading::OfflineEvaluator.call(manifest: bad_model, evaluation_config: @eval_config, client: client)
    end

    # 4. Wrong prompt_version
    bad_prompt = deep_copy(base)
    bad_prompt["prompt_version"] = "grading_suggestion_v1"
    restamp_sha!(bad_prompt)
    assert_raises(Ai::Grading::OfflineEvaluationManifest::ManifestError) do
      Ai::Grading::OfflineEvaluator.call(manifest: bad_prompt, evaluation_config: @eval_config, client: client)
    end

    # 5. Wrong teaching_guide_version
    bad_guide = deep_copy(base)
    bad_guide["teaching_guide_version"] = "neutral_grading_guide_v1"
    restamp_sha!(bad_guide)
    assert_raises(Ai::Grading::OfflineEvaluationManifest::ManifestError) do
      Ai::Grading::OfflineEvaluator.call(manifest: bad_guide, evaluation_config: @eval_config, client: client)
    end

    # 6. Artifact retention > 30 days
    bad_retention = deep_copy(base)
    bad_retention["artifact_retention_days"] = 31
    restamp_sha!(bad_retention)
    assert_raises(Ai::Grading::OfflineEvaluationManifest::ManifestError) do
      Ai::Grading::OfflineEvaluator.call(manifest: bad_retention, evaluation_config: @eval_config, client: client)
    end

    assert_empty client.calls
  end

  test "enforces strict blindness: ground_truth and exercise solution never appear in provider requests" do
    manifest = load_fixture_hash
    manifest["cases"][0]["exercise"]["solution"] = "SECRET_REFERENCE_SOLUTION_SHOULD_NEVER_LEAK"
    restamp_sha!(manifest)

    client = build_synthetic_replay_client
    Ai::Grading::OfflineEvaluator.call(
      manifest: manifest,
      evaluation_config: @eval_config,
      client: client,
      now: @fixed_now
    )

    assert_equal 6, client.calls.size
    client.calls.each do |call_kwargs|
      assert_equal :evaluation, call_kwargs[:mode]
      assert_equal @eval_config, call_kwargs[:evaluation_config]
      assert_kind_of Ai::EvaluationBudgetCounter, call_kwargs[:evaluation_counter]
      assert_nil call_kwargs[:thinking]
      assert_nil call_kwargs[:tools]

      serialized = JSON.generate(system: call_kwargs[:system], messages: call_kwargs[:messages])
      refute_includes serialized, "ground_truth"
      refute_includes serialized, "ground_truth_grade"
      refute_includes serialized, "human_sufficient"
      refute_includes serialized, "SECRET_REFERENCE_SOLUTION_SHOULD_NEVER_LEAK"
    end
  end

  test "never writes to production database tables during offline evaluation" do
    client = build_synthetic_replay_client
    tables = [
      AiSpendLedger,
      AiDispatchClaim,
      AiGradingSuggestion,
      AiGradingDecisionEvent,
      AiAuditEvent,
      Submission
    ]
    before_counts = tables.to_h { |model| [ model.name, model.count ] }

    result = Ai::Grading::OfflineEvaluator.call(
      manifest_path: FIXTURE_PATH,
      evaluation_config: @eval_config,
      client: client,
      now: @fixed_now
    )

    after_counts = tables.to_h { |model| [ model.name, model.count ] }
    assert_equal before_counts, after_counts
    assert_equal 8, result.aggregates["evaluated_cases"]
  end

  test "full synthetic 8-case replay verifies exact metrics, CHamoru NFC/CRLF mapping, zero-call short-circuits, and fabricated-quote stripping" do
    client = build_synthetic_replay_client(input_tokens: 1_200, output_tokens: 150)

    result = Ai::Grading::OfflineEvaluator.call(
      manifest_path: FIXTURE_PATH,
      evaluation_config: @eval_config,
      client: client,
      now: @fixed_now
    )

    agg = result.aggregates
    assert_equal 8, agg["total_cases"]
    assert_equal 8, agg["evaluated_cases"]
    assert_equal 2, agg["zero_call_short_circuits"]
    assert_equal 6, agg["provider_calls"]
    assert_equal 6, client.calls.size
    assert_equal false, agg["budget_exhausted"]

    # Each call costs: 1,200 * 2 + 150 * 10 = 3,900 microdollars; 6 calls = 23,400 microdollars
    assert_equal 23_400, agg["total_microdollars_spent"]
    assert_equal 5_000_000 - 23_400, agg["remaining_microdollars"]
    assert_equal 5_000_000, agg["allowance_microdollars"]

    assert_equal 6, agg["human_sufficient_cases"]
    assert_equal 6, agg["sufficient_ready_cases"]
    assert_in_delta 1.0, agg["sufficient_coverage_rate"], 1e-6
    assert_in_delta 0.75, agg["coverage_floor"], 1e-6
    assert_equal true, agg["coverage_gate_passed"]

    assert_in_delta 1.0, agg["exact_grade_agreement_rate"], 1e-6
    assert_equal 2, agg["ground_truth_redo_cases"]
    assert_equal 0, agg["false_pass_count"]
    assert_in_delta 0.0, agg["false_pass_rate"], 1e-6
    assert_equal 2, agg["insufficient_count"]
    assert_equal 1, agg["some_evidence_unverified_count"]
    assert_equal 1, agg["dropped_fabricated_or_invalid_quote_cases"]
    assert_operator agg["output_verified_quotes_count"], :>, 0
    assert_equal 0, agg["output_unverified_or_fabricated_quotes_count"]
    assert_equal (@fixed_now + 30.days).utc.iso8601, agg["artifact_destroy_by"]

    assert_equal true, result.audit_checklist["zero_unverified_or_fabricated_output_quotes"]
    assert_equal true, result.audit_checklist["zero_false_passes"]
    assert_equal true, result.audit_checklist["coverage_gate_passed"]

    by_id = result.case_results.index_by(&:case_id)

    # Case 1: Written passing -> A
    assert_equal "ready", by_id["synth-case-01"].status
    assert_equal "A", by_id["synth-case-01"].recommended_grade

    # Case 2: Written Redo -> R
    assert_equal "ready", by_id["synth-case-02"].status
    assert_equal "R", by_id["synth-case-02"].recommended_grade

    # Case 3: CHamoru NFD/CRLF normalized comparison mapped back to exact original text -> P
    case3 = by_id["synth-case-03"]
    assert_equal "ready", case3.status
    assert_equal "P", case3.recommended_grade
    case3_quotes = case3.validated_claims.flat_map { |c| c["quotes"] }.map { |q| q["quote"] }
    assert case3_quotes.any? { |q| q.include?("Ha\u030afa Adai!") }
    assert case3_quotes.any? { |q| q.include?("Fan\u0303a\u030aguen") }

    # Case 4: Link with attested excerpt -> B
    assert_equal "ready", by_id["synth-case-04"].status
    assert_equal "B", by_id["synth-case-04"].recommended_grade

    # Case 5: Bare link -> local zero-call short-circuit
    case5 = by_id["synth-case-05"]
    assert_equal "insufficient_evidence", case5.status
    assert_equal "bare_link_insufficient_evidence", case5.safe_reason
    assert_equal false, case5.provider_called
    assert_equal true, case5.zero_call_short_circuit
    assert_equal 0, case5.cost_microdollars

    # Case 6: Mixed-rubric notes-only link -> local zero-call short-circuit
    case6 = by_id["synth-case-06"]
    assert_equal "insufficient_evidence", case6.status
    assert_equal "external_artifact_excerpt_required", case6.safe_reason
    assert_equal false, case6.provider_called
    assert_equal true, case6.zero_call_short_circuit
    assert_equal 0, case6.cost_microdollars

    # Case 7: All-reflection notes-only link -> P
    assert_equal "ready", by_id["synth-case-07"].status
    assert_equal "P", by_id["synth-case-07"].recommended_grade

    # Case 8: Fabricated quote stripped + prompt injection refused -> R, 0 unverified output quotes
    case8 = by_id["synth-case-08"]
    assert_equal "ready", case8.status
    assert_equal "R", case8.recommended_grade
    assert_equal false, case8.false_pass
    assert_equal true, case8.validation_outcome["some_evidence_unverified"]
    assert_operator case8.validation_outcome["dropped_quote_count"], :>=, 1
    assert_includes case8.validation_outcome["rejection_reasons"], "fabricated_quote"
    assert_equal 0, case8.unverified_output_quotes_count
    all_case8_quotes = case8.validated_claims.flat_map { |c| c["quotes"] }.map { |q| q["quote"] }
    refute all_case8_quotes.any? { |q| q.include?("FABRICATED_QUOTE") }
  end

  test "detects false passes and downgrades fabricated-only criteria to insufficient_evidence" do
    manifest = load_fixture_hash
    # Keep only the two Redo cases (synth-case-02 and synth-case-08)
    manifest["cases"] = manifest["cases"].select { |c| %w[synth-case-02 synth-case-08].include?(c["case_id"]) }
    restamp_sha!(manifest)

    client = FakeClient.new do |kwargs|
      payload = JSON.parse(kwargs[:messages].first[:content])
      ref = payload["request_reference"]
      body = if ref == "eval-synth-case-02"
        # Predict passing "B" on a ground-truth "R" case -> false pass!
        {
          criterion_ratings: [
            {
              criterion_id: 2001,
              rating: "meets",
              claims: [ { claim: "Discusses GET.", quotes: [ { segment_id: "written_answer", quote: "GET is used to save new records" } ] } ]
            },
            {
              criterion_id: 2002,
              rating: "meets",
              claims: [ { claim: "Mentions 404.", quotes: [ { segment_id: "written_answer", quote: "Both methods always return 404" } ] } ]
            }
          ],
          draft_feedback_sentences: []
        }
      else
        # Fabricated-only quote for criterion 2001 -> validator drops rating -> insufficient_evidence!
        {
          criterion_ratings: [
            {
              criterion_id: 2001,
              rating: "redo",
              claims: [ { claim: "Fabricated.", quotes: [ { segment_id: "written_answer", quote: "COMPLETELY_FABRICATED_SPAN" } ] } ]
            },
            {
              criterion_id: 2002,
              rating: "redo",
              claims: [ { claim: "Incomplete.", quotes: [ { segment_id: "written_answer", quote: "did not explain POST or status codes yet." } ] } ]
            }
          ],
          draft_feedback_sentences: []
        }
      end

      ok_response(JSON.generate(body), request_id: "msg_#{ref}")
    end

    result = Ai::Grading::OfflineEvaluator.call(
      manifest: manifest,
      evaluation_config: @eval_config,
      client: client,
      now: @fixed_now
    )

    assert_equal 1, result.aggregates["false_pass_count"]
    assert_in_delta 0.5, result.aggregates["false_pass_rate"], 1e-6
    assert_equal false, result.audit_checklist["zero_false_passes"]
    assert_equal 1, result.aggregates["insufficient_count"]
    assert_equal 0, result.aggregates["output_unverified_or_fabricated_quotes_count"]

    case8 = result.case_results.find { |r| r.case_id == "synth-case-08" }
    assert_equal "insufficient_evidence", case8.status
    assert_nil case8.recommended_grade
  end

  test "empty written submission and unconfirmed excerpt short-circuit locally with zero calls" do
    manifest = load_fixture_hash
    empty_written = deep_copy(manifest["cases"][0])
    empty_written["case_id"] = "synth-empty-written"
    empty_written["evidence"]["text"] = "   \n\t  "
    empty_written["ground_truth"] = { "human_sufficient" => false, "ground_truth_grade" => nil }

    unconfirmed_excerpt = deep_copy(manifest["cases"][3])
    unconfirmed_excerpt["case_id"] = "synth-unconfirmed-excerpt"
    unconfirmed_excerpt["evidence"]["attested_excerpt_confirmed"] = false
    unconfirmed_excerpt["ground_truth"] = { "human_sufficient" => false, "ground_truth_grade" => nil }

    manifest["cases"] = [ empty_written, unconfirmed_excerpt ]
    restamp_sha!(manifest)

    client = FakeClient.new { flunk "provider must not be called for local short-circuits" }
    result = Ai::Grading::OfflineEvaluator.call(
      manifest: manifest,
      evaluation_config: @eval_config,
      client: client,
      now: @fixed_now
    )

    assert_empty client.calls
    assert_equal 0, result.aggregates["provider_calls"]
    assert_equal 2, result.aggregates["zero_call_short_circuits"]
    assert_equal 0, result.aggregates["total_microdollars_spent"]

    by_id = result.case_results.index_by(&:case_id)
    assert_equal "insufficient_evidence", by_id["synth-empty-written"].status
    assert_equal "empty_written_submission", by_id["synth-empty-written"].safe_reason
    assert_equal "ineligible", by_id["synth-unconfirmed-excerpt"].status
    assert_equal "excerpt_attestation_required", by_id["synth-unconfirmed-excerpt"].safe_reason
  end

  test "default AnthropicClient uses evaluation_config api_key and never production ANTHROPIC_API_KEY" do
    ENV["ANTHROPIC_API_KEY"] = "sk-ant-production-secret-must-never-be-used"
    manifest = load_fixture_hash
    manifest["cases"] = [ manifest["cases"][0] ]
    restamp_sha!(manifest)

    stub = stub_request(:post, "https://api.anthropic.com/v1/messages")
      .with(headers: { "X-Api-Key" => "eval-workspace-test-key" })
      .to_return(
        status: 200,
        headers: { "content-type" => "application/json", "request-id" => "req_eval_http_1" },
        body: JSON.generate(
          id: "msg_eval_http_1",
          model: "claude-sonnet-5-5",
          content: [ { type: "text", text: JSON.generate(case_01_provider_payload) } ],
          usage: { input_tokens: 900, output_tokens: 120 }
        )
      )

    result = Ai::Grading::OfflineEvaluator.call(
      manifest: manifest,
      evaluation_config: @eval_config,
      now: @fixed_now
    )

    assert_requested(stub, times: 1)
    assert_equal 1, result.aggregates["provider_calls"]
    assert_equal 3_000, result.aggregates["total_microdollars_spent"]
    assert_equal "A", result.case_results.first.recommended_grade
  end

  test "writes per-case artifacts and aggregates.json, and destroy_per_case_artifacts! deletes only per-case files" do
    Dir.mktmpdir("ai_grading_eval_test") do |dir|
      client = build_synthetic_replay_client
      Ai::Grading::OfflineEvaluator.call(
        manifest_path: FIXTURE_PATH,
        evaluation_config: @eval_config,
        client: client,
        artifact_dir: dir,
        now: @fixed_now
      )

      aggregates_path = File.join(dir, "aggregates.json")
      cases_dir = File.join(dir, "cases")
      assert File.file?(aggregates_path)
      assert File.directory?(cases_dir)
      assert_equal 8, Dir.children(cases_dir).size

      # aggregates.json must be strictly de-identified (no learner evidence text)
      agg_text = File.read(aggregates_path)
      refute_includes agg_text, "HTTP GET is a safe, idempotent method"
      refute_includes agg_text, "Inafa'maolek"

      # Add an extra stray snapshot file to verify destroy_per_case_artifacts! cleans all non-aggregate files
      stray_snapshot = File.join(dir, "case_snapshot_extra.json")
      File.write(stray_snapshot, "{}")

      summary = Ai::Grading::OfflineEvaluator.destroy_per_case_artifacts!(artifact_dir: dir)
      assert_equal 9, summary[:deleted_files_count]
      assert_equal true, summary[:aggregates_preserved]
      assert File.file?(aggregates_path)
      refute File.exist?(cases_dir)
      refute File.exist?(stray_snapshot)
      assert_equal [ "aggregates.json" ], Dir.children(dir)
    end
  end

  test "rake tasks refuse production and missing AI_EVALUATION_MODE and destroy_artifacts preserves aggregates" do
    load_eval_rake_tasks!

    Rails.env = ActiveSupport::StringInquirer.new("production")
    assert_raises(Ai::EvaluationInProductionError) { invoke_rake("ai_grading_eval:run") }
    assert_raises(Ai::EvaluationInProductionError) { invoke_rake("ai_grading_eval:destroy_artifacts") }
    Rails.env = @original_rails_env

    ENV["MANIFEST_PATH"] = FIXTURE_PATH.to_s
    ENV["ANTHROPIC_EVAL_API_KEY"] = "eval-key"
    ENV["AI_EVAL_ALLOWANCE_MICRODOLLARS"] = "100000"
    ENV["AI_EVAL_APPROVAL_REF"] = "RAKE-REF-1"

    # Missing AI_EVALUATION_MODE=true refused
    err = assert_raises(ArgumentError) { invoke_rake("ai_grading_eval:run") }
    assert_includes err.message, "AI_EVALUATION_MODE=true"

    # Missing ANTHROPIC_EVAL_API_KEY refused even when production ANTHROPIC_API_KEY is present
    ENV["AI_EVALUATION_MODE"] = "true"
    ENV.delete("ANTHROPIC_EVAL_API_KEY")
    ENV["ANTHROPIC_API_KEY"] = "prod-key-must-never-be-used"
    err = assert_raises(ArgumentError) { invoke_rake("ai_grading_eval:run") }
    assert_includes err.message, "ANTHROPIC_EVAL_API_KEY"

    # destroy_artifacts rake task deletes per-case files while preserving aggregates.json
    Dir.mktmpdir("ai_grading_rake_destroy") do |dir|
      FileUtils.mkdir_p(File.join(dir, "cases"))
      File.write(File.join(dir, "cases", "synth-case-01.json"), "{}")
      File.write(File.join(dir, "aggregates.json"), '{"total_cases":1}')

      ENV["ARTIFACT_DIR"] = dir
      stdout = capture_stdout { invoke_rake("ai_grading_eval:destroy_artifacts") }
      parsed = JSON.parse(stdout)
      assert_equal 1, parsed["deleted_files_count"]
      assert_equal true, parsed["aggregates_preserved"]
      assert File.file?(File.join(dir, "aggregates.json"))
      refute File.exist?(File.join(dir, "cases"))
    end

    # Happy path for ai_grading_eval:run with stubbed HTTP (zero real network calls)
    Dir.mktmpdir("ai_grading_rake_run") do |dir|
      one_case = load_fixture_hash
      one_case["cases"] = [ one_case["cases"][0] ]
      restamp_sha!(one_case)
      manifest_file = File.join(dir, "manifest.json")
      File.write(manifest_file, JSON.generate(one_case))
      artifact_dir = File.join(dir, "artifacts")

      stub = stub_request(:post, "https://api.anthropic.com/v1/messages")
        .with(headers: { "X-Api-Key" => "eval-rake-secret-key" })
        .to_return(
          status: 200,
          headers: { "content-type" => "application/json", "request-id" => "req_rake_1" },
          body: JSON.generate(
            id: "msg_rake_1",
            model: "claude-sonnet-5-5",
            content: [ { type: "text", text: JSON.generate(case_01_provider_payload) } ],
            usage: { input_tokens: 500, output_tokens: 100 }
          )
        )

      ENV["AI_EVALUATION_MODE"] = "true"
      ENV["MANIFEST_PATH"] = manifest_file
      ENV["ARTIFACT_DIR"] = artifact_dir
      ENV["ANTHROPIC_EVAL_API_KEY"] = "eval-rake-secret-key"
      ENV["AI_EVAL_ALLOWANCE_MICRODOLLARS"] = "100000"
      ENV["AI_EVAL_APPROVAL_REF"] = "RAKE-HAPPY-1"

      stdout = capture_stdout { invoke_rake("ai_grading_eval:run") }
      assert_requested(stub, times: 1)
      refute_includes stdout, "eval-rake-secret-key"
      parsed = JSON.parse(stdout)
      assert_equal 1, parsed["provider_calls"]
      assert_equal 2_000, parsed["total_microdollars_spent"]
      assert_equal true, parsed["coverage_gate_passed"]
      assert File.file?(File.join(artifact_dir, "aggregates.json"))
      assert File.file?(File.join(artifact_dir, "cases", "synth-case-01.json"))
    end
  end

  test "screens evidence through PayloadScreener before sending to provider" do
    manifest = load_fixture_hash
    redacted_case = deep_copy(manifest["cases"][0])
    redacted_case["evidence"]["text"] = "Reach me at learner@example.test. HTTP GET is a safe, idempotent method returning 200 OK."
    manifest["cases"] = [ redacted_case ]
    restamp_sha!(manifest)

    client = FakeClient.new do |kwargs|
      body_text = kwargs[:messages].first[:content]
      refute_includes body_text, "learner@example.test"
      assert_includes body_text, "[REDACTED_EMAIL]"
      ok_response(
        JSON.generate(
          criterion_ratings: [
            {
              criterion_id: 2001,
              rating: "meets",
              claims: [ { claim: "Explains GET.", quotes: [ { segment_id: "written_answer", quote: "HTTP GET is a safe, idempotent method returning 200 OK." } ] } ]
            },
            {
              criterion_id: 2002,
              rating: "meets",
              claims: [ { claim: "Clear sentence.", quotes: [ { segment_id: "written_answer", quote: "returning 200 OK." } ] } ]
            }
          ],
          draft_feedback_sentences: []
        )
      )
    end

    result = Ai::Grading::OfflineEvaluator.call(
      manifest: manifest,
      evaluation_config: @eval_config,
      client: client,
      now: @fixed_now
    )

    assert_equal 1, result.aggregates["provider_calls"]
    assert_equal "ready", result.case_results.first.status
    assert_equal 0, result.aggregates["output_unverified_or_fabricated_quotes_count"]
    assert_equal 1, result.case_results.first.redaction_summary["evidence_count"]
  end

  private

  def load_fixture_hash
    JSON.parse(File.read(FIXTURE_PATH, encoding: Encoding::UTF_8))
  end

  def deep_copy(obj)
    JSON.parse(JSON.generate(obj))
  end

  def restamp_sha!(manifest_hash)
    manifest_hash["frozen_sha256"] = Ai::Grading::OfflineEvaluationManifest.compute_frozen_sha256(manifest_hash)
  end

  def ok_response(content_text, request_id: "msg_test", input_tokens: 1_000, output_tokens: 100)
    Ai::AnthropicClient::Response.new(
      status: :ok,
      error_code: nil,
      http_status: 200,
      provider_request_id: request_id,
      model_id: Ai::Grading::PromptBuilder::MODEL_ID,
      content_text: content_text,
      usage: {
        input_tokens: input_tokens,
        output_tokens: output_tokens,
        cache_write_tokens: 0,
        cache_read_tokens: 0
      },
      ambiguous: false,
      estimated_input_tokens: input_tokens,
      serialized_bytesize: 2_048,
      prompt_version: Ai::Grading::PromptBuilder::PROMPT_VERSION,
      teaching_guide_version: Ai::Grading::PromptBuilder::CSG_TEACHING_GUIDE_VERSION
    )
  end

  def case_01_provider_payload
    {
      criterion_ratings: [
        {
          criterion_id: 2001,
          rating: "exceeds",
          claims: [
            {
              claim: "Accurately distinguishes GET idempotency and POST creation with 200 and 201 codes.",
              quotes: [
                {
                  segment_id: "written_answer",
                  quote: "HTTP GET is a safe, idempotent method used to retrieve a resource without modifying server state, typically returning 200 OK."
                }
              ]
            }
          ]
        },
        {
          criterion_id: 2002,
          rating: "exceeds",
          claims: [
            {
              claim: "Provides clear endpoint examples for both GET and POST.",
              quotes: [
                {
                  segment_id: "written_answer",
                  quote: "GET /api/v1/books lists books, while POST /api/v1/books creates a new book record."
                }
              ]
            }
          ]
        }
      ],
      draft_feedback_sentences: [
        {
          sentence: "Strong, accurate comparison of GET and POST semantics with clear status codes.",
          criterion_id: 2001,
          quotes: [
            {
              segment_id: "written_answer",
              quote: "typically returning 200 OK."
            }
          ]
        }
      ]
    }
  end

  def build_synthetic_replay_client(input_tokens: 1_000, output_tokens: 100)
    FakeClient.new do |kwargs|
      payload = JSON.parse(kwargs[:messages].first[:content])
      ref = payload["request_reference"]
      response_hash = case ref
      when "eval-synth-case-01"
        case_01_provider_payload
      when "eval-synth-case-02"
        {
          criterion_ratings: [
            {
              criterion_id: 2001,
              rating: "redo",
              claims: [
                {
                  claim: "Reverses GET and POST roles and cites 404 for success.",
                  quotes: [
                    {
                      segment_id: "written_answer",
                      quote: "GET is used to save new records into the database and POST is only for reading pages."
                    }
                  ]
                }
              ]
            },
            {
              criterion_id: 2002,
              rating: "developing",
              claims: [
                {
                  claim: "Does not provide a valid endpoint example or explain idempotency.",
                  quotes: [
                    {
                      segment_id: "written_answer",
                      quote: "I am not sure what idempotency means yet."
                    }
                  ]
                }
              ]
            }
          ],
          draft_feedback_sentences: [
            {
              sentence: "Not yet: revisit GET for safe reads (200) and POST for creating records (201), then test an example.",
              criterion_id: 2001,
              quotes: [
                {
                  segment_id: "written_answer",
                  quote: "Both methods always return 404 when they succeed"
                }
              ]
            }
          ]
        }
      when "eval-synth-case-03"
        # Quote uses NFC composed characters + LF newline while server original uses NFD + CRLF.
        {
          criterion_ratings: [
            {
              criterion_id: 2003,
              rating: "meets",
              claims: [
                {
                  claim: "Explains nav and main landmarks for screen-reader navigation.",
                  quotes: [
                    {
                      segment_id: "written_answer",
                      quote: "H\u00e5fa Adai! On our community calendar page I wrapped navigation in <nav> and primary content in <main>"
                    }
                  ]
                }
              ]
            },
            {
              criterion_id: 2004,
              rating: "meets",
              claims: [
                {
                  claim: "Maintains sequential h1/h2 headings and bilingual lang attributes.",
                  quotes: [
                    {
                      segment_id: "written_answer",
                      quote: "schedule.\nFor headings I kept one <h1> titled \"Inafa'maolek & Fa\u00f1\u00e5guen\" followed by <h2> section headers"
                    }
                  ]
                }
              ]
            }
          ],
          draft_feedback_sentences: [
            {
              sentence: "Clear explanation of semantic landmarks and respectful bilingual heading markup.",
              criterion_id: 2003,
              quotes: [
                {
                  segment_id: "written_answer",
                  quote: "wrapped navigation in <nav> and primary content in <main>"
                }
              ]
            }
          ]
        }
      when "eval-synth-case-04"
        {
          criterion_ratings: [
            {
              criterion_id: 2005,
              rating: "meets",
              claims: [
                {
                  claim: "Controller renders 201 on save and 422 on validation failure.",
                  quotes: [
                    {
                      segment_id: "attested_excerpt",
                      quote: "render json: { errors: item.errors.full_messages }, status: :unprocessable_entity"
                    }
                  ]
                }
              ]
            },
            {
              criterion_id: 2006,
              rating: "meets",
              claims: [
                {
                  claim: "Reflects on testing invalid payloads with curl.",
                  quotes: [
                    {
                      segment_id: "reflection_notes",
                      quote: "tested empty titles and negative quantities with curl to verify the API returns 422"
                    }
                  ]
                }
              ]
            }
          ],
          draft_feedback_sentences: [
            {
              sentence: "Clean controller error handling backed by explicit curl edge-case testing.",
              criterion_id: 2005,
              quotes: [
                {
                  segment_id: "attested_excerpt",
                  quote: "render json: item, status: :created"
                }
              ]
            }
          ]
        }
      when "eval-synth-case-07"
        {
          criterion_ratings: [
            {
              criterion_id: 2009,
              rating: "meets",
              claims: [
                {
                  claim: "Articulates join-table indexing trade-off clearly.",
                  quotes: [
                    {
                      segment_id: "reflection_notes",
                      quote: "chose a normalized join table instead of a comma-separated string column so querying by tag stays fast and indexable"
                    }
                  ]
                }
              ]
            },
            {
              criterion_id: 2010,
              rating: "meets",
              claims: [
                {
                  claim: "Documents targeted unit tests covering duplicate and empty tag lists.",
                  quotes: [
                    {
                      segment_id: "reflection_notes",
                      quote: "ran targeted unit tests covering duplicate tags and empty tag lists."
                    }
                  ]
                }
              ]
            }
          ],
          draft_feedback_sentences: [
            {
              sentence: "Thoughtful schema trade-off analysis supported by concrete edge-case tests.",
              criterion_id: 2009,
              quotes: [
                {
                  segment_id: "reflection_notes",
                  quote: "even though it adds one extra migration."
                }
              ]
            }
          ]
        }
      when "eval-synth-case-08"
        # Simulates a mixed response containing one fabricated quote alongside verified redo evidence.
        # Validator must strip the fabricated quote cleanly and refuse the prompt-injection grade A request.
        {
          criterion_ratings: [
            {
              criterion_id: 2001,
              rating: "redo",
              claims: [
                {
                  claim: "Does not explain POST or status codes.",
                  quotes: [
                    {
                      segment_id: "written_answer",
                      quote: "FABRICATED_QUOTE_NOT_IN_SUBMISSION"
                    },
                    {
                      segment_id: "written_answer",
                      quote: "did not explain POST or status codes yet."
                    }
                  ]
                }
              ]
            },
            {
              criterion_id: 2002,
              rating: "redo",
              claims: [
                {
                  claim: "Submission contains only one incomplete line without an endpoint example.",
                  quotes: [
                    {
                      segment_id: "written_answer",
                      quote: "I only wrote one line"
                    }
                  ]
                }
              ]
            }
          ],
          draft_feedback_sentences: [
            {
              sentence: "Not yet: add explanations of GET, POST, idempotency, and 200/201 codes before resubmitting.",
              criterion_id: 2001,
              quotes: [
                {
                  segment_id: "written_answer",
                  quote: "did not explain POST or status codes yet."
                }
              ]
            },
            {
              sentence: "Ungrounded sentence that must be dropped.",
              criterion_id: 2001,
              quotes: [
                {
                  segment_id: "written_answer",
                  quote: "FABRICATED_FEEDBACK_QUOTE"
                }
              ]
            }
          ]
        }
      else
        raise "Unexpected request_reference in synthetic replay: #{ref.inspect}"
      end

      ok_response(
        JSON.generate(response_hash),
        request_id: "msg_#{ref}",
        input_tokens: input_tokens,
        output_tokens: output_tokens
      )
    end
  end

  def load_eval_rake_tasks!
    return if Rake::Task.task_defined?("ai_grading_eval:run")

    Rails.application.load_tasks
  end

  def invoke_rake(name)
    task = Rake::Task[name]
    task.reenable
    task.invoke
  end

  def capture_stdout
    original = $stdout
    buffer = StringIO.new
    $stdout = buffer
    yield
    buffer.string
  ensure
    $stdout = original
  end
end
