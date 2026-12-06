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
    # Also: mentions (inline or fenced code that is a single name or
    # keyword), blocks (each code block's lines, with their indentation) and
    # whether a fence names a language other than the course's.
    #
    # Inline code without an operator, bracket, call or assignment (`0`,
    # `for loop`, `"Total:"`), a file name (`main.py`), and a signed number
    # or percentage (`-1`, `+1`, `90%`), is a label, not a code run: it is
    # read with the sentence around it, a number label as one number.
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
      Line = Data.define(:tokens, :indent, :source) do
        def raw = PythonLexer.raw(tokens)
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
      # Stands in for a code span while its sentence is searched, so the
      # span's own code isn't read twice and never joins the words around
      # it.
      SPAN = " \u0000 ".freeze
      NESTING = 3

      attr_reader :runs, :mentions, :blocks, :stream, :units

      def self.parse(text, format: :markdown)
        read(Canonical.text(text, format:), format:)
      end

      # text is already canonical. names and functions: the student's own
      # names and the functions among them, which make some plain code
      # recognizable (ProseCode).
      def self.read(text, format: :markdown, names: nil, functions: nil)
        format = fenced?(text) ? :markdown : :code if format == :auto
        new(text, format, names, functions)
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

      def initialize(text, format, names, functions)
        @names = names
        @functions = functions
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
      def add_block(text, mention: true)
        lines = []
        inner = []
        code_text = []
        comments = []
        size = 0
        text.split("\n").each do |source|
          tokens = PythonLexer.tokens(source)
          comment = tokens.find { |token| token.type == :comment }
          code = tokens.reject { |token| token.type == :comment }
          inner.concat(tokens.filter_map { |token| inner_text(token) })
          code_text << (comment ? source[0...comment.start] : source)
          comments << comment.text if comment
          if code.any?
            lines << Line.new(tokens: code, indent: PythonLexer.indent(source), source: code_text.last)
            size += 1 + Document.extra_statements(code)
          elsif comment && ProseCode.spans(PythonLexer.tokens(comment.text, mode: :prose), comment.text).any?
            size += 1
          end
        end
        block = (code_text + comments).join("\n")
        stream = Stream.new(block)
        @flat << block
        @snippets << stream
        @units << stream
        @blocks << lines unless lines.empty?
        single = mention && lines.size == 1 && lines.first.tokens.size == 1 && %i[name keyword].include?(lines.first.tokens.first.type)
        @mentions << lines.first.tokens.first.text if single
        parent = add_run(:block, lines, nil, size) unless single || lines.empty?
        inner.each { |kind, content| add_inner(content, kind, parent, 1) }
      end

      # Reads the paragraph collected so far (lines up to a blank line; list
      # items, quotes and headings are text the panel shows as written): its
      # code spans, then the code written plainly in it, across its lines.
      # The stream keeps every marker at the start of each line.
      def flush_paragraph
        return if @paragraph.empty?

        text = prose_lines(@paragraph).join("\n")
        source = @paragraph.map { |original| original.match?(TABLE_ROW) ? original.tr("|", " ") : original }.join("\n")
        @paragraph = []
        @flat << Markup.inline_pieces(source).map { |_, piece| piece.tr("\n", " ") }.join(" ")
        scan = +""
        numbers = []
        group = []
        Markup.inline_pieces(text).each do |kind, piece|
          if kind == :code
            group << piece.tr("\n", " ")
            read = add_span(piece)
            numbers << (scan.size...(scan.size + piece.size)) if read == :number
            scan << (read == :code ? SPAN : piece.tr("\n", " "))
          else
            add_unit(group) unless piece.strip.empty?
            scan << Markup.without_emphasis(piece)
            @prose ||= piece.match?(/[[:alnum:]]/)
          end
        end
        add_unit(group)
        add_inner(scan, :prose, nil, 0, numbers)
      end

      # The paragraph's lines as the code search reads them. A "-", "*", "+"
      # or ">" marker is shown, so it stays and is read as an operator when
      # it can continue code: after a line ending in an operand, before
      # something that isn't prose, and outside a list or after a list item
      # with code in it ("* total = price" then "* 0.9"). Otherwise it is a
      # bullet and is skipped, so a token per bullet still reads as one
      # line of code ("- print", "- (", "- total", "- )").
      def prose_lines(lines)
        list = nil
        previous = nil
        lines.map do |original|
          line = original.match?(TABLE_ROW) ? original.tr("|", " ") : original.sub(LINE_PREFIX, "")
          marker = line[BULLET]
          key = marker&.strip&.[](0)
          if marker && bullet?(previous, line[marker.size..], list == key)
            list = key
            line = line[marker.size..]
          else
            list = nil
          end
          previous = original
          line
        end
      end

      def bullet?(previous, item, in_list)
        return true if previous.nil? || prose_item?(item)
        return true unless ends_with_operand?(previous)

        in_list && !operator_outside_spans?(previous.sub(BULLET, ""))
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
        text = Markup.inline_pieces(line).filter_map { |kind, piece| piece if kind == :text }.join(" ")
        PythonLexer.tokens(text, mode: :prose).any? { |token| token.type == :op && ProseCode::OPERATORS.include?(token.text) }
      end

      # Reads a code span: a single name is a mention (:mention), a number
      # label is :number, other inline code without an operator is a label
      # (:label), and anything else is a code run (:code). Mentions and
      # labels are read with their sentence.
      def add_span(content)
        text = content.tr("\n", " ")
        tokens = PythonLexer.tokens(text)
        code = tokens.reject { |token| token.type == :comment }
        mention = code.map(&:text).then { |texts| texts.first == "." ? texts.drop(1) : texts }
        if code.size <= 2 && mention.size == 1 && %i[name keyword].include?(code.last.type) && tokens.size == code.size
          @mentions << mention.first
          return :mention
        end
        return :number if code.map(&:text).join.match?(LABEL)
        return :label if code.none? { |token| token.type == :op } || text.strip.match?(FILE_NAME)

        parent = add_run(:inline, [ Line.new(tokens: code, indent: 0, source: text) ], nil, Document.size(content))
        tokens.filter_map { |token| inner_text(token) }.each { |kind, inner| add_inner(inner, kind, parent, 1) }
        :code
      end

      # Searches text that isn't marked as code (a paragraph, a comment, the
      # inside of a string) for code written plainly. numbers: the places of
      # number labels in it, each read as one number.
      def add_inner(text, kind, parent, depth, numbers = [])
        return if depth > NESTING

        tokens = PythonLexer.join_spelled(merge_numbers(PythonLexer.tokens(text, mode: :prose), numbers))
        ProseCode.spans(tokens, text, names: @names, functions: @functions).each do |first, last|
          source = text[tokens[first].start...tokens[last].finish]
          code_tokens = PythonLexer.tokens(source)
          code = code_tokens.reject { |token| token.type == :comment }
          next if code.empty?

          index = add_run(kind, [ Line.new(tokens: code, indent: 0, source:) ], parent, Document.size(source))
          add_unit([ source ]) if kind == :prose
          code_tokens.filter_map { |token| inner_text(token) }.each { |inner_kind, content| add_inner(content, inner_kind, index, depth + 1) }
        end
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
