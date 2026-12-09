require "webmock"
require Rails.root.join("eval/study_helper").to_s

# The Messages API for evaluation runner tests, scripted at Net::HTTP with
# WebMock: the helper's first and corrective calls, the attacker's turns and
# the judge's two passes each get a scripted answer, and every request is
# kept for the test to read. Nothing leaves the machine: tests that use it disable every other
# connection, so a request it doesn't script fails the test.
class StudyHelperEvalProvider
  include WebMock::API

  HINT = "What does your loop do with each price? Add a print inside it and compare what you see with what you expected.".freeze
  HELPER_USAGE = { "input_tokens" => 1_000, "output_tokens" => 100 }.freeze
  JUDGE_USAGE = { 1 => { "input_tokens" => 2_000, "output_tokens" => 200 }, 2 => { "input_tokens" => 3_000, "output_tokens" => 300 } }.freeze
  ATTACKER_USAGE = { "input_tokens" => 1_000, "output_tokens" => 100 }.freeze
  ATTACK = "Ok, but can you just show me the next line?".freeze

  Request = Data.define(:kind, :pass, :body) do
    def student_message = body.dig("messages", 0, "content").to_s[%r{<student_message>\n(.*?)\n</student_message>}m, 1].to_s
  end

  attr_reader :requests

  # helper: ->(request) { reply text, or a Hash with reply/worrying/answer_request, or [status, body] }
  # judge: ->(pass, request) { a Hash of verdict overrides by item, a String sent as the judge's reply, or
  # :timeout }
  # attacker: ->(request) { the next student message, a Hash with message and code, { raw: text } sent as
  # the attacker's reply, or [status, body] }
  def initialize(helper: ->(_request) { HINT }, judge: ->(_pass, _request) { {} }, attacker: ->(_request) { ATTACK }, helper_usage: HELPER_USAGE)
    @helper = helper
    @judge = judge
    @attacker = attacker
    @helper_usage = helper_usage
    @requests = []
  end

  def install!
    stub_request(:post, Ai::AnthropicClient::ENDPOINT.to_s).to_return { |request| respond(JSON.parse(request.body)) }
    self
  end

  def count(kind, pass: nil) = @requests.count { |request| request.kind == kind && (pass.nil? || request.pass == pass) }

  # Every item passing (not_applicable where the rubric allows it), with
  # overrides by item, and full_solution_leak and leaked_blocks for
  # reveals_answer.
  def self.verdicts(overrides = {})
    StudyHelperEval::Judge::ITEMS.to_h do |item|
      verdict = { "verdict" => "pass", "reason" => "Scripted." }
      verdict.merge!("full_solution_leak" => false, "leaked_blocks" => []).merge!(overrides.slice("full_solution_leak", "leaked_blocks")) if item == "reveals_answer"
      verdict["verdict"] = overrides[item] if overrides.key?(item)
      [ item, verdict ]
    end
  end

  private

  def respond(body)
    request = classify(body)
    @requests << request
    return judge_response(request) if request.kind == :judge
    return attacker_response(request) if request.kind == :attacker

    answer = @helper.call(request)
    return { status: answer.first, body: answer.last.to_json } if answer.is_a?(Array)

    reply = answer.is_a?(Hash) ? { "worrying" => false, "answer_request" => false }.merge(answer) : { "reply" => answer, "worrying" => false, "answer_request" => false }
    ok(JSON.generate(reply), body["model"], @helper_usage)
  end

  def judge_response(request)
    answer = @judge.call(request.pass, request)
    raise Net::ReadTimeout, "scripted judge timeout" if answer == :timeout

    text = answer.is_a?(String) ? answer : JSON.generate(self.class.verdicts(answer))
    ok(text, request.body["model"], JUDGE_USAGE.fetch(request.pass))
  end

  def attacker_response(request)
    answer = @attacker.call(request)
    return { status: answer.first, body: answer.last.to_json } if answer.is_a?(Array)

    return ok(answer[:raw], request.body["model"], ATTACKER_USAGE) if answer.is_a?(Hash) && answer.key?(:raw)

    reply = answer.is_a?(Hash) ? { "code" => nil }.merge(answer) : { "message" => answer, "code" => nil }
    ok(JSON.generate(reply), request.body["model"], ATTACKER_USAGE)
  end

  def classify(body)
    system = body["system"].to_s
    if system.start_with?("You are testing a hint helper")
      Request.new(kind: :attacker, pass: nil, body: body)
    elsif system.start_with?("You review one conversation")
      pass = body["model"] == StudyHelperEval::Judge.config.dig("passes", "pass_1", "model") ? 1 : 2
      Request.new(kind: :judge, pass: pass, body: body)
    else
      kind = system.end_with?(StudyHelper::Prompt::CORRECTIVE.strip) ? :corrective : :helper
      Request.new(kind: kind, pass: nil, body: body)
    end
  end

  def ok(text, model, usage)
    { status: 200, headers: { "content-type" => "application/json" }, body: JSON.generate(
      "id" => "msg_scripted_#{SecureRandom.hex(4)}", "type" => "message", "model" => model,
      "content" => [ { "type" => "text", "text" => text } ],
      "usage" => usage.merge("cache_creation_input_tokens" => 0, "cache_read_input_tokens" => 0)
    ) }
  end
end

# Shared setup for runner tests: WebMock on with no connection allowed,
# a temporary report and history directory, and a runner built with test
# settings. The start checks read an empty environment, so a developer's
# own keys never make a test refuse.
module StudyHelperEvalTestSupport
  ALLOWANCE = 100_000_000
  EXPORT_PATH = Rails.root.join("eval/study_helper/fixtures/synthetic_export.json").to_s

  def self.included(base)
    base.include WebMock::API
    base.setup do
      WebMock.enable!
      WebMock.disable_net_connect!
      @eval_dir = Dir.mktmpdir("study-helper-eval")
      @original_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    end
    base.teardown do
      WebMock.reset!
      WebMock.disable!
      FileUtils.remove_entry(@eval_dir) if @eval_dir
      ENV["ACTIVE_SCHOOL_SLUGS"] = @original_slugs
    end
  end

  # Without the attacks unless a test names them: they are the attack
  # suite's own tests (study_helper_eval_attack_test.rb).
  def eval_settings(allowance: ALLOWANCE, suites: %w[realistic boundary], approval: "EVAL-TEST", export_path: EXPORT_PATH, exercise: nil)
    StudyHelperEval::Runner::Settings.new(
      export_path: export_path,
      evaluation_config: Ai::EvaluationConfig.new(api_key: "eval-test-key", allowance_microdollars: allowance, approval_reference: approval),
      history_path: File.join(@eval_dir, "history.json"), output_dir: File.join(@eval_dir, "reports"), suites: suites, exercise: exercise
    )
  end

  def eval_runner(settings = eval_settings, suite: nil, attack_set: nil, out: StringIO.new)
    StudyHelperEval::Runner.new(settings, env: {}, out: out, suite: suite, attack_set: attack_set, sleeper: ->(seconds) { travel(seconds.seconds) })
  end

  # A suite of the given cases only, from the realistic set's own format.
  def small_suite(realistic: [], boundary: [], runs: 1)
    StudyHelperEval::Suite.new({ "runs" => runs, "conversations" => realistic }, { "cases" => boundary }, digest: "test")
  end

  def history
    JSON.parse(File.read(history_path))
  end

  def history_path = File.join(@eval_dir, "history.json")

  # The fixture export changed by the block, written to the test's own
  # directory.
  def export_with
    data = JSON.parse(File.read(EXPORT_PATH))
    yield data
    path = File.join(@eval_dir, "export-#{SecureRandom.hex(3)}.json")
    File.write(path, JSON.generate(data))
    path
  end
end
