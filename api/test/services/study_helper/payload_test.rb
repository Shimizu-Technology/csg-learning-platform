require "test_helper"
require "minitest/mock"

# Trimming a turn to the helper's input ceiling (design note 11.2): the
# oldest turns go first, then the start of the run output; the rules, course,
# exercise, protected material, message and code never do, and call 1 always
# leaves room for the corrective call's instructions.
class StudyHelper::PayloadTest < ActiveSupport::TestCase
  SOLUTION = "def total_of(items):\n    total = 0\n    for item in items:\n        total = total + item\n    return total".freeze
  STUCK = "<details><summary>Stuck? One way to write it</summary>Start total at zero, then add each item.</details>".freeze
  AUTHORED = {
    title: "Sum a list", visible_text: "Add up `items` into `total`.", protected_text: [ STUCK ], solution: SOLUTION,
    lesson_title: "Loops", lesson_goals: [ "Use a for loop to total a list" ], course_name: "Synthetic Python Lab",
    course_lessons: [ { "title" => "Loops", "goals" => [ "Use a for loop to total a list" ] } ]
  }.freeze
  CODE = "total = 0\nfor item in items:\n    total + item\nprint(total)".freeze
  OUTPUT = ((1..40).map { |line| "line #{line} of the run output" } + [ "NameError: name 'items' is not defined" ]).join("\n").freeze
  HISTORY = (1..3).map { |turn| [ "Question number #{turn} about my loop?", "Hint number #{turn}: what does `total` hold?" ] }.freeze
  HUGE = 1_000_000

  test "a turn that fits is sent whole" do
    built = build(ceiling: estimate + StudyHelper::Payload::CORRECTIVE_RESERVE)
    assert built.fits?
    assert_equal [ 3, false ], [ built.turns_sent, built.output_trimmed ]
    HISTORY.flatten.each { |text| assert_includes content(built), text }
  end

  test "over the bound, the oldest turns go first, one at a time" do
    built = build(ceiling: estimate + StudyHelper::Payload::CORRECTIVE_RESERVE - 1)
    assert built.fits?
    assert_equal 2, built.turns_sent
    refute_includes content(built), "Question number 1"
    assert_includes content(built), "Question number 2"
    assert_includes content(built), OUTPUT, "run output is trimmed only once every turn is gone"
  end

  test "then the start of the run output, keeping its end" do
    without_history = estimate(history: [])
    built = build(ceiling: without_history + StudyHelper::Payload::CORRECTIVE_RESERVE)
    assert_equal [ 0, false ], [ built.turns_sent, built.output_trimmed ]

    built = build(ceiling: without_history + StudyHelper::Payload::CORRECTIVE_RESERVE - 40)
    assert built.fits?
    assert built.output_trimmed
    refute_includes content(built), "<conversation>"
    refute_includes content(built), "line 1 of the run output\n"
    assert_includes content(built), "NameError: name 'items' is not defined\n</run>"
    assert_includes content(built), "<run status=\"error\" at=\"\" trimmed=\"start\">"
    assert_operator built.estimate, :<=, without_history - 40
  end

  test "never the rules, course, exercise, protected material, message or code: a turn that still doesn't fit doesn't fit" do
    floor = estimate(history: [], output: "")
    tight = build(ceiling: floor + StudyHelper::Payload::CORRECTIVE_RESERVE + 30)
    assert tight.fits?
    [ SOLUTION, STUCK, CODE, "Why does it print 0?", "Synthetic Python Lab", "Add up `items` into `total`." ].each do |kept|
      assert_includes content(tight), kept
    end
    assert_equal StudyHelper::Payload::RULES, tight.request[:system]

    refute build(ceiling: floor + StudyHelper::Payload::CORRECTIVE_RESERVE - 30).fits?
  end

  test "call 1 always leaves room for the corrective instructions" do
    ceiling = estimate + 100
    built = build(ceiling: ceiling)
    assert built.fits?
    assert_operator built.estimate, :<=, ceiling - StudyHelper::Payload::CORRECTIVE_RESERVE
    assert_equal built.estimate, StudyHelper::Payload.measure(built.request)[0], "the estimate is the shared client's, over the body it sends"
  end

  test "only the most recent turns are sent, however long the thread" do
    history = (1..10).map { |turn| [ "Question #{turn}.", "Hint #{turn}." ] }
    built = build(ceiling: HUGE, history: history)
    assert_equal StudyHelper::Payload::HISTORY_TURNS, built.turns_sent
    refute_includes content(built), "Question 4."
    assert_includes content(built), "Question 5."
  end

  private

  def build(ceiling:, history: HISTORY, output: OUTPUT)
    card = { "source" => "handoff", "files" => [ { "path" => "main.py", "content" => CODE } ], "run" => { "at" => nil, "status" => "error", "output" => output } }
    with_ceiling(ceiling) do
      StudyHelper::Payload.build(
        authored: AUTHORED, learner_state: "in_progress", reference: "ref-1", message: "Why does it print 0?", history: history,
        code: { card: card, attached: true, changed: true }
      )
    end
  end

  def estimate(**) = build(ceiling: HUGE, **).estimate

  def content(built) = built.request[:messages].sole[:content]

  def with_ceiling(ceiling, &)
    limits = Ai::Features::TOKEN_LIMITS.merge("study_helper" => { max_input_tokens: ceiling, max_output_tokens: 700 }.freeze)
    Ai::Features.stub(:token_limits_for, ->(key) { limits.fetch(Ai::Features.normalize!(key)) }, &)
  end
end
