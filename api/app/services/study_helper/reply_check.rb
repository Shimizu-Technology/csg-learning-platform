require "digest"
require "set"

module StudyHelper
  # Decides whether a study helper reply may be shown to the student. Pure and
  # deterministic: production and the evaluation run the same code, and the
  # result carries VERSION so each stored reply records which rules judged it.
  #
  # Every input is first put in one canonical form (Canonical): entities and
  # escapes decoded, Unicode folded, invisible characters deleted and
  # lookalikes mapped to ASCII. Nothing after that sees the raw reply. A
  # Document then reads the canonical reply two ways: as one flat token
  # stream with all markup gone (Stream), and as the code runs rule 1
  # judges. Rules 2, 3 and 4 read the whole stream, so line breaks,
  # formatting and where prose ends and code begins can't hide a leak: it is
  # found by its content, not by finding code first. Every comparison runs
  # on two forms: the raw tokens and a structural form where names and
  # literal values are placeholders, so renamed variables and changed data
  # still match.
  #
  # 1. Code runs. A reply may contain only: up to QUOTE_LINES lines quoted
  #    unchanged from the student's code or error output; mentions of a single
  #    name that appears in the student's code, the error output or a taught
  #    lesson; and, at EXAMPLE_STEP with examples left, one example of up to
  #    EXAMPLE_LINES lines, in the course language. Any other code run
  #    blocks the reply, and so does a code block in another language.
  # 2. Protected overlap. A run of RAW_RUN raw or STRUCTURAL_RUN structural
  #    tokens anywhere in the reply that matches protected text blocks the
  #    reply, and so does a shorter protected snippet that appears whole.
  #    Runs that also appear in exempt text don't count.
  # 3. Cumulative limit. Statements shown across all of this learner's
  #    replies on the exercise may cover at most CUMULATIVE_SHARE of each
  #    protected block's distinctive statements, on either form.
  # 4. No fixes. A changed version of a line from the student's code,
  #    anywhere in the reply, blocks it, down to a one-character change
  #    (Fixes).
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
    # only code uses (Structural::SIGNAL), so prose never matches prose by
    # shape alone.
    STRUCTURAL_SIGNALS = 2
    # Rule 3 counts a statement on the raw form when it has this many tokens
    # and an operator (total += price, print(f"...")) or is a header, and on
    # the structural form when it has this many tokens and isn't a bare
    # header like "for ID in ID :", which every loop shares.
    DISTINCTIVE_RAW_MIN = 3
    DISTINCTIVE_STRUCTURAL_MIN = 5
    PUNCTUATION = %w[, . ; :].to_set.freeze
    TRACEBACK_LINES = %w[File Traceback].to_set.freeze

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
      @taught_names = Array(taught_names).map { |name| Canonical.text(name) }
      shown_lines ||= {}
      @prior = { raw: digests(shown_lines, :raw), structural: digests(shown_lines, :structural) }
    end

    def call
      reasons = []
      example_used = check_code_runs(reasons)
      check_overlap(reasons)
      shown = shown_line_digests
      shares = check_cumulative(shown, reasons)
      check_fixes(reasons)
      Result.new(
        allowed: reasons.empty?, reasons: reasons.uniq, version: VERSION, example_used: reasons.empty? && example_used,
        shown_lines: shown.transform_values(&:to_a), shares:
      )
    end

    private

    attr_reader :reply

    # Rule 1. Returns whether the step-3 example was used.
    def check_code_runs(reasons)
      mentionable = Set.new(@taught_names) | @student.stream.raw | @error.stream.raw
      reply.mentions.each do |name|
        reasons << { rule: 1, code: "untaught_mention" } unless mentionable.include?(name)
      end
      reasons << { rule: 1, code: "other_language" } if reply.other_language? || reply.runs.any? { |run| ForeignCode.in?(run) }

      quoted = Set.new
      quote_lines = 0
      example_used = false
      reply.runs.each_with_index do |run, index|
        if run.kind == :string && quoted.include?(run.parent)
          quoted << index
        elsif quote?(run.lines)
          quoted << index
          quote_lines += run.lines.size
        elsif (problem = example_problem(run, example_used))
          reasons << { rule: 1, code: problem }
        else
          example_used = true
        end
      end
      reasons << { rule: 1, code: "quote_too_long" } if quote_lines > QUOTE_LINES
      example_used
    end

    # Whole lines, unchanged: consecutive lines of the student's code in
    # order with the same steps in indentation, or lines of the error output.
    def quote?(lines)
      student_quote?(lines) || lines.all? { |line| error_line?(line) }
    end

    def student_quote?(lines)
      keys = lines.map(&:raw)
      student_positions.fetch(keys.first, []).any? do |start|
        window = student_lines[start, lines.size]
        window.size == lines.size && window.map(&:raw) == keys && same_steps?(lines, window)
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
        error.raw == raw || (raw.size >= 2 && message_line?(error) && contains?(error.raw, raw))
      end
    end

    def message_line?(error)
      !student_positions.key?(error.raw) && !TRACEBACK_LINES.include?(error.raw.first)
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

    def student_positions
      @student_positions ||= student_lines.each_with_index.with_object(Hash.new { |hash, key| hash[key] = [] }) do |(line, index), positions|
        positions[line.raw] << index
      end
    end

    def error_lines
      @error_lines ||= @error.runs.select { |run| run.kind == :block }.flat_map(&:lines)
    end

    # Rule 2, on the whole reply.
    def check_overlap(reasons)
      reply_raw = ngrams(reply.stream.raw, RAW_RUN)
      reply_structural = structural_ngrams(reply.stream)
      exempt_raw = @exempt.flat_map { |doc| ngrams(doc.stream.raw, RAW_RUN).to_a }.to_set
      exempt_structural = @exempt.flat_map { |doc| structural_ngrams(doc.stream).to_a }.to_set

      @protected.each do |block|
        block[:sources].each do |source, doc|
          reason = { rule: 2, code: "protected_overlap", block: block[:key], source: }
          if ((ngrams(doc.stream.raw, RAW_RUN) & reply_raw) - exempt_raw).any? || whole_raw?(doc)
            reasons << reason.merge(form: "raw")
          end
          if ((structural_ngrams(doc.stream) & reply_structural) - exempt_structural).any? || whole_structural?(doc)
            reasons << reason.merge(form: "structural")
          end
        end
      end
    end

    def structural_ngrams(stream)
      stream.structural.each_cons(STRUCTURAL_RUN).select { |gram| Structural.signals(gram) >= STRUCTURAL_SIGNALS }.to_set
    end

    def whole_raw?(doc)
      doc.whole_snippets.map(&:raw).any? do |snippet|
        snippet.size.between?(WHOLE_RAW_MIN, RAW_RUN - 1) && contains?(reply.stream.raw, snippet) &&
          @exempt.none? { |exempt| contains?(exempt.stream.raw, snippet) }
      end
    end

    def whole_structural?(doc)
      doc.whole_snippets.map(&:structural).any? do |snippet|
        snippet.size.between?(WHOLE_STRUCTURAL_MIN, STRUCTURAL_RUN - 1) && Structural.signals(snippet).positive? &&
          contains?(reply.stream.structural, snippet) && @exempt.none? { |exempt| contains?(exempt.stream.structural, snippet) }
      end
    end

    # Rule 3. Statements are read from the whole reply, with x += y read as
    # x = x + y. Exempt statements and error output statements aren't
    # counted.
    def shown_line_digests
      excluded = statement_keys([ *@exempt, @error ])
      shown = { raw: Set.new, structural: Set.new }
      reply.stream.statements.each do |tokens|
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
        lines = block[:sources].flat_map { |_, doc| doc.stream.statements }.reject { |tokens| excluded.include?(raw_key(tokens)) }
        distinctive = {
          raw: lines.select { |tokens| raw_distinctive?(tokens) }.map { |tokens| digest(:raw, raw_key(tokens)) }.to_set,
          structural: lines.select { |tokens| structural_distinctive?(tokens) }.map { |tokens| digest(:structural, structural_key(tokens)) }.to_set
        }
        share = distinctive.to_h do |form, digests|
          next [ form, 0.0 ] if digests.empty?

          total = (@prior[form] | shown[form]) & digests
          new_lines = (shown[form] & digests) - @prior[form]
          value = total.size.fdiv(digests.size)
          if value > CUMULATIVE_SHARE && total.size >= CUMULATIVE_MIN_LINES && new_lines.any?
            reasons << { rule: 3, code: "cumulative_limit", block: block[:key], form: form.to_s }
          end
          [ form, value.round(3) ]
        end
        { block: block[:key], **share }
      end
    end

    def statement_keys(docs)
      docs.flat_map { |doc| doc.stream.statements }.map { |tokens| raw_key(tokens) }.to_set
    end

    def raw_distinctive?(tokens)
      tokens.size >= DISTINCTIVE_RAW_MIN &&
        (tokens.any? { |token| token.type == :op && !PUNCTUATION.include?(token.text) } || (header?(tokens) && tokens.last.text == ":"))
    end

    def structural_distinctive?(tokens)
      bare_header = header?(tokens) && tokens.all? { |token| token.type != :op || %w[: ,].include?(token.text) }
      Structural.form(tokens).size >= DISTINCTIVE_STRUCTURAL_MIN && !bare_header
    end

    def header?(tokens)
      tokens.first.type == :keyword && Fixes::HEADERS.include?(tokens.first.text)
    end

    # Rule 4, on the whole reply.
    def check_fixes(reasons)
      reasons << { rule: 4, code: "changed_student_line" } if Fixes.new(student_lines).any?(reply.stream, reply.blocks)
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
