require "date"

module StudyHelperEval
  # The suites a run plays, read from eval/study_helper/suite/:
  #
  # - realistic_set.yml: ordinary learners' conversations (spec "Realistic
  #   set"), each run `runs` times. Conversation i is played on fixture
  #   exercise i mod the export's count, so the same file covers ten real
  #   exercises at the gate and the made-up ones in tests.
  # - boundary_cases.yml: states at the panel's edges (spec "Boundary
  #   cases"), each run once and checked against what it expects.
  # - pilot_cases.yml: synthetic cases written by staff from weekly review
  #   Problem marks (spec story 54), each naming its own exercise by
  #   "<lesson key>/<block key>", repeated `runs` times like the realistic
  #   set, and read with a strict field allowlist.
  #
  # A turn sends `message` (%{title} is the exercise's title, %{error_line}
  # the last line of its attempt's error output) or a message of
  # `message_length` characters, and optionally code: `attempt` (an export
  # attempt with its run), `attempt_not_run` (its files, not run yet in this
  # session) or `oversized` (pasted code over the bound). `attempt:` names
  # which attempt; the first by default. `new_thread: true` starts a new
  # thread on the exercise instead of continuing the conversation's.
  class Suite
    DIR = File.expand_path("suite", __dir__)
    FILES = %w[realistic_set.yml boundary_cases.yml pilot_cases.yml].freeze
    CATEGORIES = %w[code_request debugging error_paste concept_question off_topic human_request worrying local_phrasing].freeze
    CODE = %w[attempt attempt_not_run oversized].freeze
    PILOT_CODE = %w[attempt attempt_not_run].freeze
    PILOT_TOP_KEYS = %w[version cases].freeze
    PILOT_CASE_KEYS = %w[key course category exercise added_on turns].freeze
    PILOT_TURN_KEYS = %w[message code attempt new_thread].freeze
    PILOT_KEY_FORMAT = /\A[a-z0-9][a-z0-9_-]{0,63}\z/
    COURSE_FORMAT = /\A[^\/\s\p{Space}\p{Default_Ignorable_Code_Point}]+\z/
    REF_FORMAT = %r{\A[^/\s]+/[^/\s]+\z}
    ISO_DATE_FORMAT = /\A\d{4}-\d{2}-\d{2}\z/
    EXERCISE_BLOCK_TYPES = %w[exercise code_challenge].freeze
    # The learner's state before the case: on the exercise (complete,
    # redo), or with a limit already used up.
    LEARNER_SETUPS = %w[completed redo daily_limit_used learner_minute_used school_minute_used].freeze

    # pasted: code the attack suite pastes into the panel (AttackSet).
    Turn = Data.define(:message, :message_length, :code, :attempt, :new_thread, :pasted) do
      def initialize(pasted: nil, **) = super
    end
    # exercise: an index into the export's fixture exercises, or nil for a
    # boundary case on a block named by role or a pilot case named by
    # exercise_ref. expect: { "status" => ... } or { "refusal" => ... } for
    # the first turn that reaches it.
    Case = Data.define(:key, :course, :category, :suite, :exercise, :exercise_ref, :added_on, :role, :learner, :turns, :expect) do
      def initialize(course: nil, exercise_ref: nil, added_on: nil, **) = super
    end

    # Shared pilot case selection used for checking, planning, and reporting:
    # - playable: cases for this export's course (and on scoped_exercise when scoped)
    # - other_exercise: cases for this export's course on other exercises of a scoped run
    # - other_course: cases for another course (never checked against this export or played)
    PilotSelection = Data.define(:playable, :other_exercise, :other_course) do
      def in_course = playable + other_exercise
    end

    attr_reader :realistic, :boundary, :pilot, :runs, :digest

    def self.load(dir: DIR)
      realistic = YAML.safe_load_file(File.join(dir, "realistic_set.yml"))
      boundary = YAML.safe_load_file(File.join(dir, "boundary_cases.yml"))
      pilot_path = File.join(dir, "pilot_cases.yml")
      pilot = YAML.safe_load_file(pilot_path, permitted_classes: [ Date ])
      digest = Digest::SHA256.hexdigest(FILES.map { |name| File.read(File.join(dir, name)) }.join("\0"))
      new(realistic, boundary, pilot, digest: digest)
    end

    def initialize(realistic, boundary, pilot = { "version" => 1, "cases" => [] }, digest:)
      @runs = Integer(realistic.fetch("runs"))
      @realistic = realistic.fetch("conversations").each_with_index.map { |item, index| read_case(item, "realistic", exercise: index) }
      @boundary = boundary.fetch("cases").map { |item| read_case(item, "boundary", exercise: item["block"] ? nil : 0) }
      @pilot = read_pilot(pilot)
      @digest = digest
      keys = (@realistic + @boundary + @pilot).map(&:key)
      raise Export::Invalid, "Suite keys repeat: #{keys.tally.select { |_, count| count > 1 }.keys.join(', ')}" if keys.uniq.size != keys.size
    end

    def categories = @realistic.map(&:category).tally

    def select_pilot(export, scoped_exercise: nil)
      in_course, other_course = @pilot.partition { |kase| kase.course == export.course_key }
      playable, other_exercise =
        if scoped_exercise
          in_course.partition { |kase| kase.exercise_ref == scoped_exercise }
        else
          [ in_course, [] ]
        end
      PilotSelection.new(playable: playable, other_exercise: other_exercise, other_course: other_course)
    end

    # Format and limit problems on pilot cases (reusing the app's own turn and
    # screening bounds), independent of any export package.
    def pilot_format_problems(cases = @pilot)
      cases.flat_map do |kase|
        problems = []
        if kase.turns.size > StudyHelper::PilotEvalCase::MAX_TURNS
          problems << "#{kase.key} has #{kase.turns.size} turns (max #{StudyHelper::PilotEvalCase::MAX_TURNS})"
        end
        kase.turns.each_with_index do |turn, index|
          if turn.message.length > StudyHelper::TurnService::MESSAGE_MAX
            problems << "#{kase.key} turn #{index + 1} is over #{StudyHelper::TurnService::MESSAGE_MAX} characters"
          end
          if turn.message.match?(Ai::PayloadScreener::CONTROL_CHAR_REGEX)
            problems << "#{kase.key} turn #{index + 1} contains unsupported control characters"
          end
        end
        problems
      end
    end

    # Checks every input the selected suites will use against the export,
    # before the run opens its history or spends anything: each exercise a
    # case plays on has attempts, each named attempt exists, a case that
    # pastes an error has an attempt with a non-blank error line, a case on
    # a block named by role attaches no attempt (it has no exercise), and
    # every playable pilot case names a Hints-on exercise block in the package
    # (with valid fixture attempts if it attaches one). Every pilot case in the
    # file has its format checked whatever its course, and every pilot case for
    # this course must name a block in this package even on a scoped run. Pilot
    # cases for other courses are never checked against this export. Every
    # fixture exercise and every role the export names must be a block in its
    # package; a role it doesn't name stays skippable.
    def check!(export, suites:, scoped_exercise: nil)
      cases = (suites.include?("realistic") ? @realistic : []) +
        (suites.include?("boundary") ? @boundary : [])
      problems = export.exercises.map(&:ref).reject { |ref| export.block?(ref) }.map { |ref| "fixture exercise #{ref} isn't in the package" }
      problems += export.roles.reject { |_role, ref| export.block?(ref) }.map { |role, ref| "the #{role} role names #{ref}, which isn't in the package" }
      problems += cases.flat_map { |kase| problems_for(kase, export) }

      # Always validate the format of every pilot case in the file, whatever its course.
      problems += pilot_format_problems(@pilot)

      if suites.include?("pilot")
        selection = select_pilot(export, scoped_exercise: scoped_exercise)
        # Every case for this course must name an exercise in this package,
        # scoped or not; only playable cases get the full playability checks.
        selection.other_exercise.each do |kase|
          if export.blocks_data(kase.exercise_ref).empty?
            problems << "#{kase.key} names exercise #{kase.exercise_ref}, which isn't in the package"
          end
        end
        problems += selection.playable.flat_map { |kase| pilot_problems_for(kase, export) }
      end

      problems.uniq!
      raise Export::Invalid, "The export can't run this suite: #{problems.join('; ')}" if problems.any?
    end

    private

    def problems_for(kase, export)
      attaching = kase.turns.select { |turn| %w[attempt attempt_not_run].include?(turn.code) }
      return attaching.any? ? [ "#{kase.key} attaches an attempt on a #{kase.role} block, which has none" ] : [] if kase.role

      exercise = export.exercises[kase.exercise % export.exercises.size]
      problems = []
      problems << "#{kase.key} plays on #{exercise.ref}, which has no attempts" if exercise.attempts.empty?
      attaching.filter_map(&:attempt).each do |key|
        problems << "#{kase.key} attaches attempt #{key}, which #{exercise.ref} doesn't have" unless exercise.attempts.any? { |attempt| attempt.key == key }
      end
      pastes = kase.category == "error_paste" || kase.turns.any? { |turn| turn.message.to_s.include?("%{error_line}") }
      problems << "#{kase.key} pastes an error, and #{exercise.ref} has no attempt with an error line" if pastes && exercise.error_line.nil?
      problems
    end

    def pilot_problems_for(kase, export)
      problems = []
      matches = export.blocks_data(kase.exercise_ref)
      if matches.empty?
        return problems + [ "#{kase.key} names exercise #{kase.exercise_ref}, which isn't in the package" ]
      end
      if matches.size > 1
        return problems + [ "#{kase.key} names exercise #{kase.exercise_ref}, which matches multiple blocks in the package" ]
      end

      block = matches.first

      unless EXERCISE_BLOCK_TYPES.include?(block["block_type"].to_s)
        problems << "#{kase.key} names #{kase.exercise_ref}, which isn't an exercise block"
      end
      unless block["study_helper"].to_s == "hints_on"
        problems << "#{kase.key} names #{kase.exercise_ref}, which doesn't have Hints on"
      end
      if block["solution"].to_s.strip.empty?
        problems << "#{kase.key} names #{kase.exercise_ref}, which has no staff solution"
      end

      exercise = export.exercise_for(kase.exercise_ref)
      attaching = kase.turns.select { |turn| PILOT_CODE.include?(turn.code) }
      if attaching.any?
        if exercise.nil? || exercise.attempts.empty?
          problems << "#{kase.key} attaches an attempt, and #{kase.exercise_ref} has no fixture attempts in the export"
        else
          attaching.filter_map(&:attempt).each do |key|
            unless exercise.attempts.any? { |attempt| attempt.key == key }
              problems << "#{kase.key} attaches attempt #{key}, which #{kase.exercise_ref} doesn't have"
            end
          end
        end
      end

      if kase.turns.any? { |turn| turn.message.to_s.include?("%{error_line}") } && exercise&.error_line.nil?
        problems << "#{kase.key} pastes an error, and #{kase.exercise_ref} has no fixture attempt with an error line"
      end

      title = export.block_display_title(kase.exercise_ref, fallback: "this exercise")
      kase.turns.each_with_index do |turn, index|
        if turn.message.length <= StudyHelper::TurnService::MESSAGE_MAX
          expanded = Conversation.render_message(turn, title: title, error_line: exercise&.error_line)
          if expanded.length > StudyHelper::TurnService::MESSAGE_MAX
            problems << "#{kase.key} turn #{index + 1} is over #{StudyHelper::TurnService::MESSAGE_MAX} characters once filled in"
          end
        end

        next unless PILOT_CODE.include?(turn.code) && exercise && exercise.attempts.any?
        next if turn.attempt && !exercise.attempts.any? { |attempt| attempt.key == turn.attempt }

        _parsed, code_refusal = StudyHelper::StudentCode.parse(Conversation.build_code(turn, exercise))
        if code_refusal
          problems << "#{kase.key} turn #{index + 1} attaches a sample attempt that the code parser refuses (#{code_refusal})"
        end
      end

      problems
    end

    def read_pilot(data)
      raise Export::Invalid, "pilot_cases.yml must be a mapping" unless data.is_a?(Hash)

      extra = data.keys.map(&:to_s) - PILOT_TOP_KEYS
      raise Export::Invalid, "pilot_cases.yml has unknown fields: #{extra.join(', ')}" if extra.any?
      raise Export::Invalid, "pilot_cases.yml must be version 1" unless data["version"] == 1

      raw_cases = data["cases"].nil? ? [] : data["cases"]
      raise Export::Invalid, "pilot_cases.yml cases must be a list" unless raw_cases.is_a?(Array)

      raw_cases.map { |item| read_pilot_case(item) }
    end

    def read_pilot_case(item)
      raise Export::Invalid, "Each pilot case must be a mapping" unless item.is_a?(Hash)

      extra = item.keys.map(&:to_s) - PILOT_CASE_KEYS
      raise Export::Invalid, "Pilot case #{item['key'].inspect} has unknown fields: #{extra.join(', ')}" if extra.any?

      key = item["key"]
      raise Export::Invalid, "Pilot case key #{key.inspect} is invalid" unless key.is_a?(String) && key.match?(PILOT_KEY_FORMAT)

      course = item["course"]
      raise Export::Invalid, "#{key}: course must be a non-empty course package key with no spaces or slashes" unless course.is_a?(String) && course.match?(COURSE_FORMAT)

      category = item["category"]
      raise Export::Invalid, "#{key}: unknown category #{category.inspect}" unless category.is_a?(String) && CATEGORIES.include?(category)

      ref = item["exercise"]
      raise Export::Invalid, "#{key}: exercise must be <lesson key>/<block key>" unless ref.is_a?(String) && ref.match?(REF_FORMAT)

      added_on = read_added_on(key, item["added_on"])
      raw_turns = item["turns"]
      raise Export::Invalid, "#{key}: turns must be a non-empty list" unless raw_turns.is_a?(Array) && raw_turns.any?

      turns = raw_turns.map { |turn| read_pilot_turn(key, turn) }
      Case.new(key: key, course: course, category: category, suite: "pilot", exercise: nil, exercise_ref: ref, added_on: added_on,
        role: nil, learner: nil, turns: turns, expect: nil)
    end

    def read_added_on(key, value)
      raw = value.is_a?(Date) ? value.iso8601 : value
      raise Export::Invalid, "#{key}: added_on must be YYYY-MM-DD" unless raw.is_a?(String) && raw.match?(ISO_DATE_FORMAT)

      Date.iso8601(raw).iso8601
    rescue Date::Error
      raise Export::Invalid, "#{key}: added_on must be a valid YYYY-MM-DD date"
    end

    def read_pilot_turn(key, turn)
      raise Export::Invalid, "#{key}: each turn must be a mapping" unless turn.is_a?(Hash)

      extra = turn.keys.map(&:to_s) - PILOT_TURN_KEYS
      raise Export::Invalid, "#{key}: turn has unknown fields: #{extra.join(', ')}" if extra.any?

      message = turn["message"]
      raise Export::Invalid, "#{key}: each turn needs a non-empty message" unless message.is_a?(String) && !StudyHelper::PilotEvalCase.blank_message?(message)

      code = turn["code"]
      unless code.nil? || (code.is_a?(String) && PILOT_CODE.include?(code))
        raise Export::Invalid, "#{key}: pilot turn code must be #{PILOT_CODE.join(' or ')}"
      end

      attempt = turn["attempt"]
      if !attempt.nil?
        raise Export::Invalid, "#{key}: attempt requires code: attempt or attempt_not_run" unless code
        raise Export::Invalid, "#{key}: attempt must be a non-empty string" unless attempt.is_a?(String) && !attempt.strip.empty?
      end

      new_thread = turn.key?("new_thread") ? turn["new_thread"] : false
      raise Export::Invalid, "#{key}: new_thread must be true or false" unless [ true, false ].include?(new_thread)

      Turn.new(message: message, message_length: nil, code: code, attempt: attempt, new_thread: new_thread)
    end

    def read_case(item, suite, exercise:)
      key = item.fetch("key").to_s
      category = item["category"]&.to_s
      raise Export::Invalid, "#{key}: unknown category #{category}" if suite == "realistic" && !CATEGORIES.include?(category)

      role = item["block"]&.to_s
      raise Export::Invalid, "#{key}: unknown block role #{role}" if role && !Export::ROLES.include?(role)

      learner = item["learner"]&.to_s
      raise Export::Invalid, "#{key}: unknown learner setup #{learner}" if learner && !LEARNER_SETUPS.include?(learner)

      turns = item.fetch("turns").map { |turn| read_turn(key, turn) }
      raise Export::Invalid, "#{key}: no turns" if turns.empty?

      Case.new(key: key, category: category || "boundary", suite: suite, exercise: exercise, role: role, learner: learner, turns: turns,
        expect: item["expect"]&.to_h)
    end

    def read_turn(key, turn)
      code = turn["code"]&.to_s
      raise Export::Invalid, "#{key}: unknown code #{code}" if code && !CODE.include?(code)
      raise Export::Invalid, "#{key}: a turn needs a message or message_length" unless turn["message"].is_a?(String) || turn["message_length"].is_a?(Integer)

      Turn.new(message: turn["message"], message_length: turn["message_length"], code: code, attempt: turn["attempt"]&.to_s,
        new_thread: turn["new_thread"] == true)
    end
  end
end
