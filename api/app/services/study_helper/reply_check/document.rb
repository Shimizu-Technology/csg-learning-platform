module StudyHelper
  class ReplyCheck
    # Splits a reply, or a piece of protected or exempt text, into what the
    # rules compare:
    #
    # - raw: every token in document order, prose and code, with Markdown
    #   and HTML markup undone, whitespace gone and comments reduced to their
    #   words;
    # - runs: the code runs, wherever they sit. Fenced, tilde, indented and
    #   HTML blocks, inline code spans and HTML code elements are read as
    #   code, and everything else (sentences, comments, the inside of string
    #   literals, a fence's info string) is searched for code written plainly
    #   ("change it to total = total + price"). A run found inside a comment or
    #   string records the run it sits in as its parent;
    # - mentions: inline or fenced code that is a single name or keyword.
    #
    # Inline code without an operator, bracket, call or assignment (`0`,
    # `for loop`, `"Total:"`) is a label, not a code run: it is read with the
    # sentence around it.
    #
    # Format :code reads the whole text as one code block (a staff solution,
    # starter code or the student's code, with no Markdown fences).
    class Document
      Line = Data.define(:tokens, :indent) do
        def raw = PythonLexer.raw(tokens)
      end

      Run = Data.define(:kind, :lines, :parent) do
        def tokens = lines.flat_map(&:tokens)
        def structural = PythonLexer.structural(tokens)
      end

      FENCE = /\A(?<indent>[ \t]*)(?<fence>`{3,}(?=[^`]*\z)|~{3,})(?<info>.*)\z/
      LANGUAGE = /\A[[:alpha:]][\w-]*\z/
      QUOTE_MARKERS = /\A(?:[ \t]{0,3}>[ \t]?)+/
      PRE_OPEN = /\A[ \t]*<pre#{Markup::ATTRIBUTES}>/i
      PRE_CLOSE = %r{</pre\s*>}i
      INDENTED = /\A(?: {4,}|\t)/
      LIST_ITEM = /\A\s*(?:[-*+]|\d+[.)])\s+/
      LINE_PREFIX = /\A\s{0,3}\#{1,6}\s+|\A\s*(?:[-*+]|\d+[.)])\s+(?:\[[ xX]\]\s+)?/
      THEMATIC_BREAK = /\A\s*([-*_=])(?:\s*\1){2,}\s*\z/
      # Stands in for a code span while its sentence is searched, so the
      # span's own code isn't read twice.
      SPAN = " \u0000 ".freeze
      NESTING = 3

      attr_reader :raw, :runs, :mentions

      def self.parse(text, format: :markdown)
        new(Markup.unicode(MarkdownText.normalize(text.to_s)), format)
      end

      def self.fenced?(text)
        text.to_s.split("\n").any? { |line| line.sub(QUOTE_MARKERS, "").match?(FENCE) }
      end

      def initialize(text, format)
        @raw = []
        @runs = []
        @mentions = []
        @prose = false
        format == :code ? add_block(Markup.unescape(text), mention: false) : parse_markdown(text)
      end

      def lines = runs.flat_map(&:lines)

      # The pieces short enough to be checked whole under rule 2: the whole
      # text when it is only code, and each code block in it. A code span or
      # a sentence inside a longer Stuck? box is never checked on its own.
      def whole_snippets
        snippets = runs.select { |run| run.kind == :block }.map(&:tokens)
        snippets.unshift(runs.reject(&:parent).flat_map(&:tokens)) if !@prose && runs.any?
        snippets.uniq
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
            finish = closing_fence(lines, index, depth, fence)
            body = lines[(index + 1)...finish].map { |l| dequote(l, depth).sub(/\A[ \t]{0,#{fence[:indent].size}}/, "") }
            add_info(fence[:info])
            add_block(Markup.decode_entities(Markup.unescape(body.join("\n"))))
            index = finish + 1
            previous_blank = true
          elsif line.match?(PRE_OPEN)
            finish = (index...lines.size).find { |i| lines[i].match?(PRE_CLOSE) } || lines.size - 1
            inner, after = lines[index..finish].map { |l| dequote(l, depth) }.join("\n").sub(PRE_OPEN, "").split(PRE_CLOSE, 2)
            add_block(Markup.decode_entities(Markup.unescape(Markup.strip_tags(inner.to_s))))
            add_prose_line(after.to_s)
            index = finish + 1
            previous_blank = true
          elsif line.match?(INDENTED) && previous_blank && !list_context
            finish = index
            finish += 1 while finish + 1 < lines.size && (dequote(lines[finish + 1], depth).match?(INDENTED) || lines[finish + 1].strip.empty?)
            body = lines[index..finish].map { |l| dequote(l, depth).sub(INDENTED, "") }
            add_block(Markup.decode_entities(Markup.unescape(body.join("\n"))))
            index = finish + 1
            previous_blank = true
          else
            unless line.strip.empty?
              list_context = true if line.match?(LIST_ITEM)
              list_context = false unless line.match?(LIST_ITEM) || line.match?(/\A\s/)
            end
            add_prose_line(line) unless line.match?(THEMATIC_BREAK)
            previous_blank = line.strip.empty?
            index += 1
          end
        end
      end

      def dequote(line, depth)
        depth.zero? ? line : line.sub(/\A(?:[ \t]{0,3}>[ \t]?){0,#{depth}}/, "")
      end

      def closing_fence(lines, index, depth, fence)
        close = /\A[ \t]*#{Regexp.escape(fence[:fence][0])}{#{fence[:fence].size},}[ \t]*\z/
        ((index + 1)...lines.size).find { |i| dequote(lines[i], depth).match?(close) } || lines.size
      end

      # A fence's info string is hidden when it names a language, so anything
      # else written there is read like a sentence.
      def add_info(info)
        info = info.strip
        add_prose_line(info) unless info.empty? || info.match?(LANGUAGE)
      end

      def add_block(text, mention: true)
        lines = []
        inner = []
        text.split("\n").each do |source|
          tokens = PythonLexer.tokens(source)
          @raw.concat(PythonLexer.raw(tokens))
          code = tokens.reject { |token| token.type == :comment }
          inner.concat(tokens.filter_map { |token| inner_text(token) })
          lines << Line.new(tokens: code, indent: PythonLexer.indent(source)) if code.any?
        end
        single = mention && lines.size == 1 && lines.first.tokens.size == 1
        @mentions << lines.first.tokens.first.text if single && %i[name keyword].include?(lines.first.tokens.first.type)
        parent = add_run(:block, lines, nil) unless single || lines.empty?
        inner.each { |kind, content| add_inner(content, kind, parent, 1) }
      end

      def add_prose_line(line)
        line = line.sub(LINE_PREFIX, "")
        scan = +""
        raw = +""
        Markup.inline_pieces(line).each do |kind, text|
          raw << (kind == :code ? " #{text} " : text)
          if kind == :code && add_span(text)
            scan << SPAN
          else
            scan << text
            @prose ||= kind == :text && text.match?(/[[:alnum:]]/)
          end
        end
        @raw.concat(PythonLexer.words(raw))
        add_inner(scan, :prose, nil, 0)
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
        return false if code.none? { |token| token.type == :op }

        parent = add_run(:inline, [ Line.new(tokens: code, indent: 0) ], nil)
        tokens.filter_map { |token| inner_text(token) }.each { |kind, content| add_inner(content, kind, parent, 1) }
        true
      end

      # Searches text that isn't marked as code (a sentence, a comment, the
      # inside of a string) for code written plainly.
      def add_inner(text, kind, parent, depth)
        return if depth > NESTING

        tokens = PythonLexer.tokens(text, mode: :prose)
        ProseCode.spans(tokens).each do |first, last|
          code_tokens = PythonLexer.tokens(text[tokens[first].start...tokens[last].finish])
          code = code_tokens.reject { |token| token.type == :comment }
          next if code.empty?

          index = add_run(kind, [ Line.new(tokens: code, indent: 0) ], parent)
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
