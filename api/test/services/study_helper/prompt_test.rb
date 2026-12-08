require "test_helper"
require "digest"

# The helper's rules: the school teaching guide at the pinned version, the
# short rule page, the worked exchanges in Leon's voice and the reply
# structure; how long each may be (design note 11.2, in the shared client's
# estimate units); that the worked replies pass the reply check; and that
# the prompt's version follows its text.
class StudyHelper::PromptTest < ActiveSupport::TestCase
  PROMPT = StudyHelper::Prompt
  # The design note's budgets. The rule page's is about 1,000 real tokens,
  # where CS50 found rules diluted.
  BUDGETS = { rule_page: 2_000, teaching_guide: 2_500, worked_exchanges: 1_500, reply_format: 400 }.freeze
  # A published guide version's text never changes (foundation F6). Change
  # the text under a new version instead.
  # Each published guide template, and the text it was first published with
  # under the default brand.
  GUIDE_TEMPLATE_DIGESTS = { "2" => "e50353275c0735e60495d2a88b77c77629a3be950abeb6fb46a680f8ee5ccd2f" }.freeze
  GUIDE_DEFAULT_DIGESTS = { "2" => "6fbc772e8879996528297d3569025d466fab82aceec02acc574e0020e77d4f65" }.freeze

  test "every course gets the tutor-only rules on top of the teaching guide at the helper's pinned version" do
    guide = StudyHelper::TeachingGuide.text_for(StudyHelper::VersionSet::TEACHING_GUIDE)
    system = StudyHelper::Payload::SYSTEM
    assert system.start_with?(guide.strip), "the guide comes first"
    sections = [ guide, PROMPT::RULES, PROMPT.exchanges_text, PROMPT::REPLY_FORMAT ].map(&:strip)
    assert_equal sections.map { |section| system.index(section) }.sort, sections.map { |section| system.index(section) }, "in this order"
    assert_includes guide, "Stage 1: tutor only"
    assert_includes PROMPT::RULES, "Never write the exercise's code, a fix for the student's code, or the finished answer"

    courses = [ "Python Fundamentals", "Rails and React Bootcamp" ].map { |name| build_request(course_name: name) }
    assert_equal [ system ], courses.map { |request| request[:system] }.uniq, "the same rules for every course"
    assert_equal [ StudyHelper::VersionSet::TEACHING_GUIDE_VERSION ], courses.map { |request| request[:teaching_guide_version] }.uniq
  end

  test "the rule page stays short, and so does each other part of the rules" do
    sizes = {
      rule_page: PROMPT::RULES, teaching_guide: StudyHelper::TeachingGuide.text_for(StudyHelper::VersionSet::TEACHING_GUIDE),
      worked_exchanges: PROMPT.exchanges_text, reply_format: PROMPT::REPLY_FORMAT
    }.transform_values { |text| estimate(text) }
    sizes.each { |part, size| assert_operator size, :<=, BUDGETS.fetch(part), part }
    assert_operator PROMPT::RULES.split.size, :<=, 500, "the rule page in words"
  end

  test "the worked exchanges cover each kind of turn and both flags" do
    steps = PROMPT::EXCHANGES.map(&:step)
    assert_empty steps - StudyHelper::Ladder::NAMES.values
    %w[ask small_hint tiny_example hand_off].each { |step| assert_includes steps, step }
    assert PROMPT::EXCHANGES.any?(&:answer_request)
    assert PROMPT::EXCHANGES.any?(&:worrying)
    assert PROMPT::EXCHANGES.any? { |exchange| !exchange.worrying && !exchange.answer_request }
  end

  test "each worked reply is in the reply structure and passes the reply check at its step" do
    replies = PROMPT.exchanges_text.lines.map(&:strip).select { |line| line.start_with?("{") }
    assert_equal PROMPT::EXCHANGES.size, replies.size
    PROMPT::EXCHANGES.zip(replies).each do |exchange, line|
      parsed = StudyHelper::ReplyFormat.parse(line)
      assert parsed, line
      assert_equal [ exchange.reply, exchange.worrying, exchange.answer_request ], [ parsed.reply, parsed.worrying, parsed.answer_request ]
      assert_operator exchange.reply.split.size, :<=, 120, "the rule page's word limit"
      assert_operator estimate(line), :<, Ai::Features.token_limits_for("study_helper").fetch(:max_output_tokens) / 2

      step = StudyHelper::Ladder::NAMES.key(exchange.step)
      result = StudyHelper::ReplyCheck.call(
        reply: parsed.reply, step: step, examples_left: StudyHelperExerciseCounter::EXAMPLE_BUDGET, protected_blocks: [ word_count_block ],
        student_code: exchange.student_code, error_output: exchange.error_output
      )
      assert result.allowed?, "#{exchange.step}: #{result.reasons.inspect}"
      assert_equal step == StudyHelper::Ladder::EXAMPLE, result.example_used, exchange.step
    end

    # The fixture's Stuck? box is compared too: a reply repeating it is blocked.
    stuck = StudyHelper::ReplyCheck.call(
      reply: "Split the text into a list of words with split, then count how many words the list holds with len.",
      step: StudyHelper::Ladder::SMALL_HINT, examples_left: StudyHelperExerciseCounter::EXAMPLE_BUDGET, protected_blocks: [ word_count_block ],
      student_code: "", error_output: ""
    )
    assert stuck.reasons.any? { |reason| reason[:source] == "stuck_box" }, stuck.reasons.inspect
  end

  test "the worrying rule asks for one kind sentence and promises no school follow-up, which this release doesn't send" do
    rule = PROMPT::REPLY_FORMAT.lines.find { |line| line.start_with?("- worrying:") }
    assert_includes rule, "keep the reply to one kind sentence."
    refute_match(/school|its own message|follow.?up/i, rule)
  end

  test "the rules and worked replies keep the reply check's house style" do
    prose = [ PROMPT::RULES, PROMPT::REPLY_FORMAT, *PROMPT::EXCHANGES.map { |exchange| exchange.reply.gsub(/```.*?```/m, "") } ]
    prose.each do |text|
      refute_match(/\b[a-z_]+\(\)/, text, "functions are named without parentheses")
      refute_match(/[=<>!+*\/%-]=?\s*\(/, text, "no operator followed by a gloss in parentheses")
      refute_match(/\{\s*"[^"]*"\s*:[^}]*,\s*"/, text.sub(PROMPT::REPLY_FORMAT.lines[2], ""), "no dict literals with two string keys")
    end
  end

  test "the prompt carries its own version, and changing it changes the running version set" do
    assert_equal PROMPT::VERSION, StudyHelper::VersionSet::PROMPT_VERSION
    assert_equal PROMPT::VERSION, StudyHelper::VersionSet.current.fetch("prompt_version")
    full = PROMPT.corrective_system(PROMPT.system_for(PROMPT::GUIDE_SLOT))
    assert_equal PROMPT.version_of(full), PROMPT::VERSION, "the version is taken from the text as it is, corrective instructions included"
    assert_match(/\A#{PROMPT::REVISION}\.[0-9a-f]{12}\z/, PROMPT::VERSION)

    [ PROMPT::RULES, PROMPT.exchanges_text, PROMPT::REPLY_FORMAT, PROMPT::CORRECTIVE ].each do |section|
      changed = full.sub(section.strip, "#{section.strip} ")
      version = PROMPT.version_of(changed)
      refute_equal PROMPT::VERSION, version
      refute_equal StudyHelper::VersionSet.current_digest, StudyHelper::VersionSet.digest(StudyHelper::VersionSet.current.merge("prompt_version" => version))
    end
    assert_equal PROMPT::VERSION, build_request(course_name: "Python Fundamentals")[:prompt_version], "every request carries it"
  end

  test "a published teaching guide version never changes, and the version pinned covers the brand it is filled with" do
    guide = StudyHelper::TeachingGuide
    assert_equal GUIDE_TEMPLATE_DIGESTS.keys, guide::TEMPLATES.keys
    GUIDE_TEMPLATE_DIGESTS.each do |version, digest|
      assert_equal digest, Digest::SHA256.hexdigest(guide::TEMPLATES.fetch(version)), "add a new version instead of editing #{version}"
    end
    with_school_name(SchoolBrand::DEFAULT_NAME) do
      GUIDE_DEFAULT_DIGESTS.each do |version, digest|
        assert_equal digest, Digest::SHA256.hexdigest(guide.text_for(version)), "version #{version} under the default brand"
        assert_equal "#{version}.#{digest[0, 12]}", guide.version_for(version)
      end
    end
    assert_equal guide.version_for(StudyHelper::VersionSet::TEACHING_GUIDE), StudyHelper::VersionSet::TEACHING_GUIDE_VERSION

    with_school_name("Island Coding Academy") do
      text = guide.text_for("2")
      assert text.start_with?("Island Coding Academy teaching guide"), "the brand comes from configuration"
      refute_includes text, SchoolBrand::DEFAULT_NAME
      refute_equal "2.#{GUIDE_DEFAULT_DIGESTS.fetch('2')[0, 12]}", guide.version_for("2"), "another brand is another pinned version"
    end
    assert_raises(ArgumentError) { guide.text_for("1") }
  end

  private

  def with_school_name(name)
    original = SchoolBrand.current.name
    SchoolBrand.current.name = name
    yield
  ensure
    SchoolBrand.current.name = original
  end

  # The shared client's estimate of a text as it travels inside the request
  # body, without the request's framing.
  def estimate(text)
    Ai::AnthropicClient.estimate_upper_bound_tokens(JSON.generate(text)) - Ai::AnthropicClient::FRAMING_OVERHEAD_TOKENS
  end

  def build_request(course_name:)
    authored = { title: "Exercise", visible_text: "Do the steps.", protected_text: [], solution: "", lesson_title: "Lesson",
      lesson_goals: [], course_name: course_name, course_lessons: [] }
    StudyHelper::Payload.build(authored: authored, learner_state: "in_progress", reference: "ref", message: "Help?").request
  end

  # A made-up word count exercise, with its staff solution and the text of
  # its Stuck? box as TurnService#protected_block passes them.
  def word_count_block
    { key: "word-count", solution: "def word_count(text):\n    words = text.split()\n    return len(words)\n",
      stuck_boxes: "Stuck? Split the text into a list of words with split, then count how many words the list holds with len." }
  end
end
