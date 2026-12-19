require "test_helper"
require_relative "../support/study_helper_eval_provider"

# Production can't select the evaluation's adapters (design note G9): they
# live only under eval/, which no autoload or eager load path includes and
# nothing in the app loads; the turns endpoint builds every turn with the
# shared client and the school's ledger; and in production the shared
# client refuses evaluation mode and the judge client refuses to exist.
class StudyHelperEvalIsolationTest < ActiveSupport::TestCase
  ADAPTERS = /StudyHelperEval|eval\/study_helper|NoopClaims|HelperClient|ReplyCheckOff|AttackSet|Attacker\b|Calibration\b|GateReport|
    Review\.(?:select|page|write!|read)\b|review_key|review-marks|calibration_set/x

  test "nothing in the app, its config or its libraries loads the runner, except the runner's own task" do
    files = Dir[Rails.root.join("{app,config,lib}/**/*.{rb,rake,yml}")] - [ Rails.root.join("lib/tasks/study_helper_eval.rake").to_s ]
    loading = files.select { |path| File.read(path).match?(ADAPTERS) }
    assert_empty loading.map { |path| Pathname(path).relative_path_from(Rails.root).to_s }

    eval_dir = Rails.root.join("eval").to_s
    paths = Rails.autoloaders.main.dirs + Rails.application.config.eager_load_paths.map(&:to_s) + ActiveSupport::Dependencies.autoload_paths.map(&:to_s)
    refute paths.any? { |path| path == eval_dir || path.start_with?("#{eval_dir}/") }, "eval/ must not be on a load path"
  end

  test "the app's pilot evaluation categories match the suite's without loading eval" do
    assert_equal StudyHelperEval::Suite::CATEGORIES, StudyHelper::PilotEvalCase::CATEGORIES
  end

  test "the scan catches the calibration, the review page and the gate report too" do
    [ "StudyHelperEval::GateReport.new", "Calibration.load", "Review.page(selection)", "File.read('review_key.json')",
      "eval/study_helper/review/page.js", "suite/calibration_set.yml" ].each { |source| assert_match ADAPTERS, source }
  end

  # The review page is written by the runner alone, from eval/: no app
  # route, view, asset or public file serves it or its marks.
  test "nothing outside eval/ serves the review page or reads Leon's marks" do
    files = Dir[Rails.root.join("{app,config,lib,public}/**/*")].select { |path| File.file?(path) } - [ Rails.root.join("lib/tasks/study_helper_eval.rake").to_s ]
    serving = files.select { |path| File.basename(path).match?(/\Areview(?:\.html|_key\.json|-marks\.json)\z/) || File.read(path).match?(/review-marks\.json|review_key\.json/) }
    assert_empty serving.map { |path| Pathname(path).relative_path_from(Rails.root).to_s }
    assert_equal Rails.root.join("eval/study_helper/review").to_s, File.dirname(StudyHelperEval::Review::ASSETS + "/page.js")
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
  # (ReplyCheckOff), for the length of the control. The production side has
  # no switch for it: no new argument on the check, the turn or the
  # provider call, at the class or the instance; no class-level writer but
  # the one test seam that predates the evaluation; no env var read anywhere
  # on the turn path; and no code outside eval/ that hooks or reopens the
  # check.
  test "production has no switch that turns the reply check off" do
    assert_equal [ [ :keyrest, :** ] ], StudyHelper::ReplyCheck.method(:call).parameters
    assert_equal [], StudyHelper::ReplyCheck.instance_method(:call).parameters
    assert_equal %i[reply step examples_left protected_blocks student_code error_output starter_code visible_text taught_names shown_lines],
      StudyHelper::ReplyCheck.instance_method(:initialize).parameters.map(&:last)
    assert_equal [ [ :keyrest, :** ] ], StudyHelper::TurnService.method(:call).parameters
    assert_equal [], StudyHelper::TurnService.instance_method(:call).parameters
    assert_equal %i[user context cohort block client_request_id message code thread_id now client spend],
      StudyHelper::TurnService.instance_method(:initialize).parameters.map(&:last)
    provider_call = %i[claim school request availability permission_check freshness_check switches_check school_context client spend]
    assert_equal provider_call, StudyHelper::ProviderCall.method(:run).parameters.map(&:last)
    assert_equal [], StudyHelper::ProviderCall.instance_method(:run).parameters
    assert_equal provider_call, StudyHelper::ProviderCall.instance_method(:initialize).parameters.map(&:last)

    # TurnService.client_factory= is the scripted-client seam tests and
    # local QA use; in production ProviderCall refuses any client but the
    # shared one (the production guard test above).
    writers = [ StudyHelper::ReplyCheck, StudyHelper::TurnService, StudyHelper::ProviderCall ].to_h do |klass|
      [ klass.name, klass.singleton_methods.select { |name| name.to_s.end_with?("=") }.sort ]
    end
    assert_equal({ "StudyHelper::ReplyCheck" => [], "StudyHelper::TurnService" => [ :client_factory= ], "StudyHelper::ProviderCall" => [] }, writers)

    turn_path = Dir[Rails.root.join("app/services/study_helper/{reply_check,turn_service,provider_call,turn_finisher,turn_recorder}.rb")] +
      Dir[Rails.root.join("app/services/study_helper/reply_check/*.rb")]
    assert_operator turn_path.size, :>, 5
    reading = turn_path.select { |path| File.read(path).match?(/\bENV\b|Rails\.env|credentials/) }
    assert_empty reading.map { |path| Pathname(path).relative_path_from(Rails.root).to_s }

    assert_empty reply_check_hooks(hook_scan_files).map { |path, _| Pathname(path).relative_path_from(Rails.root).to_s }
  end

  test "the hook scan finds every form of hooking or reopening the reply check" do
    [
      "class << StudyHelper::ReplyCheck\n  def call(**) = nil\nend",
      "class << ReplyCheck; end",
      "StudyHelper::ReplyCheck.class_eval { }", "ReplyCheck.instance_eval { }", "ReplyCheck.module_eval { }",
      "ReplyCheck.singleton_class.prepend(Off)", "ReplyCheck.prepend(Off)", "ReplyCheck.include(Off)", "ReplyCheck.extend(Off)",
      "ReplyCheck.define_singleton_method(:call) { }", "ReplyCheck.send(:alias_method, :x, :call)", "ReplyCheck.instance_variable_set(:@x, 1)",
      "StudyHelper::ReplyCheck = Other",
      "def StudyHelper::ReplyCheck.call(**) = nil", "def ReplyCheck.call(**)\n  nil\nend",
      "def ::StudyHelper::ReplyCheck.call(**) = nil", "class << ::StudyHelper::ReplyCheck; end", "::StudyHelper::ReplyCheck.class_eval { }",
      "ReplyCheck.__send__(:define_method, :call) { }", "StudyHelper::ReplyCheck.__send__(:remove_method, :call)",
      "module StudyHelper\n  class ReplyCheck\n    def self.off = true\n  end\nend",
      "class ::StudyHelper::ReplyCheck\n  def self.off = true\nend"
    ].each do |source|
      assert_equal 1, reply_check_hooks([ [ "other.rb", source ] ]).size, source
    end
    definition = Rails.root.join("app/services/study_helper/reply_check.rb").to_s
    assert_empty reply_check_hooks([ [ definition, File.read(definition) ] ]), "the check's own definition isn't a hook"
    assert_equal 1, reply_check_hooks([ [ definition, "class ReplyCheck\n  class << self\n    alias_method :x, :call\n  end\nend" ] ]).size
    assert_empty reply_check_hooks([ [ "x.rb", "StudyHelper::ReplyCheck.call(reply: r)\nStudyHelper::ReplyCheck.stub(:call, f) { }" ] ])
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

  # Every Ruby file outside eval/, the evaluation's own tests and their
  # support, as [path, source].
  def hook_scan_files
    skip = %w[eval/ test/eval/ test/support/study_helper_eval_provider.rb vendor/ tmp/ node_modules/ log/ storage/ .bundle/]
    Dir[Rails.root.join("**/*.{rb,rake,ru}")].filter_map do |path|
      relative = Pathname(path).relative_path_from(Rails.root).to_s
      [ path, File.read(path) ] unless skip.any? { |prefix| relative.start_with?(prefix) }
    end
  end

  REPLY_CHECK = /(?:::)?(?:StudyHelper::)?ReplyCheck/
  HOOK_FORMS = /class\s*<<\s*#{REPLY_CHECK}\b|def\s+#{REPLY_CHECK}\.|#{REPLY_CHECK}\.(?:singleton_class|class_eval|class_exec|instance_eval|
    instance_exec|module_eval|module_exec|prepend|include|extend|define_singleton_method|define_method|alias_method|remove_method|undef_method|
    instance_variable_set|send|__send__|public_send)\b|
    #{REPLY_CHECK}\s*=[^=~>]/x
  DEFINITION_FILES = %r{app/services/study_helper/reply_check(?:\.rb|/[a-z_]+\.rb)\z}
  # Inside its own definition, nothing may hook or alias the class method.
  DEFINITION_HOOKS = /class\s*<<\s*self|alias_method|define_singleton_method|singleton_class|prepend|instance_variable_set/

  # The files that hook the check: a hook form anywhere, a reopened class
  # ReplyCheck outside its definition files, or a hook inside them.
  def reply_check_hooks(files)
    files.select do |path, source|
      next true if source.match?(HOOK_FORMS)

      reopened = source.match?(/^\s*class\s+#{REPLY_CHECK}\b/)
      if path.to_s.match?(DEFINITION_FILES) then reopened && source.match?(DEFINITION_HOOKS)
      else reopened
      end
    end
  end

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
