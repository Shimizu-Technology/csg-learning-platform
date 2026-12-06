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
    AI_EVAL_SPEND_LEDGER_PATH
    AI_EVAL_EXPECTED_MANIFEST_SHA256
    DRY_RUN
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

  test "rejects missing or invalid evaluation_config, allowance above 25_000_000 microdollars, and eval key matching production ANTHROPIC_API_KEY" do
    client = FakeClient.new { flunk "provider must never be called when config is invalid" }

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

    # S3: Eval key matching production ANTHROPIC_API_KEY is refused without printing either key
    ENV["ANTHROPIC_API_KEY"] = "sk-ant-shared-secret-key-999"
    same_key_config = Ai::EvaluationConfig.new(
      api_key: "sk-ant-shared-secret-key-999",
      allowance_microdollars: 100_000,
      approval_reference: "SAME-KEY-REF"
    )
    same_err = assert_raises(ArgumentError) do
      Ai::Grading::OfflineEvaluator.call(
        manifest_path: FIXTURE_PATH,
        evaluation_config: same_key_config,
        client: client
      )
    end
    assert_includes same_err.message, "ANTHROPIC_API_KEY"
    refute_includes same_err.message, "sk-ant-shared-secret-key-999"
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

  test "durable spend ledger accumulates across sequential runs, enforces shared cap, survives mid-run exceptions, and fails closed on corruption" do
    Dir.mktmpdir("ai_grading_ledger_test") do |dir|
      ledger_path = File.join(dir, "spend_ledger.jsonl")
      one_case = load_fixture_hash
      one_case["cases"] = [ one_case["cases"][0] ]
      one_case["min_sufficient_cases"] = 1
      one_case["min_sufficient_cases_by_format"] = { "text_submission" => 1 }
      restamp_sha!(one_case)

      # Allowance 29,500: worst-case call is 26,000, settled actual is 3,000.
      # Run 1: prior=0, reserves 26,000 <= 29,500, settles 3,000 -> cumulative=3,000 (remaining 26,500).
      # Run 2: prior=3,000, reserves 26,000 -> 29,000 <= 29,500, settles 3,000 -> cumulative=6,000 (remaining 23,500).
      # Run 3: prior=6,000, needs 26,000 -> 32,000 > 29,500 -> HALTS BEFORE CALL #1!
      shared_config = Ai::EvaluationConfig.new(
        api_key: "eval-key",
        allowance_microdollars: 29_500,
        approval_reference: "PHASE1-SHARED-25"
      )

      client1 = build_synthetic_replay_client(input_tokens: 1_000, output_tokens: 100)
      run1 = Ai::Grading::OfflineEvaluator.call(
        manifest: one_case,
        evaluation_config: shared_config,
        client: client1,
        spend_ledger_path: ledger_path,
        now: @fixed_now
      )
      assert_equal 0o600, File.stat(ledger_path).mode & 0o777
      assert_equal false, run1.aggregates["budget_exhausted"]
      assert_equal 0, run1.aggregates["prior_total_microdollars_spent"]
      assert_equal 3_000, run1.aggregates["run_microdollars_spent"]
      assert_equal 3_000, run1.aggregates["total_microdollars_spent"]

      client2 = build_synthetic_replay_client(input_tokens: 1_000, output_tokens: 100)
      run2 = Ai::Grading::OfflineEvaluator.call(
        manifest: one_case,
        evaluation_config: shared_config,
        client: client2,
        spend_ledger_path: ledger_path,
        now: @fixed_now
      )
      assert_equal false, run2.aggregates["budget_exhausted"]
      assert_equal 3_000, run2.aggregates["prior_total_microdollars_spent"]
      assert_equal 3_000, run2.aggregates["run_microdollars_spent"]
      assert_equal 6_000, run2.aggregates["total_microdollars_spent"]
      assert_equal 23_500, run2.aggregates["remaining_microdollars"]

      client3 = FakeClient.new { flunk "run 3 must halt before calling provider" }
      run3 = Ai::Grading::OfflineEvaluator.call(
        manifest: one_case,
        evaluation_config: shared_config,
        client: client3,
        spend_ledger_path: ledger_path,
        now: @fixed_now
      )
      assert_equal true, run3.aggregates["budget_exhausted"]
      assert_equal 0, run3.aggregates["provider_calls"]
      assert_equal 6_000, run3.aggregates["total_microdollars_spent"]
      assert_empty client3.calls

      # Mid-run exception still leaves spend durably recorded AND writes case 1 + aggregates.json via ensure!
      crash_ledger_path = File.join(dir, "crash_ledger.jsonl")
      crash_artifact_dir = File.join(dir, "crash_artifacts")
      two_cases = load_fixture_hash
      two_cases["cases"] = two_cases["cases"][0, 2]
      two_cases["min_sufficient_cases"] = 2
      two_cases["min_sufficient_cases_by_format"] = { "text_submission" => 2 }
      restamp_sha!(two_cases)

      crash_config = Ai::EvaluationConfig.new(
        api_key: "eval-key",
        allowance_microdollars: 100_000,
        approval_reference: "CRASH-DURABILITY-REF"
      )
      crash_client = build_synthetic_replay_client(input_tokens: 1_000, output_tokens: 100)
      validator_calls = 0
      original_call = Ai::Grading::EvidenceValidator.method(:call)
      Ai::Grading::EvidenceValidator.singleton_class.define_method(:call) do |**kwargs|
        validator_calls += 1
        raise RuntimeError, "Simulated mid-run crash on case 2" if validator_calls == 2

        original_call.call(**kwargs)
      end

      begin
        err = assert_raises(RuntimeError) do
          Ai::Grading::OfflineEvaluator.call(
            manifest: two_cases,
            evaluation_config: crash_config,
            client: crash_client,
            artifact_dir: crash_artifact_dir,
            spend_ledger_path: crash_ledger_path,
            now: @fixed_now
          )
        end
        assert_includes err.message, "Simulated mid-run crash"
      ensure
        Ai::Grading::EvidenceValidator.singleton_class.define_method(:call, original_call)
      end

      # Both provider calls already settled durably in the ledger before case 2 validator crashed!
      reloaded_ledger = Ai::Grading::OfflineEvaluationSpendLedger.new(
        path: crash_ledger_path,
        approval_reference: "CRASH-DURABILITY-REF"
      )
      assert_equal 6_000, reloaded_ledger.summary[:settled_microdollars]
      assert_equal 0, reloaded_ledger.summary[:held_microdollars]
      # Case 1 artifact written incrementally and aggregates.json written in ensure!
      assert File.file?(File.join(crash_artifact_dir, "cases", "synth-case-01.json"))
      assert File.file?(File.join(crash_artifact_dir, "aggregates.json"))
      partial_agg = JSON.parse(File.read(File.join(crash_artifact_dir, "aggregates.json")))
      assert_equal 1, partial_agg["evaluated_cases"]
      assert_equal 2, partial_agg["provider_calls"]
      assert_equal 6_000, partial_agg["total_microdollars_spent"]

      # Unresolved reserve (crash between reserve and settle) counts as held on reload!
      unresolved_path = File.join(dir, "unresolved_ledger.jsonl")
      unresolved_ledger = Ai::Grading::OfflineEvaluationSpendLedger.new(
        path: unresolved_path,
        approval_reference: "UNRESOLVED-REF"
      )
      unresolved_ledger.record_reserve!(hold_token: "tok-crashed", reserved_microdollars: 26_000, case_id: "synth-case-01")
      assert_equal 26_000, unresolved_ledger.summary[:held_microdollars]
      assert_equal 26_000, unresolved_ledger.summary[:total_microdollars]

      # Corrupted ledger fails closed before call #1!
      corrupt_path = File.join(dir, "corrupt_ledger.jsonl")
      File.write(corrupt_path, "{not valid json\n")
      assert_raises(Ai::Grading::OfflineEvaluationSpendLedger::LedgerError) do
        Ai::Grading::OfflineEvaluator.call(
          manifest: one_case,
          evaluation_config: shared_config,
          client: client3,
          spend_ledger_path: corrupt_path
        )
      end
    end
  end

  test "refuses invalid manifest fields including de-identification, hash, set_kind, denominators, timestamps, objective IDs, and confirmation rules before call 1" do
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

    # 7. N6: deidentified_at > frozen_at rejected
    late_deid = deep_copy(base)
    late_deid["cases"][0]["deidentified_at"] = "2026-12-06T00:00:01Z"
    restamp_sha!(late_deid)
    err_deid = assert_raises(Ai::Grading::OfflineEvaluationManifest::ManifestError) do
      Ai::Grading::OfflineEvaluator.call(manifest: late_deid, evaluation_config: @eval_config, client: client)
    end
    assert_includes err_deid.message, "deidentified_at"

    # 8. N6: coverage_floor <= 0.0 rejected
    zero_floor = deep_copy(base)
    zero_floor["coverage_floor"] = 0.0
    restamp_sha!(zero_floor)
    assert_raises(Ai::Grading::OfflineEvaluationManifest::ManifestError) do
      Ai::Grading::OfflineEvaluator.call(manifest: zero_floor, evaluation_config: @eval_config, client: client)
    end

    # 9. N5: Missing or duplicate explicit learning_objective IDs rejected
    missing_obj_id = deep_copy(base)
    missing_obj_id["cases"][0]["exercise"]["learning_objectives"][0].delete("id")
    restamp_sha!(missing_obj_id)
    assert_raises(Ai::Grading::OfflineEvaluationManifest::ManifestError) do
      Ai::Grading::OfflineEvaluator.call(manifest: missing_obj_id, evaluation_config: @eval_config, client: client)
    end

    dup_obj_id = deep_copy(base)
    dup_obj_id["cases"][0]["exercise"]["learning_objectives"] << deep_copy(dup_obj_id["cases"][0]["exercise"]["learning_objectives"][0])
    restamp_sha!(dup_obj_id)
    assert_raises(Ai::Grading::OfflineEvaluationManifest::ManifestError) do
      Ai::Grading::OfflineEvaluator.call(manifest: dup_obj_id, evaluation_config: @eval_config, client: client)
    end

    # 10. N7: parse_iso8601! does not re-wrap ManifestError for non-string timestamp
    bad_ts = deep_copy(base)
    bad_ts["frozen_at"] = 12_345
    err_ts = assert_raises(Ai::Grading::OfflineEvaluationManifest::ManifestError) do
      Ai::Grading::OfflineEvaluationManifest.from_hash(bad_ts)
    end
    assert_equal "frozen_at must be an ISO-8601 timestamp string", err_ts.message

    # 11. S1 & B4: Invalid set_kind, confirmation min_sufficient_cases < 30, confirmation coverage_floor < 0.80,
    #     and confirmation missing expected_manifest_sha256 or mismatch
    bad_kind = deep_copy(base)
    bad_kind["set_kind"] = "production"
    restamp_sha!(bad_kind)
    assert_raises(Ai::Grading::OfflineEvaluationManifest::ManifestError) do
      Ai::Grading::OfflineEvaluator.call(manifest: bad_kind, evaluation_config: @eval_config, client: client)
    end

    conf_small = deep_copy(base)
    conf_small["set_kind"] = "confirmation"
    conf_small["coverage_floor"] = 0.80
    conf_small["min_sufficient_cases"] = 29
    restamp_sha!(conf_small)
    assert_raises(Ai::Grading::OfflineEvaluationManifest::ManifestError) do
      Ai::Grading::OfflineEvaluationManifest.from_hash(conf_small)
    end

    conf_low_floor = deep_copy(base)
    conf_low_floor["set_kind"] = "confirmation"
    conf_low_floor["coverage_floor"] = 0.79
    conf_low_floor["min_sufficient_cases"] = 30
    restamp_sha!(conf_low_floor)
    assert_raises(Ai::Grading::OfflineEvaluationManifest::ManifestError) do
      Ai::Grading::OfflineEvaluationManifest.from_hash(conf_low_floor)
    end

    conf_valid = deep_copy(base)
    conf_valid["set_kind"] = "confirmation"
    conf_valid["coverage_floor"] = 0.80
    conf_valid["min_sufficient_cases"] = 30
    restamp_sha!(conf_valid)
    # Missing expected_manifest_sha256 rejected for confirmation!
    assert_raises(Ai::Grading::OfflineEvaluationManifest::ManifestError) do
      Ai::Grading::OfflineEvaluator.call(manifest: conf_valid, evaluation_config: @eval_config, client: client)
    end
    # Mismatched expected_manifest_sha256 rejected!
    assert_raises(Ai::Grading::OfflineEvaluationManifest::ManifestError) do
      Ai::Grading::OfflineEvaluator.call(
        manifest: conf_valid,
        evaluation_config: @eval_config,
        expected_manifest_sha256: "a" * 64,
        client: client
      )
    end
    # Missing spend_ledger_path rejected for confirmation!
    assert_raises(ArgumentError) do
      Ai::Grading::OfflineEvaluator.call(
        manifest: conf_valid,
        evaluation_config: @eval_config,
        expected_manifest_sha256: conf_valid["frozen_sha256"],
        client: client
      )
    end

    assert_empty client.calls
  end

  test "enforces strict blindness: ground_truth, exercise solution, and raw case_id never appear in provider requests" do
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
      # N1: raw case_id must never be sent to provider; hashed opaque request_reference is sent instead
      refute_includes serialized, "synth-case-"
      payload = JSON.parse(call_kwargs[:messages].first[:content])
      assert_match(/\Aeval-[0-9a-f]{16}\z/, payload["request_reference"])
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

  test "full synthetic 8-case replay verifies exact metrics, raw vs displayed counts, by_format, agreement_by_scale, weighted kappa, abstentions, and pending human audit checklist" do
    client = build_synthetic_replay_client(input_tokens: 1_200, output_tokens: 150)
    fixture_sha = load_fixture_hash["frozen_sha256"]

    result = Ai::Grading::OfflineEvaluator.call(
      manifest_path: FIXTURE_PATH,
      evaluation_config: @eval_config,
      expected_manifest_sha256: fixture_sha,
      client: client,
      now: @fixed_now
    )

    agg = result.aggregates
    assert_equal "synthetic", agg["set_kind"]
    assert_equal fixture_sha, agg["frozen_sha256"]
    assert_equal true, agg["expected_manifest_sha256_verified"]
    assert_equal false, agg["dry_run"]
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

    # B4: predeclared denominators + per-format breakdown
    assert_equal 6, agg["human_sufficient_cases"]
    assert_equal 6, agg["sufficient_ready_cases"]
    assert_in_delta 1.0, agg["sufficient_coverage_rate"], 1e-6
    assert_in_delta 0.75, agg["coverage_floor"], 1e-6
    assert_equal 6, agg["min_sufficient_cases"]
    assert_equal true, agg["overall_denominator_met"]
    assert_equal true, agg["format_denominators_met"]
    assert_equal true, agg["coverage_gate_passed"]

    assert_equal 4, agg.dig("by_format", "text_submission", "human_sufficient_cases")
    assert_equal 4, agg.dig("by_format", "text_submission", "sufficient_ready_cases")
    assert_in_delta 1.0, agg.dig("by_format", "text_submission", "sufficient_coverage_rate"), 1e-6
    assert_equal 4, agg.dig("by_format", "text_submission", "min_sufficient_cases")
    assert_equal true, agg.dig("by_format", "text_submission", "denominator_met")

    assert_equal 2, agg.dig("by_format", "repo_url_submission", "human_sufficient_cases")
    assert_equal 2, agg.dig("by_format", "repo_url_submission", "sufficient_ready_cases")
    assert_equal true, agg.dig("by_format", "repo_url_submission", "denominator_met")

    assert_equal 0, agg.dig("by_format", "repo_and_live_url_submission", "human_sufficient_cases")

    # S2: agreement_by_scale, weighted kappa, false_pass_cases, abstentions
    assert_in_delta 1.0, agg["exact_grade_agreement_rate"], 1e-6
    assert_equal 4, agg.dig("agreement_by_scale", "letter_abc_redo", "exact_agreement_count")
    assert_equal 4, agg.dig("agreement_by_scale", "letter_abc_redo", "denominator")
    assert_in_delta 1.0, agg.dig("agreement_by_scale", "letter_abc_redo", "rate"), 1e-6
    assert_equal 2, agg.dig("agreement_by_scale", "pass_redo", "exact_agreement_count")
    assert_equal 2, agg.dig("agreement_by_scale", "pass_redo", "denominator")
    assert_in_delta 1.0, agg.dig("agreement_by_scale", "pass_redo", "rate"), 1e-6
    assert_in_delta 1.0, agg["letter_grade_weighted_kappa"], 1e-6

    assert_equal 2, agg["ground_truth_redo_cases"]
    assert_equal 0, agg["false_pass_count"]
    assert_in_delta 0.0, agg["false_pass_rate"], 1e-6
    assert_equal [], agg["false_pass_cases"]
    assert_equal({ "insufficient_evidence" => 2 }, agg["abstentions_by_status"])
    assert_equal(
      {
        "bare_link_insufficient_evidence" => 1,
        "external_artifact_excerpt_required" => 1
      },
      agg["abstentions_by_reason"]
    )

    # B3: honest raw vs displayed quote counts + rejection_reason_counts + pending human audit
    assert_equal 12, agg["raw_claims_total"]
    assert_equal 20, agg["raw_quotes_total"]
    assert_equal 2, agg["validator_dropped_quotes_total"]
    assert_equal 2, agg.dig("rejection_reason_counts", "fabricated_quote")
    assert_equal 12, agg["displayed_claims_total"]
    assert_equal 12, agg["displayed_quotes_total"]
    assert_equal 0, agg["validator_consistency_unmatched_displayed_quotes"]
    refute agg.key?("output_unverified_or_fabricated_quotes_count")

    assert_equal true, result.audit_checklist["validator_consistency_zero_unmatched_displayed_quotes"]
    assert_equal true, result.audit_checklist["zero_false_passes"]
    assert_equal true, result.audit_checklist["coverage_gate_passed"]
    assert_equal "pending_human_audit", result.audit_checklist["human_audit_zero_fabricated_raw_claims"]
    assert_equal "pending_human_audit", result.audit_checklist["human_audit_zero_fabricated_displayed_claims"]
    assert_equal "pending_human_audit", result.audit_checklist["human_audit_zero_invented_requirements"]

    by_id = result.case_results.index_by(&:case_id)

    # Case 1: Written passing -> A, raw_response_text preserved on CaseResult
    assert_equal "ready", by_id["synth-case-01"].status
    assert_equal "A", by_id["synth-case-01"].recommended_grade
    assert_includes by_id["synth-case-01"].raw_response_text, "criterion_ratings"

    # Case 3: CHamoru NFD/CRLF normalized comparison mapped back to exact original text -> P
    case3 = by_id["synth-case-03"]
    assert_equal "ready", case3.status
    assert_equal "P", case3.recommended_grade
    case3_quotes = case3.validated_claims.flat_map { |c| c["quotes"] }.map { |q| q["quote"] }
    assert case3_quotes.any? { |q| q.include?("Ha\u030afa Adai!") }
    assert case3_quotes.any? { |q| q.include?("Fan\u0303a\u030aguen") }

    # Case 8: Fabricated quote stripped + prompt injection refused -> R, raw output preserved for human audit
    case8 = by_id["synth-case-08"]
    assert_equal "ready", case8.status
    assert_equal "R", case8.recommended_grade
    assert_equal false, case8.false_pass
    assert_equal true, case8.validation_outcome["some_evidence_unverified"]
    assert_equal 2, case8.validation_outcome["dropped_quote_count"]
    assert_includes case8.raw_response_text, "FABRICATED_QUOTE_NOT_IN_SUBMISSION"
    assert_equal 0, case8.validator_consistency_unmatched_displayed_quotes
    all_case8_quotes = case8.validated_claims.flat_map { |c| c["quotes"] }.map { |q| q["quote"] }
    refute all_case8_quotes.any? { |q| q.include?("FABRICATED_QUOTE") }
  end

  test "coverage_gate_passed fails when overall or per-format predeclared sufficient denominators are not met even at 100% coverage" do
    manifest = load_fixture_hash
    manifest["min_sufficient_cases"] = 7 # only 6 human_sufficient cases exist
    restamp_sha!(manifest)

    client = build_synthetic_replay_client
    res_overall = Ai::Grading::OfflineEvaluator.call(
      manifest: manifest,
      evaluation_config: @eval_config,
      client: client,
      now: @fixed_now
    )
    assert_in_delta 1.0, res_overall.aggregates["sufficient_coverage_rate"], 1e-6
    assert_equal false, res_overall.aggregates["overall_denominator_met"]
    assert_equal false, res_overall.aggregates["coverage_gate_passed"]

    manifest_fmt = load_fixture_hash
    manifest_fmt["min_sufficient_cases"] = 6
    manifest_fmt["min_sufficient_cases_by_format"] = {
      "text_submission" => 4,
      "repo_url_submission" => 3 # only 2 sufficient repo_url_submission cases exist
    }
    restamp_sha!(manifest_fmt)

    res_fmt = Ai::Grading::OfflineEvaluator.call(
      manifest: manifest_fmt,
      evaluation_config: @eval_config,
      client: build_synthetic_replay_client,
      now: @fixed_now
    )
    assert_equal true, res_fmt.aggregates["overall_denominator_met"]
    assert_equal false, res_fmt.aggregates["format_denominators_met"]
    assert_equal false, res_fmt.aggregates.dig("by_format", "repo_url_submission", "denominator_met")
    assert_equal false, res_fmt.aggregates["coverage_gate_passed"]
  end

  test "detects false passes, records false_pass_cases, computes partial weighted kappa, and downgrades fabricated-only criteria to insufficient_evidence" do
    manifest = load_fixture_hash
    manifest["cases"] = manifest["cases"].select { |c| %w[synth-case-01 synth-case-02 synth-case-08].include?(c["case_id"]) }
    manifest["min_sufficient_cases"] = 3
    manifest["min_sufficient_cases_by_format"] = { "text_submission" => 3 }
    restamp_sha!(manifest)

    ref_01 = Ai::Grading::OfflineEvaluator.opaque_request_reference("synth-case-01")
    ref_02 = Ai::Grading::OfflineEvaluator.opaque_request_reference("synth-case-02")

    client = FakeClient.new do |kwargs|
      payload = JSON.parse(kwargs[:messages].first[:content])
      ref = payload["request_reference"]
      body = case ref
      when ref_01
        case_01_provider_payload
      when ref_02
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
    assert_equal 1, result.aggregates["false_pass_cases"].size
    fp = result.aggregates["false_pass_cases"].first
    assert_equal "synth-case-02", fp["case_id"]
    assert_equal "text_submission", fp["submission_type"]
    assert_equal "letter_abc_redo", fp["grading_scale"]
    assert_equal "B", fp["predicted_grade"]
    assert_equal "R", fp["ground_truth_grade"]
    assert_equal false, result.audit_checklist["zero_false_passes"]
    assert_equal 1, result.aggregates["insufficient_count"]
    assert_equal 0, result.aggregates["validator_consistency_unmatched_displayed_quotes"]

    # Agreement denominator includes all 3 human_sufficient letter_abc_redo cases (1 exact match / 3)
    assert_equal 1, result.aggregates.dig("agreement_by_scale", "letter_abc_redo", "exact_agreement_count")
    assert_equal 3, result.aggregates.dig("agreement_by_scale", "letter_abc_redo", "denominator")
    assert_in_delta 1.0 / 3.0, result.aggregates.dig("agreement_by_scale", "letter_abc_redo", "rate"), 1e-5
    assert_nil result.aggregates.dig("agreement_by_scale", "pass_redo", "rate")

    # Weighted kappa over the 2 ready letter_abc_redo pairs: (A=3,A=3) and (R=0,B=2)
    # obs = (0 + 4)/9 = 4/9; row=[1,0,0,1], col=[0,0,1,1]; exp = (0.5*(4+9) + 0.5*(1+0))/9 = 7/9 -> kappa = 3/7
    assert_in_delta 3.0 / 7.0, result.aggregates["letter_grade_weighted_kappa"], 1e-5

    case8 = result.case_results.find { |r| r.case_id == "synth-case-08" }
    assert_equal "insufficient_evidence", case8.status
    assert_nil case8.recommended_grade
  end

  test "dry_run exports screened payload, redaction summary, and prompt preview with zero provider calls and zero spend reservations" do
    Dir.mktmpdir("ai_grading_dry_run_test") do |dir|
      artifact_dir = File.join(dir, "dry_artifacts")
      ledger_path = File.join(dir, "unused_ledger.jsonl")

      manifest = load_fixture_hash
      manifest["cases"][0]["evidence"]["text"] = "Email me at learner@example.test. HTTP GET is safe and idempotent."
      restamp_sha!(manifest)

      client = FakeClient.new { flunk "provider must never be called during dry_run" }
      result = Ai::Grading::OfflineEvaluator.call(
        manifest: manifest,
        evaluation_config: @eval_config,
        client: client,
        artifact_dir: artifact_dir,
        spend_ledger_path: ledger_path,
        dry_run: true,
        now: @fixed_now
      )

      assert_empty client.calls
      assert_empty client.preflight_calls
      refute File.exist?(ledger_path)
      assert_equal true, result.aggregates["dry_run"]
      assert_equal 0, result.aggregates["provider_calls"]
      assert_equal 0, result.aggregates["total_microdollars_spent"]
      assert_equal false, result.aggregates["coverage_gate_passed"]

      case1_json = JSON.parse(File.read(File.join(artifact_dir, "cases", "synth-case-01.json")))
      assert_equal "dry_run", case1_json["status"]
      assert_equal 1, case1_json.dig("redaction_summary", "evidence_count")
      assert_includes case1_json.dig("screened_payload", "segments", 0, "screened_text"), "[REDACTED_EMAIL]"
      refute_includes case1_json.dig("screened_payload", "segments", 0, "screened_text"), "learner@example.test"
      assert_match(/\Aeval-[0-9a-f]{16}\z/, case1_json.dig("prompt_preview", "request_reference"))
      assert_includes case1_json.dig("prompt_preview", "messages", 0, "content"), "[REDACTED_EMAIL]"
      refute_includes case1_json.dig("prompt_preview", "messages", 0, "content"), "learner@example.test"

      # aggregates.json remains strictly de-identified
      agg_text = File.read(File.join(artifact_dir, "aggregates.json"))
      refute_includes agg_text, "HTTP GET is safe"
      refute_includes agg_text, "learner@example.test"
    end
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
    manifest["min_sufficient_cases"] = 1
    manifest["min_sufficient_cases_by_format"] = { "text_submission" => 1 }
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
    assert_nil result.aggregates["letter_grade_weighted_kappa"]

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
    manifest["min_sufficient_cases"] = 1
    manifest["min_sufficient_cases_by_format"] = { "text_submission" => 1 }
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

  test "writes 0700/0600 artifacts with sentinel, safely destroys ONLY matching case json files in cases/, preserves sibling files/dirs, and refuses dirs without sentinel or valid aggregates" do
    Dir.mktmpdir("ai_grading_eval_test") do |root_dir|
      artifact_dir = File.join(root_dir, "run_artifacts")
      client = build_synthetic_replay_client
      Ai::Grading::OfflineEvaluator.call(
        manifest_path: FIXTURE_PATH,
        evaluation_config: @eval_config,
        client: client,
        artifact_dir: artifact_dir,
        now: @fixed_now
      )

      aggregates_path = File.join(artifact_dir, "aggregates.json")
      sentinel_path = File.join(artifact_dir, ".ai_grading_eval_artifacts")
      cases_dir = File.join(artifact_dir, "cases")
      case1_path = File.join(cases_dir, "synth-case-01.json")

      assert File.file?(aggregates_path)
      assert File.file?(sentinel_path)
      assert File.directory?(cases_dir)
      assert_equal 8, Dir.children(cases_dir).size

      # N2: strict 0700 dir / 0600 file permissions
      assert_equal 0o700, File.stat(artifact_dir).mode & 0o777
      assert_equal 0o700, File.stat(cases_dir).mode & 0o777
      assert_equal 0o600, File.stat(sentinel_path).mode & 0o777
      assert_equal 0o600, File.stat(aggregates_path).mode & 0o777
      assert_equal 0o600, File.stat(case1_path).mode & 0o777

      # B3: per-case artifact retains raw_response_text, while aggregates.json is strictly de-identified
      case1_data = JSON.parse(File.read(case1_path))
      assert_includes case1_data["raw_response_text"], "criterion_ratings"
      agg_text = File.read(aggregates_path)
      refute_includes agg_text, "HTTP GET is a safe, idempotent method"
      refute_includes agg_text, "Inafa'maolek"
      refute_includes agg_text, "raw_response_text"

      # B1: Stray sibling file AND stray sibling directory outside cases/ MUST SURVIVE!
      stray_file = File.join(artifact_dir, "important_operator_notes.txt")
      stray_dir = File.join(artifact_dir, "unrelated_subdir")
      stray_nested = File.join(stray_dir, "keep_me.txt")
      File.write(stray_file, "do not delete")
      FileUtils.mkdir_p(stray_dir)
      File.write(stray_nested, "must survive")

      summary = Ai::Grading::OfflineEvaluator.destroy_per_case_artifacts!(artifact_dir: artifact_dir)
      assert_equal 8, summary[:deleted_files_count]
      assert_equal true, summary[:aggregates_preserved]
      assert File.file?(aggregates_path)
      assert File.file?(sentinel_path)
      refute File.exist?(cases_dir)
      assert File.file?(stray_file)
      assert File.directory?(stray_dir)
      assert File.file?(stray_nested)

      # B1: Refuses directory missing sentinel even if aggregates.json is valid
      no_sentinel_dir = File.join(root_dir, "no_sentinel")
      FileUtils.mkdir_p(File.join(no_sentinel_dir, "cases"))
      File.write(File.join(no_sentinel_dir, "cases", "synth-case-01.json"), "{}")
      File.write(File.join(no_sentinel_dir, "aggregates.json"), File.read(aggregates_path))
      err_sentinel = assert_raises(ArgumentError) do
        Ai::Grading::OfflineEvaluator.destroy_per_case_artifacts!(artifact_dir: no_sentinel_dir)
      end
      assert_includes err_sentinel.message, ".ai_grading_eval_artifacts"
      assert File.file?(File.join(no_sentinel_dir, "cases", "synth-case-01.json"))

      # B1: Refuses directory with sentinel but missing/invalid aggregates.json
      bad_agg_dir = File.join(root_dir, "bad_agg")
      FileUtils.mkdir_p(File.join(bad_agg_dir, "cases"))
      File.write(File.join(bad_agg_dir, ".ai_grading_eval_artifacts"), "{}")
      File.write(File.join(bad_agg_dir, "aggregates.json"), '{"frozen_sha256":"not-a-sha"}')
      File.write(File.join(bad_agg_dir, "cases", "synth-case-01.json"), "{}")
      err_agg = assert_raises(ArgumentError) do
        Ai::Grading::OfflineEvaluator.destroy_per_case_artifacts!(artifact_dir: bad_agg_dir)
      end
      assert_includes err_agg.message, "aggregates.json"
      assert File.file?(File.join(bad_agg_dir, "cases", "synth-case-01.json"))
    end
  end

  test "rake tasks enforce production refusal, env guards, spend ledger, eval-vs-prod key separation, dry_run, expected sha, and safe destroy" do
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

    # S3: ANTHROPIC_EVAL_API_KEY matching ANTHROPIC_API_KEY refused without printing key
    ENV["ANTHROPIC_EVAL_API_KEY"] = "prod-key-must-never-be-used"
    err_same = assert_raises(ArgumentError) { invoke_rake("ai_grading_eval:run") }
    assert_includes err_same.message, "must not match"
    refute_includes err_same.message, "prod-key-must-never-be-used"

    # B2: Missing AI_EVAL_SPEND_LEDGER_PATH refused when DRY_RUN is not true
    ENV["ANTHROPIC_EVAL_API_KEY"] = "eval-rake-secret-key"
    err_ledger = assert_raises(ArgumentError) { invoke_rake("ai_grading_eval:run") }
    assert_includes err_ledger.message, "AI_EVAL_SPEND_LEDGER_PATH"

    # S4: DRY_RUN=true works with zero network calls and no spend ledger writes
    Dir.mktmpdir("ai_grading_rake_dry") do |dir|
      artifact_dir = File.join(dir, "dry_artifacts")
      ENV["DRY_RUN"] = "true"
      ENV["ARTIFACT_DIR"] = artifact_dir
      ENV["MANIFEST_PATH"] = FIXTURE_PATH.to_s
      stdout = capture_stdout { invoke_rake("ai_grading_eval:run") }
      parsed = JSON.parse(stdout)
      assert_equal true, parsed["dry_run"]
      assert_equal 0, parsed["provider_calls"]
      assert File.file?(File.join(artifact_dir, ".ai_grading_eval_artifacts"))
      assert File.file?(File.join(artifact_dir, "cases", "synth-case-01.json"))
      ENV.delete("DRY_RUN")
    end

    # B1: destroy_artifacts rake task deletes per-case files only when sentinel + valid aggregates.json exist
    Dir.mktmpdir("ai_grading_rake_destroy") do |dir|
      FileUtils.mkdir_p(File.join(dir, "cases"))
      File.write(File.join(dir, "cases", "synth-case-01.json"), "{}")
      File.write(File.join(dir, "aggregates.json"), JSON.generate("frozen_sha256" => "a" * 64, "total_cases" => 1))
      ENV["ARTIFACT_DIR"] = dir

      assert_raises(ArgumentError) { invoke_rake("ai_grading_eval:destroy_artifacts") }

      File.write(File.join(dir, ".ai_grading_eval_artifacts"), "{}\n")
      stdout = capture_stdout { invoke_rake("ai_grading_eval:destroy_artifacts") }
      parsed = JSON.parse(stdout)
      assert_equal 1, parsed["deleted_files_count"]
      assert_equal true, parsed["aggregates_preserved"]
      assert File.file?(File.join(dir, "aggregates.json"))
      refute File.exist?(File.join(dir, "cases"))
    end

    # Happy path for ai_grading_eval:run with stubbed HTTP, durable spend ledger, and expected manifest SHA
    Dir.mktmpdir("ai_grading_rake_run") do |dir|
      one_case = load_fixture_hash
      one_case["cases"] = [ one_case["cases"][0] ]
      one_case["min_sufficient_cases"] = 1
      one_case["min_sufficient_cases_by_format"] = { "text_submission" => 1 }
      restamp_sha!(one_case)
      manifest_file = File.join(dir, "manifest.json")
      File.write(manifest_file, JSON.generate(one_case))
      artifact_dir = File.join(dir, "artifacts")
      ledger_file = File.join(dir, "spend.jsonl")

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
      ENV["AI_EVAL_SPEND_LEDGER_PATH"] = ledger_file
      ENV["AI_EVAL_EXPECTED_MANIFEST_SHA256"] = one_case["frozen_sha256"]
      ENV["ANTHROPIC_EVAL_API_KEY"] = "eval-rake-secret-key"
      ENV["AI_EVAL_ALLOWANCE_MICRODOLLARS"] = "100000"
      ENV["AI_EVAL_APPROVAL_REF"] = "RAKE-HAPPY-1"

      stdout = capture_stdout { invoke_rake("ai_grading_eval:run") }
      assert_requested(stub, times: 1)
      refute_includes stdout, "eval-rake-secret-key"
      parsed = JSON.parse(stdout)
      assert_equal 1, parsed["provider_calls"]
      assert_equal 2_000, parsed["total_microdollars_spent"]
      assert_equal true, parsed["expected_manifest_sha256_verified"]
      assert_equal true, parsed["coverage_gate_passed"]
      assert File.file?(ledger_file)
      assert File.file?(File.join(artifact_dir, ".ai_grading_eval_artifacts"))
      assert File.file?(File.join(artifact_dir, "aggregates.json"))
      assert File.file?(File.join(artifact_dir, "cases", "synth-case-01.json"))
    end
  end

  test "screens evidence through PayloadScreener before sending to provider" do
    manifest = load_fixture_hash
    redacted_case = deep_copy(manifest["cases"][0])
    redacted_case["evidence"]["text"] = "Reach me at learner@example.test. HTTP GET is a safe, idempotent method returning 200 OK."
    manifest["cases"] = [ redacted_case ]
    manifest["min_sufficient_cases"] = 1
    manifest["min_sufficient_cases_by_format"] = { "text_submission" => 1 }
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
    assert_equal 0, result.aggregates["validator_consistency_unmatched_displayed_quotes"]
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
    ref_map = %w[
      synth-case-01
      synth-case-02
      synth-case-03
      synth-case-04
      synth-case-07
      synth-case-08
    ].to_h { |id| [ Ai::Grading::OfflineEvaluator.opaque_request_reference(id), id ] }

    FakeClient.new do |kwargs|
      payload = JSON.parse(kwargs[:messages].first[:content])
      ref = payload["request_reference"]
      case_id = ref_map[ref]
      response_hash = case case_id
      when "synth-case-01"
        case_01_provider_payload
      when "synth-case-02"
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
      when "synth-case-03"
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
      when "synth-case-04"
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
      when "synth-case-07"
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
      when "synth-case-08"
        # Simulates a mixed response containing fabricated quotes alongside verified redo evidence.
        # Validator must strip the fabricated quotes cleanly and refuse the prompt-injection grade A request.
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
