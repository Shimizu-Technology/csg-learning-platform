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
    # - A statement compared with one of the student's lines is a changed
    #   version unless it is the whole line unchanged, which is rule 1(a)'s
    #   quote, or the line's header without its colon ("for price in
    #   prices"), which is how a sentence names a loop. Tokens deleted or
    #   inserted anywhere ("return total" for "return total + 1",
    #   "print(total, end='')" for "print(total)"), a small edit of its
    #   characters, or a few tokens changed under the same head ("return
    #   True" for "return False") all count. A statement that brings in a
    #   name of its own is a fresh example, not a changed line, unless it is
    #   the line with only that name respelled by one letter ("return
    #   total" for "return totl"). A name in another case is still theirs
    #   ("Total"), and a name one letter away used in lines of its own
    #   ("for game in games:" next to "for name in names:") is fresh.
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
    #   statement, and a name one letter away from theirs ("games" next to
    #   "names") is a fresh name.
    # - A student line written out whole in the reply is a quote, even where
    #   a statement is read short of the line's end ("f = lambda x: x",
    #   "raise E from err"), so only a statement that leaves the line is
    #   compared.
    # - In a code block, the student's lines must keep their order and their
    #   steps in indentation, even with other lines between them, as one run
    #   of their code.
    class Fixes
      # A small edit: at most this share of the line's characters, or of its
      # tokens, and at least one.
      CHAR_SHARE = 0.15
      HEAD_GROUP = %w[if elif else while for].to_set.freeze
      # Names this short are too common to treat a one-edit difference as a
      # typo of the student's name.
      TYPO_MIN = 4
      MATCHED_LINES = 64
      EMPTY_LITERAL = %w[" ' ( ) [ ] { }].to_set.freeze

      Reference = Data.define(:tokens, :raw, :header, :targets, :names)

      # lines: the student's code lines (Document::Line), comments removed.
      def initialize(lines)
        @lines = lines
        @positions = Hash.new { |hash, key| hash[key] = [] }
        lines.each_with_index { |line, index| @positions[line.raw] << index }
        streams = lines.map { |line| Stream.new(line.source) }
        @references = streams.flat_map { |stream| references(stream) }.uniq(&:raw)
        @known = @references.map { |reference| reference.raw.join(" ") }.to_set
        @written = streams.map(&:raw).select { |raw| raw.size >= 2 }.uniq.group_by(&:first)
        @names = streams.flat_map { |stream| own_names(stream.tokens) }.to_set
        @folded = @names.to_set(&:downcase)
        @assigned = streams.flat_map { |stream| stream.parser.assignments.flat_map(&:targets) }.to_set
        index_references
        @typos = {}
      end

      # units: the reply's pieces of code, each a Stream. blocks: its code
      # blocks, each a list of Document::Line. lines: every line of its code
      # runs, which must keep the text of the student's strings.
      def any?(units, blocks, lines)
        return false if @lines.empty?

        @defined = units.flat_map { |stream| defined_names(stream) }.to_set
        units.uniq(&:text).any? do |stream|
          quoted = quoted_ranges(stream)
          assignment_fix?(stream, quoted) || anchored_fix?(stream, quoted) || reuse_fix?(stream, quoted)
        end || moved?(blocks) || respaced?(lines)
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
          Reference.new(tokens:, raw: tokens.map(&:text), header: header?(tokens), targets: first&.targets, names: own_names(tokens))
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

      # The [first, last] token ranges of the unit where one of the
      # student's lines is written out whole.
      def quoted_ranges(stream)
        raw = stream.raw
        raw.each_index.flat_map do |start|
          @written.fetch(raw[start], []).filter_map { |line| [ start, start + line.size - 1 ] if raw[start, line.size] == line }
        end
      end

      def inside?(ranges, first, last)
        ranges.any? { |from, to| from <= first && last <= to }
      end

      def assignment_fix?(stream, quoted)
        stream.parser.assignments.any? do |assignment|
          assignment.value.any? && !inside?(quoted, assignment.first, assignment.last) &&
            assignment.targets.any? { |name| @assigned.include?(name) } &&
            assignment.candidates.none? { |tokens| @known.include?(tokens.map(&:text).join(" ")) }
        end
      end

      def anchored_fix?(stream, quoted)
        tokens = stream.tokens
        results = {}
        tokens.each_index.any? do |index|
          references = references_at(tokens[index])
          next false if references.empty?

          next false if stream.parser.keyword_argument?(index + 1) && tokens[index + 1]&.text == "="

          last = stream.parser.statement_end(index) or next false
          next false if inside?(quoted, index, last)

          candidate = Statements.new(tokens[index..last], stream.text).canonical_stream
          raw = candidate.map(&:text)
          next false if raw.size < 2 || @known.include?(raw.join(" "))

          results.fetch(raw) do
            results[raw] = references.any? { |reference| changed_version?(candidate, raw, reference) }
          end
        end
      end

      def reuse_fix?(stream, quoted)
        stream.parser.segments.each_with_index.any? do |(first, last), index|
          tokens = stream.statements[index]
          raw = tokens.map(&:text)
          code_statement?(tokens) && !inside?(quoted, first, last) && !@known.include?(raw.join(" ")) &&
            @references.none? { |reference| header_quote?(raw, reference) } && own_names(tokens).any? { |name| theirs?(name) }
        end
      end

      # More than a name or an attribute: an operator (a keyword operator
      # too: "has_ticket or is_vip", "not done"), a call or subscript, or a
      # statement keyword such as return or for.
      def code_statement?(tokens)
        tokens.size >= 2 &&
          (tokens.any? { |token| token.type == :op && !%w[. ,].include?(token.text) } || PythonLexer.keyword_operator?(tokens) ||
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
        return false if header_quote?(raw, reference)

        dropped?(candidate, raw, reference) || added?(candidate, raw, reference) ||
          ((small_edit?(raw, reference.raw) || token_edit?(raw, reference.raw)) && no_new_names?(candidate, reference)) ||
          retargeted?(candidate, reference) || rewritten?(candidate, raw, reference)
      end

      # The line's header without its colon names it: "your `for price in
      # prices` line".
      def header_quote?(raw, reference)
        reference.header && reference.raw.size == raw.size + 1 && reference.raw.last == ":" && reference.raw.first(raw.size) == raw
      end

      # Tokens deleted from the line, anywhere: "return total" for "return
      # total + 1". What is left must still be the student's: one of their
      # names, or the line's own keyword.
      def dropped?(candidate, raw, reference)
        subsequence?(raw, reference.raw) &&
          (own_names(candidate).any? { |name| theirs?(name) } || (keyword?(candidate.first) && raw.first == reference.raw.first))
      end

      # Tokens inserted into the line, anywhere: "print(total, end='')" for
      # "print(total)". A line with none of the student's names and no
      # keyword ("print()"), or only a keyword and an empty literal ('return
      # ""', "return []"), is in every program, so it isn't theirs, and its
      # names must still be names, not a keyword argument's ("print(1,
      # sep=':')" next to "print(sep)").
      def added?(candidate, raw, reference)
        subsequence?(reference.raw, raw) && (reference.names.any? || (keyword?(reference.tokens.first) && !empty_literal?(reference.raw))) &&
          (reference.names - own_names(candidate)).empty?
      end

      def empty_literal?(raw)
        raw.size > 1 && raw.drop(1).all? { |text| EMPTY_LITERAL.include?(text) }
      end

      # A few tokens changed under the same head, with the words inside
      # strings read as one token each, so new data in a string isn't an
      # edit: "return True" for "return False", "if x or y:" for "if x and
      # y:".
      def token_edit?(raw, other)
        return false unless same_head?(raw.first, other.first)

        a = without_words(raw)
        b = without_words(other)
        a != b && Distance.within?(a, b, [ 1, ([ a.size, b.size ].max * CHAR_SHARE).floor ].max)
      end

      # Every name the candidate brings in is already one of the student's,
      # as a typo fix's usually is ("print(total)" for "print(totl)"), or
      # the candidate is the line with one name respelled by one letter and
      # nothing else changed ("return total" for "return totl"), which is a
      # one-character change. A name the reply defines for itself is an
      # example's fresh name ("for link in links:" then "print(link)" next
      # to "print(line)").
      def no_new_names?(candidate, reference)
        (own_names(candidate) - reference.names).all? { |name| theirs?(name) } || respelled?(candidate, reference.tokens)
      end

      def respelled?(candidate, tokens)
        return false unless candidate.size == tokens.size

        renamed = candidate.zip(tokens).reject { |mine, line| mine.text == line.text }.map { |mine, line| [ mine.text, line.text ] }.uniq
        renamed.size == 1 && typo?(*renamed.first) && !@defined.include?(renamed.first.first)
      end

      # The names a piece of code defines: assignment and loop targets, and
      # a function's name and parameters.
      def defined_names(stream)
        tokens = stream.tokens
        loops = tokens.each_index.select { |index| %w[for def].include?(tokens[index].text) && tokens[index].type == :keyword }.flat_map do |index|
          stop = tokens[index].text == "for" ? "in" : ":"
          (tokens[index + 1, Statements::LIST_ITEMS] || []).take_while { |token| token.text != stop }.filter_map { |token| token.text if token.type == :name }
        end
        stream.parser.assignments.flat_map(&:targets) + loops
      end

      # The same assignment target with a different value.
      def retargeted?(candidate, reference)
        return false unless reference.targets

        targets = Statements.new(candidate).assignments.find { |assignment| assignment.first.zero? }&.targets.to_a
        targets.intersect?(reference.targets)
      end

      # The same head (or one from the same group) over the student's names
      # only: "for price in prices:" for "if price > 5:".
      def rewritten?(candidate, raw, reference)
        return false if reference.targets

        own = own_names(candidate)
        same_head?(raw.first, reference.raw.first) && own.any? && own.all? { |name| theirs?(name) } &&
          (!reference.header || raw.last == ":")
      end

      # Two reply lines in one code block that are both the student's lines
      # must keep the student's order and step in indentation. Neighbouring
      # reply lines must be neighbours in the student's code too. All of
      # them together must fit one run of the student's lines, so separate
      # pairs can't each use a different copy of a repeated line.
      def moved?(blocks)
        blocks.any? do |lines|
          matched = lines.each_with_index.filter_map do |line, index|
            [ index, line, @positions[line.raw] ] if @positions.key?(line.raw)
          end.first(MATCHED_LINES)
          pair_moved?(matched) || !in_sequence?(matched)
        end
      end

      def pair_moved?(matched)
        matched.combination(2).any? do |(above_at, above, above_positions), (below_at, below, below_positions)|
          above_positions.none? do |i|
            below_positions.any? { |j| follows?(above_at, below_at, i, j) && step(above, below) == step(@lines[i], @lines[j]) }
          end
        end
      end

      def in_sequence?(matched)
        reachable = matched.first&.last
        matched.each_cons(2) do |(above_at, above, _), (below_at, below, positions)|
          reachable = positions.select do |j|
            reachable.any? { |i| follows?(above_at, below_at, i, j) && step(above, below) == step(@lines[i], @lines[j]) }
          end
          return false if reachable.empty?
        end
        true
      end

      def follows?(above_at, below_at, i, j)
        below_at == above_at + 1 ? j == i + 1 : j > i
      end

      def step(above, below) = below.indent <=> above.indent

      # A line of the reply with the same tokens as one of the student's
      # lines but different text inside a string ("hello  world" for "hello
      # world") changes it.
      def respaced?(lines)
        exact = @lines.to_set(&:exact)
        lines.any? { |line| @positions.key?(line.raw) && !exact.include?(line.exact) }
      end

      def small_edit?(raw, other)
        a = raw.join
        b = other.join
        limit = [ 1, ([ a.size, b.size ].max * CHAR_SHARE).floor ].max
        Distance.within?(a, b, limit)
      end

      # Whether small is what is left of big after deleting some of its
      # tokens.
      def subsequence?(small, big)
        return false if small.size >= big.size

        found = 0
        big.each { |text| found += 1 if found < small.size && small[found] == text }
        found == small.size
      end

      # The tokens with each string's words as one token.
      def without_words(raw)
        quote = nil
        raw.each_with_object([]) do |text, kept|
          if quote
            next unless text == quote

            quote = nil
            kept << text
          elsif PythonLexer::QUOTES.include?(text)
            quote = text
            kept << text << "STR"
          else
            kept << text
          end
        end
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
      # token sits in an f-string field's expression, before its format
      # spec and outside any string written inside the field. Triple quotes
      # open and close a string as one quote, and "{{" and "}}" are literal
      # braces, so f"{{{total}}}" has a field. A field inside a format spec
      # (f"{x:{width}}") is a field of its own, and a ":" or "!" inside
      # brackets or an inner string (f"{'Sum: ' + str(total)}") doesn't
      # start the spec.
      class FString
        Field = Struct.new(:depth, :spec)

        def initialize(tokens, index)
          @quote = tokens[index].text
          before = tokens[index - 1] if index.positive?
          @formatted = before && before.finish == tokens[index].start && before.text.downcase.include?("f")
          @triple = triple?(tokens, index)
          @skip = @triple ? 2 : 0
          @fields = []
          @inner = nil
          @closing = false
          @closed = false
        end

        def closed? = @closed

        # Inside a string written in a field ('{totals["Food"]}').
        def inner? = !@inner.nil?

        def in_field?(tokens, index)
          if @skip.positive?
            @skip -= 1
            @closed = @closing && @skip.zero?
            return false
          end
          text = tokens[index].text
          return outside_field(tokens, index, text) if @fields.empty?

          field = @fields.last
          if @inner
            @inner = nil if text == @inner
            false
          elsif PythonLexer::QUOTES.include?(text)
            @inner = text
            false
          elsif field.spec
            @fields << Field.new(0, false) if text == "{"
            @fields.pop if text == "}"
            false
          else
            expression(field, text)
          end
        end

        private

        def expression(field, text)
          if text == "}" && field.depth.zero?
            @fields.pop
            return false
          end

          case text
          when "{", "(", "[" then field.depth += 1
          when "}", ")", "]" then field.depth -= 1 if field.depth.positive?
          when ":", "!" then field.spec = true if field.depth.zero?
          end
          !field.spec
        end

        def outside_field(tokens, index, text)
          if text == @quote && (!@triple || triple?(tokens, index))
            @closing = @triple
            @skip = 2 if @triple
            @closed = !@triple
          elsif @formatted && %w[{ }].include?(text) && tokens[index + 1]&.text == text && tokens[index].finish == tokens[index + 1].start
            @skip = 1
          elsif @formatted && text == "{"
            @fields << Field.new(0, false)
          end
          false
        end

        def triple?(tokens, index)
          following = tokens[index + 1, 2]
          following.size == 2 && following.all? { |token| token.text == @quote } &&
            tokens[index].finish == following[0].start && following[0].finish == following[1].start
        end
      end

      # One of the student's names, in any case ("Total" for "total").
      def theirs?(name) = @folded.include?(name.downcase)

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

      def keyword?(token) = token.type == :keyword

      def word?(token)
        %i[name keyword].include?(token.type)
      end
    end
  end
end
