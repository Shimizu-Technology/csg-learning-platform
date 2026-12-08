require "test_helper"
require "webmock"

# Study helper settings on the shared client: its own bounds over the whole
# request (corrective instructions included), its own pinned teaching-guide
# version, and the production refusal of evaluation mode.
class Ai::StudyHelperClientSettingsTest < ActiveSupport::TestCase
  include WebMock::API

  ENDPOINT = "https://api.anthropic.com/v1/messages".freeze
  HELPER_GUIDE_VERSION = "helper_guide_v1".freeze

  setup do
    WebMock.enable!
    WebMock.reset!
    WebMock.disable_net_connect!(allow_localhost: true)
    @saved_env = {}
    %w[AI_ENV_MODE AI_EVALUATION_MODE ANTHROPIC_EVAL_API_KEY ANTHROPIC_API_KEY AI_PROVIDER_TIMEOUT_SECONDS ACTIVE_SCHOOL_SLUGS].each do |key|
      @saved_env[key] = ENV[key]
      ENV.delete(key)
    end
    @client = Ai::AnthropicClient.new(api_key: "test-prod-key")
    @rules = "Helper rules: ask what they tried, give one hint at a time. " * 10
    @call_one_messages = [ { role: "user", content: "word " * 11_000 } ]
    @corrective = "Corrective instructions: the last reply showed code; reply again in words only. "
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

  test "study_helper input bound counts the complete request, corrective instructions included, before any call" do
    limits = Ai::Features.token_limits_for("study_helper")
    assert_equal({ max_input_tokens: 25_000, max_output_tokens: 700 }, limits)

    call_one = helper_preflight(system: @rules)
    assert call_one.ok?
    assert_equal 700, call_one.max_output_tokens
    assert_operator call_one.estimated_input_tokens, :>, Ai::Features.token_limits_for("grading")[:max_input_tokens]
    assert_operator call_one.estimated_input_tokens, :<=, limits[:max_input_tokens]
    assert_equal Ai::AnthropicClient.estimate_upper_bound_tokens(call_one.serialized_body), call_one.estimated_input_tokens

    # The same payload is over grading's own ceiling, so the helper is not borrowing grading's bound.
    grading = @client.preflight_check(
      feature_key: "grading", system: @rules, messages: @call_one_messages, prompt_version: "grading_v1"
    )
    assert_equal :input_bound_exceeded, grading.error_code

    # Call 2 is call 1 plus the corrective instructions; the estimate covers them.
    fitting_corrective = "#{@rules}\n\n#{@corrective * 10}"
    call_two = helper_preflight(system: fitting_corrective)
    assert call_two.ok?
    assert_includes call_two.serialized_body, @corrective
    assert_operator call_two.estimated_input_tokens, :>, call_one.estimated_input_tokens
    assert_operator call_two.estimated_input_tokens, :<=, limits[:max_input_tokens]

    oversized_corrective = "#{@rules}\n\n#{@corrective * 120}"
    over = helper_preflight(system: oversized_corrective)
    assert over.error?
    assert_equal :input_bound_exceeded, over.error_code
    assert_operator over.estimated_input_tokens, :>, limits[:max_input_tokens]
    assert_not over.response.ambiguous?

    assert_not_requested(:post, ENDPOINT)
  end

  test "a study_helper request over its input or output bound makes no provider call" do
    stub = stub_request(:post, ENDPOINT).to_return(status: 200, body: "{}")

    over_input = @client.create_message(
      feature_key: "study_helper",
      system: "#{@rules}\n\n#{@corrective * 120}",
      messages: @call_one_messages,
      prompt_version: "helper_v1",
      teaching_guide_version: HELPER_GUIDE_VERSION
    )
    assert_equal :input_bound_exceeded, over_input.error_code
    assert_not over_input.ambiguous?

    over_output = @client.create_message(
      feature_key: "study_helper",
      messages: [ { role: "user", content: "ok" } ],
      max_tokens: 701,
      prompt_version: "helper_v1",
      teaching_guide_version: HELPER_GUIDE_VERSION
    )
    assert_equal :output_bound_exceeded, over_output.error_code

    assert_not_requested(stub)
  end

  test "study_helper calls and claims keep the helper's pinned guide version when grading uses another" do
    school = School.create!(slug: "sh-guide-#{SecureRandom.hex(3)}", name: "Guide Version School", time_zone: "Pacific/Guam")
    ENV["ACTIVE_SCHOOL_SLUGS"] = school.slug
    %w[grading study_helper].each do |feature_key|
      AiFeatureApproval.create!(
        school: school, feature_key: feature_key, status: "active", approval_reference: "APR-#{feature_key}",
        permitted_use: "Guide version verification", policy_version: "2026-12-06",
        effective_on: Date.new(2026, 12, 6), disclosure_summary: "Synthetic disclosure"
      )
      AiFeatureBudget.create!(school: school, feature_key: feature_key, monthly_limit_microdollars: 1_000_000)
    end
    now = Time.utc(2026, 12, 10, 12, 0, 0)

    helper_envelope = Ai::SpendLedger.reserve_turn_envelope!(
      school: school, feature_key: "study_helper", allocations: [ 32_000, 32_000 ],
      prompt_version: "helper_v1", teaching_guide_version: HELPER_GUIDE_VERSION,
      turn_envelope_id: SecureRandom.uuid, now: now
    )
    assert helper_envelope.ok?

    # A guide edit made for grading only changes what grading passes.
    grading_claim = Ai::SpendLedger.reserve_single!(
      school: school, feature_key: "grading", reserved_microdollars: 26_000,
      prompt_version: "grading_v1", teaching_guide_version: "grading_guide_v2", now: now
    )
    assert grading_claim.ok?

    next_envelope = Ai::SpendLedger.reserve_turn_envelope!(
      school: school, feature_key: "study_helper", allocations: [ 32_000, 32_000 ],
      prompt_version: "helper_v1", teaching_guide_version: HELPER_GUIDE_VERSION,
      turn_envelope_id: SecureRandom.uuid, now: now
    )
    assert next_envelope.ok?

    helper_versions = AiDispatchClaim.where(school_id: school.id, feature_key: "study_helper").pluck(:teaching_guide_version)
    assert_equal [ HELPER_GUIDE_VERSION ] * 4, helper_versions
    assert_equal "grading_guide_v2", grading_claim.claim.reload.teaching_guide_version

    stub_request(:post, ENDPOINT).to_return(
      status: 200,
      headers: { "content-type" => "application/json" },
      body: JSON.generate(
        id: "msg_guide", model: "claude-sonnet-5-5",
        content: [ { type: "text", text: "hint" } ],
        usage: { input_tokens: 50, output_tokens: 10 }
      )
    )
    log_io = StringIO.new
    original_logger = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(log_io)

    grading_response = @client.create_message(
      feature_key: "grading", messages: [ { role: "user", content: "grade" } ],
      prompt_version: "grading_v1", teaching_guide_version: "grading_guide_v2"
    )
    helper_response = @client.create_message(
      feature_key: "study_helper", messages: [ { role: "user", content: "help" } ],
      prompt_version: "helper_v1", teaching_guide_version: HELPER_GUIDE_VERSION
    )

    assert_equal "grading_guide_v2", grading_response.teaching_guide_version
    assert_equal HELPER_GUIDE_VERSION, helper_response.teaching_guide_version
    assert_includes log_io.string, "feature=study_helper model=claude-sonnet-5-5 prompt_version=helper_v1 guide_version=#{HELPER_GUIDE_VERSION}"
  ensure
    Rails.logger = original_logger if original_logger
  end

  test "production refuses study_helper evaluation mode and credentials before any call or spend record" do
    eval_config = Ai::EvaluationConfig.new(
      api_key: "eval-key", allowance_microdollars: 100_000, approval_reference: "EVAL-APPROVAL-1"
    )
    eval_counter = Ai::EvaluationBudgetCounter.new(allowance_microdollars: 100_000)
    evaluation_args = { mode: :evaluation, evaluation_config: eval_config, evaluation_counter: eval_counter }

    assert_no_difference [ "AiDispatchClaim.count", "AiSpendLedger.count" ] do
      # An evaluation run pointed at production.
      ENV["AI_ENV_MODE"] = "production"
      %i[preflight_check create_message].each do |method|
        assert_raises(Ai::EvaluationInProductionError) { @client.public_send(method, **helper_args, **evaluation_args) }
      end

      # Evaluation credentials loaded in a production process refuse even ordinary calls.
      { "AI_EVALUATION_MODE" => "true", "ANTHROPIC_EVAL_API_KEY" => "sk-ant-eval-secret" }.each do |key, value|
        ENV[key] = value
        %i[preflight_check create_message].each do |method|
          assert_raises(Ai::EvaluationInProductionError) { @client.public_send(method, **helper_args) }
        end
        ENV.delete(key)
      end
      ENV.delete("AI_ENV_MODE")

      original_env = Rails.env
      begin
        Rails.env = ActiveSupport::StringInquirer.new("production")
        assert_raises(Ai::EvaluationInProductionError) { @client.create_message(**helper_args, **evaluation_args) }
      ensure
        Rails.env = original_env
      end
    end

    assert_not_requested(:post, ENDPOINT)
  end

  test "study_helper evaluation outside production spends only the evaluation allowance" do
    stub = stub_request(:post, ENDPOINT)
      .with(headers: { "X-Api-Key" => "eval-workspace-key" })
      .to_return(
        status: 200,
        headers: { "content-type" => "application/json" },
        body: JSON.generate(
          id: "msg_eval_helper", model: "claude-sonnet-5-5",
          content: [ { type: "text", text: "hint" } ],
          usage: { input_tokens: 1_000, output_tokens: 100 }
        )
      )
    eval_config = Ai::EvaluationConfig.new(
      api_key: "eval-workspace-key", allowance_microdollars: 100_000, approval_reference: "EVAL-APPROVAL-1"
    )
    eval_counter = Ai::EvaluationBudgetCounter.new(allowance_microdollars: 100_000)

    assert_no_difference [ "AiDispatchClaim.count", "AiSpendLedger.count" ] do
      response = Ai::AnthropicClient.new.create_message(
        **helper_args, mode: :evaluation, evaluation_config: eval_config, evaluation_counter: eval_counter
      )
      assert response.ok?
      assert_equal HELPER_GUIDE_VERSION, response.teaching_guide_version
    end

    assert_requested(stub, times: 1)
    assert_equal 3_000, eval_counter.snapshot[:settled_microdollars]
    assert_equal 0, eval_counter.snapshot[:held_microdollars]
  end

  private

  def helper_preflight(system:)
    @client.preflight_check(
      feature_key: "study_helper",
      system: system,
      messages: @call_one_messages,
      prompt_version: "helper_v1",
      teaching_guide_version: HELPER_GUIDE_VERSION
    )
  end

  def helper_args
    {
      feature_key: "study_helper",
      messages: [ { role: "user", content: "hi" } ],
      prompt_version: "helper_v1",
      teaching_guide_version: HELPER_GUIDE_VERSION
    }
  end
end
