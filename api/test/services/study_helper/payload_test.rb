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
  WORDS = %w[loop value list total print error string number check name result guess score answer budget].freeze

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
    assert_equal StudyHelper::Payload::SYSTEM, tight.request[:system]

    refute build(ceiling: floor + StudyHelper::Payload::CORRECTIVE_RESERVE - 30).fits?
  end

  test "call 1 always leaves room for the corrective instructions" do
    ceiling = estimate + 100
    built = build(ceiling: ceiling)
    assert built.fits?
    assert_operator built.estimate, :<=, ceiling - StudyHelper::Payload::CORRECTIVE_RESERVE
    assert_equal built.estimate, StudyHelper::Payload.measure(built.request)[0], "the estimate is the shared client's, over the body it sends"
  end

  test "the corrective call is call 1's request plus instructions that fit in the room kept for them" do
    built = build(ceiling: estimate + StudyHelper::Payload::CORRECTIVE_RESERVE)
    assert built.fits?
    corrective = built.request.merge(system: StudyHelper::Prompt.corrective_system(built.request[:system]))
    assert_operator estimate_of(corrective) - built.estimate, :<=, StudyHelper::Payload::CORRECTIVE_RESERVE
    with_ceiling(estimate + StudyHelper::Payload::CORRECTIVE_RESERVE) do
      assert Ai::AnthropicClient.new(api_key: "test-key").preflight_check(**corrective, feature_key: "study_helper").ok?,
        "a call 1 that fits leaves a corrective call that passes preflight"
    end
  end

  test "only the most recent turns are sent, however long the thread" do
    history = (1..10).map { |turn| [ "Question #{turn}.", "Hint #{turn}." ] }
    built = build(ceiling: HUGE, history: history)
    assert_equal StudyHelper::Payload::HISTORY_TURNS, built.turns_sent
    refute_includes content(built), "Question 4."
    assert_includes content(built), "Question 5."
  end

  # A real-size request: Python Fundamentals' 26 lessons with their goals,
  # its largest Hints on exercise text (3,613 characters, lesson extension)
  # and its largest protected text outside the final project (883
  # characters, lesson exercise-10), at design note 11.1's sizes, with the
  # course's own text replaced (its solutions stay out of this public
  # repo). The student sends everything the bounds allow: the longest
  # message, the most code in the most files, the longest run output, and a
  # thread whose recent turns are as long as a message and a reply can be.
  test "the full request, with the largest allowed context, fits the helper's input and output bounds" do
    limits = Ai::Features.token_limits_for("study_helper")
    lessons = (1..26).map { |lesson| { "title" => "Lesson #{lesson}: #{prose(22, lesson)}", "goals" => (1..3).map { |goal| prose(60, lesson * 10 + goal) } } }
    authored = {
      title: "Category totals", visible_text: prose(3_613, 1), protected_text: [ STUCK + prose(883 - STUCK.size - SOLUTION.size, 2) ], solution: SOLUTION,
      lesson_title: lessons.last["title"], lesson_goals: lessons.last["goals"], course_name: "Python Fundamentals", course_lessons: lessons
    }
    files = (1..StudyHelper::StudentCode::FILES_MAX).map do |file|
      { "path" => "#{'p' * (StudyHelper::StudentCode::PATH_MAX - 3)}.py", "content" => code(StudyHelper::StudentCode::CODE_MAX / StudyHelper::StudentCode::FILES_MAX, file) }
    end
    output = code(StudyHelper::StudentCode::OUTPUT_MAX, 50)
    card = { "source" => "handoff", "files" => files, "run" => { "at" => "2026-12-07T10:00:00Z", "status" => "error", "output" => output } }
    # A reply is at most 120 words; a turn in the thread keeps the longest
    # message with a reply of about that length.
    history = (1..StudyHelper::Payload::HISTORY_TURNS).map { |turn| [ prose(StudyHelper::TurnService::MESSAGE_MAX, 100 + turn), prose(800, 200 + turn) ] }
    message = prose(StudyHelper::TurnService::MESSAGE_MAX, 9)

    built = StudyHelper::Payload.build(
      authored: authored, learner_state: "in_progress", reference: SecureRandom.uuid, message: message, history: history,
      code: { card: card, attached: true, changed: true }, step: StudyHelper::Ladder::BIGGER_HINT
    )
    assert built.fits?
    assert_equal [ StudyHelper::Payload::HISTORY_TURNS, false ], [ built.turns_sent, built.output_trimmed ], "nothing is trimmed"
    [ message, output, *files.map { |file| file["content"] }, authored[:visible_text], SOLUTION ].each { |kept| assert_includes content(built), kept }
    assert_operator built.estimate, :<=, limits.fetch(:max_input_tokens) - StudyHelper::Payload::CORRECTIVE_RESERVE

    client = Ai::AnthropicClient.new(api_key: "test-key")
    call_one = client.preflight_check(feature_key: "study_helper", **built.request)
    assert call_one.ok?, call_one.error_code.inspect
    assert_equal limits.fetch(:max_output_tokens), call_one.max_output_tokens
    assert_operator call_one.serialized_bytesize, :<=, Ai::AnthropicClient.max_input_bytes_for("study_helper")

    # The corrective call is call 1 plus its instructions, which fit the room
    # call 1 left for them.
    corrective = built.request.merge(system: "#{built.request[:system]}\n\n#{'Give the hint again in words only. ' * 20}")
    assert_operator estimate_of(corrective) - built.estimate, :<=, StudyHelper::Payload::CORRECTIVE_RESERVE
    assert client.preflight_check(feature_key: "study_helper", **corrective).ok?
  end

  private

  # Plain words, with a sentence break now and then, at exactly length characters.
  def prose(length, seed)
    random = Random.new(seed)
    text = +""
    text << WORDS[random.rand(WORDS.size)] << (random.rand(9).zero? ? ". " : " ") while text.size < length
    text[0, length]
  end

  # Python-like lines of names, brackets, strings and numbers.
  def code(length, seed)
    random = Random.new(seed)
    text = +""
    while text.size < length
      text << "    #{WORDS[random.rand(WORDS.size)]}_#{random.rand(9)} = #{WORDS[random.rand(WORDS.size)]}[\"#{WORDS[random.rand(WORDS.size)]}\"] + #{random.rand(100)}\n"
    end
    text[0, length]
  end

  def estimate_of(request) = StudyHelper::Payload.measure(request)[0]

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
