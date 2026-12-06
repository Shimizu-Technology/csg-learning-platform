require "set"

module StudyHelper
  class ReplyCheck
    # Reads Python statements out of a flat token stream (Stream), where line
    # breaks and markup are already gone, so a statement split over lines or
    # spans reads the same as one written on a single line. The grammar is
    # forgiving: a word of prose is an expression statement of its own, and
    # two operands with nothing between them end a statement, which is where
    # prose and code meet ("change it to total = total + price and run it").
    #
    # Rule 3 lists a text's statements with #segments. Rule 4 (Fixes) reads
    # the statement that starts at a token with #statement_end and finds
    # every assignment, wherever it sits, with #assignments. #canonical_stream
    # rewrites x += y as x = x + y, a walrus as =, and drops a type
    # annotation, so each spelling of an assignment compares equal.
    class Statements
      HEADERS = %w[if elif while].to_set.freeze
      BARE_HEADERS = %w[else try finally].to_set.freeze
      SIMPLE = %w[return yield raise del assert].to_set.freeze
      WORDS = %w[pass break continue].to_set.freeze
      NAMES = %w[import from global nonlocal].to_set.freeze
      BINARY = %w[+ - * / // % ** @ == != < > <= >= & | ^ << >>].to_set.freeze
      KEYWORD_BINARY = %w[and or in is].to_set.freeze
      UNARY = %w[- + ~ * **].to_set.freeze
      UNARY_KEYWORDS = %w[not await].to_set.freeze
      ASSIGN = (%w[= :=] + PythonLexer::AUGMENTED.to_a).to_set.freeze
      QUOTES = %w[" '].to_set.freeze
      CLOSERS = { "(" => ")", "[" => "]", "{" => "}" }.freeze
      OPENERS = CLOSERS.invert.freeze
      STRING_PREFIXES = %w[f r b u fr rf br rb].to_set.freeze
      # Annotations are read only for built-in type names, so "Note: total =
      # price" stays an assignment to total.
      TYPES = %w[int float str bool list dict set tuple bytes complex object].to_set.freeze
      # Bounds on how far one statement, group or string reaches, so a long
      # reply stays cheap to read.
      LIMIT = 400
      QUOTE_REACH = 64
      NESTING = 8
      LIST_ITEMS = 32

      Assignment = Data.define(:first, :targets, :candidates)

      attr_reader :tokens

      def initialize(tokens, text = nil)
        @tokens = tokens
        @text = text
        @closers = {}
        @openers = {}
        @nesting = 0
        @operand_ends = {}
        @expression_ends = {}
        pair_brackets
        mark_unary_runs
      end

      # [first, last] token indexes of each statement, left to right.
      def segments
        found = []
        index = 0
        while index < tokens.size
          if (last = statement_end(index))
            found << [ index, last ]
            index = last + 1
          else
            index += 1
          end
        end
        found
      end

      # The index of the last token of the statement starting at index, or
      # nil when no statement starts there.
      def statement_end(index)
        token = tokens[index]
        return unless token
        return simple_end(index) unless token.type == :keyword

        text = token.text
        if HEADERS.include?(text) then colon(expression_end(index + 1) || index)
        elsif text == "for" then for_end(index)
        elsif BARE_HEADERS.include?(text) then colon(index)
        elsif %w[except with].include?(text) then colon(alias_end(expression_end(index + 1) || index))
        elsif %w[def class].include?(text) then colon(definition_end(index))
        elsif SIMPLE.include?(text) then expression_end(index + 1) || index
        elsif WORDS.include?(text) then index
        elsif NAMES.include?(text) then names_end(index)
        elsif PythonLexer::LITERAL_KEYWORDS.include?(text) || UNARY_KEYWORDS.include?(text) then simple_end(index)
        end
      end

      def assignments
        tokens.each_index.filter_map { |index| assignment_at(index) if assignment?(index) }
      end

      def canonical_stream
        replaced = {}
        tokens.each_index do |index|
          next unless assignment?(index)

          op = tokens[index]
          if op.text == ":="
            replaced[index] = [ op.with(text: "=") ]
          elsif op.text != "="
            first = target_start(index - 1) or next
            replaced[index] = [ op.with(text: "="), *tokens[first...index], op.with(text: op.text.delete_suffix("=")) ]
          elsif (start = annotation_start(index))
            (start...index).each { |dropped| replaced[dropped] = [] }
          end
        end
        tokens.each_index.flat_map { |index| replaced.fetch(index) { [ tokens[index] ] } }
      end

      def assignment?(index)
        token = tokens[index]
        token&.type == :op && ASSIGN.include?(token.text)
      end

      private

      def assignment_at(index)
        if tokens[index].text == ":="
          return unless index.positive? && tokens[index - 1].type == :name

          first = stop = index - 1
        else
          stop = (annotation_start(index) || index) - 1
          first = target_start(stop) or return
        end
        value_end = expression_end(index + 1)
        value = value_end ? tokens[(index + 1)..value_end] : []
        target = tokens[first..stop]
        candidates = target_lists(target).map { |list| canonical(list, tokens[index], value) }
        Assignment.new(first:, targets: target_names(target), candidates:)
      end

      def canonical(target, op, value)
        equals = op.with(text: "=")
        return [ *target, equals, *value ] if %w[= :=].include?(op.text)

        [ *target, equals, *target, op.with(text: op.text.delete_suffix("=")), *value ]
      end

      # The first token of the assignment target that ends at stop: names
      # joined by dots and commas, subscripts and parenthesized groups. nil
      # when the "=" sits inside brackets, as a keyword argument or a default
      # does.
      def target_start(stop)
        index = stop
        first = nil
        piece = true
        while index >= 0 && stop - index < LIMIT
          token = tokens[index]
          if piece && token.type == :name
            first = index
            piece = false
          elsif piece && (opener = @openers[index])
            first = index = opener
            # A name written against the group owns it: prices[0].
            piece = index.positive? && tokens[index - 1].type == :name && adjacent?(index - 1, index)
          elsif !piece && [ ".", "," ].include?(token.text)
            piece = true
          else
            break
          end
          index -= 1
        end
        first unless first.nil? || (index >= 0 && CLOSERS.key?(tokens[index].text))
      end

      # The index of the ":" of a type annotation before the "=" at index:
      # "total: float = 0".
      def annotation_start(index)
        type_end = index - 1
        return if type_end.negative?

        type_start = tokens[type_end].text == "]" ? @openers[type_end]&.pred : type_end
        return unless type_start && type_start >= 2 && TYPES.include?(tokens[type_start].text)

        colon = type_start - 1
        colon if tokens[colon].text == ":" && tokens[colon - 1].type == :name
      end

      # The target list and each shorter list after one of its commas, so a
      # word before a comma ("Yes, total = price") isn't read as a target.
      def target_lists(target)
        depth = 0
        cuts = target.each_with_index.filter_map do |token, index|
          depth += 1 if CLOSERS.key?(token.text)
          depth -= 1 if OPENERS.key?(token.text)
          index + 1 if depth.zero? && token.text == ","
        end
        [ target, *cuts.last(LIST_ITEMS).map { |cut| target[cut..] } ].reject(&:empty?)
      end

      # The names a target assigns to, without attributes or subscripts.
      def target_names(target)
        depth = 0
        target.each_with_index.filter_map do |token, index|
          depth += 1 if token.text == "["
          depth -= 1 if token.text == "]"
          token.text if depth.zero? && token.type == :name && !(index.positive? && target[index - 1].text == ".")
        end.uniq
      end

      def simple_end(index)
        last = expression_end(index) or return
        listed = list_end(last)
        last = listed if assignment?(listed + 1)
        last = annotation_end(last) || last
        while assignment?(last + 1)
          value = expression_end(last + 2)
          return last + 1 unless value

          last = value
        end
        last
      end

      def list_end(last)
        LIST_ITEMS.times do
          following = tokens[last + 1]&.text == "," && expression_end(last + 2)
          break unless following

          last = following
        end
        last
      end

      def annotation_end(last)
        return unless tokens[last + 1]&.text == ":" && TYPES.include?(tokens[last + 2]&.text)

        type_end = postfix(last + 2)
        type_end if tokens[type_end + 1]&.text == "="
      end

      def for_end(index)
        last = operand_end(index + 1) or return index
        LIST_ITEMS.times do
          following = tokens[last + 1]&.text == "," && operand_end(last + 2)
          break unless following

          last = following
        end
        return index unless keyword?(last + 1, "in")

        colon(expression_end(last + 2) || last + 1)
      end

      def alias_end(last)
        keyword?(last + 1, "as") && tokens[last + 2]&.type == :name ? last + 2 : last
      end

      def definition_end(index)
        return index unless tokens[index + 1]&.type == :name

        last = index + 1
        last = closer(last + 1) || last if tokens[last + 1]&.text == "("
        last = expression_end(last + 2) || last if tokens[last + 1]&.text == "->"
        last
      end

      # import, from, global and nonlocal: names joined by dots, commas,
      # "import" and "as". Two words in a row end it ("from the list").
      def names_end(index)
        last = index
        name = true
        while (token = tokens[last + 1])
          if name && (token.type == :name || token.text == "*")
            name = false
          elsif !name && (%w[. ,].include?(token.text) || keyword?(last + 1, "import") || keyword?(last + 1, "as"))
            name = true
          else
            break
          end
          last += 1
        end
        last
      end

      def colon(last)
        tokens[last + 1]&.text == ":" ? last + 1 : last
      end

      def expression_end(index)
        @expression_ends.fetch(index) do
          last = operand_end(index)
          while last && last - index < LIMIT && (following = continuation(last))
            last = following
          end
          @expression_ends[index] = last
        end
      end

      # The end of the operator and operand that continue an expression
      # after last, or nil. A keyword operator followed by a lone word and
      # then another word on the same line is prose, not code: "total =
      # price and the loop" ends after price.
      def continuation(last)
        op = last + 1
        token = tokens[op] or return
        if token.type == :op && BINARY.include?(token.text)
          operand_end(op + 1)
        elsif keyword?(op, "if")
          conditional_end(op)
        elsif (operator = keyword_operator_end(op)) && (following = operand_end(operator + 1)) && !prose?(operator + 1, following)
          following
        end
      end

      # "price if price > 5 else 0". Without the else, the if starts the
      # next statement.
      def conditional_end(op)
        return if @nesting >= NESTING

        @nesting += 1
        begin
          condition = expression_end(op + 1)
          condition && keyword?(condition + 1, "else") ? expression_end(condition + 2) : nil
        ensure
          @nesting -= 1
        end
      end

      def keyword_operator_end(index)
        token = tokens[index]
        return unless token&.type == :keyword

        if KEYWORD_BINARY.include?(token.text)
          token.text == "is" && keyword?(index + 1, "not") ? index + 1 : index
        elsif token.text == "not" && keyword?(index + 1, "in")
          index + 1
        end
      end

      # A lone word followed on the same line by another word, or by an
      # apostrophe ("and you'll see").
      def prose?(first, last)
        following = last + 1
        first == last && tokens[first].type == :name && tokens[following] && !newline_between?(last, following) &&
          (operand_start?(following) || (QUOTES.include?(tokens[following].text) && adjacent?(last, following)))
      end

      def operand_start?(index)
        token = tokens[index]
        %i[name number].include?(token.type) || PythonLexer::LITERAL_KEYWORDS.include?(token.text) || opening_quote?(index)
      end

      def operand_end(index)
        @operand_ends.fetch(index) do
          start = @past_unary[index] || index
          token = tokens[start] if start - index <= LIMIT
          last =
            if token.nil? then nil
            elsif %i[name number].include?(token.type) || PythonLexer::LITERAL_KEYWORDS.include?(token.text)
              prefixed_string_end(start) || start
            elsif opening_quote?(start)
              string_end(start)
            elsif CLOSERS.key?(token.text)
              closer(start)
            end
          @operand_ends[index] = last && postfix(last)
        end
      end

      def unary?(index)
        token = tokens[index]
        token && tokens[index + 1] &&
          ((token.type == :op && UNARY.include?(token.text)) || (token.type == :keyword && UNARY_KEYWORDS.include?(token.text)))
      end

      # For each run of unary operators, the index of the first token after
      # it, so "not not not x" is read once.
      def mark_unary_runs
        @past_unary = {}
        after = nil
        (tokens.size - 1).downto(0) do |index|
          if unary?(index)
            after ||= index + 1
            @past_unary[index] = after
          else
            after = nil
          end
        end
      end

      # Calls, subscripts and attributes after an operand: print(total),
      # names[0], names.append(x). An attribute is written tight, so the
      # full stop in "if x == 0. Compare" isn't one.
      def postfix(last)
        loop do
          following = tokens[last + 1]
          if following && [ "(", "[" ].include?(following.text) && (close = closer(last + 1))
            last = close
          elsif following&.text == "." && tokens[last + 2]&.type == :name && adjacent?(last, last + 1) && adjacent?(last + 1, last + 2)
            last += 2
          else
            return last
          end
        end
      end

      def prefixed_string_end(index)
        return unless STRING_PREFIXES.include?(tokens[index].text.downcase) && QUOTES.include?(tokens[index + 1]&.text)

        string_end(index + 1) if adjacent?(index, index + 1)
      end

      # A quote opens a string unless it is an apostrophe ("it's").
      def opening_quote?(index)
        QUOTES.include?(tokens[index].text) &&
          !(index.positive? && %i[name number].include?(tokens[index - 1].type) && adjacent?(index - 1, index))
      end

      # The matching quote on the same line.
      def string_end(index)
        quote = tokens[index].text
        ((index + 1)...[ tokens.size, index + QUOTE_REACH ].min).each do |i|
          return if newline_between?(i - 1, i)
          return i if tokens[i].text == quote
        end
        nil
      end

      def closer(index)
        close = @closers[index]
        close if close && close - index <= LIMIT
      end

      def keyword?(index, text)
        token = tokens[index]
        token&.type == :keyword && token.text == text
      end

      def adjacent?(left, right)
        tokens[left].finish == tokens[right].start
      end

      def newline_between?(left, right)
        !@text.nil? && @text[tokens[left].finish...tokens[right].start].to_s.include?("\n")
      end

      def pair_brackets
        stacks = Hash.new { |hash, key| hash[key] = [] }
        tokens.each_with_index do |token, index|
          next unless token.type == :op

          if CLOSERS.key?(token.text)
            stacks[token.text] << index
          elsif (opener = OPENERS[token.text]) && (start = stacks[opener].pop)
            @closers[start] = index
            @openers[index] = start
          end
        end
      end
    end
  end
end
