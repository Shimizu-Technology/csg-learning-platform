require "set"

module StudyHelper
  class ReplyCheck
    # Rule 4: finds changed versions of the student's lines in a reply. It
    # reads each piece of code in the reply on its own (Document#units): a
    # code block, a group of code spans, or code written plainly in a
    # sentence. Line breaks and how the code is split don't matter, and the
    # words around a quoted line never join it, so an unchanged quote stays
    # unchanged.
    #
    # - An assignment to one of the student's variables that isn't one of
    #   the student's own statements is a changed version, however it is
    #   written: walrus, chained, augmented, annotated, starred, tuple or
    #   parenthesized targets. A bare "total =" is part of a quote, not a
    #   change.
    # - Every token that could start a changed version of a student line
    #   (the line's first token, a keyword from the same group such as if,
    #   elif, while and for, or a one-edit typo of it) starts a candidate
    #   statement, which is compared with the line. Only those tokens are
    #   tried, which keeps a long reply cheap.
    # - Any other statement that uses one of the student's names, and isn't
    #   one of their statements, changes their code too: a renamed target
    #   with their right-hand side ("cost = total + price"), a return or
    #   print around their expression ("return n * 2", "print(total)"), or
    #   their values in a new call. A name alone is a mention, not a
    #   statement.
    # - In a code block, the student's lines must keep their order and their
    #   steps in indentation, even with other lines between them.
    class Fixes
      # A small edit: at most this share of the line's characters, and at
      # least one character.
      CHAR_SHARE = 0.15
      HEAD_GROUP = %w[if elif else while for].to_set.freeze
      # With any operator, the tokens whose removal from the ends of a line
      # can fix it: a stray bracket, operator or colon.
      JUNK_PUNCTUATION = %w[( ) [ ] { } , : .].to_set.freeze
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

      # units: the reply's pieces of code, each a Stream. blocks: its code
      # blocks, each a list of Document::Line.
      def any?(units, blocks)
        return false if @lines.empty?

        units.uniq(&:text).any? { |stream| assignment_fix?(stream) || anchored_fix?(stream) || reuse_fix?(stream) } || moved?(blocks)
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
          assignment.value.any? && assignment.targets.any? { |name| near?(name, @assigned) } &&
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

      # Part of a student line ("for price in prices" without its colon) is
      # a quote, not a change.
      def reuse_fix?(stream)
        stream.statements.any? do |tokens|
          raw = tokens.map(&:text)
          code_statement?(tokens) && !@known.include?(raw.join(" ")) && @references.none? { |reference| position(reference.raw, raw) } &&
            own_names(tokens).any? { |name| near?(name, @names) }
        end
      end

      # More than a name or an attribute: an operator, a call or subscript,
      # or a statement keyword such as return or for.
      def code_statement?(tokens)
        tokens.size >= 2 &&
          (tokens.any? { |token| token.type == :op && !%w[. ,].include?(token.text) } ||
           Statements::SIMPLE.include?(tokens.first.text) || PythonLexer::BLOCK_HEADERS.include?(tokens.first.text))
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

        removed.all? { |text| Statements::BINARY.include?(text) || Statements.assign?(text) || JUNK_PUNCTUATION.include?(text) }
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
      # attribute after a dot, not a keyword argument's name, not a string's
      # f/r/b prefix and not a word inside a string. In an f-string the
      # names in each field count, up to the field's format spec:
      # f"Sum: {total:.2f}" and f"{total=}" hold total.
      def own_names(tokens)
        depth = 0
        string = nil
        tokens.each_with_index.filter_map do |token, index|
          text = token.text
          field = false
          if string
            field = string.in_field?(tokens, index)
            string = nil if string.closed?
            next unless field
          elsif PythonLexer.opening_quote?(tokens, index)
            string = FString.new(tokens, index)
            next
          else
            depth += 1 if PythonLexer::CLOSERS.key?(text)
            depth -= 1 if PythonLexer::OPENERS.key?(text)
          end
          next unless token.type == :name && PythonLexer.own_name?(text)
          next if index.positive? && tokens[index - 1].text == "."
          next if !field && depth.positive? && tokens[index + 1]&.text == "="
          next if prefix?(tokens, index)

          text
        end.uniq
      end

      def prefix?(tokens, index)
        following = tokens[index + 1]
        following && PythonLexer::STRING_PREFIXES.include?(tokens[index].text.downcase) &&
          PythonLexer::QUOTES.include?(following.text) && tokens[index].finish == following.start
      end

      # Walks a string literal token by token: in_field? says whether a
      # token sits in an f-string field before its format spec. Triple
      # quotes open and close a string as one quote, and "{{" and "}}" are
      # literal braces, so f"{{{total}}}" has a field.
      class FString
        def initialize(tokens, index)
          @quote = tokens[index].text
          before = tokens[index - 1] if index.positive?
          @formatted = before && before.finish == tokens[index].start && before.text.downcase.include?("f")
          @triple = triple?(tokens, index)
          @skip = @triple ? 2 : 0
          @field = 0
          @spec = false
          @closing = false
          @closed = false
        end

        def closed? = @closed

        def in_field?(tokens, index)
          if @skip.positive?
            @skip -= 1
            @closed = @closing && @skip.zero?
            return false
          end
          text = tokens[index].text
          return outside_field(tokens, index, text) if @field.zero?

          case text
          when "{" then @field += 1
          when "}" then @field -= 1
          when ":", "!" then @spec = true if @field == 1
          end
          @field.positive? && !@spec && !%w[{ }].include?(text)
        end

        private

        def outside_field(tokens, index, text)
          if text == @quote && (!@triple || triple?(tokens, index))
            @closing = @triple
            @skip = 2 if @triple
            @closed = !@triple
          elsif @formatted && %w[{ }].include?(text) && tokens[index + 1]&.text == text && tokens[index].finish == tokens[index + 1].start
            @skip = 1
          elsif @formatted && text == "{"
            @field = 1
            @spec = false
          end
          false
        end

        def triple?(tokens, index)
          following = tokens[index + 1, 2]
          following.size == 2 && following.all? { |token| token.text == @quote } &&
            tokens[index].finish == following[0].start && following[0].finish == following[1].start
        end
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
        tokens.first.type == :keyword && PythonLexer::BLOCK_HEADERS.include?(tokens.first.text)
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
