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

  private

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
