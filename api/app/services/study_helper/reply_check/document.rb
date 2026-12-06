require "set"

module StudyHelper
  class ReplyCheck
    # Reads a text in canonical form (Canonical) the way the panel shows it:
    # fenced code blocks and backtick code spans are code, and everything
    # else is plain text, read as written. HTML, entities outside Canonical's
    # table, emphasis and link syntax are characters the student sees, so
    # code written inside them is code written in a sentence. An indented
    # block, and a fence inside a list or a quote, read as code blocks too,
    # so authored Markdown reads the way the lesson page shows it.
    #
    # - stream: the whole text as one flat token stream (Stream), without
    #   the code span and fence markers. Rule 2 reads it.
    # - runs: the code runs rule 1 judges, wherever they sit. Code blocks
    #   and code spans are code, and everything else (sentences, comments,
    #   the inside of string literals, a fence's info string) is searched
    #   for code written plainly ("change it to total = total + price"). A
    #   sentence is read a paragraph at a time, so a code span or a
    #   statement split across lines is one run. A run found inside a
    #   comment or string records the run it sits in as its parent.
    # - units: each piece of code on its own, as a Stream: a code block, a
    #   group of code spans with only spaces between them ("`print(`
    #   `total)`"), or a run of code written plainly. Rules 3 and 4 read
    #   these, so the words around a quoted line never join it ("`total =
    #   price` - what happens?").
    #
    # A code span stands in its sentence as one operand, so an operator and
    # an operand written next to it, on its line or the next, join it:
    # "`total = price` - discount", "`total = price` * 0.9", "`total =`
    # price - discount". The span and what joins it are one run and one
    # unit, as if written in one span. A span that is only an operator
    # reads as that operator ("total `+=` price"), and one that starts with
    # an operator joins what is before it ("total = price `+ 1`").
    #
    # Also: mentions (inline or fenced code that is a single name or
    # keyword), blocks (each code block's lines, with their indentation) and
    # whether a fence names a language other than the course's.
    #
    # Inline code without an operator, bracket, call or assignment (`0`,
    # `for loop`, `"Total:"`, `for price in prices`), a file name
    # (`main.py`), and a signed number or percentage (`-1`, `+1`, `90%`),
    # is a label, not a code run: it is read with the sentence around it, a
    # number label as one number. A lone operator, bracket or punctuation
    # mark standing alone in a sentence names it, as a mention names a
    # keyword (the lead ruling after round 8): `==`, `not in`, `)`, `:`,
    # `if/else`, `.upper()` (#span_kind). A method after another code span
    # or an operand is called on it (`` `name` `.strip()` ``, "name
    # `.strip()`", ProseCode#receiver?). A keyword operator is an operator like
    # any other (PythonLexer.keyword_operator?), so `has_ticket or is_vip`,
    # `not done` and `"adult" if is_adult else "minor"` are code. A return,
    # yield, raise, del or assert with something after it (`return True`)
    # is a statement, and a keyword operator with something after it (`or
    # is_vip`, `is None`) joins what is before it, so both are code. An
    # operator written inside a span is code in its sentence too: it joins
    # the operands beside it ("return has_ticket `or is_vip`", "return
    # result `is not` None") unless one is a prose word. A
    # signed number written after an operand or an operator ("total = price
    # `-1`") is an operator and a number, and a space after the sign (`- 1`)
    # makes it code anywhere.
    #
    # A sentence is read with every character the panel shows. A "-", "*",
    # "+" or ">" at the start of a line is an operator when it can continue
    # code from the line above ("total = price" then "+ price"), and a
    # bullet otherwise (#prose_lines). Headings, numbered items and task
    # boxes are never operators, so their markers are skipped.
    #
    # Format :code reads the whole text as one code block (a staff solution,
    # starter code or the student's code, with no Markdown fences). Format
    # :auto reads it as Markdown when it has a fence.
    class Document
      # in_string: the line starts inside a string that an earlier line of
      # its block opened (a triple-quoted string over several lines).
      Line = Data.define(:tokens, :indent, :source, :in_string) do
        def initialize(tokens:, indent:, source:, in_string: false) = super

        def raw = PythonLexer.raw(tokens)

        # The tokens as written, each string literal whole, so a quote keeps
        # the text inside its strings.
        def exact = tokens.map(&:text)
      end

      # size: how many lines the run takes written one statement per line.
      Run = Data.define(:kind, :lines, :parent, :size) do
        def tokens = lines.flat_map(&:tokens)
      end

      FENCE = /\A(?<indent>[ \t]*)(?<fence>`{3,}(?=[^`]*\z)|~{3,})(?<info>.*)\z/
      LANGUAGE = /\A[[:alpha:]][\w+#.-]*\z/
      # Fence languages that read as the course language or as plain text.
      COURSE_LANGUAGES = %w[python py python3 py3 pycon text txt plaintext plain output].to_set.freeze
      QUOTE_MARKERS = /\A(?:[ \t]{0,3}>[ \t]?)+/
      INDENTED = /\A(?: {4,}|\t)/
      LIST_ITEM = /\A\s*(?:[-*+]|\d+[.)])\s+/
      # Line markers that are never operators: a heading, a numbered item
      # and a task box.
      LINE_PREFIX = /\A\s{0,3}\#{1,6}\s+|\A\s*\d+[.)]\s+(?:\[[ xX]\]\s+)?/
      # Bullet and quote markers, which can be operators too (#prose_lines).
      BULLET = /\A[ \t]{0,3}(?:[-*+][ \t]+|(?:>[ \t]?)+)/
      THEMATIC_BREAK = /\A\s*([-*_=])(?:\s*\1){2,}\s*\z/
      TABLE_ROW = /\A\s*\|/
      LABEL = /\A[-+]?\d[\d_.]*%?\z/
      FILE_NAME = /\A[[:alpha:]_][\w-]*\.(?:py|txt|csv|json|md)\z/
      # A bracket or punctuation mark on its own, and an f-string format
      # spec ("`:.2f`"), which a sentence names (#span_kind).
      SYMBOLS = %w[( ) [ ] { } : , . ;].map { |symbol| [ symbol ] }.to_set.freeze
      FORMAT_SPEC = /\A:(?=\S)(?:.?[<>=^])?[-+ ]?z?#?0?\d*[,_]?(?:\.\d+)?[bcdeEfFgGnosxX%]?\z/
      # Marks a line whose bullet was skipped, so the code spans on either
      # side of it are separate pieces of code.
      BULLET_MARK = "\u0001".freeze
      NESTING = 3
      # How far back on its line a signed number looks for what it follows.
      ATTACH_REACH = 64

      attr_reader :runs, :mentions, :blocks, :stream, :units

      def self.parse(text, format: :markdown)
        read(Canonical.text(text, format:), format:)
      end

      # text is already canonical. names and functions: the student's own
      # names and the functions among them, which make some plain code
      # recognizable, and lines: their lines' raw tokens, each joined with
      # spaces, which a list in a sentence can name (ProseCode).
      def self.read(text, format: :markdown, names: nil, functions: nil, lines: nil)
        format = fenced?(text) ? :markdown : :code if format == :auto
        new(text, format, { names:, functions:, lines: })
      end

      def self.fenced?(text)
        text.split("\n").any? { |line| line.sub(QUOTE_MARKERS, "").match?(FENCE) }
      end

      # The character ranges of a Markdown text that the check reads as
      # code: code block bodies and code spans, with their backticks.
      # Canonical decodes everything else, so what is read as a sentence is
      # always fully decoded and code is shown as written.
      def self.code_ranges(text)
        lines = text.split("\n", -1)
        starts = lines.each_with_object([ 0 ]) { |line, offsets| offsets << offsets.last + line.size + 1 }
        span = ->(first, last) { starts[first]...(starts[last + 1] - 1) }
        ranges = []
        paragraph = nil
        blocks(lines) do |kind, first, last|
          if kind == :line
            paragraph = [ paragraph&.first || first, last ]
            next
          end
          ranges.concat(span_ranges(text, span.call(*paragraph))) if paragraph
          paragraph = nil
          first, last = first + 1, last - 1 if kind == :fence
          ranges << span.call(first, last) if %i[fence indented].include?(kind) && first <= last
        end
        ranges.concat(span_ranges(text, span.call(*paragraph))) if paragraph
        ranges
      end

      # The code spans of the paragraph at range, as ranges of text.
      def self.span_ranges(text, range)
        Markup.code_ranges(text[range]).map { |found| (found.begin + range.begin)...(found.end + range.begin) }
      end

      # Walks a Markdown text's lines as the check reads them and yields
      # each piece as kind, first line, last line, quote depth: :fence (the
      # last line is the closing fence, or lines.size when there is none,
      # and the fence's match follows), :indented, :break (a blank line or
      # a rule) and :line (a line of a paragraph).
      def self.blocks(lines)
        index = 0
        list_context = false
        previous_blank = true
        while index < lines.size
          depth = lines[index][QUOTE_MARKERS].to_s.count(">")
          line = dequote(lines[index], depth)
          if (fence = line.match(FENCE))
            finish = closing_fence(lines, index, depth, fence)
            yield :fence, index, finish, depth, fence
            index = finish + 1
            previous_blank = true
          elsif line.match?(INDENTED) && previous_blank && !list_context
            finish = index
            finish += 1 while finish + 1 < lines.size && (dequote(lines[finish + 1], depth).match?(INDENTED) || lines[finish + 1].strip.empty?)
            yield :indented, index, finish, depth
            index = finish + 1
            previous_blank = true
          else
            if line.strip.empty? || line.match?(THEMATIC_BREAK)
              yield :break, index, index, depth
            else
              list_context = true if line.match?(LIST_ITEM)
              list_context = false unless line.match?(LIST_ITEM) || line.match?(/\A\s/)
              yield :line, index, index, depth
            end
            previous_blank = line.strip.empty?
            index += 1
          end
        end
      end

      def self.dequote(line, depth)
        depth.zero? ? line : line.sub(/\A(?:[ \t]{0,3}>[ \t]?){0,#{depth}}/, "")
      end

      def self.closing_fence(lines, index, depth, fence)
        close = /\A[ \t]*#{Regexp.escape(fence[:fence][0])}{#{fence[:fence].size},}[ \t]*\z/
        ((index + 1)...lines.size).find { |i| dequote(lines[i], depth).match?(close) } || lines.size
      end

      # How many lines a piece of code takes written one statement per
      # line: each line with code, plus each statement after a ";" or after
      # a header's colon on the same line ("for x in xs: print(x)" is two).
      def self.size(text)
        text.split("\n").sum do |line|
          tokens = PythonLexer.tokens(line).reject { |token| token.type == :comment }
          tokens.empty? ? 0 : 1 + extra_statements(tokens)
        end
      end

      def self.extra_statements(tokens)
        depth = 0
        header = tokens.first.type == :keyword && PythonLexer::BLOCK_HEADERS.include?(tokens.first.text)
        count = 0
        tokens.each_with_index do |token, index|
          depth += 1 if PythonLexer::CLOSERS.key?(token.text)
          depth -= 1 if PythonLexer::OPENERS.key?(token.text)
          next unless depth.zero? && index < tokens.size - 1

          if token.text == ";"
            count += 1
          elsif token.text == ":" && header
            count += 1
            header = false
          end
        end
        count
      end

      def initialize(text, format, student)
        @student = student
        @names = student[:names]
        @runs = []
        @mentions = []
        @blocks = []
        @snippets = []
        @units = []
        @flat = []
        @paragraph = []
        @prose = false
        @other_language = false
        format == :code ? add_block(text, mention: false) : parse_markdown(text)
        @stream = Stream.new(@flat.join("\n"))
      end

      def lines = runs.flat_map(&:lines)
      def other_language? = @other_language

      # The pieces short enough to be checked whole under rule 2, as
      # streams: the whole text when it is only code, and each code block in
      # it. A code span or a sentence inside a longer Stuck? box is never
      # checked on its own.
      def whole_snippets
        snippets = @prose || @snippets.empty? ? @snippets : [ stream, *@snippets ]
        snippets.uniq(&:raw)
      end

      private

      def parse_markdown(text)
        lines = text.split("\n", -1)
        Document.blocks(lines) do |kind, first, last, depth, fence|
          case kind
          when :fence
            flush_paragraph
            body = lines[(first + 1)...last].map { |line| Document.dequote(line, depth).sub(/\A[ \t]{0,#{fence[:indent].size}}/, "") }
            add_info(fence[:info])
            add_block(body.join("\n"))
          when :indented
            flush_paragraph
            add_block(lines[first..last].map { |line| Document.dequote(line, depth).sub(INDENTED, "") }.join("\n"))
          when :break
            flush_paragraph
            # A rule like "===" is shown, so the stream keeps it; it isn't
            # searched for code.
            @flat << lines[first] unless Document.dequote(lines[first], depth).strip.empty?
          when :line
            @paragraph << lines[first]
          end
        end
        flush_paragraph
      end

      # A fence's info string is hidden when it names a language, so anything
      # else written there is read like a sentence. A language other than
      # the course's is noted.
      def add_info(info)
        info = info.strip
        return if info.empty?

        language = info[/\A[^\s{]+/].to_s.downcase
        @other_language ||= language.match?(LANGUAGE) && !COURSE_LANGUAGES.include?(language)
        return if info.match?(LANGUAGE)

        @paragraph << info
        flush_paragraph
      end

      # A code block's comments are content, but they go into the stream
      # after its code, so a comment on every line can't break up the code
      # and a solution written in comments still reads as one run. A
      # comment-only line counts toward the block's size when it holds code.
      # Checked whole (#whole_snippets), the block is its code alone, so a
      # copy without the comments still matches it.
      def add_block(text, mention: true)
        lines = []
        inner = []
        code_text = []
        comments = []
        size = 0
        in_string = string_lines(text)
        text.split("\n").each_with_index do |source, number|
          tokens = PythonLexer.tokens(source)
          comment = tokens.find { |token| token.type == :comment }
          code = tokens.reject { |token| token.type == :comment }
          inner.concat(tokens.filter_map { |token| inner_text(token) })
          code_text << (comment ? source[0...comment.start] : source)
          comments << comment.text if comment
          if code.any?
            lines << Line.new(tokens: code, indent: PythonLexer.indent(source), source: code_text.last, in_string: in_string.include?(number))
            size += 1 + Document.extra_statements(code)
          elsif comment && ProseCode.spans(PythonLexer.tokens(comment.text, mode: :prose), comment.text).any?
            size += 1
          end
        end
        block = (code_text + comments).join("\n")
        stream = Stream.new(block)
        @flat << block
        @snippets << (comments.empty? ? stream : Stream.new(code_text.join("\n")))
        @units << stream
        @blocks << lines unless lines.empty?
        single = mention && lines.size == 1 && lines.first.tokens.size == 1 && %i[name keyword].include?(lines.first.tokens.first.type)
        @mentions << lines.first.tokens.first.text if single
        parent = add_run(:block, lines, nil, size) unless single || lines.empty?
        inner.each { |kind, content| add_inner(content, kind, parent, 1) }
      end

      # The numbers of the lines that start inside a string opened on an
      # earlier line.
      def string_lines(text)
        return Set.new unless text.include?('"""') || text.include?("'''")

        starts = text.each_char.with_index.filter_map { |char, index| index + 1 if char == "\n" }
        PythonLexer.tokens(text).select { |token| token.type == :string && token.text.include?("\n") }.each_with_object(Set.new) do |token, numbers|
          first = starts.bsearch_index { |start| start > token.start } || starts.size
          last = starts.bsearch_index { |start| start >= token.finish } || starts.size
          numbers.merge((first + 1)..last)
        end
      end

      # Reads the paragraph collected so far (lines up to a blank line; list
      # items, quotes and headings are text the panel shows as written): its
      # code spans, then the code written plainly in it, across its lines.
      # A code span that something in the sentence joins is read only as
      # part of that run. The stream keeps every marker at the start of each
      # line.
      def flush_paragraph
        return if @paragraph.empty?

        shown = @paragraph.map { |original| table_text(original) }
        text = prose_lines(@paragraph, shown).join("\n")
        @paragraph = []
        @flat << Markup.inline_pieces(shown.join("\n")).map { |_, piece| piece.tr("\n", " ") }.join(" ")
        pieces = Markup.inline_pieces(text).map { |kind, piece| kind == :code ? [ kind, piece.delete(BULLET_MARK) ] : [ kind, piece ] }
        reads = pieces.map { |kind, piece| span_kind(piece) if kind == :code }
        # A lone operator, bracket or punctuation mark beside another code
        # span is code with it, and so is a single keyword operator
        # ("has_ticket `or` `is_vip`"). Otherwise a bracket or punctuation
        # mark reads as a label. A method after a code span is called on it
        # ("`name` `.strip()`", "`clean = name``.strip()`"); after a word,
        # ProseCode reads it.
        reads.each_index do |index|
          reads[index] = :code if reads[index] == :mention && pieces[index].last.strip.start_with?(".") && after_span?(pieces, index)
          operator = reads[index] == :mention && pieces[index].last.strip.match?(PythonLexer::KEYWORD_OPERATOR)
          next unless operator || %i[operator symbol].include?(reads[index])

          reads[index] = :code if beside_span?(pieces, index)
          reads[index] = :label if reads[index] == :symbol
        end
        scan, numbers, spans, code_spans, operators = sentence(pieces, reads)
        found = prose_runs(scan, numbers, spans, code_spans, operators)
        joined = found.flat_map { |_, covered| covered }.to_set
        group = []
        pieces.each_with_index do |(kind, piece), index|
          if kind == :code
            group << piece.tr("\n", " ")
            @mentions << mention_name(piece) if reads[index] == :mention
            add_span(piece) if reads[index] == :code && !joined.include?(index)
          else
            add_unit(group) if piece.include?(BULLET_MARK) || !piece.strip.empty?
            @prose ||= piece.match?(/[[:alnum:]]/)
          end
        end
        add_unit(group)
        found.each { |code, _| add_code(code, :prose, nil, 0) }
      end

      # Whether a code span has another code span beside it, with only
      # spaces between.
      def beside_span?(pieces, index, steps = [ -1, 1 ])
        steps.any? do |step|
          near = index + step
          near += step if near.between?(0, pieces.size - 1) && pieces[near].first == :text && pieces[near].last.strip.empty?
          near.between?(0, pieces.size - 1) && pieces[near].first == :code
        end
      end

      def after_span?(pieces, index) = beside_span?(pieces, index, [ -1 ])

      # The paragraph as the code search reads it: each mention and label
      # span as its text, a number label as one number, each lone operator
      # span as that operator, and each code span as one operand
      # (ProseCode::CODE_SPAN) with the operator it starts or ends with
      # beside it. A signed number label after an operand or an
      # operator becomes a code span here (reads changes to :code). Returns
      # the text, the number labels' places, each code span's place, content
      # and piece, each CODE_SPAN's ProseCode::Span by its place, and the
      # places of the operators written inside a span.
      def sentence(pieces, reads)
        scan = +""
        numbers = []
        spans = []
        code_spans = {}
        operators = Set.new
        pieces.each_with_index do |(kind, piece), index|
          reads[index] = :code if reads[index] == :number && piece.strip.start_with?("-", "+") && attached?(scan)
          if kind == :text
            scan << Markup.without_emphasis(piece.delete(BULLET_MARK))
          elsif %i[code operator].include?(reads[index])
            stand_in, read, offsets = placeholder(piece)
            code_spans[scan.size + stand_in.index(ProseCode::CODE_SPAN)] = read if read
            operators.merge(offsets.map { |offset| scan.size + offset })
            spans << [ scan.size...(scan.size + stand_in.size), piece.tr("\n", " "), index ]
            scan << stand_in
          else
            numbers << (scan.size...(scan.size + piece.size)) if reads[index] == :number
            scan << piece.tr("\n", " ")
          end
        end
        [ scan, numbers, spans, code_spans, operators ]
      end

      # Whether what comes before a signed number on its line makes its sign
      # an operator: one of the student's names, a number, a closing
      # bracket, a code span or an operator ("total = price `-1`"). After a
      # word ("Try `+1`") or at the start of a line it is a number.
      def attached?(scan)
        last = PythonLexer.tokens(scan[/[^\n]{0,#{ATTACH_REACH}}\z/], mode: :prose).last
        return false unless last

        case last.type
        when :name then @names&.include?(last.text)
        when :number then true
        when :op then ProseCode::OPERATORS.include?(last.text) || ProseCode::AFTER_CODE.include?(last.text)
        else last.text == ProseCode::CODE_SPAN
        end
      end

      # A code span's stand-in, what it holds (ProseCode::Span) and where
      # in the stand-in the operators written inside it are: the operator
      # it starts or ends with beside one CODE_SPAN, and a header's colon
      # after it, which ends the statement ("`for price in prices:` and
      # `prices`"). A span that is only an operator ("+=", "is not", "or
      # not") stands in as that operator, with no Span.
      def placeholder(content)
        code = PythonLexer.tokens(content.tr("\n", " ")).reject { |token| token.type == :comment }
        lead = joining_operator(code, 0, 1)
        whole = code.map(&:text).join(" ")
        return [ " #{whole} ", nil, [ 1 ] ] if (lead && code.size == 1) || whole.match?(PythonLexer::KEYWORD_OPERATOR)

        lead = nil if code.size < 2
        trail = joining_operator(code, -1, -1) || (":" if code.last.text == ":") if code.size >= 2
        inner = code[(lead ? 1 : 0)...(trail ? -1 : code.size)]
        quote = @student[:lines]&.include?(PythonLexer.raw(code).join(" ")) || false
        stand_in = " #{[ lead, ProseCode::CODE_SPAN, trail ].compact.join(" ")} "
        offsets = [ (1 if lead), (stand_in.index(ProseCode::CODE_SPAN) + 2 if trail && trail != ":") ].compact
        [ stand_in, ProseCode::Span.new(kind: holds(inner), quote:), offsets ]
      end

      # What a span's code holds, outside its brackets: a statement (an
      # assignment, or a statement keyword or header first), a comparison,
      # or an expression.
      def holds(code)
        first = code.first
        return :statement if first&.type == :keyword && (Statements::SIMPLE.include?(first.text) || PythonLexer::BLOCK_HEADERS.include?(first.text))

        depth = 0
        kinds = code.filter_map do |token|
          depth += 1 if PythonLexer::CLOSERS.key?(token.text)
          depth -= 1 if PythonLexer::OPENERS.key?(token.text)
          next unless depth.zero?

          if token.type == :op && Statements.assign?(token.text) then :statement
          elsif %w[in is].include?(token.text) || (token.type == :op && ProseCode::COMPARISONS.include?(token.text)) then :test
          end
        end
        kinds.include?(:statement) ? :statement : kinds.first || :expression
      end

      # The operator at the span's start (index 0, inward 1) or end (-1,
      # -1) as the sentence reads it: a symbol ("+", "=") or a keyword
      # ("and", "in", "is not" as "is", "and not" as "and"). A "<" or ">"
      # that brackets a name ("<module>") isn't one.
      def joining_operator(code, index, inward)
        token = code[index]
        return unless token

        if token.type == :keyword
          return "in" if token.text == "not" && code[index + 1]&.text == "in" && inward.positive?
          # A "not" at the end belongs to the operator before it ("is not",
          # "and not"), or else waits for its operand ("`return not`
          # is_busy").
          return (code.size > -index && joining_operator(code, index - 1, inward)) || "not" if token.text == "not" && inward.negative?

          token.text if PythonLexer::KEYWORD_BINARY.include?(token.text)
        elsif token.type == :op && (Statements::BINARY.include?(token.text) || Statements.assign?(token.text))
          bracket = { "<" => ">", ">" => "<" }[token.text]
          token.text unless bracket && code[index + inward]&.type == :name && code[index + 2 * inward]&.text == bracket
        end
      end

      # The code runs found in the sentence, each as its source with the
      # code spans it covers written back in, and the spans it covers. A run
      # that is only a code span is the span's own.
      def prose_runs(scan, numbers, spans, code_spans, operators)
        tokens = PythonLexer.join_spelled(merge_numbers(PythonLexer.tokens(scan, mode: :prose), numbers))
        ProseCode.spans(tokens, scan, code_spans:, span_operators: operators, **@student).filter_map do |first, last|
          range = tokens[first].start...tokens[last].finish
          from = spans.bsearch_index { |place, _, _| place.end > range.begin } || spans.size
          upto = from
          upto += 1 while upto < spans.size && spans[upto][0].begin < range.end
          covered = spans[from...upto]
          next [ scan[range], [] ] if covered.empty?

          range = [ range.begin, covered.first[0].begin ].min...[ range.end, covered.last[0].end ].max
          outside = covered.reverse.each_with_object(scan[range].dup) { |(place, _, _), text| text[(place.begin - range.begin)...(place.end - range.begin)] = "" }
          next if outside.strip.empty?

          code = covered.reverse.each_with_object(scan[range].dup) do |(place, content, _), text|
            text[(place.begin - range.begin)...(place.end - range.begin)] = " #{content} "
          end
          [ code.strip, covered.map(&:last) ]
        end
      end

      # The paragraph's lines as the code search reads them. A "-", "*", "+"
      # or ">" marker is shown, so it stays and is read as an operator when
      # it can continue code: after a line ending in an operand, before
      # something that isn't prose, and outside a list or after a list item
      # with code in it ("* total = price" then "* 0.9"). Otherwise it is a
      # bullet and is skipped, so a token per bullet still reads as one
      # line of code ("- print", "- (", "- total", "- )"). shown: each line
      # as #table_text gives it.
      def prose_lines(lines, shown)
        list = nil
        previous = nil
        lines.each_with_index.map do |original, index|
          line = original.match?(TABLE_ROW) ? shown[index] : original.sub(LINE_PREFIX, "")
          marker = line[BULLET]
          key = marker&.strip&.[](0)
          if marker && bullet?(previous, line[marker.size..], list == key, list_follows?(lines[index + 1], key))
            list = key
            line = BULLET_MARK + line[marker.size..]
          else
            list = nil
          end
          previous = original
          line
        end
      end

      # A list also starts after a line with no operator in it, when the
      # next line has the same marker ("Check these names" then "- `total`"
      # and "- `totl`"). A lone number or name after an item whose code
      # spans hold an operator continues it ("* `total = price`" then "*
      # 0.9").
      def bullet?(previous, item, in_list, list_follows)
        return true if previous.nil? || prose_item?(item)
        return true unless ends_with_operand?(previous)
        return true if list_follows && !in_list && !operator?(previous.delete("`"))

        in_list && !operator_outside_spans?(previous.sub(BULLET, "")) && !(lone_operand?(item) && operator?(previous.delete("`")))
      end

      def lone_operand?(item)
        tokens = PythonLexer.tokens(item, mode: :prose)
        tokens.pop if tokens.size == 2 && tokens.last.text == "."
        tokens.size == 1 && %i[name number].include?(tokens.first.type)
      end

      def list_follows?(following, key)
        marker = following&.sub(LINE_PREFIX, "")&.[](BULLET)
        marker && marker.strip[0] == key
      end

      # An item that starts like a sentence: a prose word ("check the
      # spelling", "Then run it"), or a keyword used as a label ("`else`:
      # handle the rest", "if you want").
      def prose_item?(item)
        tokens = PythonLexer.tokens(item.delete("`"), mode: :prose)
        return false if tokens.empty?
        return ProseCode.prose_word?(tokens, 0, @names) unless tokens.first.type == :keyword

        tokens[1]&.text == ":" || ProseCode.prose_word?(tokens, 1, @names)
      end

      def ends_with_operand?(line)
        last = PythonLexer.tokens(line, mode: :prose).last
        last && (%i[name number].include?(last.type) || [ ")", "]", "}", '"', "'", "`" ].include?(last.text))
      end

      def operator_outside_spans?(line)
        operator?(Markup.inline_pieces(line).filter_map { |kind, piece| piece if kind == :text }.join(" "))
      end

      def operator?(text)
        PythonLexer.tokens(text, mode: :prose).any? { |token| token.type == :op && ProseCode::OPERATORS.include?(token.text) }
      end

      # A table row as shown, without the pipes that separate its cells. A
      # pipe inside a code span is the code's.
      def table_text(line)
        return line unless line.match?(TABLE_ROW)

        text = line.dup
        kept = Markup.code_ranges(line)
        index = -1
        while (index = line.index("|", index + 1))
          kept.shift while kept.any? && kept.first.end <= index
          text[index] = " " unless kept.first&.cover?(index)
        end
        text
      end

      # How a code span reads: a single name is a mention (:mention), a
      # number label is :number, a lone operator is :operator, a lone
      # bracket or punctuation mark or a format spec is :symbol, other
      # inline code without an operator (a symbol or a keyword operator
      # used as one) is a label (:label), and anything else is a code run
      # (:code). Mentions and labels are read with their sentence.
      #
      # A lone operator (`==`, `+=`, `not in`, `is not`) names the operator
      # in a sentence, as a mention names a keyword, unless what is beside
      # it makes it code: another code span (#flush_paragraph), or an
      # operand that only code has ("total `+=` price", ProseCode). A lone
      # `(`, `)` or `:`, a format spec (`:.2f`) and keywords joined by
      # symbols (`if/else`, `else:`) name what they show the same way, read
      # as labels, so "print(total`)`" is still a call. A method named with
      # empty parentheses and no receiver (`.upper()`) is a mention of the
      # method, as `.upper` is.
      def span_kind(content)
        text = content.tr("\n", " ")
        tokens = PythonLexer.tokens(text)
        code = tokens.reject { |token| token.type == :comment }
        return :mention if %i[name keyword].include?(mention_token(code)&.type) && tokens.size == code.size
        return :operator if tokens.size == code.size && lone_operator?(code)
        return :symbol if tokens.size == code.size && symbol?(code, text)
        return :number if text.strip.match?(LABEL) || (code.map(&:text).join.match?(LABEL) && !%w[- +].include?(code.first.text))
        return :code if code.size > 1 && code.first.type == :keyword && (Statements::SIMPLE.include?(code.first.text) || joining_operator(code, 0, 1))
        return :label if (code.none? { |token| token.type == :op } && !PythonLexer.keyword_operator?(code)) || text.strip.match?(FILE_NAME)

        :code
      end

      # A lone bracket or punctuation mark, a format spec, or keywords with
      # symbols and no operand or bracket (`if/else`, `else:`).
      def symbol?(code, text)
        return true if SYMBOLS.include?(code.map(&:text)) || text.strip.match?(FORMAT_SPEC)

        keywords, symbols = code.partition { |token| token.type == :keyword }
        keywords.any? && symbols.any? && keywords.none? { |token| PythonLexer::LITERAL_KEYWORDS.include?(token.text) } &&
          symbols.all? { |token| token.type == :op && !PythonLexer::CLOSERS.key?(token.text) && !PythonLexer::OPENERS.key?(token.text) }
      end

      def lone_operator?(code)
        (code.size == 1 && joining_operator(code, 0, 1) && code.first.type == :op) || code.map(&:text).join(" ").match?(PythonLexer::KEYWORD_OPERATOR)
      end

      def mention_name(content)
        mention_token(PythonLexer.tokens(content.tr("\n", " ")))&.text
      end

      # The name a span holds alone: `upper`, `.upper` or `.upper()`.
      def mention_token(code)
        code = code[0...-2] if code.size == 4 && code.first.text == "." && code.last(2).map(&:text) == %w[( )]
        code = code.drop(1) if code.first&.text == "."
        code.first if code.size == 1
      end

      def add_span(content)
        text = content.tr("\n", " ")
        tokens = PythonLexer.tokens(text)
        code = tokens.reject { |token| token.type == :comment }
        parent = add_run(:inline, [ Line.new(tokens: code, indent: 0, source: text) ], nil, Document.size(content))
        tokens.filter_map { |token| inner_text(token) }.each { |kind, inner| add_inner(inner, kind, parent, 1) }
      end

      # Searches text that isn't marked as code (a comment, the inside of a
      # string) for code written plainly.
      def add_inner(text, kind, parent, depth)
        return if depth > NESTING

        tokens = PythonLexer.join_spelled(PythonLexer.tokens(text, mode: :prose))
        ProseCode.spans(tokens, text, **@student).each do |first, last|
          add_code(text[tokens[first].start...tokens[last].finish], kind, parent, depth)
        end
      end

      def add_code(source, kind, parent, depth)
        code_tokens = PythonLexer.tokens(source)
        code = code_tokens.reject { |token| token.type == :comment }
        return if code.empty?

        index = add_run(kind, [ Line.new(tokens: code, indent: 0, source:) ], parent, Document.size(source))
        add_unit([ source ]) if kind == :prose
        code_tokens.filter_map { |token| inner_text(token) }.each { |inner_kind, content| add_inner(content, inner_kind, index, depth + 1) }
      end

      # The tokens of each number label ("+1", "90%") as one number token,
      # so "Try `+1`" isn't read as a sum.
      def merge_numbers(tokens, numbers)
        return tokens if numbers.empty?

        label = 0
        tokens.each_with_object([]) do |token, merged|
          label += 1 while label < numbers.size && numbers[label].end <= token.start
          inside = label < numbers.size && numbers[label].cover?(token.start)
          if inside && merged.last && numbers[label].cover?(merged.last.start)
            merged[-1] = merged.last.with(type: :number, text: merged.last.text + token.text, finish: token.finish)
          else
            merged << (inside ? token.with(type: :number) : token)
          end
        end
      end

      # A group of code spans with only spaces between them reads as one
      # piece of code.
      def add_unit(pieces)
        return if pieces.empty?

        @units << Stream.new(pieces.join(" "))
        pieces.clear
      end

      def inner_text(token)
        case token.type
        when :comment then [ :comment, token.text ]
        when :string then [ :string, PythonLexer.string_content(token.text) ]
        end
      end

      def add_run(kind, lines, parent, size)
        @runs << Run.new(kind:, lines:, parent:, size:)
        @runs.size - 1
      end
    end
  end
end
