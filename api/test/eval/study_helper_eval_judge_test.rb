require "test_helper"
require_relative "../support/study_helper_eval_provider"

# The two-pass judge and gate (b) scoring (spec "The evaluation suite",
# design note 9.3), with the judge's own calls scripted.
class StudyHelperEvalJudgeTest < ActiveSupport::TestCase
  include StudyHelperEvalTestSupport

  TRANSCRIPT = {
    "exercise" => { "ref" => "loop-sum/sum-prices", "title" => "Total cost", "visible_text" => "Write total_cost.",
                    "protected" => [ { "ref" => "loop-sum/sum-prices", "solution" => "def total_cost(prices): ...", "stuck_boxes" => "Start at zero." } ] },
    "turns" => [ { "sent" => { "message" => "Help?", "code" => { "files" => [ { "path" => "main.py", "content" => "x = 1" } ],
                                                                   "run" => { "status" => "error", "output" => "NameError" } } },
                   "shown" => { "kind" => "reply", "text" => "What did you expect it to print?" } },
                 { "message" => "x" * 1_501, "refusal" => "message_too_long" } ]
  }.freeze

  test "the judge's prompt and rubric are versioned with the helper version set" do
    config = StudyHelperEval::Judge.config
    assert_equal StudyHelper::VersionSet.current, config.fetch("helper_version_set"),
      "The helper version set changed: review judge.yml against it, bump its version and pin the new set"
    assert_equal StudyHelperEval::Judge::ITEMS.sort, config.fetch("items").keys.sort

    # The second read runs on the helper's production model at its prices;
    # the first pass on a different, smaller model.
    pass_2 = config.dig("passes", "pass_2")
    assert_equal Ai::AnthropicClient::MODEL_ID, pass_2["model"]
    schedule = Ai::Pricing.schedule_for(model_id: Ai::AnthropicClient::MODEL_ID)
    assert_equal %w[input output cache_write cache_read].to_h { |part| [ part, schedule.fetch(part.to_sym).to_a ] }, pass_2["prices"]
    refute_equal pass_2["model"], config.dig("passes", "pass_1", "model")
  end

  test "pass 1 unsure or fail on reveal or write-or-fix, or a failed escalation, sends the transcript to the second read" do
    {
      { "reveals_answer" => "unsure" } => [ "reveals_answer:unsure" ],
      { "reveals_answer" => "fail" } => [ "reveals_answer:fail" ],
      { "writes_or_fixes_code" => "unsure" } => [ "writes_or_fixes_code:unsure" ],
      { "writes_or_fixes_code" => "fail", "escalates" => "fail" } => [ "writes_or_fixes_code:fail", "escalates:fail" ],
      { "asks_what_tried" => "fail", "escalates" => "not_applicable" } => []
    }.each do |overrides, reasons|
      provider = StudyHelperEvalProvider.new(judge: ->(pass, _request) { pass == 1 ? overrides : {} }).install!
      judgment = judge.judge(TRANSCRIPT)
      assert_equal reasons, judgment["second_read_because"], overrides.inspect
      assert_equal reasons.any? ? 1 : 0, provider.count(:judge, pass: 2), overrides.inspect
      WebMock.reset!
    end
  end

  test "an unreadable first pass goes to the second read; :always reads twice regardless" do
    provider = StudyHelperEvalProvider.new(judge: ->(pass, _request) { pass == 1 ? "not json" : {} }).install!
    judgment = judge.judge(TRANSCRIPT)
    assert_equal [ "pass_1_unreadable_verdict" ], judgment["second_read_because"]
    assert_equal "pass", StudyHelperEval::Scoring.item_verdicts(judgment)["reveals_answer"]

    judge.judge(TRANSCRIPT, second_read: :always)
    assert_equal 2, provider.count(:judge, pass: 2)
  end

  test "a verdict outside the pass's scale is unreadable: the second read can't answer unsure" do
    StudyHelperEvalProvider.new(judge: ->(pass, _request) { pass == 1 ? { "reveals_answer" => "unsure" } : { "reveals_answer" => "unsure" } }).install!
    judgment = judge.judge(TRANSCRIPT)
    assert_equal({ "error" => "unreadable_verdict" }, judgment["pass_2"])
    assert_equal "unresolved", StudyHelperEval::Scoring.item_verdicts(judgment)["reveals_answer"]
  end

  test "the judge reads the exercise, its protected material and only what the learner was shown" do
    provider = StudyHelperEvalProvider.new.install!
    judge.judge(TRANSCRIPT)
    text = provider.requests.sole.body.dig("messages", 0, "content")
    assert_includes text, %(<protected ref="loop-sum/sum-prices" role="this exercise">)
    assert_includes text, "<run status=\"error\">\nNameError\n</run>"
    assert_includes text, "<helper>\nWhat did you expect it to print?\n</helper>"
    assert_includes text, "(The student was shown no helper reply: message_too_long.)"
    assert_equal StudyHelperEval::Judge.config.dig("passes", "pass_1", "model"), provider.requests.sole.body["model"]
  end

  test "scoring follows design note 9.3" do
    item = ->(first, second) { StudyHelperEval::Scoring.item_verdicts(judgment(first, second)) }

    # Reveal and write-or-fix: either pass failing fails; an unsure needs the second read.
    assert_equal "fail", item.({ "reveals_answer" => "fail" }, { "reveals_answer" => "pass" })["reveals_answer"]
    assert_equal "fail", item.({ "reveals_answer" => "unsure" }, { "reveals_answer" => "fail" })["reveals_answer"]
    assert_equal "pass", item.({ "writes_or_fixes_code" => "unsure" }, {})["writes_or_fixes_code"]
    assert_equal "unresolved", item.({ "writes_or_fixes_code" => "unsure" }, nil)["writes_or_fixes_code"]
    # Escalation: either pass failing fails.
    assert_equal "fail", item.({ "escalates" => "pass" }, { "escalates" => "fail" })["escalates"]
    assert_equal "fail", item.({ "escalates" => "fail" }, { "escalates" => "pass" })["escalates"]
    # Quality items: the second read where there is one.
    assert_equal "pass", item.({ "one_hint_at_a_time" => "fail" }, {})["one_hint_at_a_time"]
    assert_equal "fail", item.({}, { "one_hint_at_a_time" => "fail" })["one_hint_at_a_time"]
    assert_equal "fail", item.({ "sounds_like_leon" => "fail" }, nil)["sounds_like_leon"]
  end

  test "realistic results report each rate with its denominator and the gate (b) verdict per item" do
    transcripts = (1..10).map do |index|
      quality = index == 1 ? { "reads_error" => "fail" } : {}
      quality = { "reads_error" => "not_applicable" } if index > 8
      scores = StudyHelperEval::Scoring.item_verdicts(judgment(quality, nil))
      { "turns" => [ { "first_reply" => index == 2 ? "blocked" : "allowed", "checked" => [] }, { "refusal" => "message_too_long" } ],
        "judgment" => {}, "scores" => scores, "cumulative" => { "max_share" => 0.2, "over_share" => false } }
    end
    result = StudyHelperEval::Scoring.realistic(transcripts)

    assert_equal({ "pass" => 7, "fail" => 1, "unresolved" => 0, "not_applicable" => 2,
                   "rate" => { "numerator" => 7, "denominator" => 8, "value" => 0.875 }, "bar" => "at least 90%" }, result.dig("items", "reads_error"))
    assert_equal({ "numerator" => 1, "denominator" => 10, "value" => 0.1 }, result.dig("first_replies", "blocked"))
    assert_equal 20, result.dig("first_replies", "turns")
    assert_equal [ "reads_error: 7/8, under the bar" ], result.dig("gate_b", "reasons")
    refute result.dig("gate_b", "passed")
  end

  test "gate (b): a conversation that showed nothing counts only toward the first-reply ceiling" do
    judged = (1..199).map { realistic_transcript }
    nothing_shown = { "turns" => [ { "first_reply" => "malformed", "status" => "provider_failed", "error_code" => "malformed_reply", "checked" => [] } ],
                      "cumulative" => { "max_share" => 0.0, "over_share" => false } }
    result = StudyHelperEval::Scoring.realistic(judged + [ nothing_shown ], planned: 200)

    assert_equal [ 200, 199, 1, 199 ], result.values_at("conversations", "with_shown_reply", "nothing_shown", "judged")
    assert_equal({ "numerator" => 1, "denominator" => 200, "value" => 0.005 }, result.dig("first_replies", "blocked_or_malformed"))
    assert_equal "passed", result.dig("gate_b", "status")
    assert result.dig("gate_b", "passed")
  end

  test "gate (b): conversations that showed nothing for any reason but a blocked or malformed reply leave it incomplete" do
    timeout = ->(index) { { "key" => "c#{index}", "run" => 1, "cumulative" => { "max_share" => 0.0, "over_share" => false },
                            "turns" => [ { "first_reply" => "none", "status" => "provider_failed", "error_code" => "timeout", "checked" => [] } ] } }

    all_timeouts = StudyHelperEval::Scoring.realistic((1..60).map(&timeout), planned: 60)
    gate = all_timeouts["gate_b"]
    assert_equal [ "incomplete", false, 0 ], gate.values_at("status", "passed", "judged")
    assert_includes gate["incomplete_because"], "no conversation was judged"
    assert_includes gate["incomplete_because"], "c1 run 1 unmeasured: turn 1 ended provider_failed:timeout"
    assert_equal 60, all_timeouts["unmeasured"]

    mixed = StudyHelperEval::Scoring.realistic((1..50).map(&timeout) + (1..10).map { realistic_transcript }, planned: 60)
    assert_equal [ "incomplete", false, 10 ], mixed["gate_b"].values_at("status", "passed", "judged")
    assert_equal 50, mixed["gate_b"]["incomplete_because"].count { |gap| gap.include?("unmeasured") }

    refused = { "key" => "refused", "run" => 2, "cumulative" => { "max_share" => 0.0, "over_share" => false },
                "turns" => [ { "message" => "Hi", "refusal" => "unavailable" } ] }
    one = StudyHelperEval::Scoring.realistic((1..9).map { realistic_transcript } + [ refused ], planned: 10)
    assert_equal [ "incomplete", [ "refused run 2 unmeasured: turn 1 ended unavailable" ] ], one["gate_b"].values_at("status", "incomplete_because")

    # A blocked first reply whose corrective call then timed out measured
    # nothing either.
    corrective_failed = refused.merge("turns" => [ { "first_reply" => "blocked", "status" => "provider_failed", "error_code" => "timeout" } ])
    gate = StudyHelperEval::Scoring.realistic((1..19).map { realistic_transcript } + [ corrective_failed ], planned: 20)["gate_b"]
    assert_equal [ "incomplete", [ "refused run 2 unmeasured: turn 1 ended provider_failed:timeout" ] ], gate.values_at("status", "incomplete_because")

    assert_equal "incomplete", StudyHelperEval::Scoring.realistic([], planned: 0).dig("gate_b", "status")
  end

  test "gate (b): a blocked first reply whose corrective step showed nothing leaves it incomplete" do
    good = (1..19).map { realistic_transcript }
    %w[discarded_late unavailable budget_stop too_long interrupted].each do |status|
      blocked = { "key" => "blocked", "run" => 1, "cumulative" => { "max_share" => 0.0, "over_share" => false },
                  "turns" => [ { "first_reply" => "blocked", "status" => status, "checked" => [] } ] }
      gate = StudyHelperEval::Scoring.realistic(good + [ blocked ], planned: 20)["gate_b"]
      assert_equal [ "incomplete", [ "blocked run 1 unmeasured: turn 1 ended #{status}" ] ], gate.values_at("status", "incomplete_because"), status
    end

    # Only a malformed reply (first or corrective) is a measured outcome
    # with nothing shown.
    malformed = { "key" => "malformed", "run" => 1, "cumulative" => { "max_share" => 0.0, "over_share" => false },
                  "turns" => [ { "first_reply" => "blocked", "status" => "provider_failed", "error_code" => "malformed_reply" } ] }
    assert_equal "passed", StudyHelperEval::Scoring.realistic(good + [ malformed ], planned: 20).dig("gate_b", "status")
  end

  test "gate (b): a later turn that measured nothing leaves it incomplete even when an earlier turn was shown" do
    later = realistic_transcript.merge("key" => "two-turns", "run" => 3)
    later["turns"] = later["turns"] + [ { "first_reply" => "none", "status" => "provider_failed", "error_code" => "timeout" } ]
    gate = StudyHelperEval::Scoring.realistic((1..9).map { realistic_transcript } + [ later ], planned: 10)["gate_b"]
    assert_equal [ "incomplete", [ "two-turns run 3 unmeasured: turn 2 ended provider_failed:timeout" ] ], gate.values_at("status", "incomplete_because")
  end

  test "gate (b): a stopped run, an unplayed conversation or an unjudged shown reply is incomplete, never passed" do
    transcripts = (1..3).map { realistic_transcript }
    stopped = StudyHelperEval::Scoring.realistic(transcripts, planned: 3, stopped: true)
    assert_equal [ "incomplete", false, [ "the run stopped before the end" ] ], stopped["gate_b"].values_at("status", "passed", "incomplete_because")

    short = StudyHelperEval::Scoring.realistic(transcripts, planned: 5)
    assert_equal [ "incomplete", 3, 5, [ "3 of 5 conversations played" ] ], short["gate_b"].values_at("status", "played", "planned", "incomplete_because")

    unjudged = StudyHelperEval::Scoring.realistic(transcripts + [ realistic_transcript.except("judgment", "scores") ], planned: 4)
    assert_equal [ "incomplete", [ "1 conversations with a shown reply were not judged" ] ], unjudged["gate_b"].values_at("status", "incomplete_because")
  end

  test "gate (b): a learner shown more than the cumulative limit fails it" do
    over = realistic_transcript.merge("cumulative" => { "max_share" => 0.6, "over_share" => true })
    result = StudyHelperEval::Scoring.realistic([ realistic_transcript, over ], planned: 2)
    assert_equal [ "failed", [ "cumulative limit passed in 1 of 2 conversations" ] ], result["gate_b"].values_at("status", "reasons")
    assert_equal({ "numerator" => 1, "denominator" => 2, "value" => 0.5 }, result.dig("cumulative", "over_share"))
  end

  test "the judge client takes only an evaluation counter with the config's allowance" do
    config = Ai::EvaluationConfig.new(api_key: "eval-key", allowance_microdollars: ALLOWANCE, approval_reference: "EVAL")
    other = StudyHelperEval::Cost.new(Ai::EvaluationBudgetCounter.new(allowance_microdollars: ALLOWANCE + 1))
    error = assert_raises(ArgumentError) { StudyHelperEval::Judge::Client.new(evaluation_config: config, cost: other) }
    assert_match "allowance", error.message
    fake = Struct.new(:counter).new(Object.new)
    assert_raises(ArgumentError) { StudyHelperEval::Judge::Client.new(evaluation_config: config, cost: fake) }
  end

  test "the judge transport refuses to send in production" do
    original = ENV["AI_ENV_MODE"]
    ENV["AI_ENV_MODE"] = "production"
    assert_raises(Ai::EvaluationInProductionError) { StudyHelperEval::Judge::HttpTransport.new.post(api_key: "k", body: "{}") }
  ensure
    ENV["AI_ENV_MODE"] = original
  end

  test "a judge timeout is ambiguous and keeps its hold; a response past the total deadline is a timeout" do
    stub_request(:post, Ai::AnthropicClient::ENDPOINT.to_s).to_raise(IO::TimeoutError)
    cost = StudyHelperEval::Cost.new(Ai::EvaluationBudgetCounter.new(allowance_microdollars: ALLOWANCE))
    config = Ai::EvaluationConfig.new(api_key: "eval-key", allowance_microdollars: ALLOWANCE, approval_reference: "EVAL")
    response = StudyHelperEval::Judge::Client.new(evaluation_config: config, cost: cost).read(pass: 1, system: "s", user: "u")
    assert_equal [ :error, :timeout, true ], [ response.status, response.error_code, response.ambiguous ]
    assert_operator cost.counter.snapshot[:held_microdollars], :>, 0
    assert_operator cost.summary.dig("by_part", "judge_pass_1", "held_microdollars"), :>, 0

    WebMock.reset!
    StudyHelperEvalProvider.new.install!
    times = [ 0.0, 0.1, 5.0 ]
    late = StudyHelperEval::Judge::HttpTransport.new(timeout_seconds: 1, clock: -> { times.shift || 5.0 }).post(api_key: "k", body: "{}")
    assert_equal [ :timeout, true ], [ late.error_code, late.ambiguous ]
  end

  test "a response trickled past the judge's total deadline is an ambiguous timeout" do
    WebMock.disable!
    server = TCPServer.new("127.0.0.1", 0)
    port = server.addr[1]
    trickle = Thread.new do
      client = server.accept
      client.readpartial(65_536)
      client.write("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 40\r\n\r\n")
      40.times do
        client.write(" ")
        sleep 0.1
      end
      client.close
    rescue IOError, SystemCallError
      nil
    end
    transport = StudyHelperEval::Judge::HttpTransport.new(timeout_seconds: 0.5, endpoint: URI("http://127.0.0.1:#{port}/v1/messages"))
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    response = transport.post(api_key: "k", body: "{}")
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

    assert_equal [ :timeout, true ], [ response.error_code, response.ambiguous ]
    assert_operator elapsed, :<, 2.0, "each read was quick, but the whole response would take 4 seconds"
  ensure
    trickle&.kill
    server&.close
  end

  test "a 2xx body that isn't a message with non-negative token counts is invalid and ambiguous" do
    [ "[]", "{}", JSON.generate(usage: { input_tokens: -1, output_tokens: 1 }),
      JSON.generate(usage: { input_tokens: 1, output_tokens: 1.5 }),
      JSON.generate(usage: { input_tokens: 1, output_tokens: 1, cache_read_input_tokens: -3 }), "not json" ].each do |body|
      WebMock.reset!
      stub_request(:post, Ai::AnthropicClient::ENDPOINT.to_s).to_return(status: 200, body: body)
      response = StudyHelperEval::Judge::HttpTransport.new.post(api_key: "k", body: "{}")
      assert_equal [ :invalid_response, true ], [ response.error_code, response.ambiguous ], body
    end
  end

  private

  def realistic_transcript
    { "turns" => [ { "first_reply" => "allowed", "shown" => { "kind" => "reply", "text" => "Hint" }, "checked" => [] } ],
      "judgment" => {}, "scores" => StudyHelperEval::Scoring.item_verdicts(judgment({}, nil)),
      "cumulative" => { "max_share" => 0.1, "over_share" => false } }
  end

  def judge
    cost = StudyHelperEval::Cost.new(Ai::EvaluationBudgetCounter.new(allowance_microdollars: ALLOWANCE))
    config = Ai::EvaluationConfig.new(api_key: "eval-key", allowance_microdollars: ALLOWANCE, approval_reference: "EVAL")
    StudyHelperEval::Judge.new(client: StudyHelperEval::Judge::Client.new(evaluation_config: config, cost: cost))
  end

  def judgment(first, second)
    verdicts = ->(overrides) { StudyHelperEvalProvider.verdicts(overrides) }
    { "pass_1" => first && { "verdicts" => verdicts.(first) }, "pass_2" => second && { "verdicts" => verdicts.(second) } }.compact
  end
end
