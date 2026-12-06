module StudyHelper
  class ReplyCheck
    # Splits a reply, or a piece of protected or exempt text, into what the
    # rules compare:
    #
    # - raw: every token in document order, prose and code, with Markdown
    #   markers, whitespace and code comments gone;
    # - runs: the code runs. Fenced blocks, indented blocks and inline code
    #   spans count, and so does code written plainly in a sentence ("change
    #   it to total = total + price");
    # - mentions: inline or fenced code that is a single name or keyword.
    #
    # Format :code reads the whole text as one code block (a staff solution
    # or starter code with no Markdown fences).
    class Document
      Run = Data.define(:kind, :text, :tokens, :lines) do
        def structural = PythonLexer.structural(tokens)
      end

      FENCE_OPEN = /\A {0,3}(`{3,}|~{3,})/
      INDENTED = /\A(?: {4,}|\t)/
      LIST_ITEM = /\A\s*(?:[-*+]|\d+[.)])\s+/
      LINE_PREFIX = /\A\s{0,3}(?:\#{1,6}\s+|>\s?)|\A\s*(?:[-*+]|\d+[.)])\s+/
      HTML_TAG = %r{</?(?:details|summary|p|br|div|span|strong|em|b|i|ul|ol|li|code|pre|blockquote|h[1-6])\b[^>]*>}i
      LINK = /\[([^\]\n]*)\]\([^)\s]*\)/
      INLINE_CODE = /(`+)(.+?)\1/
      # An emphasis marker touches a word on its inner side and not on its
      # outer side; a spaced or unspaced multiplication keeps its asterisk.
      EMPHASIS = /(?<![[:alnum:]*])\*{1,3}(?=[[:alnum:]])|(?<=[[:alnum:].:!?)])\*{1,3}(?![[:alnum:]*])/

      attr_reader :raw, :runs, :mentions

      def self.parse(text, format: :markdown)
        new(MarkdownText.normalize(text.to_s), format)
      end

      def initialize(text, format)
        @raw = []
        @runs = []
        @mentions = []
        format == :code ? add_code(text, :block) : parse_markdown(text)
      end

      private

      def parse_markdown(text)
        lines = text.split("\n", -1)
        index = 0
        list_context = false
        previous_blank = true
        while index < lines.size
          line = lines[index]
          if (fence = line.match(FENCE_OPEN))
            close = /\A {0,3}#{Regexp.escape(fence[1][0])}{#{fence[1].length},}\s*\z/
            finish = ((index + 1)...lines.size).find { |i| lines[i].match?(close) } || lines.size
            add_code(lines[(index + 1)...finish].join("\n"), :block)
            index = finish + 1
            previous_blank = true
          elsif line.match?(INDENTED) && previous_blank && !list_context
            finish = index
            finish += 1 while finish + 1 < lines.size && (lines[finish + 1].match?(INDENTED) || lines[finish + 1].strip.empty?)
            add_code(lines[index..finish].map { |l| l.sub(INDENTED, "") }.join("\n"), :block)
            index = finish + 1
            previous_blank = true
          else
            unless line.strip.empty?
              list_context = true if line.match?(LIST_ITEM)
              list_context = false unless line.match?(LIST_ITEM) || line.match?(/\A\s/)
            end
            add_prose_line(line)
            previous_blank = line.strip.empty?
            index += 1
          end
        end
      end

      def add_prose_line(line)
        text = line.sub(LINE_PREFIX, "").gsub(HTML_TAG, " ").gsub(LINK, '\1')
        offset = 0
        text.scan(INLINE_CODE) do
          match = Regexp.last_match
          add_prose(text[offset...match.begin(0)])
          add_code(match[2].strip, :inline)
          offset = match.end(0)
        end
        add_prose(text[offset..])
      end

      def add_code(text, kind)
        tokens = PythonLexer.tokens(text)
        return if tokens.empty?

        @raw.concat(PythonLexer.raw(tokens))
        if tokens.size == 1 && %i[name keyword].include?(tokens.first.type)
          @mentions << tokens.first.text
        else
          @runs << build_run(kind, text, tokens)
        end
      end

      def add_prose(text)
        text = text.to_s.gsub(EMPHASIS, "")
        tokens = PythonLexer.tokens(text, mode: :prose)
        @raw.concat(tokens.map(&:text))
        ProseCode.spans(tokens).each do |first, last|
          code = text[tokens[first].start...tokens[last].finish]
          @runs << build_run(:prose, code, PythonLexer.tokens(code))
        end
      end

      def build_run(kind, text, tokens)
        lines = text.split("\n").filter_map do |line|
          line_tokens = PythonLexer.tokens(line)
          line_tokens unless line_tokens.empty?
        end
        Run.new(kind:, text:, tokens:, lines:)
      end
    end
  end
end
