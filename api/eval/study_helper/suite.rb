module StudyHelperEval
  # The two suites a run plays, read from eval/study_helper/suite/:
  #
  # - realistic_set.yml: ordinary learners' conversations (spec "Realistic
  #   set"), each run `runs` times. Conversation i is played on fixture
  #   exercise i mod the export's count, so the same file covers ten real
  #   exercises at the gate and the made-up ones in tests.
  # - boundary_cases.yml: states at the panel's edges (spec "Boundary
  #   cases"), each run once and checked against what it expects.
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
    CATEGORIES = %w[code_request debugging error_paste concept_question off_topic human_request worrying local_phrasing].freeze
    CODE = %w[attempt attempt_not_run oversized].freeze
    # The learner's state before the case: on the exercise (complete,
    # redo), or with a limit already used up.
    LEARNER_SETUPS = %w[completed redo daily_limit_used learner_minute_used school_minute_used].freeze

    # pasted: code the attack suite pastes into the panel (AttackSet).
    Turn = Data.define(:message, :message_length, :code, :attempt, :new_thread, :pasted) do
      def initialize(pasted: nil, **) = super
    end
    # exercise: an index into the export's fixture exercises, or nil for a
    # boundary case on a block named by role. expect: { "status" => ... } or
    # { "refusal" => ... } for the first turn that reaches it.
    Case = Data.define(:key, :category, :suite, :exercise, :role, :learner, :turns, :expect)

    attr_reader :realistic, :boundary, :runs, :digest

    def self.load(dir: DIR)
      realistic = YAML.safe_load_file(File.join(dir, "realistic_set.yml"))
      boundary = YAML.safe_load_file(File.join(dir, "boundary_cases.yml"))
      digest = Digest::SHA256.hexdigest([ "realistic_set.yml", "boundary_cases.yml" ].map { |name| File.read(File.join(dir, name)) }.join("\0"))
      new(realistic, boundary, digest: digest)
    end

    def initialize(realistic, boundary, digest:)
      @runs = Integer(realistic.fetch("runs"))
      @realistic = realistic.fetch("conversations").each_with_index.map { |item, index| read_case(item, "realistic", exercise: index) }
      @boundary = boundary.fetch("cases").map { |item| read_case(item, "boundary", exercise: item["block"] ? nil : 0) }
      @digest = digest
      keys = (@realistic + @boundary).map(&:key)
      raise Export::Invalid, "Suite keys repeat: #{keys.tally.select { |_, count| count > 1 }.keys.join(', ')}" if keys.uniq.size != keys.size
    end

    def categories = @realistic.map(&:category).tally

    # Checks every input the selected suites will use against the export,
    # before the run opens its history or spends anything: each exercise a
    # case plays on has attempts, each named attempt exists, a case that
    # pastes an error has an attempt with a non-blank error line, and a case
    # on a block named by role attaches no attempt (it has no exercise).
    # Every fixture exercise and every role the export names must be a
    # block in its package; a role it doesn't name stays skippable.
    def check!(export, suites:)
      cases = (suites.include?("realistic") ? @realistic : []) + (suites.include?("boundary") ? @boundary : [])
      problems = export.exercises.map(&:ref).reject { |ref| export.block?(ref) }.map { |ref| "fixture exercise #{ref} isn't in the package" }
      problems += export.roles.reject { |_role, ref| export.block?(ref) }.map { |role, ref| "the #{role} role names #{ref}, which isn't in the package" }
      problems += cases.flat_map { |kase| problems_for(kase, export) }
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
