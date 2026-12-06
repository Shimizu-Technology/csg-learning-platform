require "test_helper"
require "webmock"

class Ai::AnthropicClientTest < ActiveSupport::TestCase
  include WebMock::API

  setup do
    WebMock.enable!
    WebMock.reset!
    WebMock.disable_net_connect!(allow_localhost: true)
    @saved_env = {}
    %w[AI_ENV_MODE AI_EVALUATION_MODE ANTHROPIC_EVAL_API_KEY ANTHROPIC_API_KEY AI_PROVIDER_TIMEOUT_SECONDS].each do |key|
      @saved_env[key] = ENV[key]
      ENV.delete(key)
    end
  end

  teardown do
    @saved_env.each do |key, value|
      if value.nil?
        ENV.delete(key)
      else
        ENV[key] = value
      end
    end
    WebMock.reset!
    WebMock.disable!
  end

  test "dispatches pinned claude-sonnet-5-5 with versions and zero sensitive logging" do
    stub = stub_request(:post, "https://api.anthropic.com/v1/messages")
      .with do |req|
        body = JSON.parse(req.body)
        req.headers["X-Api-Key"] == "test-prod-key" &&
          req.headers["Anthropic-Version"] == "2023-06-01" &&
          body["model"] == "claude-sonnet-5-5" &&
          body["max_tokens"] == 500 &&
          !body.key?("thinking") &&
          !body.key?("tools")
      end
      .to_return(
        status: 200,
        headers: { "content-type" => "application/json", "request-id" => "req_abc123" },
        body: JSON.generate(
          id: "msg_001",
          model: "claude-sonnet-5-5",
          content: [ { type: "text", text: "SENSITIVE_RESPONSE_DRAFT_XYZ" } ],
          usage: {
            input_tokens: 120,
            output_tokens: 45,
            cache_creation_input_tokens: 0,
            cache_read_input_tokens: 0
          }
        )
      )

    log_io = StringIO.new
    original_logger = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(log_io)

    client = Ai::AnthropicClient.new(api_key: "test-prod-key")
    response = client.create_message(
      feature_key: "grading",
      system: "SENSITIVE_SYSTEM_PROMPT_SECRET",
      messages: [ { role: "user", content: "SENSITIVE_STUDENT_SUBMISSION_CONTENT" } ],
      max_tokens: 500,
      prompt_version: "grading_v1",
      teaching_guide_version: "csg_guide_v1"
    )

    assert_requested(stub, times: 1)
    assert response.ok?
    assert_equal "req_abc123", response.provider_request_id
    assert_equal "SENSITIVE_RESPONSE_DRAFT_XYZ", response.content_text
    assert_equal({ input_tokens: 120, output_tokens: 45, cache_write_tokens: 0, cache_read_tokens: 0 }, response.usage)
    assert_equal "grading_v1", response.prompt_version
    assert_equal "csg_guide_v1", response.teaching_guide_version

    logs = log_io.string
    assert_includes logs, "feature=grading"
    assert_includes logs, "prompt_version=grading_v1"
    assert_includes logs, "guide_version=csg_guide_v1"
    refute_includes logs, "SENSITIVE_SYSTEM_PROMPT_SECRET"
    refute_includes logs, "SENSITIVE_STUDENT_SUBMISSION_CONTENT"
    refute_includes logs, "SENSITIVE_RESPONSE_DRAFT_XYZ"
  ensure
    Rails.logger = original_logger if original_logger
  end

  test "enforces serialized-body input and output bounds for ASCII and multi-byte CHamoru diacritics before HTTP" do
    client = Ai::AnthropicClient.new(api_key: "test-prod-key")

    # ASCII payload exceeding grading 8,000-token ceiling
    large_ascii = "word " * 4_500 # 22,500 bytes => > 8,000 upper-bound tokens
    ascii_resp = client.create_message(
      feature_key: "grading",
      messages: [ { role: "user", content: large_ascii } ],
      prompt_version: "grading_v1"
    )
    assert ascii_resp.error?
    assert_equal :input_bound_exceeded, ascii_resp.error_code
    assert_not ascii_resp.ambiguous?
    assert_not_requested(:post, "https://api.anthropic.com/v1/messages")

    # Multi-byte CHamoru diacritics (composed & decomposed) counted conservatively by UTF-8 byte
    # 3,000 chars of "åñʼ" (each 2 bytes UTF-8) = 6,000 chars / 12,000+ non-ASCII bytes => > 8,000 tokens
    chamoru_payload = ("Håfa ådai ñåʼ " + "a\u030A") * 850
    chamoru_resp = client.create_message(
      feature_key: "grading",
      messages: [ { role: "user", content: chamoru_payload } ],
      prompt_version: "grading_v1"
    )
    assert chamoru_resp.error?
    assert_equal :input_bound_exceeded, chamoru_resp.error_code
    assert_not_requested(:post, "https://api.anthropic.com/v1/messages")

    # Output token ceiling: grading max 1,000, study_helper max 700
    grading_out = client.create_message(
      feature_key: "grading",
      messages: [ { role: "user", content: "ok" } ],
      max_tokens: 1_001,
      prompt_version: "grading_v1"
    )
    assert_equal :output_bound_exceeded, grading_out.error_code

    helper_out = client.create_message(
      feature_key: "study_helper",
      messages: [ { role: "user", content: "ok" } ],
      max_tokens: 701,
      prompt_version: "helper_v1"
    )
    assert_equal :output_bound_exceeded, helper_out.error_code
    assert_not_requested(:post, "https://api.anthropic.com/v1/messages")
  end

  test "forbids model fallback, extended thinking, and tools" do
    client = Ai::AnthropicClient.new(api_key: "test-prod-key")

    assert_raises(ArgumentError) do
      client.create_message(
        feature_key: "grading",
        messages: [ { role: "user", content: "hi" } ],
        prompt_version: "v1",
        model_id: "claude-opus-4"
      )
    end
    assert_raises(ArgumentError) do
      client.create_message(
        feature_key: "grading",
        messages: [ { role: "user", content: "hi" } ],
        prompt_version: "v1",
        thinking: { type: "enabled" }
      )
    end
    assert_raises(ArgumentError) do
      client.create_message(
        feature_key: "grading",
        messages: [ { role: "user", content: "hi" } ],
        prompt_version: "v1",
        tools: [ { name: "search" } ]
      )
    end
    assert_not_requested(:post, "https://api.anthropic.com/v1/messages")
  end

  test "enforces zero automatic retries and marks timeouts as ambiguous" do
    assert_equal 25.0, Ai::AnthropicClient.provider_timeout_seconds

    ENV["AI_PROVIDER_TIMEOUT_SECONDS"] = "18"
    assert_equal 18.0, Ai::AnthropicClient.provider_timeout_seconds

    timeout_stub = stub_request(:post, "https://api.anthropic.com/v1/messages").to_timeout
    client = Ai::AnthropicClient.new(api_key: "test-prod-key", timeout_seconds: 5)
    resp = client.create_message(
      feature_key: "grading",
      messages: [ { role: "user", content: "check timeout" } ],
      prompt_version: "grading_v1"
    )

    assert_requested(timeout_stub, times: 1)
    assert resp.error?
    assert_equal :timeout, resp.error_code
    assert resp.ambiguous?

    WebMock.reset!
    server_err_stub = stub_request(:post, "https://api.anthropic.com/v1/messages").to_return(status: 503, body: "{}")
    resp_503 = client.create_message(
      feature_key: "grading",
      messages: [ { role: "user", content: "check no retry" } ],
      prompt_version: "grading_v1"
    )
    assert_requested(server_err_stub, times: 1)
    assert_equal :provider_error, resp_503.error_code
    assert resp_503.ambiguous?
  end

  test "hard-refuses evaluation mode, env, and credentials in production before any network call" do
    ENV["AI_ENV_MODE"] = "production"
    client = Ai::AnthropicClient.new(api_key: "test-prod-key")
    eval_config = Ai::EvaluationConfig.new(
      api_key: "eval-key",
      allowance_microdollars: 100_000,
      approval_reference: "EVAL-APPROVAL-1"
    )
    eval_counter = Ai::EvaluationBudgetCounter.new(allowance_microdollars: 100_000)

    # 1. Explicit mode: :evaluation in production
    assert_raises(Ai::EvaluationInProductionError) do
      client.create_message(
        feature_key: "grading",
        messages: [ { role: "user", content: "hi" } ],
        prompt_version: "v1",
        mode: :evaluation,
        evaluation_config: eval_config,
        evaluation_counter: eval_counter
      )
    end

    # 2. AI_EVALUATION_MODE env var set in production (even on production mode call)
    ENV["AI_EVALUATION_MODE"] = "true"
    assert_raises(Ai::EvaluationInProductionError) do
      client.create_message(
        feature_key: "grading",
        messages: [ { role: "user", content: "hi" } ],
        prompt_version: "v1"
      )
    end
    ENV.delete("AI_EVALUATION_MODE")

    # 3. ANTHROPIC_EVAL_API_KEY present in production
    ENV["ANTHROPIC_EVAL_API_KEY"] = "sk-ant-eval-secret"
    assert_raises(Ai::EvaluationInProductionError) do
      client.create_message(
        feature_key: "grading",
        messages: [ { role: "user", content: "hi" } ],
        prompt_version: "v1"
      )
    end
    ENV.delete("ANTHROPIC_EVAL_API_KEY")
    ENV.delete("AI_ENV_MODE")

    # 4. Rails.env.production? also refuses mode: :evaluation even without AI_ENV_MODE
    original_env = Rails.env
    Rails.env = ActiveSupport::StringInquirer.new("production")
    assert_raises(Ai::EvaluationInProductionError) do
      client.create_message(
        feature_key: "grading",
        messages: [ { role: "user", content: "hi" } ],
        prompt_version: "v1",
        mode: :evaluation,
        evaluation_config: eval_config,
        evaluation_counter: eval_counter
      )
    end

    assert_not_requested(:post, "https://api.anthropic.com/v1/messages")
  ensure
    Rails.env = original_env if original_env
  end

  test "non-production evaluation mode enforces isolated EvaluationBudgetCounter and never touches ai_spend_ledgers" do
    worst_case = Ai::Pricing.worst_case_microdollars(feature_key: "grading") # 26,000
    # Allowance enough for 1 full worst-case call (30,000), not 2 (after 1 settles at 2,000, remaining = 28,000 -> allows 2nd!
    # So use allowance = 28,000: 1st call reserves 26,000, settles at 3,000 -> remaining 25,000 < 26,000 -> 2nd call refused!)
    eval_config = Ai::EvaluationConfig.new(
      api_key: "eval-workspace-key",
      allowance_microdollars: 28_000,
      approval_reference: "OWNER-EVAL-2026-12"
    )
    eval_counter = Ai::EvaluationBudgetCounter.new(allowance_microdollars: 28_000)

    stub = stub_request(:post, "https://api.anthropic.com/v1/messages")
      .with(headers: { "X-Api-Key" => "eval-workspace-key" })
      .to_return(
        status: 200,
        headers: { "content-type" => "application/json" },
        body: JSON.generate(
          id: "msg_eval_1",
          model: "claude-sonnet-5-5",
          content: [ { type: "text", text: "ok" } ],
          usage: { input_tokens: 1_000, output_tokens: 100 } # 2,000 + 1,000 = 3,000 microdollars
        )
      )

    client = Ai::AnthropicClient.new
    assert_no_difference "AiSpendLedger.count" do
      resp = client.create_message(
        feature_key: "grading",
        messages: [ { role: "user", content: "synthetic case 1" } ],
        prompt_version: "grading_v1",
        mode: :evaluation,
        evaluation_config: eval_config,
        evaluation_counter: eval_counter
      )
      assert resp.ok?
    end

    assert_requested(stub, times: 1)
    snap = eval_counter.snapshot
    assert_equal 3_000, snap[:settled_microdollars]
    assert_equal 0, snap[:held_microdollars]
    assert_equal 25_000, snap[:remaining_microdollars]
    assert worst_case > snap[:remaining_microdollars]

    # Second call requires worst_case (26,000) > remaining (25,000) -> hard refusal BEFORE HTTP!
    assert_raises(Ai::EvaluationBudgetExceededError) do
      client.create_message(
        feature_key: "grading",
        messages: [ { role: "user", content: "synthetic case 2" } ],
        prompt_version: "grading_v1",
        mode: :evaluation,
        evaluation_config: eval_config,
        evaluation_counter: eval_counter
      )
    end
    assert_requested(stub, times: 1)
  end

  test "preflight_check validates bounds, API key, pricing, feature, and production evaluation isolation locally before dispatch" do
    # Missing API key refused locally with zero HTTP
    no_key_client = Ai::AnthropicClient.new(api_key: nil)
    missing_key = no_key_client.preflight_check(
      feature_key: "grading",
      messages: [ { role: "user", content: "ok" } ],
      prompt_version: "grading_v1"
    )
    assert missing_key.error?
    assert_equal :missing_api_key, missing_key.error_code
    assert_equal :missing_api_key, missing_key.response.error_code
    assert_not missing_key.response.ambiguous?

    client = Ai::AnthropicClient.new(api_key: "test-prod-key")

    # Output bound exceeded
    out_err = client.preflight_check(
      feature_key: "grading",
      messages: [ { role: "user", content: "ok" } ],
      max_tokens: 1_001,
      prompt_version: "grading_v1"
    )
    assert out_err.error?
    assert_equal :output_bound_exceeded, out_err.error_code

    # Input bound exceeded
    in_err = client.preflight_check(
      feature_key: "grading",
      messages: [ { role: "user", content: "word " * 4_500 } ],
      prompt_version: "grading_v1"
    )
    assert in_err.error?
    assert_equal :input_bound_exceeded, in_err.error_code

    # Unknown feature and missing pricing raise
    assert_raises(Ai::UnknownFeatureError) do
      client.preflight_check(feature_key: "unknown", messages: [ { role: "user", content: "ok" } ], prompt_version: "v1")
    end
    assert_raises(Ai::PricingUnavailableError) do
      client.preflight_check(
        feature_key: "grading",
        messages: [ { role: "user", content: "ok" } ],
        prompt_version: "v1",
        price_schedule_version: "missing_v99"
      )
    end

    # Production evaluation refusal
    ENV["AI_ENV_MODE"] = "production"
    ENV["AI_EVALUATION_MODE"] = "true"
    assert_raises(Ai::EvaluationInProductionError) do
      client.preflight_check(feature_key: "grading", messages: [ { role: "user", content: "ok" } ], prompt_version: "v1")
    end
    ENV.delete("AI_EVALUATION_MODE")
    ENV.delete("AI_ENV_MODE")

    # Valid preflight succeeds with serialized payload and token estimate
    ok = client.preflight_check(
      feature_key: "grading",
      messages: [ { role: "user", content: "short answer" } ],
      prompt_version: "grading_v1"
    )
    assert ok.ok?
    assert_equal "grading", ok.feature_key
    assert_equal 1_000, ok.max_output_tokens
    assert ok.serialized_body.is_a?(String)
    assert ok.estimated_input_tokens.positive?
    assert_not_requested(:post, "https://api.anthropic.com/v1/messages")
  end

  test "enforces monotonic total deadline guard when response completes past deadline" do
    stub_request(:post, "https://api.anthropic.com/v1/messages")
      .to_return(
        status: 200,
        headers: { "content-type" => "application/json" },
        body: JSON.generate(
          id: "msg_slow",
          model: "claude-sonnet-5-5",
          content: [ { type: "text", text: "late" } ],
          usage: { input_tokens: 10, output_tokens: 5 }
        )
      )

    # Simulate monotonic clock advancing past the 5s deadline during response completion:
    # Call 1 (create_message started_at) = 100.0
    # Call 2 (execute_http deadline = 100.0 + 5.0 = 105.0) = 100.0
    # Call 3 (inside http.start remaining = 105.0 - 101.0 = 4.0 > 0) = 101.0
    # Call 4 (post-response guard: 106.0 > 105.0 -> raises Net::ReadTimeout!) = 106.0
    # Call 5 (telemetry duration) = 106.0
    ticks = [ 100.0, 100.0, 101.0, 106.0, 106.0 ]
    client = Ai::AnthropicClient.new(api_key: "test-prod-key", timeout_seconds: 5)
    client.define_singleton_method(:monotonic_now) { ticks.shift || 106.0 }

    resp = client.create_message(
      feature_key: "grading",
      messages: [ { role: "user", content: "slow response" } ],
      prompt_version: "grading_v1"
    )

    assert resp.error?
    assert_equal :timeout, resp.error_code
    assert resp.ambiguous?
  end
end
