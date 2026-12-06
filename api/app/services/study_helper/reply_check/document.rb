require "set"

module StudyHelper
  class ReplyCheck
    # Reads a text in canonical form (Canonical) two ways:
    #
    # - stream: the whole text as one flat token stream (Stream), with every
    #   piece of markup gone and its text kept. Rules 2, 3 and 4 read this.
    # - runs: the code runs rule 1 judges, wherever they sit. Fenced, tilde,
    #   indented and HTML blocks, inline code spans and HTML code elements
    #   are read as code, and everything else (sentences, comments, the
    #   inside of string literals, a fence's info string) is searched for
    #   code written plainly ("change it to total = total + price"). A
    #   sentence is read a paragraph at a time, so a code span or a statement
    #   split across lines is one run. A run found inside a comment or string
    #   records the run it sits in as its parent.
    #
    # Also: mentions (inline or fenced code that is a single name or
    # keyword), blocks (each code block's lines, with their indentation) and
    # whether a fence names a language other than the course's.
    #
    # Inline code without an operator, bracket, call or assignment (`0`,
    # `for loop`, `"Total:"`), and a signed number or percentage (`-1`,
    # `90%`), is a label, not a code run: it is read with the sentence around
    # it.
    #
    # Format :code reads the whole text as one code block (a staff solution,
    # starter code or the student's code, with no Markdown fences). Format
    # :auto reads it as Markdown when it has a fence.
    class Document
      Line = Data.define(:tokens, :indent, :source) do
        def raw = PythonLexer.raw(tokens)
      end

      Run = Data.define(:kind, :lines, :parent) do
        def tokens = lines.flat_map(&:tokens)
      end

      FENCE = /\A(?<indent>[ \t]*)(?<fence>`{3,}(?=[^`]*\z)|~{3,})(?<info>.*)\z/
      LANGUAGE = /\A[[:alpha:]][\w+#.-]*\z/
      # Fence languages that read as the course language or as plain text.
      COURSE_LANGUAGES = %w[python py python3 py3 pycon text txt plaintext plain output].to_set.freeze
      QUOTE_MARKERS = /\A(?:[ \t]{0,3}>[ \t]?)+/
      PRE_OPEN = /\A[ \t]*<pre#{Markup::ATTRIBUTES}>/i
      PRE_CLOSE = %r{</pre\s*>}i
      INDENTED = /\A(?: {4,}|\t)/
      LIST_ITEM = /\A\s*(?:[-*+]|\d+[.)])\s+/
      HEADING = /\A\s{0,3}\#{1,6}\s/
      LINE_PREFIX = /\A\s{0,3}\#{1,6}\s+|\A\s*(?:[-*+]|\d+[.)])\s+(?:\[[ xX]\]\s+)?/
      THEMATIC_BREAK = /\A\s*([-*_=])(?:\s*\1){2,}\s*\z/
      TABLE_ROW = /\A\s*\|/
      LABEL = /\A[-+]?\d[\d_.]*%?\z/
      # Stands in for a code span while its sentence is searched, so the
      # span's own code isn't read twice.
      SPAN = " \u0000 ".freeze
      NESTING = 3

      attr_reader :runs, :mentions, :blocks, :stream

      def self.parse(text, format: :markdown)
        text = Canonical.text(text)
        format = fenced?(text) ? :markdown : :code if format == :auto
        new(text, format)
      end

      def self.fenced?(text)
        text.split("\n").any? { |line| line.sub(QUOTE_MARKERS, "").match?(FENCE) }
      end

      def initialize(text, format)
        @runs = []
        @mentions = []
        @blocks = []
        @snippets = []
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
        index = 0
        list_context = false
        previous_blank = true
        while index < lines.size
          depth = lines[index][QUOTE_MARKERS].to_s.count(">")
          line = dequote(lines[index], depth)
          if (fence = line.match(FENCE))
            flush_paragraph
            finish = closing_fence(lines, index, depth, fence)
            body = lines[(index + 1)...finish].map { |l| dequote(l, depth).sub(/\A[ \t]{0,#{fence[:indent].size}}/, "") }
            add_info(fence[:info])
            add_block(body.join("\n"))
            index = finish + 1
            previous_blank = true
          elsif line.match?(PRE_OPEN)
            flush_paragraph
            finish = (index...lines.size).find { |i| lines[i].match?(PRE_CLOSE) } || lines.size - 1
            inner, after = lines[index..finish].map { |l| dequote(l, depth) }.join("\n").sub(PRE_OPEN, "").split(PRE_CLOSE, 2)
            add_block(Markup.strip_tags(inner.to_s))
            @paragraph << [ after.to_s, after.to_s ]
            flush_paragraph
            index = finish + 1
            previous_blank = true
          elsif line.match?(INDENTED) && previous_blank && !list_context
            flush_paragraph
            finish = index
            finish += 1 while finish + 1 < lines.size && (dequote(lines[finish + 1], depth).match?(INDENTED) || lines[finish + 1].strip.empty?)
            add_block(lines[index..finish].map { |l| dequote(l, depth).sub(INDENTED, "") }.join("\n"))
            index = finish + 1
            previous_blank = true
          else
            if line.strip.empty? || line.match?(THEMATIC_BREAK)
              flush_paragraph
            else
              list_context = true if line.match?(LIST_ITEM)
              list_context = false unless line.match?(LIST_ITEM) || line.match?(/\A\s/)
              flush_paragraph if line.match?(LIST_ITEM) || line.match?(HEADING)
              @paragraph << [ line, lines[index] ]
              flush_paragraph if line.match?(HEADING)
            end
            previous_blank = line.strip.empty?
            index += 1
          end
        end
        flush_paragraph
      end

      def dequote(line, depth)
        depth.zero? ? line : line.sub(/\A(?:[ \t]{0,3}>[ \t]?){0,#{depth}}/, "")
      end

      def closing_fence(lines, index, depth, fence)
        close = /\A[ \t]*#{Regexp.escape(fence[:fence][0])}{#{fence[:fence].size},}[ \t]*\z/
        ((index + 1)...lines.size).find { |i| dequote(lines[i], depth).match?(close) } || lines.size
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

        @paragraph << [ info, info ]
        flush_paragraph
      end

      # A code block's comments are content, but they go into the stream
      # after its code, so a comment on every line can't break up the code
      # and a solution written in comments still reads as one run.
      def add_block(text, mention: true)
        lines = []
        inner = []
        code_text = []
        comments = []
        text.split("\n").each do |source|
          tokens = PythonLexer.tokens(source)
          comment = tokens.find { |token| token.type == :comment }
          code = tokens.reject { |token| token.type == :comment }
          inner.concat(tokens.filter_map { |token| inner_text(token) })
          code_text << (comment ? source[0...comment.start] : source)
          comments << comment.text if comment
          lines << Line.new(tokens: code, indent: PythonLexer.indent(source), source: code_text.last) if code.any?
        end
        block = (code_text + comments).join("\n")
        @flat << block
        @snippets << Stream.new(block)
        @blocks << lines unless lines.empty?
        single = mention && lines.size == 1 && lines.first.tokens.size == 1 && %i[name keyword].include?(lines.first.tokens.first.type)
        @mentions << lines.first.tokens.first.text if single
        parent = add_run(:block, lines, nil) unless single || lines.empty?
        inner.each { |kind, content| add_inner(content, kind, parent, 1) }
      end

      # Reads the paragraph collected so far: its inline markup, then the
      # code written plainly in it, across its lines. The stream keeps the
      # list and quote markers at the start of each line, since a "+", "*"
      # or ">" there may be an operator split onto its own line.
      def flush_paragraph
        return if @paragraph.empty?

        text = @paragraph.map { |line, _| prose_line(line) }.join("\n")
        source = @paragraph.map { |_, original| original.match?(TABLE_ROW) ? original.tr("|", " ") : original }.join("\n")
        @paragraph = []
        @flat << Markup.inline_pieces(source).map(&:last).join(" ")
        scan = +""
        Markup.inline_pieces(text).each do |kind, piece|
          if kind == :code && add_span(piece)
            scan << SPAN
          else
            scan << piece
            @prose ||= kind == :text && piece.match?(/[[:alnum:]]/)
          end
        end
        add_inner(scan, :prose, nil, 0)
      end

      def prose_line(line)
        line = line.sub(LINE_PREFIX, "")
        line.match?(TABLE_ROW) ? line.tr("|", " ") : line
      end

      # Returns true when the span is a code run; a label or a mention is
      # read with its sentence instead.
      def add_span(text)
        tokens = PythonLexer.tokens(text)
        code = tokens.reject { |token| token.type == :comment }
        mention = code.map(&:text).then { |texts| texts.first == "." ? texts.drop(1) : texts }
        if code.size <= 2 && mention.size == 1 && %i[name keyword].include?(code.last.type) && tokens.size == code.size
          @mentions << mention.first
          return false
        end
        return false if code.none? { |token| token.type == :op } || code.map(&:text).join.match?(LABEL)

        parent = add_run(:inline, [ Line.new(tokens: code, indent: 0, source: text) ], nil)
        tokens.filter_map { |token| inner_text(token) }.each { |kind, content| add_inner(content, kind, parent, 1) }
        true
      end

      # Searches text that isn't marked as code (a paragraph, a comment, the
      # inside of a string) for code written plainly.
      def add_inner(text, kind, parent, depth)
        return if depth > NESTING

        tokens = PythonLexer.tokens(text, mode: :prose)
        ProseCode.spans(tokens, text).each do |first, last|
          source = text[tokens[first].start...tokens[last].finish]
          code_tokens = PythonLexer.tokens(source)
          code = code_tokens.reject { |token| token.type == :comment }
          next if code.empty?

          index = add_run(kind, [ Line.new(tokens: code, indent: 0, source:) ], parent)
          code_tokens.filter_map { |token| inner_text(token) }.each { |inner_kind, content| add_inner(content, inner_kind, index, depth + 1) }
        end
      end

      def inner_text(token)
        case token.type
        when :comment then [ :comment, token.text ]
        when :string then [ :string, PythonLexer.string_content(token.text) ]
        end
      end

      def add_run(kind, lines, parent)
        @runs << Run.new(kind:, lines:, parent:)
        @runs.size - 1
      end
    end
  end
end
