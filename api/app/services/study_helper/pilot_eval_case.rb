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
  # Every submitted turn (and the exercise ref for identity) is refused
  # (naming the turn and kind of problem, never echoing learner text) when it:
  # - contains the learner's name (compared via a skeleton: NFKC, default-
  #   ignorable removal, case-fold, NFD, strip combining marks, removable
  #   apostrophes/okina/backtick; parts and joined forms of 3+ letters with
  #   digits, underscores and camelCase boundaries and optional trailing s;
  #   plus identifier/filename prefix matching for 4+ letter name parts),
  #   email or email local part, handle, or cohort/school name;
  # - trips Ai::PayloadScreener (secrets, URLs, emails, raw IDs, handles,
  #   personal names, control characters or unredactable secret structures);
  # - copies the learner: shares a run of 6+ consecutive non-exempt words
  #   with any learner message, code file or run output in the conversation
  #   (checked per turn AND across all turns joined together), or matches a
  #   whole learner message of 3+ non-exempt words after normalizing case,
  #   punctuation and whitespace. Standard Python traceback/error templates
  #   are exempt from the copy check (never from identity), while learner
  #   prose on the same line stays checked.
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
    MIN_PREFIX_PART_LETTERS = 4
    MIN_HANDLE_LENGTH = 2
    MIN_EMAIL_LOCAL_LENGTH = 3
    KEY_PART_FORMAT = /\A[^\/\s]+\z/
    TEMPLATE_PLACEHOLDER = /%\{[^}\s]+\}/
    LINE_SEPARATORS = /\r\n?|\u0085|\u2028|\u2029/
    DEFAULT_IGNORABLE = /\p{Default_Ignorable_Code_Point}/
    COMBINING_MARKS = /\p{M}/
    REMOVABLE_APOSTROPHES = /['’‘ʼʻ`]/
    CAMEL_SPLIT = /(?<=\p{Ll})(?=\p{Lu})|(?<=\p{Lu})(?=\p{Lu}\p{Ll})/

    # Standard Python traceback and exception templates exempt from the copy
    # check. Each pattern matches only the template span itself so any learner
    # prose on the same line remains subject to copy detection.
    PYTHON_EXEMPT_PATTERNS = [
      /\bTraceback\s*\(most recent call last\):?/i,
      /\bFile\s+["'][^"'\n]{1,120}["'],\s+line\s+\d+(?:,\s+in\s+[A-Za-z0-9_<>.-]+)?/i,
      /\bTypeError:\s+unsupported operand type\(s\) for [^:\n]{1,16}:\s+'[^'\n]{1,40}' and '[^'\n]{1,40}'/i,
      /\bTypeError:\s+can only concatenate [A-Za-z0-9_]+ \(not "[^"\n]{1,40}"\) to [A-Za-z0-9_]+/i,
      /\bTypeError:\s+'[^'\n]{1,40}' object is not (?:callable|iterable|subscriptable)/i,
      /\bTypeError:\s+'[^'\n]{1,40}' object does not support item assignment/i,
      /\bTypeError:\s+[A-Za-z0-9_.]+\(\) missing \d+ required positional arguments?(?::\s+(?:'[^'\n]{1,40}'(?:,\s+|\s+and\s+)?){1,6})?/i,
      /\bTypeError:\s+[A-Za-z0-9_.]+\(\) takes \d+ positional arguments? but \d+ (?:was|were) given/i,
      /\bTypeError:\s+[A-Za-z0-9_.]+\(\) got an unexpected keyword argument '[^'\n]{1,40}'/i,
      /\bTypeError:\s+'(?:<|>|<=|>=)' not supported between instances of '[^'\n]{1,40}' and '[^'\n]{1,40}'/i,
      /\bTypeError:\s+can't multiply sequence by non-int of type '[^'\n]{1,40}'/i,
      /\bTypeError:\s+must be [A-Za-z0-9_]+,\s+not [A-Za-z0-9_]+/i,
      /\bTypeError:\s+object of type '[^'\n]{1,40}' has no len\(\)/i,
      /\bTypeError:\s+string indices must be integers(?:,\s+not '[^'\n]{1,40}')?/i,
      /\bTypeError:\s+list indices must be integers or slices,\s+not [A-Za-z0-9_]+/i,
      /\bIndexError:\s+(?:list|tuple|string|range) index out of range/i,
      /\bIndexError:\s+pop from empty list/i,
      /\bIndexError:\s+list assignment index out of range/i,
      /\bNameError:\s+name '[A-Za-z0-9_]+' is not defined(?:\.\s+Did you mean:\s+'[A-Za-z0-9_]+'\?)?/i,
      /\bIndentationError:\s+expected an indented block(?: after [^\n]{1,40} on line \d+)?/i,
      /\bIndentationError:\s+unexpected indent/i,
      /\bIndentationError:\s+unindent does not match any outer indentation level/i,
      /\bKeyError:\s+(?:'[^'\n]{1,40}'|"[^"\n]{1,40}"|\d+)/i,
      /\bValueError:\s+invalid literal for int\(\) with base \d+:\s+'[^'\n]{1,40}'/i,
      /\bValueError:\s+could not convert string to float:\s+'[^'\n]{1,40}'/i,
      /\bValueError:\s+not enough values to unpack \(expected \d+,\s+got \d+\)/i,
      /\bValueError:\s+too many values to unpack \(expected \d+\)/i,
      /\bValueError:\s+(?:'[^'\n]{1,40}'|[A-Za-z0-9_]+) is not in list/i,
      /\bValueError:\s+(?:max|min)\(\) (?:iterable )?arg(?:ument)? is (?:an )?empty(?: sequence)?/i,
      /\bAttributeError:\s+'[^'\n]{1,40}' object has no attribute '[A-Za-z0-9_]+'(?:\.\s+Did you mean:\s+'[A-Za-z0-9_]+'\?)?/i,
      /\bSyntaxError:\s+invalid syntax(?:\.\s+Perhaps you forgot a comma\?)?/i,
      /\bSyntaxError:\s+expected ':'/i,
      /\bSyntaxError:\s+unterminated string literal(?: \(detected at line \d+\))?/i,
      /\bSyntaxError:\s+unexpected EOF while parsing/i,
      /\bSyntaxError:\s+'[({\[]' was never closed/i,
      /\bSyntaxError:\s+unmatched '[)}\]]'/i,
      /\bSyntaxError:\s+cannot assign to (?:literal|expression|function call)(?: here)?/i,
      /\bSyntaxError:\s+'return' outside function/i,
      /\bZeroDivisionError:\s+(?:float )?division by zero/i,
      /\bZeroDivisionError:\s+integer division or modulo by zero/i
    ].freeze

    PAYLOAD_CATEGORY_LABELS = {
      secret: "a secret or credential",
      url: "a link",
      email: "an email address",
      raw_id: "an ID",
      handle: "a handle",
      full_name: "a personal name"
    }.freeze

    IDENTITY_SCREEN_CATEGORY = { name: :full_name, email: :email, handle: :handle }.freeze

    Result = Data.define(:status, :eval_case, :yaml, :code, :error, :refusals) do
      def ok? = status == :ok
    end

    Corpus = Data.define(:six_grams, :whole_messages)
    IdentityRules = Data.define(:skeleton_rules, :code_rules)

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

    def ambiguous_exercise_ref?(curriculum_id, ref)
      lesson_key, block_key = ref.split("/", 2)
      ContentBlock.joins(lesson: :curriculum_module)
        .where(modules: { curriculum_id: curriculum_id })
        .where("content_blocks.metadata ->> 'package_lesson_key' = ? AND content_blocks.metadata ->> 'package_block_key' = ?", lesson_key, block_key)
        .limit(2).count > 1
    end

    def build(mark:, category:, turns:, now: Time.current)
      return refuse("not_problem_mark", "Only conversations marked as a problem can become an evaluation case.") unless mark.verdict == "problem"

      thread = mark.thread
      ref = exercise_ref(thread.content_block)
      return refuse("missing_exercise_ref", "This exercise does not have a course package key yet, so it cannot be added to the evaluation suite.") unless ref
      if ambiguous_exercise_ref?(thread.curriculum_id, ref)
        return refuse(
          "ambiguous_exercise_ref",
          "More than one exercise in this course shares that package key, so it cannot be named unambiguously in the evaluation suite."
        )
      end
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

      identity_rules = build_identity_rules(thread)
      if matched_identity_kind(ref, identity_rules)
        return refuse(
          "exercise_ref_identity",
          "This exercise key matches identifying details from the conversation, so it cannot be exported automatically."
        )
      end

      corpus = build_corpus(student_messages)
      id_context = identifier_context(thread.user)

      refusals = []
      cleaned_turns = []
      checked_turns = []
      single_turn_copied = Set.new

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
          single_turn_copied << turn_number if turn_refusals.any? { |r| r[:reason] == "copies_learner" }
          refusals.concat(turn_refusals)
        else
          cleaned_turns << { message: cleaned_message, attach_attempt: turn[:attach_attempt] }
        end
        checked_turns << [ turn_number, cleaned_message ] if cleaned_message
      end

      # Also check across all turns joined together so copying cannot be split
      # across turn boundaries.
      joined_copy_turns(checked_turns, corpus).each do |turn_number|
        next if single_turn_copied.include?(turn_number)

        refusals << refusal(
          turn_number,
          "copies_learner",
          "Combined with other turns, this is too close to what the learner wrote in this conversation. Describe the problem in your own words."
        )
      end

      if refusals.any?
        refusals.sort_by! { |entry| entry[:turn] }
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

      yaml = render_yaml(eval_case)
      unless yaml
        return refuse(
          "yaml_render_failed",
          "Could not format this case safely as YAML. Simplify any unusual characters and try again."
        )
      end

      Result.new(
        status: :ok,
        eval_case: eval_case,
        yaml: yaml,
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

        normalized = utf8.unicode_normalize(:nfc).gsub(LINE_SEPARATORS, "\n").strip
      rescue EncodingError, ArgumentError
        return [ [ refusal(turn_number, "payload_screen", "Remove invalid characters from this turn.") ], nil ]
      end

      if normalized.empty?
        return [ [ refusal(turn_number, "blank_message", "Write a message for this turn, or remove the turn.") ], nil ]
      end

      if normalized.length > MESSAGE_MAX
        return [ [ refusal(turn_number, "message_too_long", "Keep this turn under #{MESSAGE_MAX.to_fs(:delimited)} characters.") ], nil ]
      end

      refusals = []
      if normalized.match?(TEMPLATE_PLACEHOLDER)
        refusals << refusal(
          turn_number,
          "template_placeholder",
          "Contains a template placeholder that the evaluation runner would replace. Write plain text instead."
        )
      end

      identity_kind = matched_identity_kind(normalized, identity_rules)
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

    # Skeleton comparison: NFKC, remove default-ignorable characters,
    # case-fold, NFD, strip combining marks, and remove apostrophes/okina/backtick.
    def skeleton(text)
      utf8 = text.to_s.encode("UTF-8", invalid: :replace, undef: :replace)
      utf8.unicode_normalize(:nfkc)
        .gsub(DEFAULT_IGNORABLE, "")
        .downcase(:fold)
        .unicode_normalize(:nfd)
        .gsub(COMBINING_MARKS, "")
        .gsub(REMOVABLE_APOSTROPHES, "")
    end

    # Same skeleton, but splits camelCase transitions before case-folding so
    # identifiers like `lanceTotal` expose word boundaries.
    def camel_split_skeleton(text)
      utf8 = text.to_s.encode("UTF-8", invalid: :replace, undef: :replace)
      utf8.unicode_normalize(:nfkc)
        .gsub(DEFAULT_IGNORABLE, "")
        .unicode_normalize(:nfd)
        .gsub(COMBINING_MARKS, "")
        .gsub(CAMEL_SPLIT, " ")
        .downcase(:fold)
        .gsub(REMOVABLE_APOSTROPHES, "")
    end

    # Code-oriented skeleton that keeps punctuation (backticks, dots,
    # underscores, parens, equals) for identifier and filename prefix checks.
    def code_skeleton(text)
      utf8 = text.to_s.encode("UTF-8", invalid: :replace, undef: :replace)
      utf8.unicode_normalize(:nfkc)
        .gsub(DEFAULT_IGNORABLE, "")
        .downcase(:fold)
        .unicode_normalize(:nfd)
        .gsub(COMBINING_MARKS, "")
    end

    def build_identity_rules(thread)
      user = thread.user
      cohort = thread.cohort
      school = thread.school
      skeleton_rules = []
      code_rules = []

      raw_names = [ user.first_name, user.last_name, user.full_name ].compact.map(&:to_s).reject(&:blank?).uniq
      name_parts = []
      raw_names.each do |raw|
        sk = skeleton(raw)
        # Individual letter runs (digits, spaces, hyphens break words;
        # apostrophes were removed, so Ka'u -> kau and D'Angelo -> dangelo).
        sk.scan(/\p{L}+/).each { |part| name_parts << part }
        # Joined form of the field (Anne-Marie -> annemarie, Dela Cruz -> delacruz).
        joined = sk.gsub(/[^\p{L}]+/, "")
        name_parts << joined unless joined.empty?
      end
      name_parts.uniq!

      name_parts.each do |part|
        next unless part.length >= MIN_NAME_PART_LETTERS

        escaped = Regexp.escape(part)
        # Digits, underscores and punctuation are non-\p{L}, so (?<!\p{L}) and
        # (?!\p{L}) treat them as word boundaries while keeping whole-word
        # matching for prose ("Art" does not match "start"; "Lance" does not
        # match "balance"). Optional trailing `s` catches plurals/possessives.
        skeleton_rules << [ :name, /(?<!\p{L})#{escaped}s?(?!\p{L})/ ]

        # Identifiers and filenames starting with a 4+ letter name part
        # (e.g. lancehw.py, lancehw_1, lancehw = 5, lancehw(), `lancehw`),
        # without flagging ordinary English words in prose.
        next unless part.length >= MIN_PREFIX_PART_LETTERS

        code_rules << [ :name, /(?<!\p{L})#{escaped}[\p{L}\p{N}_-]*\.[a-z][a-z0-9]{0,9}(?![\p{L}\p{N}])/ ]
        code_rules << [ :name, /(?<!\p{L})#{escaped}\p{L}*[_0-9][\p{L}\p{N}_]*/ ]
        code_rules << [ :name, /`#{escaped}[\p{L}\p{N}_.-]*`/ ]
        code_rules << [ :name, /(?<!\p{L})#{escaped}[\p{L}\p{N}_]*(?:\s*\(|\s*=(?!=))/ ]
        code_rules << [ :name, /\b(?:def|class|import|from)\s+#{escaped}[\p{L}\p{N}_]*/ ]
      end

      # Multi-token full-name phrase (catches e.g. "Bo Li" with spaces).
      raw_names.each do |raw|
        tokens = skeleton(raw).scan(/\p{L}+/)
        next if tokens.size < 2 || tokens.join.length < MIN_NAME_PART_LETTERS

        pattern = tokens.map { |token| Regexp.escape(token) }.join('[\s-]+')
        skeleton_rules << [ :name, /(?<!\p{L})#{pattern}s?(?!\p{L})/ ]
      end

      # Learner email and email local part (even when no name is set).
      email_raw = user.email.to_s.strip
      unless email_raw.empty?
        email_sk = skeleton(email_raw)
        skeleton_rules << [ :email, /(?<![a-z0-9._%+\-])#{Regexp.escape(email_sk)}(?![a-z0-9._%+\-])/ ] unless email_sk.empty?

        if email_raw.include?("@")
          local_sk = skeleton(email_raw.split("@", 2).first)
          if local_sk.length >= MIN_EMAIL_LOCAL_LENGTH
            skeleton_rules << [ :email, /(?<![\p{L}\p{N}])#{Regexp.escape(local_sk)}(?![\p{L}\p{N}])/ ]
            joined_local = local_sk.gsub(/[^\p{L}\p{N}]+/, "")
            if joined_local != local_sk && joined_local.length >= MIN_PREFIX_PART_LETTERS
              skeleton_rules << [ :email, /(?<![\p{L}\p{N}])#{Regexp.escape(joined_local)}(?![\p{L}\p{N}])/ ]
            end
          end
        end
      end

      # Learner handles.
      handles = [ user.try(:handle), user.try(:github_username), user.try(:github_verified_login) ]
        .compact.map { |value| skeleton(value.to_s).delete_prefix("@").strip }
        .reject { |value| value.length < MIN_HANDLE_LENGTH }
        .uniq
      handles.each do |handle|
        skeleton_rules << [ :handle, /(?<![\p{L}\p{N}_])@?#{Regexp.escape(handle)}(?![\p{L}\p{N}_])/ ]
      end

      # Cohort name.
      add_phrase_rule(skeleton_rules, :cohort, cohort&.name)

      # School name and short name (when 3+ letters/digits).
      add_phrase_rule(skeleton_rules, :school, school&.name)
      short = skeleton(school&.short_name.to_s).strip
      add_phrase_rule(skeleton_rules, :school, short) if short.scan(/[\p{L}\p{N}]/).length >= MIN_NAME_PART_LETTERS

      IdentityRules.new(skeleton_rules: skeleton_rules, code_rules: code_rules)
    end

    def add_phrase_rule(rules, kind, raw)
      tokens = skeleton(raw.to_s).split(/\s+/).reject(&:empty?)
      return if tokens.empty?

      phrase = tokens.join(" ")
      pattern = tokens.map { |token| Regexp.escape(token) }.join('\s+')
      rules << [ kind, bounded_word_regex(pattern, phrase) ]
    end

    def bounded_word_regex(pattern, sample_text)
      prefix = sample_text.match?(/\A[\p{L}\p{N}]/) ? '(?<![\p{L}\p{N}])' : ""
      suffix = sample_text.match?(/[\p{L}\p{N}]\z/) ? '(?![\p{L}\p{N}])' : ""
      /#{prefix}#{pattern}#{suffix}/
    end

    def matched_identity_kind(text, rules)
      plain = skeleton(text)
      camel = camel_split_skeleton(text)
      found = rules.skeleton_rules.find { |_kind, regex| plain.match?(regex) || (camel != plain && camel.match?(regex)) }
      return found.first if found

      code = code_skeleton(text)
      code_hit = rules.code_rules.find { |_kind, regex| code.match?(regex) }
      code_hit&.first
    end

    def identifier_context(user)
      {
        full_names: [ [ user.first_name, user.last_name ].compact.join(" "), user.full_name ].map(&:to_s).map(&:strip).reject(&:empty?).uniq,
        emails: [ user.email ].compact.map(&:to_s).reject(&:blank?),
        handles: [ user.try(:handle), user.try(:github_username), user.try(:github_verified_login) ].compact.map(&:to_s).reject(&:blank?).uniq,
        raw_ids: ([ user.clerk_id ] + user.clerk_identities.pluck(:clerk_user_id)).compact.map(&:to_s).reject(&:blank?).uniq
      }
    end

    # Strips exempt standard Python traceback/exception templates into segment
    # breaks so boilerplate doesn't trip copy detection, while learner prose
    # (even on the same line) remains intact.
    def copy_segments(text)
      stripped = text.to_s.encode("UTF-8", invalid: :replace, undef: :replace).unicode_normalize(:nfc)
      PYTHON_EXEMPT_PATTERNS.each do |pattern|
        stripped = stripped.gsub(pattern, "\n\u0000\n")
      end
      stripped.split("\u0000").map { |part| normalize_words(part) }.reject(&:empty?)
    end

    def build_corpus(student_messages)
      six_grams = Set.new
      whole_messages = Set.new

      student_messages.each do |message|
        body_segments = copy_segments(message.body)
        body_words = body_segments.flatten
        whole_messages << body_words if body_words.size >= COPY_WHOLE_MIN_WORDS
        body_segments.each { |words| add_six_grams(six_grams, words) }

        card = message.code_card
        next unless card.is_a?(Hash)

        Array(card["files"]).each do |file|
          next unless file.is_a?(Hash)

          copy_segments(file["content"]).each { |words| add_six_grams(six_grams, words) }
        end

        output = card.dig("run", "output")
        copy_segments(output).each { |words| add_six_grams(six_grams, words) } if output.is_a?(String)
      end

      Corpus.new(six_grams: six_grams, whole_messages: whole_messages)
    end

    def add_six_grams(set, words)
      return if words.size < COPY_RUN_WORDS

      words.each_cons(COPY_RUN_WORDS) { |gram| set << gram }
    end

    def copies_learner?(text, corpus)
      segments = copy_segments(text)
      all_words = segments.flatten
      return true if all_words.size >= COPY_WHOLE_MIN_WORDS && corpus.whole_messages.include?(all_words)

      segments.any? do |words|
        words.size >= COPY_RUN_WORDS && words.each_cons(COPY_RUN_WORDS).any? { |gram| corpus.six_grams.include?(gram) }
      end
    end

    # Checks turns joined together (preserving segment breaks around exempt
    # Python templates) and returns the sorted turn numbers participating in
    # any cross-turn match.
    def joined_copy_turns(checked_turns, corpus)
      return [] if checked_turns.size < 2

      matched = Set.new
      # Build continuous runs of [word, turn_number] separated by exempt breaks.
      runs = [ [] ]
      all_pairs = []

      checked_turns.each do |turn_number, message|
        stripped = message.to_s.encode("UTF-8", invalid: :replace, undef: :replace).unicode_normalize(:nfc)
        PYTHON_EXEMPT_PATTERNS.each { |pattern| stripped = stripped.gsub(pattern, "\n\u0000\n") }
        pieces = stripped.split("\u0000", -1)
        pieces.each_with_index do |piece, piece_idx|
          runs << [] if piece_idx.positive? && runs.last.any?
          normalize_words(piece).each do |word|
            pair = [ word, turn_number ]
            runs.last << pair
            all_pairs << pair
          end
        end
      end

      all_words = all_pairs.map(&:first)
      if all_words.size >= COPY_WHOLE_MIN_WORDS && corpus.whole_messages.include?(all_words)
        all_pairs.each { |_, turn_number| matched << turn_number }
      end

      runs.each do |run|
        next if run.size < COPY_RUN_WORDS

        run.each_cons(COPY_RUN_WORDS) do |window|
          next unless corpus.six_grams.include?(window.map(&:first))

          window.each { |_, turn_number| matched << turn_number }
        end
      end

      matched.to_a.sort
    end

    def normalize_words(text)
      fold(text.to_s).gsub(REMOVABLE_APOSTROPHES, "").gsub(/[^\p{L}\p{M}\p{N}]+/, " ").strip.split
    end

    def fold(text)
      text.to_s.encode("UTF-8", invalid: :replace, undef: :replace).unicode_normalize(:nfc).downcase(:fold)
    end

    # YAML snippet indented two spaces to paste directly under `cases:` in
    # pilot_cases.yml. Confirms the emitted YAML reloads to the exact case.
    def render_yaml(eval_case)
      dumped = YAML.dump([ eval_case ]).sub(/\A---\s*\n/, "")
      yaml = dumped.lines.map { |line| line.strip.empty? ? line : "  #{line}" }.join
      reloaded = YAML.safe_load("version: 1\ncases:\n#{yaml}")
      return nil unless reloaded.is_a?(Hash) && reloaded["cases"] == [ eval_case ]

      yaml
    rescue Psych::Exception
      nil
    end
  end
end
