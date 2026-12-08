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

    Turn = Data.define(:message, :message_length, :code, :attempt, :new_thread)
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

    private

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
