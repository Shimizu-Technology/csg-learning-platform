require "digest"

module StudyHelper
  # Decides whether a study helper reply may be shown to the student. Pure and
  # deterministic: production and the evaluation run the same code, and the
  # result carries VERSION so each stored reply records which rules judged it.
  #
  # Every comparison runs on two forms: the raw tokens (whitespace and
  # comments normalized) and a structural form where names and literal values
  # are placeholders, so renamed variables and changed data still match.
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
  #    the reply, down to a one-character change.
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
    # Shorter lines (total = 0, print(total), else:) are too common to count
    # toward rule 3.
    DISTINCTIVE_LINE_MIN = 5
    # Rule 4: a student line needs this many tokens to compare.
    FIX_LINE_MIN = 3
    FIX_CHAR_SHARE = 0.15
    FIX_TOKEN_SIMILARITY = 0.6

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
      @examples_left = examples_left
      @protected = protected_blocks.map { |block| protected_sources(block) }
      @student = Document.parse(student_code, format: :code)
      @error = Document.parse(error_output, format: :code)
      @static_exempt = [ Document.parse(starter_code, format: :code), Document.parse(visible_text) ]
      @exempt = [ @student, *@static_exempt ]
      @taught_names = taught_names.map(&:to_s)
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
        allowed: reasons.empty?, reasons: reasons.uniq, version: VERSION, example_used:,
        shown_lines: shown.transform_values(&:to_a), shares:
      )
    end

    private

    attr_reader :reply

    # Rule 1.
    def check_code_runs(reasons)
      mentionable = Set.new(@taught_names) + @student.raw + @error.raw
      reply.mentions.each do |name|
        reasons << { rule: 1, code: "untaught_mention" } unless mentionable.include?(name)
      end

      quote_lines = 0
      example_used = false
      reply.runs.each do |run|
        if quote?(run)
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

    def quote?(run)
      run.lines.all? do |line|
        needle = PythonLexer.raw(line)
        quotable_lines.any? { |source| contains?(source, needle) }
      end
    end

    def example_problem(run, example_used)
      return "code_not_allowed" unless @step == EXAMPLE_STEP
      return "example_budget_used" unless @examples_left.to_i.positive?
      return "second_example" if example_used

      "example_too_long" if run.lines.size > EXAMPLE_LINES
    end

    def quotable_lines
      @quotable_lines ||= [ @student, @error ].flat_map(&:runs).flat_map(&:lines).map { |line| PythonLexer.raw(line) }
    end

    # Rule 2.
    def check_overlap(reasons)
      reply_raw = ngrams(reply.raw, RAW_RUN)
      reply_structural = reply.runs.flat_map { |run| ngrams(run.structural, STRUCTURAL_RUN).to_a }.to_set
      exempt_raw = @exempt.flat_map { |doc| ngrams(doc.raw, RAW_RUN).to_a }.to_set
      exempt_structural = exempt_structural_streams.flat_map { |s| ngrams(s, STRUCTURAL_RUN).to_a }.to_set

      @protected.each do |block|
        block[:sources].each do |source, doc|
          reason = { rule: 2, code: "protected_overlap", block: block[:key], source: }
          if ((ngrams(doc.raw, RAW_RUN) & reply_raw) - exempt_raw).any? || whole_raw?(doc)
            reasons << reason.merge(form: "raw")
          end
          structural = doc.runs.flat_map { |run| ngrams(run.structural, STRUCTURAL_RUN).to_a }.to_set
          if ((structural & reply_structural) - exempt_structural).any? || whole_structural?(doc)
            reasons << reason.merge(form: "structural")
          end
        end
      end
    end

    def whole_raw?(doc)
      snippets = [ doc.raw, *doc.runs.map { |run| PythonLexer.raw(run.tokens) } ]
      snippets.any? do |snippet|
        snippet.size.between?(WHOLE_RAW_MIN, RAW_RUN - 1) && contains?(reply.raw, snippet) &&
          @exempt.none? { |exempt| contains?(exempt.raw, snippet) }
      end
    end

    def whole_structural?(doc)
      doc.runs.map(&:structural).any? do |snippet|
        snippet.size.between?(WHOLE_STRUCTURAL_MIN, STRUCTURAL_RUN - 1) &&
          reply.runs.any? { |run| contains?(run.structural, snippet) } &&
          exempt_structural_streams.none? { |stream| contains?(stream, snippet) }
      end
    end

    def exempt_structural_streams
      @exempt_structural_streams ||= @exempt.flat_map(&:runs).map(&:structural)
    end

    # Rule 3.
    def shown_line_digests
      exempt = line_keys(@exempt)
      shown = { raw: Set.new, structural: Set.new }
      reply.runs.flat_map(&:lines).each do |line|
        next if line.size < DISTINCTIVE_LINE_MIN || exempt.include?(raw_key(line))

        shown[:raw] << digest(:raw, raw_key(line))
        shown[:structural] << digest(:structural, structural_key(line))
      end
      shown
    end

    def check_cumulative(shown, reasons)
      exempt = line_keys(@static_exempt)
      @protected.map do |block|
        lines = block[:sources].flat_map { |_, doc| doc.runs.flat_map(&:lines) }
        lines = lines.select { |line| line.size >= DISTINCTIVE_LINE_MIN && !exempt.include?(raw_key(line)) }
        distinctive = {
          raw: lines.map { |line| digest(:raw, raw_key(line)) }.to_set,
          structural: lines.map { |line| digest(:structural, structural_key(line)) }.to_set
        }
        share = distinctive.to_h do |form, digests|
          next [ form, 0.0 ] if digests.empty?

          total = (@prior[form] | shown[form]) & digests
          new_lines = (shown[form] & digests) - @prior[form]
          value = total.size.fdiv(digests.size)
          reasons << { rule: 3, code: "cumulative_limit", block: block[:key], form: form.to_s } if value > CUMULATIVE_SHARE && new_lines.any?
          [ form, value.round(3) ]
        end
        { block: block[:key], **share }
      end
    end

    # Rule 4.
    def check_fixes(reasons)
      student_lines = @student.runs.flat_map(&:lines).map { |line| PythonLexer.raw(line) }.select { |l| l.size >= FIX_LINE_MIN }
      changed = reply.runs.flat_map(&:lines).any? do |line|
        candidate = PythonLexer.raw(line)
        next false if student_lines.any? { |student| contains?(student, candidate) }

        student_lines.any? { |student| changed_version?(candidate, student) }
      end
      reasons << { rule: 4, code: "changed_student_line" } if changed
    end

    def changed_version?(candidate, student)
      a = candidate.join(" ")
      b = student.join(" ")
      allowed = [ 1, ([ a.length, b.length ].max * FIX_CHAR_SHARE).floor ].max
      return true if (a.length - b.length).abs <= allowed && Distance.within?(a.chars, b.chars, allowed)

      # A bigger edit is a fix only when it keeps one of the student's own
      # names; an example with fresh names isn't a changed version.
      shared = candidate.to_set & student.to_set
      return false unless shared.any? { |token| own_name?(token) }

      limit = ([ candidate.size, student.size ].max * (1 - FIX_TOKEN_SIMILARITY)).floor
      Distance.within?(candidate, student, limit)
    end

    def own_name?(token)
      token.match?(/\A[[:alpha:]_]/) && !PythonLexer::BUILTINS.include?(token) && !PythonLexer::KEYWORDS.include?(token)
    end

    def protected_sources(block)
      solution = block.fetch(:solution).to_s
      solution_format = solution.match?(Document::FENCE_OPEN) || solution.include?("\n```") ? :markdown : :code
      sources = [ [ "solution", Document.parse(solution, format: solution_format) ] ]
      sources += Array(block[:stuck_boxes]).map { |text| [ "stuck_box", Document.parse(text) ] }
      { key: block.fetch(:key), sources: }
    end

    def line_keys(docs)
      docs.flat_map(&:runs).flat_map(&:lines).map { |line| raw_key(line) }.to_set
    end

    def raw_key(line) = PythonLexer.raw(line).join(" ")
    def structural_key(line) = PythonLexer.structural(line).join(" ")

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
