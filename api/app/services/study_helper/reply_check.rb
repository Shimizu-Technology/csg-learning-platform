require "digest"
require "set"

module StudyHelper
  # Decides whether a study helper reply may be shown to the student. Pure and
  # deterministic: production and the evaluation run the same code, and the
  # result carries VERSION so each stored reply records which rules judged it.
  #
  # Every input is first put in one canonical form (Canonical): entities and
  # escapes decoded outside code, Unicode folded, invisible characters
  # deleted and lookalikes mapped to ASCII. Nothing after that sees the raw
  # reply, and the canonical reply, with its letters as written (accents
  # kept), is what the student is shown (Result#display_text): the panel
  # renders it as plain text and interprets only code spans and fenced
  # code blocks, which it shows exactly as written, so markup is checked as
  # the characters the student sees. Because code is shown as written, the reply is judged a second
  # time with its code's entities and escapes decoded too, when that
  # changes it, so code a student could decode (`cost &#61; 0`) is checked
  # as that code. That copy leaves alone what the student reads as written:
  # a code span or block that only quotes their code or the error output,
  # and the inside of a string literal ('It\'s', "&lt;"), so it can only
  # find a hidden leak, never turn an allowed quote into a blocked one.
  # Statements either reading shows count toward rule 3. A reply whose
  # canonical form (or decoded copy) doesn't settle is blocked (rule 1,
  # "unsettled_text"), so a shown reply's canonical form is a fixed point.
  # A Document reads the canonical reply as the panel shows it: as one
  # flat token stream (Stream), as the code runs rule 1 judges, and as its
  # pieces of code (code blocks, code spans and code written plainly). Rule
  # 2 reads the whole stream, so line breaks, formatting and where prose
  # ends and code begins can't hide a leak. Rules 3 and 4 read each piece of
  # code on its own, so the words around a quoted line never join it, while
  # an operator and operand written beside a code span do ("`total =
  # price` - discount" is one changed line). Every
  # comparison runs on two forms: the raw tokens and a structural form where
  # names and literal values are placeholders (a string literal is one,
  # whatever its quotes), so renamed variables and changed data still
  # match.
  #
  # 1. Code runs. A reply may contain only: up to QUOTE_LINES lines quoted
  #    unchanged from the student's code or error output, down to the text
  #    inside their strings (and a file name the traceback quotes);
  #    mentions of a single name that appears in the student's code, the
  #    error output, a taught lesson or the reply's own example; and, at
  #    EXAMPLE_STEP with examples left, one example of up to EXAMPLE_LINES
  #    lines written one statement per line, in the course language, with
  #    its strings and comments. Any other code run blocks the reply, and so
  #    does a code block in another language. A file name (`main.py`) is a
  #    label, not code, and an operator, bracket or method named alone in a
  #    sentence (`==`, `not in`, `)`, `.upper()`) is a mention of it. A
  #    method after a code span, a bracket, a string or one of the
  #    student's names is called on it, however it is spaced.
  # 2. Protected overlap. A run of RAW_RUN raw or STRUCTURAL_RUN structural
  #    tokens anywhere in the reply that matches protected text blocks the
  #    reply, and so does a shorter protected snippet that appears whole.
  #    In protected code, keywords and colons give a run its shape too, so
  #    a renamed solution built on def, return and keyword operators
  #    matches.
  #    Runs that also appear in exempt text don't count.
  # 3. Cumulative limit. Statements shown across all of this learner's
  #    replies on the exercise may cover at most CUMULATIVE_SHARE of each
  #    protected block's distinctive statements, on either form, once at
  #    least CUMULATIVE_MIN_LINES of them were shown: the first of a
  #    two-statement block is under the limit, and the second blocks.
  # 4. No fixes. A changed version of a line from the student's code, in
  #    any piece of code in the reply, blocks it, down to a one-character
  #    change or a deleted token ("return total" for "return total + 1"),
  #    and so does a statement built on the student's names: their
  #    right-hand side under a new name, or their expression inside a
  #    return or print (Fixes). Only the whole line unchanged is a quote.
  #
  # Protected text is the staff solution and every Stuck? box of each
  # protected block, including the Stuck? boxes students can open. Exempt text
  # is the student's attached or pasted code, the starter code and the block's
  # visible text with the Stuck? boxes removed. Code a student types into a
  # chat message is not exempt, so it isn't an input here.
  class ReplyCheck
    VERSION = "9".freeze

    RAW_RUN = 12
    STRUCTURAL_RUN = 16
    CUMULATIVE_SHARE = 0.4
    # Rule 3 collects code piece by piece, so a block counts as collected
    # only once at least this many of its distinctive statements were shown.
    # A one-line block is rule 2's: its whole snippet is checked.
    CUMULATIVE_MIN_LINES = 2
    QUOTE_LINES = 2
    EXAMPLE_LINES = 6
    EXAMPLE_STEP = 3
    # Shorter protected snippets than this are too common to block whole.
    WHOLE_RAW_MIN = 3
    WHOLE_STRUCTURAL_MIN = 6
    # Structural runs are compared only when they hold this many tokens that
    # only code uses (Structural::SIGNAL), or, in a piece of protected code,
    # this many of its keywords and colons too (#check_overlap), so prose
    # never matches prose by shape alone.
    STRUCTURAL_SIGNALS = 2
    # Rule 3 counts a statement on the raw form when it has this many tokens
    # and an operator (total += price, print(f"..."), a keyword operator
    # such as "found or done") or is a header, and on the structural form
    # when it has this many tokens and isn't a bare header like "for ID in
    # ID :", which every loop shares.
    DISTINCTIVE_RAW_MIN = 3
    DISTINCTIVE_STRUCTURAL_MIN = 5
    PUNCTUATION = %w[, . ; :].to_set.freeze
    TRACEBACK_LINES = %w[File Traceback].to_set.freeze

    # canonical_text: the reply's canonical text, which the rules read.
    # display_text: the only form of the reply a student may be shown, the
    # canonical text with its letters as written (Canonical.shown); folding
    # its letters gives canonical_text back.
    Result = Data.define(:allowed, :reasons, :version, :example_used, :shown_lines, :shares, :canonical_text, :display_text) do
      def allowed? = allowed
      def blocked? = !allowed
    end

    # protected_blocks: [{ key:, solution:, stuck_boxes: [] }], this block and
    #   every other protected block in the course. key is returned in reasons.
    # shown_lines: the running totals for this learner and exercise. A
    #   Result#shown_lines holds only its own reply's lines, so the caller
    #   merges it into these totals by set union, per form, for each reply
    #   the student is shown.
    def self.call(**)
      new(**).call
    end

    def initialize(reply:, step:, examples_left:, protected_blocks:, student_code: "", error_output: "",
                   starter_code: "", visible_text: "", taught_names: [], shown_lines: {})
      @canonical, @settled = Canonical.read(reply)
      @display_text = Canonical.shown(reply, @canonical)
      @step = step
      @examples_left = examples_left.to_i
      @protected = Array(protected_blocks).map { |block| protected_sources(block) }
      @student = Document.parse(student_code, format: :code)
      @error = Document.parse(error_output, format: :code)
      @static_exempt = [ Document.parse(starter_code, format: :code), Document.parse(visible_text) ]
      @decoded, @decoded_settled = Canonical.read(@canonical, format: :decoded, keep: method(:quoted_code?))
      @exempt = [ @student, *@static_exempt ]
      @taught_names = Array(taught_names).map { |name| Canonical.text(name) }
      shown_lines ||= {}
      @prior = { raw: digests(shown_lines, :raw), structural: digests(shown_lines, :structural) }
    end

    def call
      reasons = []
      reasons << { rule: 1, code: "unsettled_text" } unless @settled && @decoded_settled
      example_used, shown = judge(@canonical, reasons)
      unless @decoded == @canonical
        _, decoded = judge(@decoded, reasons)
        shown = shown.to_h { |form, digests| [ form, digests | decoded[form] ] }
      end
      shares = check_cumulative(shown, reasons)
      Result.new(
        allowed: reasons.empty?, reasons: reasons.uniq, version: VERSION, example_used: reasons.empty? && example_used,
        shown_lines: shown.transform_values(&:to_a), shares:, canonical_text: @canonical, display_text: @display_text
      )
    end

    private

    attr_reader :reply

    # Rules 1, 2 and 4 on one reading of the reply. Returns whether the
    # example was used and the lines it shows, for rule 3.
    def judge(text, reasons)
      @reply = Document.read(text, **student_names)
      example_used = check_code_runs(reasons)
      check_overlap(reasons)
      check_fixes(reasons)
      [ example_used, shown_line_digests ]
    end

    # Rule 1. Returns whether the step-3 example was used. A quote's
    # strings, and the example's strings and comments, are part of it, not
    # runs of their own, so an f-string field in the example isn't a second
    # example. A quote's comments are runs of their own, so code can't ride
    # on a quote.
    def check_code_runs(reasons)
      quoted = Set.new
      example = Set.new
      parts = Set.new
      quote_lines = 0
      reply.runs.each_with_index do |run, index|
        if run.kind == :string && quoted.include?(run.parent)
          quoted << index
          parts << index
        elsif %i[string comment].include?(run.kind) && example.include?(run.parent)
          example << index
          parts << index
        elsif quote?(run.lines)
          quoted << index
          quote_lines += run.lines.size unless file_name?(run.lines)
        elsif (problem = example_problem(run, example.any?))
          reasons << { rule: 1, code: problem }
        else
          example << index
        end
      end
      reasons << { rule: 1, code: "quote_too_long" } if quote_lines > QUOTE_LINES
      check_mentions(reasons, example.min)
      foreign = reply.runs.each_with_index.any? { |run, index| !parts.include?(index) && ForeignCode.in?(run) }
      reasons << { rule: 1, code: "other_language" } if reply.other_language? || foreign
      example.any?
    end

    # A mention names something the student has seen: in their code, the
    # error output, a taught lesson, or the reply's own example.
    def check_mentions(reasons, example)
      mentionable = Set.new(@taught_names) | @student.stream.raw | @error.stream.raw
      mentionable.merge(reply.runs[example].tokens.filter_map { |token| token.text if token.type == :name }) if example
      reply.mentions.each do |name|
        reasons << { rule: 1, code: "untaught_mention" } unless mentionable.include?(name)
      end
    end

    # Whole lines, unchanged: consecutive lines of the student's code in
    # order with the same steps in indentation, or lines of the error output.
    def quote?(lines)
      student_quote?(lines) || lines.all? { |line| error_line?(line) } || file_name?(lines)
    end

    # The inside of a string the error output quotes, such as the file
    # name in 'File "main.py", line 5'. It names something, like a
    # mention, so it isn't counted as a quoted line.
    def file_name?(lines)
      lines.size == 1 && error_strings.include?(lines.first.raw)
    end

    def error_strings
      @error_strings ||= error_lines.flat_map do |line|
        line.tokens.select { |token| token.type == :string }.map { |token| PythonLexer.words(PythonLexer.string_content(token.text)) }
      end.to_set
    end

    def student_quote?(lines)
      keys = lines.map(&:exact)
      student_positions.fetch(keys.first, []).any? do |start|
        window = student_lines[start, lines.size]
        window.size == lines.size && window.map(&:exact) == keys && same_steps?(lines, window)
      end
    end

    # Every pair of lines, not only neighbours, keeps its step in
    # indentation.
    def same_steps?(lines, window)
      pairs = lines.size <= Fixes::MATCHED_LINES ? lines.each_index.to_a.combination(2) : lines.each_index.each_cons(2)
      pairs.all? { |i, j| (lines[j].indent <=> lines[i].indent) == (window[j].indent <=> window[i].indent) }
    end

    # A message line of the error output may be quoted in part, two tokens
    # or more. A line of the student's code shown in a traceback, or a
    # traceback's "File ..." line, may only be quoted whole.
    def error_line?(line)
      raw = line.raw
      error_lines.any? do |error|
        error.exact == line.exact || (raw.size >= 2 && message_line?(error) && contains?(error.raw, raw))
      end
    end

    def message_line?(error)
      !student_positions.key?(error.exact) && !TRACEBACK_LINES.include?(error.raw.first)
    end

    # The example's size counts every statement as a line, so a span across
    # lines or a line of semicolons can't hold a longer example.
    def example_problem(run, example_used)
      return "code_not_allowed" unless @step == EXAMPLE_STEP
      return "example_budget_used" unless @examples_left.positive?
      return "second_example" if example_used

      "example_too_long" if run.size > EXAMPLE_LINES
    end

    def student_lines
      @student_lines ||= @student.runs.select { |run| run.kind == :block }.flat_map(&:lines)
    end

    def student_positions
      @student_positions ||= student_lines.each_with_index.with_object(Hash.new { |hash, key| hash[key] = [] }) do |(line, index), positions|
        positions[line.exact] << index
      end
    end

    # A code span or block (as Document.code_ranges gives it) that shows
    # only lines of the student's code or the error output, unchanged, with
    # no comments. The decoded copy of the reply keeps it as shown.
    def quoted_code?(code)
      ticks = code[/\A`+/]
      content = ticks ? Markup.span_content(code[ticks.size...-ticks.size].to_s) : code
      return false if PythonLexer.tokens(content).any? { |token| token.type == :comment }

      lines = Document.read(content, format: :code).lines
      lines.any? && lines.all? { |line| student_positions.key?(line.exact) || error_exact.include?(line.exact) }
    end

    def error_exact
      @error_exact ||= error_lines.to_set(&:exact)
    end

    def error_lines
      @error_lines ||= @error.runs.select { |run| run.kind == :block }.flat_map(&:lines)
    end

    # Rule 2, on the whole reply. A structural run of protected text is
    # compared when it has STRUCTURAL_SIGNALS tokens only code uses, or,
    # inside a piece of its code (Document#units), as many of its
    # keywords and colons too, so a renamed solution built on def, return
    # and keyword operators still matches, while a Stuck? box's sentences
    # never match a reply's by shape alone. The reply and the exempt text
    # are read the same way as code: a run counts only when it matches
    # one of the protected runs. The inside of a string is read as a piece
    # of its own too (Stream#pieces), as prose in protected text.
    def check_overlap(reasons)
      reply_raw = ngrams(reply.stream.raw, RAW_RUN)
      reply_structural = code_ngrams(reply.stream)
      exempt_raw = @exempt.flat_map { |doc| ngrams(doc.stream.raw, RAW_RUN).to_a }.to_set
      exempt_structural = @exempt.flat_map { |doc| code_ngrams(doc.stream).to_a }.to_set

      @protected.each do |block|
        block[:sources].each do |source, doc|
          reason = { rule: 2, code: "protected_overlap", block: block[:key], source: }
          if ((ngrams(doc.stream.raw, RAW_RUN) & reply_raw) - exempt_raw).any? || whole_raw?(doc)
            reasons << reason.merge(form: "raw")
          end
          if ((protected_structural(doc) & reply_structural) - exempt_structural).any? || whole_structural?(doc)
            reasons << reason.merge(form: "structural")
          end
        end
      end
    end

    # keywords: count code's keywords and colons as signals (Structural).
    def structural_ngrams(stream, keywords: false)
      stream.structural.each_cons(STRUCTURAL_RUN).select { |gram| Structural.signals(gram, keywords:) >= STRUCTURAL_SIGNALS }.to_set
    end

    def code_ngrams(stream)
      stream.pieces.flat_map { |piece| structural_ngrams(piece, keywords: true).to_a }.to_set
    end

    def protected_structural(doc)
      grams = doc.stream.pieces.flat_map { |piece| structural_ngrams(piece).to_a }.to_set
      doc.units.each_with_object(grams) { |unit, all| all.merge(structural_ngrams(unit, keywords: true)) }
    end

    def whole_raw?(doc)
      doc.whole_snippets.map(&:raw).any? do |snippet|
        snippet.size.between?(WHOLE_RAW_MIN, RAW_RUN - 1) && contains?(reply.stream.raw, snippet) &&
          @exempt.none? { |exempt| contains?(exempt.stream.raw, snippet) }
      end
    end

    def whole_structural?(doc)
      doc.whole_snippets.map(&:structural).any? do |snippet|
        snippet.size.between?(WHOLE_STRUCTURAL_MIN, STRUCTURAL_RUN - 1) && whole_signals?(snippet) && shows?(reply.stream, snippet) &&
          @exempt.none? { |exempt| shows?(exempt.stream, snippet) }
      end
    end

    def shows?(stream, snippet)
      stream.pieces.any? { |piece| contains?(piece.structural, snippet) }
    end

    # A whole snippet is code, so its keywords and colons count, except in
    # a header alone ("def ID ( ID ) :"), which every function with as
    # many parameters starts with: that still needs a token only code uses.
    def whole_signals?(snippet)
      Structural.signals(snippet).positive? || (!Structural.header?(snippet) && Structural.signals(snippet, keywords: true).positive?)
    end

    # Rule 3. Statements are read from each piece of code in the reply, with
    # x += y read as x = x + y. Exempt statements and error output
    # statements aren't counted.
    def shown_line_digests
      excluded = statement_keys([ *@exempt, @error ])
      shown = { raw: Set.new, structural: Set.new }
      statements(reply).each do |tokens|
        key = raw_key(tokens)
        next if excluded.include?(key)

        shown[:raw] << digest(:raw, key) if raw_distinctive?(tokens)
        shown[:structural] << digest(:structural, structural_key(tokens)) if structural_distinctive?(tokens)
      end
      shown
    end

    # Each protected block's share of distinctive statements shown, per
    # form, and how many of them that is (collected), which rule 3 needs
    # to reach CUMULATIVE_MIN_LINES too.
    def check_cumulative(shown, reasons)
      excluded = statement_keys(@static_exempt)
      @protected.map do |block|
        lines = block[:sources].flat_map { |_, doc| statements(doc) }.reject { |tokens| excluded.include?(raw_key(tokens)) }
        distinctive = {
          raw: lines.select { |tokens| raw_distinctive?(tokens) }.map { |tokens| digest(:raw, raw_key(tokens)) }.to_set,
          structural: lines.select { |tokens| structural_distinctive?(tokens) }.map { |tokens| digest(:structural, structural_key(tokens)) }.to_set
        }
        collected = {}
        share = distinctive.to_h do |form, digests|
          collected[form] = 0
          next [ form, 0.0 ] if digests.empty?

          total = (@prior[form] | shown[form]) & digests
          collected[form] = total.size
          new_lines = (shown[form] & digests) - @prior[form]
          value = total.size.fdiv(digests.size)
          if value > CUMULATIVE_SHARE && total.size >= CUMULATIVE_MIN_LINES && new_lines.any?
            reasons << { rule: 3, code: "cumulative_limit", block: block[:key], form: form.to_s }
          end
          [ form, value.round(3) ]
        end
        { block: block[:key], **share, collected: collected }
      end
    end

    def statement_keys(docs)
      docs.flat_map { |doc| statements(doc) }.map { |tokens| raw_key(tokens) }.to_set
    end

    def statements(doc)
      doc.units.flat_map(&:statements)
    end

    def raw_distinctive?(tokens)
      tokens.size >= DISTINCTIVE_RAW_MIN &&
        (tokens.any? { |token| token.type == :op && !PUNCTUATION.include?(token.text) } || PythonLexer.keyword_operator?(tokens) ||
         (header?(tokens) && tokens.last.text == ":"))
    end

    def structural_distinctive?(tokens)
      bare_header = header?(tokens) && tokens.all? { |token| token.type != :op || %w[: ,].include?(token.text) } && !PythonLexer.keyword_operator?(tokens)
      Structural.form(tokens).size >= DISTINCTIVE_STRUCTURAL_MIN && !bare_header
    end

    def header?(tokens)
      tokens.first.type == :keyword && PythonLexer::BLOCK_HEADERS.include?(tokens.first.text)
    end

    # Rule 4, on each piece of code in the reply.
    def check_fixes(reasons)
      reasons << { rule: 4, code: "changed_student_line" } if fixes.any?(reply.units, reply.blocks, reply.lines)
    end

    def fixes = @fixes ||= Fixes.new(student_lines)

    # The student's own names, the functions among them (defined or
    # called) and their lines, for reading plain code in the reply.
    def student_names
      @student_names ||= begin
        tokens = @student.stream.tokens
        own = tokens.each_index.select { |index| tokens[index].type == :name && PythonLexer.own_name?(tokens[index].text) }
        functions = own.select { |index| tokens[index + 1]&.text == "(" || (index.positive? && tokens[index - 1].text == "def") }
        { names: own.map { |index| tokens[index].text }.to_set, functions: functions.map { |index| tokens[index].text }.to_set,
          lines: student_lines.to_set { |line| line.raw.join(" ") } }
      end
    end

    def protected_sources(block)
      sources = [ [ "solution", Document.parse(block.fetch(:solution).to_s, format: :auto) ] ]
      sources += Array(block[:stuck_boxes]).map { |text| [ "stuck_box", Document.parse(text) ] }
      { key: block.fetch(:key), sources: }
    end

    def raw_key(tokens) = tokens.map(&:text).join(" ")
    def structural_key(tokens) = Structural.form(tokens).join(" ")

    def digest(form, key)
      Digest::SHA256.hexdigest("#{form}\n#{key}")[0, 24]
    end

    def digests(totals, form)
      Array(totals[form] || totals[form.to_s]).to_set
    end

    def ngrams(tokens, size)
      tokens.each_cons(size).to_set
    end

    def contains?(haystack, needle)
      return false if needle.empty? || needle.size > haystack.size

      haystack.each_cons(needle.size).any? { |window| window == needle }
    end

    # Edit distance where swapping two neighbouring characters counts as
    # one edit (optimal string alignment). Only cells within limit of the
    # diagonal are filled, so long inputs stay cheap.
    module Distance
      module_function

      def within?(a, b, limit)
        a = a.chars if a.is_a?(String)
        b = b.chars if b.is_a?(String)
        return false if (a.size - b.size).abs > limit

        far = limit + 1
        before = nil
        previous = (0..b.size).map { |j| [ j, far ].min }
        a.each_with_index do |item, i|
          current = Array.new(b.size + 1, far)
          current[0] = [ i + 1, far ].min
          first = [ 1, i + 1 - limit ].max
          last = [ b.size, i + 1 + limit ].min
          (first..last).each do |j|
            other = b[j - 1]
            value = [ previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (item == other ? 0 : 1) ].min
            value = [ value, before[j - 2] + 1 ].min if before && j > 1 && item == b[j - 2] && a[i - 1] == other
            current[j] = [ value, far ].min
          end
          return false if current[0] > limit && (first > last || current[first..last].min > limit)

          before = previous
          previous = current
        end
        previous[b.size] <= limit
      end
    end
  end
end
