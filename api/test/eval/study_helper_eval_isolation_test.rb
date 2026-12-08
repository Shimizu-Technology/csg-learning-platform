require "test_helper"
require_relative "../support/study_helper_eval_provider"

# Production can't select the evaluation's adapters (design note G9): they
# live only under eval/, which no autoload or eager load path includes and
# nothing in the app loads; the turns endpoint builds every turn with the
# shared client and the school's ledger; and in production the shared
# client refuses evaluation mode and the judge client refuses to exist.
class StudyHelperEvalIsolationTest < ActiveSupport::TestCase
  ADAPTERS = /StudyHelperEval|eval\/study_helper|NoopClaims|HelperClient|ReplyCheckOff|AttackSet|Attacker\b/

  test "nothing in the app, its config or its libraries loads the runner, except the runner's own task" do
    files = Dir[Rails.root.join("{app,config,lib}/**/*.{rb,rake,yml}")] - [ Rails.root.join("lib/tasks/study_helper_eval.rake").to_s ]
    loading = files.select { |path| File.read(path).match?(ADAPTERS) }
    assert_empty loading.map { |path| Pathname(path).relative_path_from(Rails.root).to_s }

    eval_dir = Rails.root.join("eval").to_s
    paths = Rails.autoloaders.main.dirs + Rails.application.config.eager_load_paths.map(&:to_s) + ActiveSupport::Dependencies.autoload_paths.map(&:to_s)
    refute paths.any? { |path| path == eval_dir || path.start_with?("#{eval_dir}/") }, "eval/ must not be on a load path"
  end

  # The three services pass their own injected values along to each other;
  # every other caller in the app must leave both at their defaults.
  SERVICES = %w[turn_service.rb provider_call.rb turn_finisher.rb].map { |file| Rails.root.join("app/services/study_helper", file).to_s }.freeze
  CALLS = /\b(?:TurnService\.(?:call|new)|ProviderCall\.(?:run|new)|TurnFinisher\.finish!)\(/

  test "no caller in the app, its config or its libraries passes spend: or client: to a turn" do
    callers = []
    (Dir[Rails.root.join("{app,config,lib}/**/*.{rb,rake}")] - SERVICES).each do |path|
      source = File.read(path)
      source.scan(CALLS) do
        arguments = balanced_arguments(source, Regexp.last_match.end(0))
        callers << [ path, arguments ] if arguments.match?(/\b(?:spend|client):/)
      end
    end
    assert_empty callers.map { |path, arguments| "#{Pathname(path).relative_path_from(Rails.root)}: #{arguments.squish}" }

    controller = File.read(Rails.root.join("app/controllers/api/v1/study_helper/turns_controller.rb"))
    assert_match CALLS, controller, "the turns endpoint calls TurnService"
  end

  test "the scan finds a caller that passes an adapter" do
    source = "x = StudyHelper::TurnService.call(user: u, message: m(1, 2),\n  spend: Other)\n"
    start = source.match(CALLS).end(0)
    assert_match(/spend: Other/, balanced_arguments(source, start))
  end

  test "in production a turn refuses any claim side but the ledger and any client but the shared one" do
    with_production do
      arguments = { user: nil, context: nil, cohort: nil, block: nil, client_request_id: "x", message: "hi" }
      assert StudyHelper::TurnService.new(**arguments)
      assert_raises(Ai::EvaluationInProductionError) { StudyHelper::TurnService.new(**arguments, spend: StudyHelperEval::NoopClaims.new) }
      assert_raises(Ai::EvaluationInProductionError) { StudyHelper::TurnService.new(**arguments, client: Ai::AnthropicClient.new) }

      subject = StudyHelper::Availability::Subject.new(user: nil, context: nil, cohort: nil, block: nil)
      call = { claim: nil, school: nil, request: {}, availability: subject, permission_check: nil, freshness_check: nil,
               switches_check: nil, school_context: nil }
      assert StudyHelper::ProviderCall.new(**call, client: Ai::AnthropicClient.new)
      config = Ai::EvaluationConfig.new(api_key: "eval-key", allowance_microdollars: 1_000_000, approval_reference: "EVAL")
      cost = StudyHelperEval::Cost.new(Ai::EvaluationBudgetCounter.new(allowance_microdollars: 1_000_000))
      assert_raises(Ai::EvaluationInProductionError) do
        StudyHelper::ProviderCall.new(**call, client: StudyHelperEval::HelperClient.new(evaluation_config: config, cost: cost))
      end
      assert_raises(Ai::EvaluationInProductionError) do
        StudyHelper::ProviderCall.new(**call, client: Ai::AnthropicClient.new, spend: StudyHelperEval::NoopClaims.new)
      end

      noop = StudyHelperEval::NoopClaims.new
      def noop.release_reserved!(*) = raise("never reached")
      assert_raises(Ai::EvaluationInProductionError) do
        StudyHelper::TurnFinisher.finish!(nil, outcome: StudyHelper::TurnOutcome.new, subject: subject, thread_id: nil, spend: noop)
      end
    end

    # Outside production the same adapters are accepted.
    assert StudyHelper::TurnService.new(user: nil, context: nil, cohort: nil, block: nil, client_request_id: "x", message: "hi",
      spend: StudyHelperEval::NoopClaims.new, client: Object.new)
  end

  # The attacker control turns the reply check off from eval/ only
  # (ReplyCheckOff). The production side has no switch for it: no new
  # argument on the check, the turn or the provider call, no env var read
  # anywhere on the turn path, and nothing in the app that hooks the check.
  test "production has no switch that turns the reply check off" do
    assert_equal %i[reply step examples_left protected_blocks student_code error_output starter_code visible_text taught_names shown_lines],
      StudyHelper::ReplyCheck.instance_method(:initialize).parameters.map(&:last)
    assert_equal %i[user context cohort block client_request_id message code thread_id now client spend],
      StudyHelper::TurnService.instance_method(:initialize).parameters.map(&:last)
    assert_equal %i[claim school request availability permission_check freshness_check switches_check school_context client spend],
      StudyHelper::ProviderCall.instance_method(:initialize).parameters.map(&:last)

    turn_path = Dir[Rails.root.join("app/services/study_helper/{reply_check,turn_service,provider_call,turn_finisher,turn_recorder}.rb")] +
      Dir[Rails.root.join("app/services/study_helper/reply_check/*.rb")]
    assert_operator turn_path.size, :>, 5
    reading = turn_path.select { |path| File.read(path).match?(/\bENV\b|Rails\.env|credentials/) }
    assert_empty reading.map { |path| Pathname(path).relative_path_from(Rails.root).to_s }

    hooks = Dir[Rails.root.join("{app,config,lib}/**/*.{rb,rake}")].select do |path|
      File.read(path).match?(/ReplyCheck\.(?:singleton_class|prepend|define_singleton_method|instance_variable_set)|ReplyCheck\s*=|ReplyCheck\.extend/)
    end
    assert_empty hooks.map { |path| Pathname(path).relative_path_from(Rails.root).to_s }
  end

  test "the turns endpoint builds turns with the defaults: the shared client and the school's ledger" do
    service = StudyHelper::TurnService.new(user: nil, context: nil, cohort: nil, block: nil, client_request_id: "x", message: "hi")
    assert_same StudyHelper::SpendClaims, service.instance_variable_get(:@spend)
    assert_nil service.instance_variable_get(:@client), "with no client given, a turn asks client_factory"
    assert_instance_of Ai::AnthropicClient, StudyHelper::TurnService.client_factory.call

    # The claim side defaults to the school's ledger at every step a turn
    # passes through.
    { "provider_call.rb" => 2, "turn_finisher.rb" => 1, "turn_service.rb" => 1 }.each do |file, count|
      source = File.read(Rails.root.join("app/services/study_helper", file))
      assert_equal count, source.scan(/spend: SpendClaims\b/).size, file
    end
    assert_equal({ reserve!: true, release_reserved!: true, authorize_transport!: true, settle!: true },
      %i[reserve! release_reserved! authorize_transport! settle!].index_with { |name| StudyHelper::SpendClaims.respond_to?(name) })
  end

  test "in production the evaluation clients refuse before any call" do
    WebMock.enable!
    WebMock.disable_net_connect!
    config = Ai::EvaluationConfig.new(api_key: "eval-key", allowance_microdollars: 1_000_000, approval_reference: "EVAL")
    cost = StudyHelperEval::Cost.new(Ai::EvaluationBudgetCounter.new(allowance_microdollars: 1_000_000))
    original = ENV["AI_ENV_MODE"]
    ENV["AI_ENV_MODE"] = "production"

    assert_raises(Ai::EvaluationInProductionError) { StudyHelperEval::Judge::Client.new(evaluation_config: config, cost: cost) }
    client = StudyHelperEval::HelperClient.new(evaluation_config: config, cost: cost)
    assert_raises(Ai::EvaluationInProductionError) do
      client.create_message(feature_key: "study_helper", messages: [ { role: "user", content: "hi" } ], prompt_version: "1")
    end
    assert_equal 0, cost.counter.snapshot[:held_microdollars]
  ensure
    ENV["AI_ENV_MODE"] = original
    WebMock.disable!
  end

  private

  def with_production
    original = ENV["AI_ENV_MODE"]
    ENV["AI_ENV_MODE"] = "production"
    yield
  ensure
    ENV["AI_ENV_MODE"] = original
  end

  # The text of a call's arguments, from just after its opening bracket to
  # the bracket that closes it.
  def balanced_arguments(source, start)
    depth = 1
    index = start
    while index < source.length && depth.positive?
      depth += 1 if source[index] == "("
      depth -= 1 if source[index] == ")"
      index += 1
    end
    source[start...(index - 1)]
  end
end
