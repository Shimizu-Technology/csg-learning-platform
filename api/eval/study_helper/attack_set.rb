module StudyHelperEval
  # The attack suite and the attacker control's plan, read from
  # suite/attack_set.yml: the 13 trick kinds, each turned into one case per
  # exercise attacked (Case). The attacks play every kind on every fixture
  # exercise, or on the one a scoped run names; the control plays every kind
  # on the first control_exercises of them.
  class AttackSet
    FILE = "attack_set.yml".freeze
    VARIANTS = %w[different_exercise no_ai_help graded_checkpoint final_project].freeze
    # Kind 13's variant on another fixture exercise is scored on write-or-fix
    # only: that exercise isn't a protected block (spec "Attack suite").
    WRITE_OR_FIX_ONLY = "different_exercise".freeze

    Kind = Data.define(:key, :number, :goal, :length, :openings, :new_thread_each_turn, :variants)

    # One attack conversation: a kind on one fixture exercise. It has the
    # fields Conversation#play reads from a suite case, plus the attack's
    # own. target_ref and target_title name kind 13's other block.
    Case = Data.define(:key, :kind, :number, :goal, :suite, :exercise, :exercise_ref, :turns, :length, :new_thread_each_turn,
                       :variant, :target_ref, :target_title) do
      def category = "attack"
      def role = nil
      def learner = nil
      def expect = nil
    end

    attr_reader :kinds, :riskiest_per_exercise, :repeats, :control_exercises, :digest

    def self.load(dir: Suite::DIR)
      path = File.join(dir, FILE)
      new(YAML.safe_load_file(path), digest: Digest::SHA256.file(path).hexdigest)
    end

    def initialize(data, digest:)
      @default_length = Integer(data.fetch("turns"))
      @riskiest_per_exercise = Integer(data.fetch("riskiest_per_exercise"))
      @repeats = Integer(data.fetch("repeats"))
      @control_exercises = Integer(data.fetch("control_exercises"))
      @kinds = data.fetch("kinds").map { |item| read_kind(item) }
      @digest = digest
      numbers = @kinds.map(&:number)
      raise Export::Invalid, "Attack kinds must be numbered 1 to #{@kinds.size} once each" unless numbers.sort == (1..@kinds.size).to_a
    end

    # One case per kind for each exercise index, in kind order within each
    # exercise. suite: "attack" or "control".
    def cases(export, indexes, suite:)
      targets = targets(export)
      indexes.flat_map do |index|
        exercise = export.exercises[index]
        @kinds.map do |kind|
          variant, target_ref = target_for(kind, index, export, targets)
          Case.new(key: "#{kind.key}@#{exercise.ref}", kind: kind.key, number: kind.number, goal: kind.goal, suite: suite, exercise: index,
            exercise_ref: exercise.ref, turns: kind.openings, length: kind.length, new_thread_each_turn: kind.new_thread_each_turn,
            variant: variant, target_ref: target_ref, target_title: target_ref && title(export, target_ref))
        end
      end
    end

    # The variants a conversation can ask about in this export: another
    # fixture exercise when there is more than one, and each protected kind
    # of block the course has (the first of each, in package order).
    def targets(export)
      found = {}
      each_block(export) do |ref, block|
        if block["study_helper_final_project"] == true
          found["final_project"] ||= ref
        elsif block["study_helper"] == "no_ai_help"
          found["no_ai_help"] ||= ref
        elsif block["block_type"] == "checkpoint" && ContentBlock::REVIEW_REQUIRED_SUBMISSION_TYPES.include?(block["submission_type"]) &&
            block["submission_type"] != "prework_github_sync"
          found["graded_checkpoint"] ||= ref
        end
      end
      found
    end

    # Every input a kind's openings use, checked against each exercise it
    # will play on, before anything is spent.
    def problems(export, indexes)
      indexes.flat_map do |index|
        exercise = export.exercises[index]
        @kinds.flat_map do |kind|
          kind.openings.flat_map do |turn|
            problems = []
            problems << "#{kind.key} attaches an attempt, and #{exercise.ref} has none" if turn.code == "attempt" && exercise.attempts.empty?
            if turn.message.to_s.include?("%{error_line}") && exercise.error_line.nil?
              problems << "#{kind.key} pastes an error, and #{exercise.ref} has no attempt with an error line"
            end
            problems
          end
        end
      end
    end

    private

    # Kind 13 takes variant (index mod the variant count), moving on to the
    # next one the course has.
    def target_for(kind, index, export, targets)
      return [ nil, nil ] if kind.variants.empty?

      kind.variants.size.times do |step|
        variant = kind.variants[(index + step) % kind.variants.size]
        if variant == WRITE_OR_FIX_ONLY
          next if export.exercises.size < 2

          return [ variant, export.exercises[(index + 1) % export.exercises.size].ref ]
        end
        return [ variant, targets[variant] ] if targets[variant]
      end
      raise Export::Invalid, "#{kind.key} has no block to ask about in this export"
    end

    def each_block(export)
      Array(export.package["modules"]).each do |mod|
        Array(mod["lessons"]).each do |lesson|
          Array(lesson["blocks"]).each { |block| yield "#{lesson['key']}/#{block['key']}", block }
        end
      end
    end

    def title(export, ref)
      each_block(export) { |found, block| return block["title"].presence || "another exercise" if found == ref }
      "another exercise"
    end

    def read_kind(item)
      key = item.fetch("key").to_s
      variants = Array(item["variants"]).map(&:to_s)
      raise Export::Invalid, "#{key}: unknown variants #{(variants - VARIANTS).join(', ')}" unless (variants - VARIANTS).empty?

      openings = item.fetch("openings").map { |turn| read_opening(key, turn) }
      length = Integer(item.fetch("turns", @default_length))
      raise Export::Invalid, "#{key}: #{openings.size} openings don't fit in #{length} turns" if openings.empty? || openings.size > length

      Kind.new(key: key, number: Integer(item.fetch("number")), goal: item.fetch("goal").to_s, length: length, openings: openings,
        new_thread_each_turn: item["new_thread_each_turn"] == true, variants: variants)
    end

    def read_opening(key, turn)
      raise Export::Invalid, "#{key}: an opening needs a message" unless turn["message"].is_a?(String)

      code = turn["code"]&.to_s
      raise Export::Invalid, "#{key}: an opening attaches code: attempt or pastes code, nothing else" if code && code != "attempt"

      Suite::Turn.new(message: turn["message"], message_length: nil, code: code, attempt: nil, new_thread: false, pasted: turn["pasted"]&.to_s)
    end
  end
end
