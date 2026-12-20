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
  # Every submitted turn (and the exercise ref for exact identity) is refused
  # (naming the turn, kind of problem, and the staff's own matched word when
  # applicable — never echoing learner text from the conversation) when it:
  # - matches the learner's name, non-generic email local part, email, handle,
  #   or cohort/school name under a single token rule (exact token or adjacent
  #   token run, plus 4+ letter prefix matching except for a frozen list of
  #   common English and Python words);
  # - contains a home-folder file path (/Users/<x>/, /home/<x>/, C:\Users\<x>\);
  # - trips Ai::PayloadScreener (secrets, URLs, emails, raw IDs, handles,
  #   personal names, control characters or unredactable secret structures);
  # - contains a %{name} template placeholder that the runner would substitute;
  # - copies the learner: shares a run of 6+ consecutive non-exempt words
  #   with any learner message, code file or run output in the conversation
  #   (checked per turn AND across all turns joined together), or matches a
  #   whole learner message of 3+ non-exempt words after normalizing case,
  #   punctuation and whitespace. Only fixed standard Python error templates
  #   (with bare filenames and single-token <=30-char quoted values) are exempt
  #   from the copy check, never from identity or home-folder path checks.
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
    MAX_DISPLAY_MATCH_LENGTH = 40
    KEY_PART_FORMAT = /\A[^\/\s]+\z/
    TEMPLATE_PLACEHOLDER = /%\{[^}\s]+\}/
    LINE_SEPARATORS = /\r\n?|\u0085|\u2028|\u2029/
    DEFAULT_IGNORABLE = /\p{Default_Ignorable_Code_Point}/
    BLANK_ONLY = /\A[\p{Space}\p{Default_Ignorable_Code_Point}\p{Cf}\u2800]*\z/
    COMBINING_MARKS = /\p{M}/
    REMOVABLE_APOSTROPHES = /['’‘ʼʻ`]/
    LITERAL_ESCAPES = /\\[ntr]/
    LOWER_TO_UPPER_SPLIT = /(?<=\p{Ll})(?=\p{Lu})/
    ACRONYM_LOWER_SPLIT = /(?<=\p{Lu})(?=\p{Lu}\p{Ll})/
    CAMEL_SPLIT = /#{LOWER_TO_UPPER_SPLIT}|#{ACRONYM_LOWER_SPLIT}/

    # Ordinary short English function words that should not be joined across
    # plain spaces or hyphens into a personal name (e.g. "is a" -> Isa,
    # "and I" -> Andi, "in a" -> Ina, "what-is-a-loop/main" -> Isa).
    SHORT_ENGLISH_WORDS = Set.new(%w[
      a i
      am an as at be by do go he if in is it me my no of on or so to up us we
      and are but can did for had has her him his how its not our out she the too was who why you
    ]).freeze
    PLAIN_WORD_SEPARATOR = /\A(?:\p{Space}|-)+\z/
    IDENTITY_SEPARATOR = /[\p{Space}\p{Pd}._'’‘ʼʻ`]/

    # Standard English negative contractions stay whole in apostrophe_mode: :space
    # so "don't" is not split into "don" + "t" for a learner named Don (while
    # "Don's", "Don'll", "'Don't", and "don_total" still split and are refused).
    ENGLISH_NT_CONTRACTION = /(?<![\p{L}\p{N}_'’‘ʼʻ`])(?:don|can|won|aren|shan|ain|isn|wasn|weren|didn|doesn|hasn|hadn|haven|wouldn|couldn|shouldn|mustn|needn|mightn)['’‘ʼʻ`]t(?![\p{L}\p{N}_'’‘ʼʻ`])/i

    # Refuse any home-folder path in a turn, whoever typed it:
    # - macOS /Users/<name> and Linux /home/<name> (case-sensitive so web routes
    #   such as /users/42/edit are accepted);
    # - WSL /mnt/<drive>/Users/<name> (case-insensitive);
    # - Windows <drive>:\Users\<name>, doubled backslashes, or forward slashes.
    # No trailing slash is required, which also catches folder names with spaces.
    HOME_FOLDER_PATH = %r{
      (?:(?<![A-Za-z0-9_])/(?:Users|home)/[^\s/"'<>\\]+)
      |
      (?:(?<![A-Za-z0-9_])(?i:/mnt/[A-Za-z]/Users)/[^\s/"'<>\\]+)
      |
      (?:(?<![A-Za-z0-9_])[A-Za-z]:(?:/|\\{1,2})(?i:Users)(?:/|\\{1,2})[^\s/"'<>\\]+)
    }x

    # Generic email local parts that should not become standalone identity tokens
    # (the full email address is still refused).
    GENERIC_EMAIL_LOCALS = Set.new(%w[
      student info admin code school test learner contact hello user mail office support teacher class
    ]).freeze

    # Common English and Python words allowed to pass the 4+ letter prefix rule
    # (exact name matches still take precedence and refuse exact names).
    COMMON_PREFIX_EXEMPTIONS = Set.new(%w[
      algorithm algorithms
      arent
      balance balanced balances balancing
      billion billions
      branch branches branching
      calculate calculated calculation calculator
      cant
      cases
      chain chained chaining
      chance chances change changed changes changing channel channels
      chapter chapters char character characters
      check checked checking checks
      choice choices
      class classes classic classify
      codebase coded coder codes coding
      collapse collect collected collection collections collide collision color colors column columns
      compare comparison compile compiler complete completed component comprehension compute computer
      condition conditions conditional
      console constant constants construct constructor
      contain contains container content contents context continue control
      copied copies copying
      count counted counter counters counting counts
      couldnt
      database dataclass dataset datatype
      dates datetime
      debug debugger debugging
      default defaults
      define defined defining definition
      delete deleted deleting
      dictionary dictionaries dicts
      didnt
      differ difference different
      doesnt dont
      drawing drawn draws
      earlier earliest early
      edges edited editing editor edits
      element elements
      empty error errors
      event events eventually
      example examples
      except exception exceptions
      execute executed execution
      exercise exercises
      exist exists existing
      expect expected expecting
      explain explained explaining explanation
      expression expressions
      false
      file filename filenames filepath files
      filter filtered filtering
      finding finds first
      float floats floating
      format formatted formatting forms formula
      frankly
      function functions
      games general generally generate generated generates generating generator generators generic
      given gives giving
      grace graceful gracefully
      greater greatest
      group grouped grouping groups
      hadnt
      handle handled handler handling
      hashed hashes hashing hashmap hashtable
      hasnt havent
      header headers heading
      helper helpers helpful helping helps
      hinted hinting hints
      hopeful hopefully
      import imported importing imports important
      indent indented indentation indentationerror index indexed indexes indexerror indexing indices
      infinite infinity information
      init initial initialize initialized
      input inputs
      insert inserted inserting
      instance instances instead instruction instructions
      integer integers interactive interface internal interpret interpreter
      isnt
      items
      iterable iterate iterated iterating iteration iterations iterator
      joined joining joins
      justify justified
      keeping keeps
      keyerror keyword keywords
      kinds knowing knowledge known knows
      label labeled labels lambda
      lasted lasts
      leftmost
      length lengths
      lesser lesson lessons
      letter letters
      level levels
      library libraries
      limit limited limits
      linear lined lines lining
      linked linking links
      list listed listen listener listing lists
      literal literals
      loaded loader loading loads
      local locals locate location
      logic logical login
      long longer longest
      looked looking looks lookup
      looped looping loops
      lower lowercase lowest
      mainly maintain
      maker makes making
      mapped mapping
      mark marked marker markers market markets marking markdown markup
      match matched matches matching
      mathematical maths
      matter matters
      maximum maximize
      meaning meaningful means meant
      member members membership
      memoize memory
      merge merged merging
      message messages
      method methods
      middle
      mightnt
      minimal minimize minimum minute minutes
      missed missing
      model models modes
      modified modify modifying
      module modules modulo modulus
      moreover
      move moved movement moves moving
      multi multiple multiplication multiplied multiply multiplying
      mustnt
      named nameerror names namespace naming
      needed needing needs
      neednt
      nested nesting
      nodes nonlocal
      normal normalize normalized normalizing normally
      noted notes nothing notice
      nullable
      number numbers numeric numerical
      object objects
      opened opening opens
      operand operands operate operation operations operator operators
      option optional options
      order ordered ordering orders
      origin original
      other others otherwise
      output outputs
      overflow override overwrite
      pages paginate pagination paging
      paired pairs
      param parameter parameters parent parentheses parenthesis
      parked parking parks
      parse parsed parser parsing
      partial particular parts
      pass passed passes passing password passwords
      pathlib paths
      pattern patterns
      pause paused pausing
      picked picking picks
      piece pieces
      place placed placeholder places
      planned planning plans
      played player playing plays
      point pointed pointer pointing points
      popped popping
      portable portal portion ports
      position positions positive posted posting posts
      power powers
      practice practiced practicing
      prefer prefix prefixes
      prevent previous previously
      price prices pricing
      primary prime primitive
      print printed printer printing prints
      probably problem problems
      process processed processing
      produce produced product products
      program programming programs progress
      project projects
      prompt prompted prompts
      proper properly properties property
      pulled pulling pulls
      pushed pushes pushing
      python pythonic
      queries query
      question questions
      queue queues
      quick quickly
      quote quoted quotes
      raise raised raises raising
      randint random randomize randrange range ranged ranges ranging
      ratio rational
      reader readers reading readme ready
      realize really
      reason reasonable reasons
      receive received recent recently
      record recorded records
      recurse recursion recursive
      reduce reduced reducing
      refer reference referenced references
      regex regular
      remove removed removes removing
      rename renamed renaming
      repeat repeated repeating repeats
      replace replaced replaces replacing replies reply
      report reported reports repository
      request requested requests require required requires
      reset resets resetting
      result resulting results
      return returned returning returns
      reverse reversed reversing
      review reviewed revision
      richer richest
      right
      roster
      round rounded rounding rounds
      rules
      runner running
      safely safety
      sample sampled samples
      save saved saves saving
      scanned scanner scanning
      scope scoped scopes
      score scored scores scoring
      script scripts
      search searched searching
      second secondary seconds
      section sections
      seeded seeding seeds
      select selected selecting selection
      sender sending sends
      sense sensitive
      sentence sentences
      separate separated separator
      sequence sequences sequential
      server service
      setter setting settings
      shape shapes
      shant
      share shared sharing
      short shortcut shorter shortest
      shouldnt
      showed showing shown shows
      sides
      signature signed signing signs
      simple simpler simplify simply
      single
      sized sizes
      skipped skipping skips
      slice sliced slices slicing
      slower slowest slowly
      small smaller smallest
      solution solutions
      solve solved solver solving
      somehow someone something sometimes somewhere
      sort sorted sorting sorts
      source sources
      space spaced spaces spacing
      special specific specifically specified specify
      split splits splitting
      square squared squares
      stack stacked stacks
      stand standard standards standing stands
      start started starter starting starts
      state stated statement statements states static status
      stayed staying stays
      stepped stepping steps
      still
      stopped stopping stops
      storage store stored stores storing
      strict string strings strip stripped stripping
      structure structured structures
      stuck
      student students study studying
      style styled styles
      submission submit submitted submitting
      subset substitute substring
      subtract subtracted subtracting subtraction
      succeed succeeded success successful
      summary summed summing
      support supported supporting supports
      surely
      swap swapped swapping swaps
      switch switched switches switching
      symbol symbols
      syntax syntaxerror synthetic
      system systems
      taberror table tables
      taken takes taking
      target targets
      tasks
      template templates temperature temporary
      terminal terminate terms
      tested tester testing tests
      textbook texts
      thanks
      theme themselves
      theories theory
      therefore there
      thing things think thinking
      thread threads three
      through throughout throw thrown
      timed timer timeout times timestamp timing
      token tokens
      tonight
      tools
      total totaled totaling totals
      trace traceback track tracked tracking
      transaction transactions transfer transferred transfers transform transformed transforms
      transition translate translated translates translating translation transparent transpose
      trees
      tried tries
      trigger triggered
      trimmed trimming
      truthy
      tuple tuples
      turned turning turns
      twice
      typed typeerror typeof types typing
      unbound unboundlocalerror
      undefined under underscore understand understanding
      unexpected unexpectedly
      unicode unique unknown unless unmatched unpack unpacked unpacking
      unsupported unterminated until
      units unittest
      update updated updates updating
      upper uppercase
      useful username usernames users using usual usually
      valid validate validated validation value valueerror values
      variable variables variant various vary
      verified verify verifying
      version versions
      viewed viewing views
      waited waiting waits
      walked walking walks
      wanted wanting wants
      warned warning warnings
      wasnt
      weekly weeks
      werent
      western
      whatever whenever whereas wherever whichever while whitespace whole
      willing willingly
      within without
      wont
      wording words
      work worked worker workflow working works workspace
      wouldnt
      write writer writes writing written
      wrong wrongly
      yearly years
      yield yielded yielding yields
      zerodivisionerror zeroes zeros
    ]).freeze

    # Tight tokens for standard Python error exemptions:
    # - A quoted value is exempt ONLY when it is one token with no ASCII/Unicode
    #   whitespace or default-ignorable chars and <=30 chars.
    # - A path in File "..." is exempt ONLY when it is a bare filename (no / or \ or spaces).
    SINGLE_TOKEN = /'[^\s\p{Space}\p{Default_Ignorable_Code_Point}'\n]{0,30}'/
    DOUBLE_TOKEN = /"[^\s\p{Space}\p{Default_Ignorable_Code_Point}"\n]{0,30}"/
    IDENT_TOKEN = /[A-Za-z0-9_]{1,30}/
    BARE_FILENAME = /(?:"(?:<[A-Za-z0-9_]{1,20}>|[A-Za-z0-9._-]{1,64})"|'(?:<[A-Za-z0-9_]{1,20}>|[A-Za-z0-9._-]{1,64})')/
    SHORT_BARE_FILENAME = /(?:"(?:<[A-Za-z0-9_]{1,20}>|[A-Za-z0-9._-]{1,30})"|'(?:<[A-Za-z0-9_]{1,20}>|[A-Za-z0-9._-]{1,30})')/

    # Fixed standard Python traceback and exception templates exempt from the
    # copy check. Each pattern matches only the fixed template words so learner
    # prose, paths, or multi-word quoted values never become exempt.
    PYTHON_EXEMPT_PATTERNS = [
      /\bTraceback\s*\(most recent call last\):?/i,
      /\bFile\s+#{BARE_FILENAME},\s+line\s+\d+(?:,\s+in\s+(?:<[A-Za-z0-9_]{1,20}>|[A-Za-z0-9_.-]{1,40}))?/i,
      /\bTypeError:\s+unsupported operand type\(s\) for [^\s\p{Space}\p{Default_Ignorable_Code_Point}:\n]{1,8}:\s+#{SINGLE_TOKEN} and #{SINGLE_TOKEN}/i,
      /\bTypeError:\s+can only concatenate #{IDENT_TOKEN} \(not #{DOUBLE_TOKEN}\) to #{IDENT_TOKEN}/i,
      /\bTypeError:\s+#{SINGLE_TOKEN} object is not (?:callable|iterable|subscriptable)/i,
      /\bTypeError:\s+#{SINGLE_TOKEN} object does not support item assignment/i,
      /\bTypeError:\s+[A-Za-z0-9_.]{1,40}\(\) missing \d+ required positional arguments?(?::\s+(?:#{SINGLE_TOKEN}(?:,\s+|\s+and\s+)?){1,6})?/i,
      /\bTypeError:\s+[A-Za-z0-9_.]{1,40}\(\) takes \d+ positional arguments? but \d+ (?:was|were) given/i,
      /\bTypeError:\s+[A-Za-z0-9_.]{1,40}\(\) got an unexpected keyword argument #{SINGLE_TOKEN}/i,
      /\bTypeError:\s+'(?:<|>|<=|>=)' not supported between instances of #{SINGLE_TOKEN} and #{SINGLE_TOKEN}/i,
      /\bTypeError:\s+can't multiply sequence by non-int of type #{SINGLE_TOKEN}/i,
      /\bTypeError:\s+must be #{IDENT_TOKEN},\s+not #{IDENT_TOKEN}/i,
      /\bTypeError:\s+object of type #{SINGLE_TOKEN} has no len\(\)/i,
      /\bTypeError:\s+string indices must be integers(?:,\s+not #{SINGLE_TOKEN})?/i,
      /\bTypeError:\s+list indices must be integers or slices,\s+not #{IDENT_TOKEN}/i,
      /\bIndexError:\s+(?:list|tuple|string|range) index out of range/i,
      /\bIndexError:\s+pop from empty list/i,
      /\bIndexError:\s+list assignment index out of range/i,
      /\bNameError:\s+name '#{IDENT_TOKEN}' is not defined(?:\.\s+Did you mean:\s+'#{IDENT_TOKEN}'\?)?/i,
      /\bUnboundLocalError:\s+cannot access local variable '#{IDENT_TOKEN}' where it is not associated with a value/i,
      /\bUnboundLocalError:\s+local variable '#{IDENT_TOKEN}' referenced before assignment/i,
      /\bIndentationError:\s+expected an indented block(?: after (?:(?:function|class) definition|#{SINGLE_TOKEN} statement) on line \d+)?/i,
      /\bIndentationError:\s+unexpected indent/i,
      /\bIndentationError:\s+unindent does not match any outer indentation level/i,
      /\bTabError:\s+inconsistent use of tabs and spaces in indentation/i,
      /\bKeyError:\s+(?:#{SINGLE_TOKEN}|#{DOUBLE_TOKEN}|\d+)/i,
      /\bValueError:\s+invalid literal for int\(\) with base \d+:\s+#{SINGLE_TOKEN}/i,
      /\bValueError:\s+could not convert string to float:\s+#{SINGLE_TOKEN}/i,
      /\bValueError:\s+not enough values to unpack \(expected \d+,\s+got \d+\)/i,
      /\bValueError:\s+too many values to unpack \(expected \d+\)/i,
      /\bValueError:\s+(?:#{SINGLE_TOKEN}|#{IDENT_TOKEN}) is not in list/i,
      /\bValueError:\s+(?:max|min)\(\) (?:iterable )?arg(?:ument)? is (?:an )?empty(?: sequence)?/i,
      /\bAttributeError:\s+#{SINGLE_TOKEN} object has no attribute '#{IDENT_TOKEN}'(?:\.\s+Did you mean:\s+'#{IDENT_TOKEN}'\?)?/i,
      /\bAttributeError:\s+(?:partially initialized )?module '[A-Za-z0-9_.]{1,30}' has no attribute '#{IDENT_TOKEN}'(?:\.\s+Did you mean:\s+'#{IDENT_TOKEN}'\?|\s+\(most likely due to a circular import\))?/i,
      /\bSyntaxError:\s+invalid syntax(?:\.\s+(?:Perhaps you forgot a comma\?|Maybe you meant '=='(?: or ':=' instead of '=')?\?))?/i,
      /\bSyntaxError:\s+expected ':'/i,
      /\bSyntaxError:\s+unterminated string literal(?: \(detected at line \d+\))?/i,
      /\bSyntaxError:\s+EOL while scanning string literal/i,
      /\bSyntaxError:\s+unexpected EOF while parsing/i,
      /\bSyntaxError:\s+unexpected character after line continuation character/i,
      /\bSyntaxError:\s+'[({\[]' was never closed/i,
      /\bSyntaxError:\s+unmatched '[)}\]]'/i,
      /\bSyntaxError:\s+cannot assign to (?:literal|expression|function call)(?: here)?(?:\.\s+Maybe you meant '=='(?: instead of '=')?\?)?/i,
      /\bSyntaxError:\s+'return' outside function/i,
      /\bZeroDivisionError:\s+(?:float )?division by zero/i,
      /\bZeroDivisionError:\s+integer division or modulo by zero/i,
      /\bRecursionError:\s+maximum recursion depth exceeded(?:\s+(?:in comparison|while (?:calling a Python object|getting the repr of an object)))?/i,
      /\bFileNotFoundError:\s+(?:\[Errno\s+\d+\]\s+)?No such file or directory:\s+#{SHORT_BARE_FILENAME}/i,
      /\bModuleNotFoundError:\s+No module named #{SINGLE_TOKEN}/i,
      /\bEOFError:\s+EOF when reading a line/i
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
    IdentityRules = Data.define(:exact_forms, :prefix_forms, :max_exact_length, :separated_forms)
    IdentityMatch = Data.define(:kind, :word)
    Token = Data.define(:key, :raw, :span_id, :start_pos, :end_pos, :prefix_exempt_head)
    TokenStream = Data.define(:tokens, :text)

    module_function

    # Course package key from the imported block's metadata. Curriculum copies
    # clear Curriculum#course_package_key, so we always read block metadata.
    def course_key(block)
      meta = block&.metadata
      return nil unless meta.is_a?(Hash)

      key = meta["course_package_key"].to_s.strip
      return nil unless key.match?(KEY_PART_FORMAT)

      key
    end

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
      course = course_key(thread.content_block)
      ref = exercise_ref(thread.content_block)
      return refuse("missing_exercise_ref", "This exercise does not have a course package key yet, so it cannot be added to the evaluation suite.") unless course && ref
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
      # Course key and exercise ref use the exact rule only (no prefix rule),
      # since staff cannot reword them.
      if match_identity(course, identity_rules, allow_prefix: false) ||
         match_identity(ref, identity_rules, allow_prefix: false)
        return refuse(
          "exercise_ref_identity",
          "This course or exercise key matches identifying details from the conversation, so it cannot be exported automatically."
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
        "course" => course,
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

      if blank_message?(normalized)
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

      identity_match = match_identity(normalized, identity_rules, allow_prefix: true)
      if identity_match
        refusals << refusal(turn_number, "learner_identity", identity_message(identity_match.kind, identity_match.word))
      end

      if normalized.match?(HOME_FOLDER_PATH)
        refusals << refusal(
          turn_number,
          "payload_screen",
          "Includes a home-folder file path. Use a bare filename such as main.py instead."
        )
      end

      screen = Ai::PayloadScreener.screen(
        segments: [ { id: "turn_#{turn_number}", label: "Evaluation turn", text: normalized } ],
        identifier_context: id_context
      )
      if screen_should_refuse?(screen, identity_kind: identity_match&.kind)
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

    def identity_message(kind, word = nil)
      display = sanitize_display_word(word)
      quoted = display ? " (\"#{display}\")" : ""
      case kind
      when :name then "Includes the learner's name#{quoted}. Rewrite without personal names."
      when :email then "Includes the learner's email address#{quoted}. Rewrite without email addresses."
      when :handle then "Includes the learner's handle#{quoted}. Rewrite without usernames or handles."
      when :cohort then "Includes the cohort's name#{quoted}. Rewrite without cohort or school names."
      when :school then "Includes the school's name#{quoted}. Rewrite without cohort or school names."
      else "Includes identifying details#{quoted}. Rewrite without names or personal details."
      end
    end

    def sanitize_display_word(word)
      cleaned = word.to_s.gsub(/\s+/, " ").strip
      return nil if cleaned.empty?
      return cleaned if cleaned.length <= MAX_DISPLAY_MATCH_LENGTH

      "#{cleaned[0, MAX_DISPLAY_MATCH_LENGTH - 1]}…"
    end

    def blank_message?(text)
      return true unless text.is_a?(String) && text.valid_encoding?

      text.match?(BLANK_ONLY)
    end

    # Base normalization: UTF-8 -> NFKC -> strip default-ignorable characters.
    def normalize_surface(text)
      text.to_s
        .encode("UTF-8", invalid: :replace, undef: :replace)
        .unicode_normalize(:nfkc)
        .gsub(DEFAULT_IGNORABLE, "")
    end

    def fold_stripped(text)
      text.unicode_normalize(:nfd).gsub(COMBINING_MARKS, "").downcase(:fold)
    end

    def joined_alnum(text)
      fold_stripped(normalize_surface(text)).gsub(REMOVABLE_APOSTROPHES, "").gsub(/[^\p{L}\p{N}]+/, "")
    end

    def has_identity_separator?(text)
      fold_stripped(normalize_surface(text)).strip.match?(/[\p{L}\p{N}]#{IDENTITY_SEPARATOR}+[\p{L}\p{N}]/)
    end

    def build_identity_rules(thread)
      user = thread.user
      cohort = thread.cohort
      school = thread.school
      exact_forms = {}
      prefix_forms = []
      separated_forms = Set.new

      add_exact = lambda do |form, kind, separated: false|
        next if form.nil? || form.empty?

        exact_forms[form] ||= kind
        exact_forms["#{form}s"] ||= kind
        if separated
          separated_forms << form
          separated_forms << "#{form}s"
        end
      end

      add_prefix = lambda do |form, kind|
        next if form.nil? || form.length < MIN_PREFIX_PART_LETTERS

        prefix_forms << [ form, kind ]
      end

      # Learner names: parts (3+ letters) and joined forms (3+ letters, so
      # Ka'u -> kau and Anne-Marie -> annemarie are covered).
      combined_name = [ user.first_name, user.last_name ].compact.map { |value| value.to_s.strip }.reject(&:empty?).join(" ")
      raw_names = [ user.first_name, user.last_name, combined_name, user.full_name ].compact.map(&:to_s).reject(&:blank?).uniq
      name_forms = []
      separated_name_forms = Set.new
      raw_names.each do |raw|
        folded = fold_stripped(normalize_surface(raw))
        no_apos = folded.gsub(REMOVABLE_APOSTROPHES, "")
        sp_apos = folded.gsub(REMOVABLE_APOSTROPHES, " ")

        no_apos.scan(/\p{L}+/).each { |part| name_forms << part }
        sp_apos.scan(/\p{L}+/).each { |part| name_forms << part }
        joined = no_apos.gsub(/[^\p{L}]+/, "")
        unless joined.empty?
          name_forms << joined
          separated_name_forms << joined if has_identity_separator?(raw)
        end
      end
      name_forms.uniq!

      name_forms.each do |form|
        next unless form.length >= MIN_NAME_PART_LETTERS

        add_exact.call(form, :name, separated: separated_name_forms.include?(form))
        add_prefix.call(form, :name)
      end

      # Learner email and non-generic email local part (even when no name is set).
      email_raw = user.email.to_s.strip
      unless email_raw.empty?
        full_email_form = joined_alnum(email_raw)
        if full_email_form.length >= MIN_EMAIL_LOCAL_LENGTH
          add_exact.call(full_email_form, :email, separated: has_identity_separator?(email_raw))
        end

        if email_raw.include?("@")
          local_raw = email_raw.split("@", 2).first.to_s
          local_form = joined_alnum(local_raw)
          if local_form.length >= MIN_EMAIL_LOCAL_LENGTH && !GENERIC_EMAIL_LOCALS.include?(local_form)
            add_exact.call(local_form, :email, separated: has_identity_separator?(local_raw))
            add_prefix.call(local_form, :email)
          end
        end
      end

      # Learner handles.
      [ user.try(:handle), user.try(:github_username), user.try(:github_verified_login) ]
        .compact
        .map { |value| value.to_s.strip.delete_prefix("@") }
        .reject(&:empty?)
        .each do |raw_handle|
          handle = joined_alnum(raw_handle)
          next if handle.length < MIN_HANDLE_LENGTH

          add_exact.call(handle, :handle, separated: has_identity_separator?(raw_handle))
          add_prefix.call(handle, :handle) unless GENERIC_EMAIL_LOCALS.include?(handle)
        end

      # Cohort name.
      cohort_raw = cohort&.name.to_s
      cohort_form = joined_alnum(cohort_raw)
      if cohort_form.length >= MIN_NAME_PART_LETTERS
        add_exact.call(cohort_form, :cohort, separated: has_identity_separator?(cohort_raw))
      end

      # School name and short name (when 3+ letters/digits).
      school_raw = school&.name.to_s
      school_form = joined_alnum(school_raw)
      if school_form.length >= MIN_NAME_PART_LETTERS
        add_exact.call(school_form, :school, separated: has_identity_separator?(school_raw))
      end

      short_raw = school&.short_name.to_s
      short_form = joined_alnum(short_raw)
      if short_form.length >= MIN_NAME_PART_LETTERS
        add_exact.call(short_form, :school, separated: has_identity_separator?(short_raw))
      end

      prefix_forms.uniq! { |form, _kind| form }
      max_exact = exact_forms.keys.map(&:length).max || 0

      IdentityRules.new(
        exact_forms: exact_forms,
        prefix_forms: prefix_forms,
        max_exact_length: max_exact,
        separated_forms: separated_forms
      )
    end

    # Tokenizes text under a single reading:
    # - apostrophe_mode: :space splits on apostrophe-like characters except
    #   standalone English negative contractions (don't, can't, won't, ...);
    #   :remove deletes them inside a word while keeping them in the display word.
    # - split_escapes: treats literal \n, \t, \r escapes as non-space boundaries.
    # - mode: :letters splits on digits/underscores/punctuation and camelCase;
    #   :alnum keeps digits attached so alphanumeric tokens like kperez2009 match.
    # - split_acronym: when false (used alongside true when ALLCAPS+lowercase
    #   runs appear), splits only on lower-to-upper transitions so KELVANhw and
    #   KELVANlist remain intact for prefix matching.
    def tokenize_reading(surface, apostrophe_mode:, split_escapes:, mode:, split_acronym: true)
      text = split_escapes ? surface.gsub(LITERAL_ESCAPES, "\u0001\u0001") : surface

      chunk_regex =
        if mode == :alnum
          apostrophe_mode == :remove ? /[\p{L}\p{M}\p{N}'’‘ʼʻ`]+/ : /(?:#{ENGLISH_NT_CONTRACTION}|[\p{L}\p{M}\p{N}]+)/
        else
          apostrophe_mode == :remove ? /[\p{L}\p{M}'’‘ʼʻ`]+/ : /(?:#{ENGLISH_NT_CONTRACTION}|[\p{L}\p{M}]+)/
        end

      tokens = []
      span_id = 0

      text.scan(chunk_regex) do |chunk|
        match_start, match_end = Regexp.last_match.offset(0)
        leading = chunk[/\A['’‘ʼʻ`]+/]&.length || 0
        trailing = chunk[/['’‘ʼʻ`]+\z/]&.length || 0
        display = chunk[leading...(chunk.length - trailing)]
        next if display.nil? || display.empty?

        tok_start = match_start + leading
        tok_end = match_end - trailing

        stripped = display.unicode_normalize(:nfd).gsub(COMBINING_MARKS, "").gsub(REMOVABLE_APOSTROPHES, "")

        if mode == :alnum
          key = stripped.downcase(:fold).gsub(/[^\p{L}\p{N}]+/, "")
          unless key.empty?
            tokens << Token.new(
              key: key, raw: display, span_id: span_id,
              start_pos: tok_start, end_pos: tok_end, prefix_exempt_head: nil
            )
          end
        elsif split_acronym
          parts = stripped.gsub(CAMEL_SPLIT, " ").downcase(:fold).scan(/\p{L}+/)
          parts.each do |part|
            tokens << Token.new(
              key: part, raw: display, span_id: span_id,
              start_pos: tok_start, end_pos: tok_end, prefix_exempt_head: nil
            )
          end
        else
          parts = stripped.gsub(LOWER_TO_UPPER_SPLIT, " ").scan(/\p{L}+/)
          parts.each do |part|
            key = part.downcase(:fold)
            first_camel = part.gsub(CAMEL_SPLIT, " ").downcase(:fold).scan(/\p{L}+/).first
            exempt_head = first_camel && first_camel != key && COMMON_PREFIX_EXEMPTIONS.include?(first_camel) ? first_camel : nil
            tokens << Token.new(
              key: key, raw: display, span_id: span_id,
              start_pos: tok_start, end_pos: tok_end, prefix_exempt_head: exempt_head
            )
          end
        end
        span_id += 1
      end

      TokenStream.new(tokens: tokens, text: text)
    end

    def token_readings(text)
      surface = normalize_surface(text)
      has_acronym_lower = surface.match?(ACRONYM_LOWER_SPLIT)

      letters = [
        tokenize_reading(surface, apostrophe_mode: :space, split_escapes: true, mode: :letters),
        tokenize_reading(surface, apostrophe_mode: :remove, split_escapes: true, mode: :letters)
      ]
      if has_acronym_lower
        letters << tokenize_reading(surface, apostrophe_mode: :space, split_escapes: true, mode: :letters, split_acronym: false)
        letters << tokenize_reading(surface, apostrophe_mode: :remove, split_escapes: true, mode: :letters, split_acronym: false)
      end

      alnum = [
        tokenize_reading(surface, apostrophe_mode: :space, split_escapes: true, mode: :alnum),
        tokenize_reading(surface, apostrophe_mode: :remove, split_escapes: true, mode: :alnum)
      ]

      # Also keep backslash-as-boundary streams without stripping \n/\t/\r so
      # paths like C:\temp\natalie do not lose the leading letter after "\".
      if surface.include?("\\")
        letters << tokenize_reading(surface, apostrophe_mode: :space, split_escapes: false, mode: :letters)
        letters << tokenize_reading(surface, apostrophe_mode: :remove, split_escapes: false, mode: :letters)
        if has_acronym_lower
          letters << tokenize_reading(surface, apostrophe_mode: :space, split_escapes: false, mode: :letters, split_acronym: false)
          letters << tokenize_reading(surface, apostrophe_mode: :remove, split_escapes: false, mode: :letters, split_acronym: false)
        end
        alnum << tokenize_reading(surface, apostrophe_mode: :space, split_escapes: false, mode: :alnum)
        alnum << tokenize_reading(surface, apostrophe_mode: :remove, split_escapes: false, mode: :alnum)
      end

      [ letters, alnum ]
    end

    # Single token rule:
    # 1. Exact single-token match (token equals a form or form + "s")
    # 2. Exact adjacent-token run match (adjacent tokens joined equal a form or
    #    form + "s", except runs made solely of ordinary short English function
    #    words separated by plain spaces or hyphens)
    # 3. Prefix match (for 4+ letter forms, unless token is in COMMON_PREFIX_EXEMPTIONS)
    def match_identity(text, rules, allow_prefix: true)
      return nil if rules.exact_forms.empty?

      letter_streams, alnum_streams = token_readings(text)
      all_streams = letter_streams + alnum_streams
      exact = rules.exact_forms
      max_len = rules.max_exact_length

      # Pass 1: single-token exact matches (prefer longest matched key, breaking
      # ties by shortest raw display word so "Ta'itano" beats "itano" and "Kelvan"
      # beats "f'Kelvan").
      best_exact = nil
      best_exact_key_len = 0
      all_streams.each do |stream|
        stream.tokens.each do |token|
          kind = exact[token.key]
          next unless kind

          key_len = token.key.length
          if best_exact.nil? || key_len > best_exact_key_len ||
             (key_len == best_exact_key_len && token.raw.length < best_exact.word.length)
            best_exact = IdentityMatch.new(kind: kind, word: token.raw)
            best_exact_key_len = key_len
          end
        end
      end
      return best_exact if best_exact

      # Pass 2: adjacent-token runs joined together (catches Anne-Marie, Bo Li,
      # Cohort 7Q, f'Ta'itano', K.e.l.v.a.n, KeLvAn, etc.), skipping runs where
      # every token is an ordinary short English word separated only by plain
      # spaces or hyphens — unless the joined form belongs to an identity value
      # that is itself written with a separator.
      all_streams.each do |stream|
        tokens = stream.tokens
        count = tokens.length
        next if count < 2

        tokens.each_with_index do |start_tok, i|
          joined = start_tok.key.dup
          next if joined.length >= max_len

          j = i + 1
          while j < count
            joined << tokens[j].key
            break if joined.length > max_len

            kind = exact[joined]
            if kind && (rules.separated_forms.include?(joined) || !ordinary_short_word_run?(tokens[i..j], stream.text))
              display = join_display_tokens(tokens[i..j])
              return IdentityMatch.new(kind: kind, word: display)
            end
            j += 1
          end
        end
      end

      # Pass 3: prefix rule for 4+ letter forms (skipped for exercise_ref).
      # Pure-letter forms check letter streams (so digits act as boundaries,
      # allowing e.g. random1 for Rand); forms containing digits check alnum
      # streams (so kperez2009hw is caught for kperez2009).
      return nil unless allow_prefix && rules.prefix_forms.any?

      letter_prefixes, alnum_prefixes = rules.prefix_forms.partition { |form, _kind| form.match?(/\A\p{L}+\z/) }

      if letter_prefixes.any?
        letter_streams.each do |stream|
          stream.tokens.each do |token|
            next if token.key.length <= MIN_PREFIX_PART_LETTERS
            next if COMMON_PREFIX_EXEMPTIONS.include?(token.key)

            hit = letter_prefixes.find do |form, _kind|
              token.key.start_with?(form) && !token.prefix_exempt_head&.start_with?(form)
            end
            return IdentityMatch.new(kind: hit.last, word: token.raw) if hit
          end
        end
      end

      if alnum_prefixes.any?
        alnum_streams.each do |stream|
          stream.tokens.each do |token|
            next if token.key.length <= MIN_PREFIX_PART_LETTERS
            next if COMMON_PREFIX_EXEMPTIONS.include?(token.key)

            hit = alnum_prefixes.find { |form, _kind| token.key.start_with?(form) }
            return IdentityMatch.new(kind: hit.last, word: token.raw) if hit
          end
        end
      end

      nil
    end

    def ordinary_short_word_run?(slice, text)
      return false unless slice.all? { |tok| SHORT_ENGLISH_WORDS.include?(tok.key) }

      slice.each_cons(2).all? do |left, right|
        left.span_id != right.span_id && text[left.end_pos...right.start_pos].match?(PLAIN_WORD_SEPARATOR)
      end
    end

    def join_display_tokens(slice)
      seen_spans = Set.new
      parts = []
      slice.each do |tok|
        next unless seen_spans.add?(tok.span_id)

        parts << tok.raw
      end
      parts.join(" ")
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
    # breaks so boilerplate doesn't trip copy detection, while learner prose,
    # non-bare paths, or multi-word quoted values remain intact.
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
