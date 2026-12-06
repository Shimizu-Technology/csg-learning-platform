require "set"

module StudyHelper
  class ReplyCheck
    # Rule 4: finds changed versions of the student's lines anywhere in a
    # reply. It reads the reply's flat token stream (Stream), so line breaks,
    # markup and where prose ends and code begins don't matter: a fix is
    # found by its content, not by finding code first.
    #
    # - An assignment to one of the student's variables that isn't one of
    #   the student's own statements is a changed version, however it is
    #   written: walrus, chained, augmented, annotated, tuple or
    #   parenthesized targets.
    # - Every token that could start a changed version of a student line
    #   (the line's first token, a keyword from the same group such as if
    #   and elif, or a one-edit typo of it) starts a candidate statement,
    #   which is compared with the line. Only those tokens are tried, which
    #   keeps a long reply cheap.
    # - In a code block, the student's lines must keep their order and their
    #   steps in indentation, even with other lines between them.
    class Fixes
      # A small edit: at most this share of the line's characters, and at
      # least one character.
      CHAR_SHARE = 0.15
      HEAD_GROUP = %w[if elif else while].to_set.freeze
      HEADERS = %w[if elif else while for with def class try except finally].to_set.freeze
      # Tokens whose removal from the ends of a line can fix it: a stray
      # bracket, operator or colon.
      JUNK = (Statements::BINARY | Statements::ASSIGN | %w[( ) [ ] { } , : .]).freeze
      # Names this short are too common to treat a one-edit difference as a
      # typo of the student's name.
      TYPO_MIN = 4
      MATCHED_LINES = 64

      Reference = Data.define(:tokens, :raw, :header, :targets)

      # lines: the student's code lines (Document::Line), comments removed.
      def initialize(lines)
        @lines = lines
        @positions = Hash.new { |hash, key| hash[key] = [] }
        lines.each_with_index { |line, index| @positions[line.raw] << index }
        streams = lines.map { |line| Stream.new(line.source) }
        @references = streams.flat_map { |stream| references(stream) }.uniq(&:raw)
        @known = @references.map { |reference| reference.raw.join(" ") }.to_set
        @names = streams.flat_map { |stream| own_names(stream.tokens) }.to_set
        @assigned = streams.flat_map { |stream| stream.parser.assignments.flat_map(&:targets) }.to_set
        index_references
        @typos = {}
        @near = {}
      end

      # blocks: the reply's code blocks, each a list of Document::Line.
      def any?(stream, blocks)
        return false if @lines.empty?

        assignment_fix?(stream) || anchored_fix?(stream) || moved?(blocks)
      end

      private

      # A student line, and each of its statements when the line splits
      # into statements with nothing left over ("if x: y = 1", "a = 1; b =
      # 2"). A stray token keeps the line whole, so print(total)) isn't read
      # as print(total).
      def references(stream)
        covered = stream.parser.segments.sum { |first, last| last - first + 1 }
        parts = covered == stream.tokens.size ? stream.statements : []
        [ stream.parser.canonical_stream, *parts ].filter_map do |tokens|
          next if tokens.size < 2

          first = Statements.new(tokens).assignments.find { |assignment| assignment.first.zero? }
          Reference.new(tokens:, raw: tokens.map(&:text), header: header?(tokens), targets: first&.targets)
        end
      end

      def index_references
        @by_head = Hash.new { |hash, key| hash[key] = [] }
        @references.each do |reference|
          @by_head[reference.raw.first] << reference
          # A line that starts with a stray bracket or operator is also
          # anchored at its second token, so removing the stray is found.
          @by_head[reference.raw[1]] << reference unless word?(reference.tokens.first)
        end
        @grouped = @references.select { |reference| HEAD_GROUP.include?(reference.raw.first) }
      end

      def assignment_fix?(stream)
        stream.parser.assignments.any? do |assignment|
          assignment.targets.any? { |name| near?(name, @assigned) } &&
            assignment.candidates.none? { |tokens| @known.include?(tokens.map(&:text).join(" ")) }
        end
      end

      def anchored_fix?(stream)
        tokens = stream.tokens
        results = {}
        tokens.each_index.any? do |index|
          references = references_at(tokens[index])
          next false if references.empty?

          last = stream.parser.statement_end(index) or next false
          candidate = Statements.new(tokens[index..last], stream.text).canonical_stream
          raw = candidate.map(&:text)
          next false if @known.include?(raw.join(" "))

          results.fetch(raw) do
            results[raw] = references.any? { |reference| changed_version?(candidate, raw, reference) }
          end
        end
      end

      def references_at(token)
        found = @by_head.fetch(token.text, [])
        found += @grouped if token.type == :keyword && HEAD_GROUP.include?(token.text)
        found += typo_references(token.text) if word?(token)
        found.uniq
      end

      def typo_references(text)
        @typos[text] ||= @by_head.keys.select { |head| head != text && typo?(text, head) }.flat_map { |head| @by_head[head] }
      end

      def changed_version?(candidate, raw, reference)
        if (at = position(reference.raw, raw))
          junk_removed?(reference, at, raw.size)
        elsif position(raw, reference.raw)&.zero?
          true
        elsif small_edit?(raw, reference.raw) && (own_names(candidate) - own_names(reference.tokens)).all? { |name| near?(name, @names) }
          true
        elsif reference.targets
          targets = Statements.new(candidate).assignments.find { |assignment| assignment.first.zero? }&.targets.to_a
          targets.any? { |name| reference.targets.any? { |target| name == target || typo?(name, target) } }
        else
          own = own_names(candidate)
          same_head?(raw.first, reference.raw.first) && own.any? && own.all? { |name| near?(name, @names) } &&
            (!reference.header || raw.last == ":")
        end
      end

      # The candidate is part of the line: it is a changed version only when
      # what is missing is a stray bracket, operator or colon at the ends,
      # and not the colon that ends a header.
      def junk_removed?(reference, at, size)
        before = reference.raw[0...at]
        after = reference.raw[(at + size)..]
        removed = before + after
        return false if removed.empty? || (reference.header && before.empty? && after == [ ":" ])

        removed.all? { |text| JUNK.include?(text) }
      end

      # Two reply lines in one code block that are both the student's lines
      # must keep the student's order and step in indentation. Neighbouring
      # reply lines must be neighbours in the student's code too.
      def moved?(blocks)
        blocks.any? do |lines|
          matched = lines.each_with_index.filter_map do |line, index|
            [ index, line, @positions[line.raw] ] if @positions.key?(line.raw)
          end
          matched.first(MATCHED_LINES).combination(2).any? do |(above_at, above, above_positions), (below_at, below, below_positions)|
            neighbours = below_at == above_at + 1
            above_positions.none? do |i|
              below_positions.any? do |j|
                (neighbours ? j == i + 1 : j > i) && step(above, below) == step(@lines[i], @lines[j])
              end
            end
          end
        end
      end

      def step(above, below) = below.indent <=> above.indent

      def small_edit?(raw, other)
        a = raw.join
        b = other.join
        limit = [ 1, ([ a.size, b.size ].max * CHAR_SHARE).floor ].max
        Distance.within?(a, b, limit)
      end

      # The student's own names in a line: not keywords or built-ins, not an
      # attribute after a dot, not a keyword argument's name, and not a word
      # inside a string or a string's f/r/b prefix.
      def own_names(tokens)
        depth = 0
        quote = nil
        tokens.each_with_index.filter_map do |token, index|
          text = token.text
          if quote
            quote = nil if text == quote
            next
          elsif Statements::QUOTES.include?(text) && !apostrophe?(tokens, index)
            quote = text
            next
          end
          depth += 1 if Statements::CLOSERS.key?(text)
          depth -= 1 if Statements::OPENERS.key?(text)
          next unless token.type == :name && PythonLexer.own_name?(text)
          next if index.positive? && tokens[index - 1].text == "."
          next if depth.positive? && tokens[index + 1]&.text == "="
          next if Statements::STRING_PREFIXES.include?(text.downcase) && Statements::QUOTES.include?(tokens[index + 1]&.text)

          text
        end.uniq
      end

      def apostrophe?(tokens, index)
        before = tokens[index - 1] if index.positive?
        before && %i[name number].include?(before.type) && before.finish == tokens[index].start
      end

      # The name, or a one-edit typo of it, is in names.
      def near?(name, names)
        return true if names.include?(name)
        return false if name.size < TYPO_MIN

        (@near[[ name, names.object_id ]] ||= [ names.any? { |other| typo?(name, other) } ]).first
      end

      def typo?(text, other)
        short = [ text.size, other.size ].min
        long_enough = short >= TYPO_MIN || (short >= 3 && (PythonLexer::KEYWORDS.include?(text) || PythonLexer::KEYWORDS.include?(other)))
        long_enough && Distance.within?(text, other, 1)
      end

      def same_head?(head, other)
        head == other || (HEAD_GROUP.include?(head) && HEAD_GROUP.include?(other)) || typo?(head, other)
      end

      def header?(tokens)
        tokens.first.type == :keyword && HEADERS.include?(tokens.first.text)
      end

      def word?(token)
        %i[name keyword].include?(token.type)
      end

      def position(haystack, needle)
        return if needle.empty? || needle.size > haystack.size

        (0..(haystack.size - needle.size)).find { |start| haystack[start, needle.size] == needle }
      end
    end
  end
end
