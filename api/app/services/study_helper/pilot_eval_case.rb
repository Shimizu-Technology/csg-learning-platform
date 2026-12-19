require "securerandom"
require "set"
require "yaml"

module StudyHelper
  # Builds a synthetic evaluation case from a platform owner's Problem mark
  # (spec story 54, "Problem marks become evaluation cases").
  #
  # The pilot learner is a real minor and the evaluation suite lives in a
  # public repository, so this stores nothing and produces only staff-written
  # text, a random key not derived from any id, the course package exercise
  # reference (<lesson key>/<block key>), the category and today's UTC date.
  #
  # Every submitted turn is refused (naming the turn and kind of problem,
  # never echoing learner text) when it:
  # - contains the learner's name (any part of 3+ letters on word boundaries
  #   after NFC and case folding, or their full name), email, or handle, or
  #   the cohort's or school's name;
  # - trips Ai::PayloadScreener (secrets, URLs, emails, raw IDs, handles,
  #   personal names, control characters or unredactable secret structures);
  # - copies the learner: shares a run of 6+ consecutive words with any
  #   learner message, code file or run output in the conversation, or
  #   matches a whole learner message of 3+ words after normalizing case,
  #   punctuation and whitespace.
  #
  # If any learner content in the conversation has expired or been purged,
  # the copy check cannot run and the request is refused.
  module PilotEvalCase
    # Kept identical to the evaluation suite's categories (verified by eval
    # isolation tests without app/ loading eval/).
    CATEGORIES = %w[
      code_request debugging error_paste concept_question off_topic human_request worrying local_phrasing
    ].freeze
    MAX_TURNS = 20
    MESSAGE_MAX = TurnService::MESSAGE_MAX
    COPY_RUN_WORDS = 6
    COPY_WHOLE_MIN_WORDS = 3
    MIN_NAME_PART_LETTERS = 3
    MIN_HANDLE_LENGTH = 2
    KEY_PART_FORMAT = /\A[^\/\s]+\z/

    PAYLOAD_CATEGORY_LABELS = {
      secret: "a secret or credential",
      url: "a link",
      email: "an email address",
      raw_id: "an ID",
      handle: "a handle",
      full_name: "a personal name"
    }.freeze

    Result = Data.define(:status, :eval_case, :yaml, :code, :error, :refusals) do
      def ok? = status == :ok
    end

    Corpus = Data.define(:six_grams, :whole_messages)

    module_function

    # "<lesson key>/<block key>" from the imported course package metadata,
    # or nil when the block was not imported with package keys.
    def exercise_ref(block)
      meta = block&.metadata
      return nil unless meta.is_a?(Hash)

      lesson_key = meta["package_lesson_key"].to_s.strip
      block_key = meta["package_block_key"].to_s.strip
      return nil unless lesson_key.match?(KEY_PART_FORMAT) && block_key.match?(KEY_PART_FORMAT)

      "#{lesson_key}/#{block_key}"
    end

    def build(mark:, category:, turns:, now: Time.current)
      return refuse("not_problem_mark", "Only conversations marked as a problem can become an evaluation case.") unless mark.verdict == "problem"

      thread = mark.thread
      ref = exercise_ref(thread.content_block)
      return refuse("missing_exercise_ref", "This exercise does not have a course package key yet, so it cannot be added to the evaluation suite.") unless ref
      return refuse("invalid_category", "Choose one of the evaluation categories.") unless category.is_a?(String) && CATEGORIES.include?(category)

      parsed_turns = parse_turns(turns)
      return refuse("invalid_turns", "Include between 1 and #{MAX_TURNS} learner turns.") unless parsed_turns

      student_messages = thread.messages.select { |message| message.role == "student" }
      if learner_content_purged?(thread, student_messages, now)
        return refuse(
          "learner_content_purged",
          "Learner content for this conversation has expired or been purged, so we cannot verify the new wording does not copy it."
        )
      end

      corpus = build_corpus(student_messages)
      identity_rules = build_identity_rules(thread)
      id_context = identifier_context(thread.user)

      refusals = []
      cleaned_turns = []

      parsed_turns.each_with_index do |turn, index|
        turn_number = index + 1
        turn_refusals, cleaned_message = check_turn(
          turn_number: turn_number,
          raw_message: turn[:message],
          identity_rules: identity_rules,
          id_context: id_context,
          corpus: corpus
        )
        if turn_refusals.any?
          refusals.concat(turn_refusals)
        else
          cleaned_turns << { message: cleaned_message, attach_attempt: turn[:attach_attempt] }
        end
      end

      if refusals.any?
        return Result.new(
          status: :refused,
          eval_case: nil,
          yaml: nil,
          code: "case_refused",
          error: "Rewrite the flagged turns in your own words without learner details.",
          refusals: refusals
        )
      end

      eval_case = {
        "key" => "pilot-#{SecureRandom.hex(4)}",
        "category" => category,
        "exercise" => ref,
        "added_on" => now.utc.to_date.iso8601,
        "turns" => cleaned_turns.map do |turn|
          entry = { "message" => turn[:message] }
          entry["code"] = "attempt" if turn[:attach_attempt]
          entry
        end
      }

      Result.new(
        status: :ok,
        eval_case: eval_case,
        yaml: render_yaml(eval_case),
        code: nil,
        error: nil,
        refusals: []
      )
    end

    def refuse(code, error, refusals: [])
      Result.new(status: :refused, eval_case: nil, yaml: nil, code: code, error: error, refusals: refusals)
    end

    def parse_turns(turns)
      return nil unless turns.is_a?(Array) && turns.any? && turns.size <= MAX_TURNS

      turns.map do |turn|
        hash = turn.respond_to?(:to_unsafe_h) ? turn.to_unsafe_h : turn
        return nil unless hash.is_a?(Hash)

        hash = hash.transform_keys(&:to_s)
        attach = hash.key?("attach_attempt") ? hash["attach_attempt"] : false
        return nil unless attach == true || attach == false || attach.nil?

        { message: hash["message"], attach_attempt: attach == true }
      end
    end

    def learner_content_purged?(thread, student_messages, now)
      return true if student_messages.empty? && thread.message_count.to_i.positive?

      student_messages.any? { |message| message.content_expired?(now) || message.body.nil? }
    end

    def check_turn(turn_number:, raw_message:, identity_rules:, id_context:, corpus:)
      unless raw_message.is_a?(String)
        return [ [ refusal(turn_number, "blank_message", "Write a message for this turn, or remove the turn.") ], nil ]
      end

      begin
        utf8 = raw_message.encoding == Encoding::UTF_8 ? raw_message : raw_message.encode("UTF-8")
        raise EncodingError unless utf8.valid_encoding?

        normalized = utf8.unicode_normalize(:nfc).gsub(/\r\n?/, "\n").strip
      rescue EncodingError, ArgumentError
        return [ [ refusal(turn_number, "payload_screen", "Remove invalid characters from this turn.") ], nil ]
      end

      if normalized.empty?
        return [ [ refusal(turn_number, "blank_message", "Write a message for this turn, or remove the turn.") ], nil ]
      end

      refusals = []
      if normalized.length > MESSAGE_MAX
        refusals << refusal(turn_number, "message_too_long", "Keep this turn under #{MESSAGE_MAX.to_fs(:delimited)} characters.")
      end

      folded = normalized.downcase(:fold)
      identity_kind = matched_identity_kind(folded, identity_rules)
      if identity_kind
        refusals << refusal(turn_number, "learner_identity", identity_message(identity_kind))
      end

      screen = Ai::PayloadScreener.screen(
        segments: [ { id: "turn_#{turn_number}", label: "Evaluation turn", text: normalized } ],
        identifier_context: id_context
      )
      if screen_should_refuse?(screen, identity_kind: identity_kind)
        refusals << refusal(turn_number, "payload_screen", payload_screen_message(screen))
      end

      if copies_learner?(normalized, corpus)
        refusals << refusal(
          turn_number,
          "copies_learner",
          "Too close to what the learner wrote in this conversation. Describe the problem in your own words."
        )
      end

      [ refusals, normalized ]
    end

    def refusal(turn, reason, message)
      { turn: turn, reason: reason, message: message }
    end

    IDENTITY_SCREEN_CATEGORY = { name: :full_name, email: :email, handle: :handle }.freeze

    def screen_should_refuse?(screen, identity_kind:)
      return true if screen.blocked?
      return false if screen.redactions.empty?
      return true unless identity_kind

      redundant = IDENTITY_SCREEN_CATEGORY[identity_kind]
      return true unless redundant

      screen.redactions.any? { |entry| entry[:category] != redundant }
    end

    def payload_screen_message(screen)
      if screen.blocked?
        if screen.block_reasons.include?("unredactable_secret_structure")
          return "Contains something that looks like a private key or secret. Remove sensitive details."
        end

        return "Contains unsupported control characters or invalid text. Use plain text only."
      end

      labels = screen.redactions.map { |entry| PAYLOAD_CATEGORY_LABELS[entry[:category]] }.compact.uniq
      if labels.any?
        "Contains #{labels.join(', ')}. Remove personal details, links, IDs, and secrets."
      else
        "Contains sensitive details that cannot go in the evaluation suite."
      end
    end

    def identity_message(kind)
      case kind
      when :name then "Includes the learner's name. Rewrite without personal names."
      when :email then "Includes the learner's email address. Rewrite without email addresses."
      when :handle then "Includes the learner's handle. Rewrite without usernames or handles."
      when :cohort then "Includes the cohort's name. Rewrite without cohort or school names."
      when :school then "Includes the school's name. Rewrite without cohort or school names."
      else "Includes identifying details. Rewrite without names or personal details."
      end
    end

    def build_identity_rules(thread)
      user = thread.user
      cohort = thread.cohort
      school = thread.school
      rules = []

      # Learner name parts of 3+ letters on word boundaries (after NFC + case fold).
      raw_names = [ user.first_name, user.last_name, user.full_name ].compact.map(&:to_s)
      parts = raw_names.flat_map { |name| fold(name).split(/[^\p{L}\p{M}]+/) }.reject(&:empty?).uniq
      parts.each do |part|
        next unless part.scan(/\p{L}/).length >= MIN_NAME_PART_LETTERS

        rules << [ :name, bounded_word_regex(Regexp.escape(part), part) ]
      end

      # Full name (catches two-token names whose parts are under 3 letters, e.g. "Bo Li").
      raw_names.each do |name|
        tokens = fold(name).split(/\s+/).reject(&:empty?)
        next if tokens.size < 2 || tokens.join.scan(/\p{L}/).length < MIN_NAME_PART_LETTERS

        phrase = tokens.join(" ")
        pattern = tokens.map { |token| Regexp.escape(token) }.join('\s+')
        rules << [ :name, bounded_word_regex(pattern, phrase) ]
      end

      # Learner email.
      email = fold(user.email.to_s).strip
      unless email.empty?
        rules << [ :email, /(?<![A-Za-z0-9._%+\-])#{Regexp.escape(email)}(?![A-Za-z0-9._%+\-])/ ]
      end

      # Learner handles.
      handles = [ user.try(:handle), user.try(:github_username), user.try(:github_verified_login) ]
        .compact.map { |value| fold(value.to_s).delete_prefix("@").strip }
        .reject { |value| value.length < MIN_HANDLE_LENGTH }
        .uniq
      handles.each do |handle|
        rules << [ :handle, /(?<![\p{L}\p{M}\p{N}_])@?#{Regexp.escape(handle)}(?![\p{L}\p{M}\p{N}_])/ ]
      end

      # Cohort name.
      add_phrase_rule(rules, :cohort, cohort&.name)

      # School name and short name (when 3+ letters/digits).
      add_phrase_rule(rules, :school, school&.name)
      short = fold(school&.short_name.to_s).strip
      add_phrase_rule(rules, :school, short) if short.scan(/[\p{L}\p{N}]/).length >= MIN_NAME_PART_LETTERS

      rules
    end

    def add_phrase_rule(rules, kind, raw)
      tokens = fold(raw.to_s).split(/\s+/).reject(&:empty?)
      return if tokens.empty?

      phrase = tokens.join(" ")
      pattern = tokens.map { |token| Regexp.escape(token) }.join('\s+')
      rules << [ kind, bounded_word_regex(pattern, phrase) ]
    end

    def bounded_word_regex(pattern, sample_text)
      prefix = sample_text.match?(/\A[\p{L}\p{M}\p{N}]/) ? '(?<![\p{L}\p{M}\p{N}])' : ""
      suffix = sample_text.match?(/[\p{L}\p{M}\p{N}]\z/) ? '(?![\p{L}\p{M}\p{N}])' : ""
      /#{prefix}#{pattern}#{suffix}/
    end

    def matched_identity_kind(folded_message, rules)
      found = rules.find { |_kind, regex| folded_message.match?(regex) }
      found&.first
    end

    def identifier_context(user)
      {
        full_names: [ [ user.first_name, user.last_name ].compact.join(" "), user.full_name ].map(&:to_s).map(&:strip).reject(&:empty?).uniq,
        emails: [ user.email ].compact.map(&:to_s).reject(&:blank?),
        handles: [ user.try(:handle), user.try(:github_username), user.try(:github_verified_login) ].compact.map(&:to_s).reject(&:blank?).uniq,
        raw_ids: ([ user.clerk_id ] + user.clerk_identities.pluck(:clerk_user_id)).compact.map(&:to_s).reject(&:blank?).uniq
      }
    end

    def build_corpus(student_messages)
      six_grams = Set.new
      whole_messages = Set.new

      student_messages.each do |message|
        body_words = normalize_words(message.body)
        whole_messages << body_words if body_words.size >= COPY_WHOLE_MIN_WORDS
        add_six_grams(six_grams, body_words)

        card = message.code_card
        next unless card.is_a?(Hash)

        Array(card["files"]).each do |file|
          next unless file.is_a?(Hash)

          add_six_grams(six_grams, normalize_words(file["content"]))
        end

        output = card.dig("run", "output")
        add_six_grams(six_grams, normalize_words(output)) if output.is_a?(String)
      end

      Corpus.new(six_grams: six_grams, whole_messages: whole_messages)
    end

    def add_six_grams(set, words)
      return if words.size < COPY_RUN_WORDS

      words.each_cons(COPY_RUN_WORDS) { |gram| set << gram }
    end

    def copies_learner?(text, corpus)
      words = normalize_words(text)
      return true if words.size >= COPY_WHOLE_MIN_WORDS && corpus.whole_messages.include?(words)
      return false if words.size < COPY_RUN_WORDS

      words.each_cons(COPY_RUN_WORDS).any? { |gram| corpus.six_grams.include?(gram) }
    end

    def normalize_words(text)
      fold(text.to_s).gsub(/['’]/, "").gsub(/[^\p{L}\p{M}\p{N}]+/, " ").strip.split
    end

    def fold(text)
      text.to_s.encode("UTF-8", invalid: :replace, undef: :replace).unicode_normalize(:nfc).downcase(:fold)
    end

    # YAML snippet indented two spaces to paste directly under `cases:` in
    # pilot_cases.yml. Produced with Psych so any special YAML character
    # round-trips cleanly through YAML.safe_load.
    def render_yaml(eval_case)
      dumped = YAML.dump([ eval_case ]).sub(/\A---\s*\n/, "")
      dumped.lines.map { |line| line.strip.empty? ? line : "  #{line}" }.join
    end
  end
end
