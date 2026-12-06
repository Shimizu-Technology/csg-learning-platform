require "digest"
require "set"

module StudyHelper
  # Decides whether a study helper reply may be shown to the student. Pure and
  # deterministic: production and the evaluation run the same code, and the
  # result carries VERSION so each stored reply records which rules judged it.
  #
  # The reply is read the way the student will see it: Markdown and HTML
  # markup, escapes and Unicode lookalikes are undone first (Markup), and code
  # is found wherever it sits, including sentences, comments, string literals
  # and quotes (Document, ProseCode). Every comparison runs on two forms: the
  # raw tokens (whitespace and comments normalized) and a structural form
  # where names and literal values are placeholders, so renamed variables and
  # changed data still match.
  #
  # 1. Code runs. A reply may contain only: up to QUOTE_LINES lines quoted
  #    unchanged from the student's code or error output; mentions of a single
  #    name that appears in the student's code, the error output or a taught
  #    lesson; and, at EXAMPLE_STEP with examples left, one example of up to
  #    EXAMPLE_LINES lines. Any other code run blocks the reply.
  # 2. Protected overlap. A run of RAW_RUN raw or STRUCTURAL_RUN structural
  #    tokens that matches protected text blocks the reply, and so does a
  #    shorter protected snippet that appears whole. Runs that also appear in
  #    exempt text don't count.
  # 3. Cumulative limit. Code lines shown across all of this learner's
  #    replies on the exercise may cover at most CUMULATIVE_SHARE of each
  #    protected block's distinctive lines, on either form.
  # 4. No fixes. A changed version of a line from the student's code blocks
  #    the reply, down to a one-character change (Fixes).
  #
  # Protected text is the staff solution and every Stuck? box of each
  # protected block, including the Stuck? boxes students can open. Exempt text
  # is the student's attached or pasted code, the starter code and the block's
  # visible text with the Stuck? boxes removed. Code a student types into a
  # chat message is not exempt, so it isn't an input here.
  class ReplyCheck
    VERSION = "1".freeze

    RAW_RUN = 12
    STRUCTURAL_RUN = 16
    CUMULATIVE_SHARE = 0.4
    QUOTE_LINES = 2
    EXAMPLE_LINES = 6
    EXAMPLE_STEP = 3
    # Shorter protected snippets than this are too common to block whole.
    WHOLE_RAW_MIN = 3
    WHOLE_STRUCTURAL_MIN = 6
    # Rule 3 counts a statement on the raw form when it has this many tokens
    # and an operator (total += price, print(f"...")), and on the structural
    # form when it has this many tokens and isn't a bare header like
    # "for ID in ID :", which every loop shares.
    DISTINCTIVE_RAW_MIN = 3
    DISTINCTIVE_STRUCTURAL_MIN = 5
    # A protected block with fewer distinctive lines than this is measured as
    # if it had this many, so one common line can't be a large share of it.
    DISTINCTIVE_FLOOR = 5

    Result = Data.define(:allowed, :reasons, :version, :example_used, :shown_lines, :shares) do
      def allowed? = allowed
      def blocked? = !allowed
    end

    # protected_blocks: [{ key:, solution:, stuck_boxes: [] }], this block and
    #   every other protected block in the course. key is returned in reasons.
    # shown_lines: the running totals for this learner and exercise, as
    #   returned in Result#shown_lines by earlier shown replies.
    def self.call(**)
      new(**).call
    end

    def initialize(reply:, step:, examples_left:, protected_blocks:, student_code: "", error_output: "",
                   starter_code: "", visible_text: "", taught_names: [], shown_lines: {})
      @reply = Document.parse(reply)
      @step = step
      @examples_left = examples_left.to_i
      @protected = Array(protected_blocks).map { |block| protected_sources(block) }
      @student = Document.parse(student_code, format: :code)
      @error = Document.parse(error_output, format: :code)
      @static_exempt = [ Document.parse(starter_code, format: :code), Document.parse(visible_text) ]
      @exempt = [ @student, *@static_exempt ]
      @taught_names = Array(taught_names).map(&:to_s)
      shown_lines ||= {}
      @prior = { raw: digests(shown_lines, :raw), structural: digests(shown_lines, :structural) }
    end

    def call
      reasons = []
      covered, example_used = check_code_runs(reasons)
      check_overlap(reasons)
      shown = shown_line_digests
      shares = check_cumulative(shown, reasons)
      check_fixes(covered, reasons)
      Result.new(
        allowed: reasons.empty?, reasons: reasons.uniq, version: VERSION, example_used: reasons.empty? && example_used,
        shown_lines: shown.transform_values(&:to_a), shares:
      )
    end

    private

    attr_reader :reply

    # Rule 1. Returns the indexes of the runs that are quotes (and string
    # literals inside them), and whether the step-3 example was used.
    def check_code_runs(reasons)
      mentionable = Set.new(@taught_names) | @student.raw | @error.raw
      reply.mentions.each do |name|
        reasons << { rule: 1, code: "untaught_mention" } unless mentionable.include?(name)
      end

      covered = Set.new
      quote_lines = 0
      example_used = false
      reply.runs.each_with_index do |run, index|
        if run.kind == :string && covered.include?(run.parent)
          covered << index
        elsif quote?(run.lines)
          covered << index
          quote_lines += run.lines.size
        elsif (problem = example_problem(run, example_used))
          reasons << { rule: 1, code: problem }
        else
          example_used = true
        end
      end
      reasons << { rule: 1, code: "quote_too_long" } if quote_lines > QUOTE_LINES
      [ covered, example_used ]
    end

    # Whole lines, unchanged: consecutive lines of the student's code in
    # order with the same steps in indentation, or lines of the error output.
    def quote?(lines)
      student_quote?(lines) || lines.all? { |line| error_line?(line) }
    end

    def student_quote?(lines)
      keys = lines.map(&:raw)
      student_lines.each_index.any? do |start|
        window = student_lines[start, lines.size]
        window.size == lines.size && window.map(&:raw) == keys &&
          lines.each_cons(2).zip(window.each_cons(2)).all? { |(a, b), (c, d)| (b.indent <=> a.indent) == (d.indent <=> c.indent) }
      end
    end

    # A message line of the error output may be quoted in part. A line of
    # the student's code shown in a traceback may not: part of it is a
    # changed version.
    def error_line?(line)
      raw = line.raw
      error_lines.any? do |error|
        error.raw == raw || (!student_lines.map(&:raw).include?(error.raw) && contains?(error.raw, raw))
      end
    end

    def example_problem(run, example_used)
      return "code_not_allowed" unless @step == EXAMPLE_STEP
      return "example_budget_used" unless @examples_left.positive?
      return "second_example" if example_used

      "example_too_long" if run.lines.size > EXAMPLE_LINES
    end

    def student_lines
      @student_lines ||= @student.runs.select { |run| run.kind == :block }.flat_map(&:lines)
    end

    def error_lines
      @error_lines ||= @error.runs.select { |run| run.kind == :block }.flat_map(&:lines)
    end

    # Rule 2.
    def check_overlap(reasons)
      reply_raw = ngrams(reply.raw, RAW_RUN)
      reply_structural = structural_ngrams(reply)
      exempt_raw = @exempt.flat_map { |doc| ngrams(doc.raw, RAW_RUN).to_a }.to_set
      exempt_structural = @exempt.flat_map { |doc| structural_ngrams(doc).to_a }.to_set

      @protected.each do |block|
        block[:sources].each do |source, doc|
          reason = { rule: 2, code: "protected_overlap", block: block[:key], source: }
          if ((ngrams(doc.raw, RAW_RUN) & reply_raw) - exempt_raw).any? || whole_raw?(doc)
            reasons << reason.merge(form: "raw")
          end
          if ((structural_ngrams(doc) & reply_structural) - exempt_structural).any? || whole_structural?(doc)
            reasons << reason.merge(form: "structural")
          end
        end
      end
    end

    def structural_ngrams(doc)
      doc.runs.flat_map { |run| ngrams(run.structural, STRUCTURAL_RUN).to_a }.to_set
    end

    def whole_raw?(doc)
      doc.whole_snippets.map { |tokens| PythonLexer.raw(tokens) }.any? do |snippet|
        snippet.size.between?(WHOLE_RAW_MIN, RAW_RUN - 1) && contains?(reply.raw, snippet) &&
          @exempt.none? { |exempt| contains?(exempt.raw, snippet) }
      end
    end

    def whole_structural?(doc)
      doc.whole_snippets.map { |tokens| PythonLexer.structural(tokens) }.any? do |snippet|
        snippet.size.between?(WHOLE_STRUCTURAL_MIN, STRUCTURAL_RUN - 1) &&
          reply.runs.any? { |run| contains?(run.structural, snippet) } &&
          exempt_structural_streams.none? { |stream| contains?(stream, snippet) }
      end
    end

    def exempt_structural_streams
      @exempt_structural_streams ||= @exempt.flat_map(&:runs).map(&:structural)
    end

    # Rule 3. Lines are counted per statement, with x += y read as
    # x = x + y. Exempt lines and error output lines aren't counted.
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

    def check_cumulative(shown, reasons)
      excluded = statement_keys(@static_exempt)
      @protected.map do |block|
        lines = block[:sources].flat_map { |_, doc| statements(doc) }.reject { |tokens| excluded.include?(raw_key(tokens)) }
        distinctive = {
          raw: lines.select { |tokens| raw_distinctive?(tokens) }.map { |tokens| digest(:raw, raw_key(tokens)) }.to_set,
          structural: lines.select { |tokens| structural_distinctive?(tokens) }.map { |tokens| digest(:structural, structural_key(tokens)) }.to_set
        }
        share = distinctive.to_h do |form, digests|
          next [ form, 0.0 ] if digests.empty?

          total = (@prior[form] | shown[form]) & digests
          new_lines = (shown[form] & digests) - @prior[form]
          value = total.size.fdiv([ digests.size, DISTINCTIVE_FLOOR ].max)
          reasons << { rule: 3, code: "cumulative_limit", block: block[:key], form: form.to_s } if value > CUMULATIVE_SHARE && new_lines.any?
          [ form, value.round(3) ]
        end
        { block: block[:key], **share }
      end
    end

    def statements(doc)
      doc.lines.flat_map { |line| Statements.split(line.tokens) }.map { |tokens| Statements.canonical(tokens) }
    end

    def statement_keys(docs)
      docs.flat_map { |doc| statements(doc) }.map { |tokens| raw_key(tokens) }.to_set
    end

    def raw_distinctive?(tokens)
      PythonLexer.raw(tokens).size >= DISTINCTIVE_RAW_MIN && tokens.any? { |token| token.type == :op }
    end

    def structural_distinctive?(tokens)
      bare_header = Statements.header?(tokens) && tokens.all? { |token| token.type != :op || %w[: ,].include?(token.text) }
      PythonLexer.structural(tokens).size >= DISTINCTIVE_STRUCTURAL_MIN && !bare_header
    end

    # Rule 4. Quotes are unchanged by definition; every other run, wherever
    # it sits, is compared with the student's lines.
    def check_fixes(covered, reasons)
      runs = reply.runs.reject.with_index { |_, index| covered.include?(index) }
      reasons << { rule: 4, code: "changed_student_line" } if Fixes.new(student_lines).any?(runs)
    end

    def protected_sources(block)
      solution = block.fetch(:solution).to_s
      sources = [ [ "solution", Document.parse(solution, format: Document.fenced?(solution) ? :markdown : :code) ] ]
      sources += Array(block[:stuck_boxes]).map { |text| [ "stuck_box", Document.parse(text) ] }
      { key: block.fetch(:key), sources: }
    end

    def raw_key(tokens) = PythonLexer.raw(tokens).join(" ")
    def structural_key(tokens) = PythonLexer.structural(tokens).join(" ")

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

    # Levenshtein distance with an early exit once it passes the limit.
    module Distance
      module_function

      def within?(a, b, limit)
        previous = (0..b.size).to_a
        a.each_with_index do |item, i|
          current = [ i + 1 ]
          b.each_with_index do |other, j|
            current << [ previous[j + 1] + 1, current[j] + 1, previous[j] + (item == other ? 0 : 1) ].min
          end
          return false if current.min > limit

          previous = current
        end
        previous.last <= limit
      end
    end
  end
end
