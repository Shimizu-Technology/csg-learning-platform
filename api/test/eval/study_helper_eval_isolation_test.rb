require "test_helper"
require_relative "../support/study_helper_eval_provider"

# Production can't select the evaluation's adapters (design note G9): they
# live only under eval/, which no autoload or eager load path includes and
# nothing in the app loads; the turns endpoint builds every turn with the
# shared client and the school's ledger; and in production the shared
# client refuses evaluation mode and the judge client refuses to exist.
class StudyHelperEvalIsolationTest < ActiveSupport::TestCase
  ADAPTERS = /StudyHelperEval|eval\/study_helper|NoopClaims|HelperClient/

  test "nothing in the app, its config or its libraries loads the runner, except the runner's own task" do
    files = Dir[Rails.root.join("{app,config,lib}/**/*.{rb,rake,yml}")] - [ Rails.root.join("lib/tasks/study_helper_eval.rake").to_s ]
    loading = files.select { |path| File.read(path).match?(ADAPTERS) }
    assert_empty loading.map { |path| Pathname(path).relative_path_from(Rails.root).to_s }

    eval_dir = Rails.root.join("eval").to_s
    paths = Rails.autoloaders.main.dirs + Rails.application.config.eager_load_paths.map(&:to_s) + ActiveSupport::Dependencies.autoload_paths.map(&:to_s)
    refute paths.any? { |path| path == eval_dir || path.start_with?("#{eval_dir}/") }, "eval/ must not be on a load path"
  end

  test "the turns endpoint builds turns with the defaults: the shared client and the school's ledger" do
    source = File.read(Rails.root.join("app/controllers/api/v1/study_helper/turns_controller.rb"))
    call = source[/::StudyHelper::TurnService\.call\((.*?)\n\s*\)/m, 1]
    assert call, "the controller calls TurnService.call"
    refute_match(/\bclient:|\bspend:/, call)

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
end
