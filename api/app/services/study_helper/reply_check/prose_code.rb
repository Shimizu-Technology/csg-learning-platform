module StudyHelper
  class ReplyCheck
    # Finds code written plainly in text that isn't marked as code: a
    # paragraph ("change it to total = total + price"), a comment, or the
    # inside of a string literal. Line breaks are spaces here, so a
    # statement split across lines is still one run.
    #
    # Prose tokens are read as chains of operands joined by operators,
    # "and", "or", "in", "not in", "is", "is not", and "if" and "else" in a
    # conditional expression. A chain is code when it has a call, subscript
    # or bracketed literal, or an operator that prose doesn't use the same
    # way. Quotes don't hide what's between them. A
    # hyphen makes a chain code when spaced like arithmetic before a number
    # ("x - 1"), written between a letter and a number ("n-1"), or next to a
    # call or one of the student's names ("price - discount"), and a slash
    # when spaced ("a / b") or between a name and a number or one of the
    # student's names ("price/2", "total/count"), so "2-3 hints", "and/or",
    # "input/output", "1/2", "lines 3 - 5" and "the loop - it runs" stay
    # prose, and so do "50% of", "2+ more" and "A+ work".
    #
    # Once a chain holds code, every operator after it continues the code,
    # bitwise ones too, so "total = price - discount instead" and "done =
    # done and found" are whole changed lines. Only a prose word or a file
    # name after the operator ends it ("total = price - it resets", "x = y
    # and you'll see", "total = price in main.py"), and so does an en or em
    # dash, which is never a minus in prose. "and" and "or" continue code
    # once it holds an assignment, a comparison or a statement keyword
    # ("can_enter = has_ticket or is_vip", "return age >= 18 or is_vip").
    # Before that they list two things when what follows is a code span,
    # one of the student's lines or a lone name of theirs ("compare
    # print(totl) and total"), and after it only when they join two of the
    # student's lines written whole ("compare total = price and
    # print(totl)"). "is" before a number is a sentence ("total = price is
    # 4.50"). A spaced hyphen after a plain word is a dash ("the issue -
    # total = price"), and so is one inside a word ("running-total"). A
    # return, yield, raise, del or assert before code is part of it.
    #
    # A code span in a sentence reads as one operand (CODE_SPAN) that holds
    # code, so the same operators join it to what is written beside it.
    # Document says what each span holds (Span): a span holding a statement
    # starts code, and after "and" or "or" starts a statement of its own
    # ("compare `total = 0` and `total = price`"). An operator written
    # inside a span is code, so it joins the operands on either side
    # ("return has_ticket `or is_vip`", "return result `is not` None"),
    # unless one is a prose word ("Try `or is_vip`"), and a "not" at the
    # end of a span joins the operand after it ("`return not` is_busy").
    #
    # An operator standing alone names the operator, in a span or written
    # plainly ("Use == to compare", "Does `<=` include equal values?"):
    # see #alone?. A method named with empty parentheses and no receiver
    # ("Try .strip()") names the method, and one written after a receiver
    # is called on it, however it is spaced (#receiver?).
    #
    # Statement headers count too: "for x in xs:", "if not done:", "else:".
    # A header that is one keyword and a colon, or "if" with a single word
    # ("else:", "if done:"), counts only at the start of a line or right
    # after code, so "here's what to try:" and "if so:" stay prose, and a
    # bare keyword header only with nothing or code after it, so a bullet's
    # "else: handle the rest" stays prose.
    class ProseCode
      Item = Data.define(:kind, :first, :last, :code)

      # Stands in for a code span in a sentence (Document).
      CODE_SPAN = "\u0000".freeze
      # What a code span's code holds: an expression (:expression), a
      # comparison (:test) or a statement, an assignment or a statement
      # keyword (:statement). quote: the span is one of the student's lines
      # written whole.
      Span = Data.define(:kind, :quote)
      COMPARISONS = %w[== != < > <= >= in is not].to_set.freeze

      ALWAYS_CODE = %w[= == != <= >= += -= *= /= //= %= **= &= |= ^= @= >>= <<= := ** // << >>].to_set.freeze
      # Code between two operands however they are spaced, except "2+ more"
      # and "5* rating".
      TIGHT_CODE = %w[+ * < >].to_set.freeze
      DASHES = %w[- /].to_set.freeze
      # Operators that are code only next to code, since prose writes "tips
      # & tricks", "yes | no" and "@ noon".
      CONTINUING = %w[& | ^ @].to_set.freeze
      OPERATORS = ALWAYS_CODE | TIGHT_CODE | DASHES | CONTINUING | [ "%" ]
      # Operators that make code even with nothing before them: "+ price",
      # "* 0.9". "<" and ">" do only before a number, so "<module>" stays.
      LEADING_CODE = %w[+ *].to_set.freeze
      UNARY = %w[- + ~ not].to_set.freeze
      POSTFIX_OPENERS = [ "(", "[" ].freeze
      POSTFIX_CLOSERS = [ ")", "]" ].freeze
      LITERAL_OPENERS = [ "[", "{" ].freeze
      # Keywords that can't start an expression, so a bracket that opens
      # with one ("the sum (in dollars)") holds words.
      NOT_STARTS = %w[and or in is for if else elif].to_set.freeze
      AFTER_CODE = [ ")", "]", "}" ].to_set.freeze
      # Brackets and punctuation a sentence writes around an operator it
      # names: "(==)", "==, =".
      NAMING_MARKS = %w[( ) [ ] { } , . ; : !].to_set.freeze
      PLURALS = %w[s es].to_set.freeze
      QUOTE_REACH = 40
      LINE_WORDS = %w[line lines Line Lines].to_set.freeze
      # Words that start a sentence or a clause, not an operand, so an
      # operator before one ends the code: "total = price - it resets",
      # "price in your loop". One of the student's names never counts.
      PROSE_WORDS = %w[
        a an the this that these those it its they them their there here what when where which who whom whose why how
        you your yours we our us he she his her him me my so then but because since though although unless until whether also
        just only even still again too very now first next finally otherwise instead maybe probably always never often
        usually really actually basically see notice check look try think remember compare run ask watch read every each
        any some all both either neither none nothing something everything anything more less most least of on at by to
        into onto without about after before between through over under around like than line lines step steps loop
        error code python right wrong correct okay ok yes no do does did doing are was were be been being has have had
        will would can could should may might must let lets make makes get gets give gives keep keeps add adds change
        changes replace replaces reset resets overwrite overwrites stay stays become becomes mean means happen happens
        work works print prints show shows one two three four five six seven eight nine ten
      ].to_set.freeze

      # Whether the name at index starts a sentence or clause: a prose word,
      # a capitalized word ("Then", "Check") or the start of a contraction
      # ("that's"), and not one of the student's names in any case ("Total"
      # for total).
      def self.prose_word?(tokens, index, names)
        token = tokens[index]
        return false unless token&.type == :name && !names&.include?(token.text) && !names&.include?(token.text.downcase)

        following = tokens[index + 1]
        PROSE_WORDS.include?(token.text.downcase) || token.text.match?(/\A[A-Z][a-z]/) ||
          (following&.text == "'" && following.start == token.finish && tokens[index + 2]&.type == :name)
      end

      # Returns [first, last] token index pairs, one for each code run.
      # names: the student's own names, which make "total/count" code.
      # functions: the ones the student defines or calls, which make "calc
      # (prices)" a call. lines: the student's lines, each its raw tokens
      # joined with spaces. code_spans: each CODE_SPAN's Span, by the
      # character where it stands. span_operators: the characters where an
      # operator written inside a span starts.
      def self.spans(tokens, text = nil, names: nil, functions: nil, lines: nil, code_spans: nil, span_operators: nil)
        new(tokens, text, names, functions, lines, code_spans, span_operators).spans
      end

      def initialize(tokens, text, names, functions, lines, code_spans, span_operators)
        @tokens = tokens
        @text = text
        @names = names || Set.new
        @functions = functions || Set.new
        @lines = lines || Set.new
        @code_spans = code_spans || {}
        @span_operators = span_operators || Set.new
        @matches = PythonLexer.pair_brackets(tokens)
        @openers = @matches.invert
      end

      def spans
        code = chains.flat_map { |chain| chain_spans(chain) } + condition_headers + for_headers
        merge(code + bare_headers(code.to_set(&:first)))
      end

      private

      attr_reader :tokens

      # The parts of a chain between operators that prose uses the same way,
      # each a run when it holds code. An operator that isn't code on its
      # own still continues code already in the part, unless a prose word
      # follows it, so a changed line isn't cut short. A return, yield,
      # raise, del or assert just before a run joins it.
      def chain_spans(chain)
        parts = [ [] ]
        chain.each_with_index do |item, i|
          if item.kind == :op && !item.code && !continues?(chain, i, parts.last)
            parts << []
          else
            parts.last << item
          end
        end
        parts.filter_map do |part|
          next unless part.any?(&:code)

          first = part.first.first
          first -= 1 if Statements::SIMPLE.include?(keyword_at(first - 1))
          [ first, part.last.last ]
        end
      end

      # "is" continues code only before True, False, None, one of the
      # student's names or a code span ("done = found is None"), since "x =
      # 5 is the answer" and "total = price is 4.50" are sentences, and "if"
      # only with an "else" after it ("total = price if done else 0"). An operand
      # that is assigned to, or a code span holding a statement, starts a
      # statement of its own ("total = price and total = 0").
      def continues?(chain, index, part)
        right = chain[index + 1]
        return false unless right && part.any?(&:code)
        return false if Statements.assign?(tokens[right.last + 1]&.text.to_s) || span_holds?(right, :statement)

        case tokens[chain[index].first].text
        when "is"
          right.first == right.last && (PythonLexer::LITERAL_KEYWORDS.include?(tokens[right.first].text) || own_name?(right) || span?(right.first))
        when "if"
          !prose_operand?(right) && chain[(index + 2)..].any? { |item| item.kind == :op && keyword_at(item.first) == "else" }
        when "and", "or"
          !prose_operand?(right) && !listed?(chain, index, right, part)
        else
          !prose_operand?(right)
        end
      end

      # "and" or "or" naming a second thing. Before code has started (see
      # #started?), that is a code span, one of the student's lines, or a
      # lone name of theirs that ends the chain. After it, only one of the
      # student's lines written whole after another ("compare total = price
      # and print(totl)"): otherwise the operator continues the code.
      def listed?(chain, index, right, part)
        return own_line?(part.first.first, part.last.last) && !own_name?(right) && own_line?(right.first, right.last) if started?(part)

        span?(right.first) || own_line?(right.first, right.last) || (own_name?(right) && chain[index + 2].nil?)
      end

      # Whether the part holds code only a statement or a condition has: an
      # assignment, a comparison, a code span holding either, or a return,
      # yield, raise, del, assert, if, elif or while just before it.
      def started?(part)
        before = keyword_at(part.first.first - 1)
        return true if Statements::SIMPLE.include?(before) || PythonLexer::CONDITION_HEADERS.include?(before)

        part.any? do |item|
          if item.kind == :op
            Statements.assign?(tokens[item.first].text) || COMPARISONS.include?(tokens[item.first].text)
          else
            span_holds?(item, :test) || span_holds?(item, :statement)
          end
        end
      end

      # One of the student's lines, as plain tokens or a code span.
      def own_line?(first, last)
        return @code_spans[tokens[first].start]&.quote if first == last && span?(first)

        @lines.include?(tokens[first..last].map(&:text).join(" "))
      end

      def span_holds?(item, kind)
        item.first == item.last && span?(item.first) && @code_spans[tokens[item.first].start]&.kind == kind
      end

      def prose_operand?(item)
        (item.first == item.last && ProseCode.prose_word?(tokens, item.first, @names)) || file_name?(item)
      end

      def file_name?(item)
        @text && item.last > item.first && @text[tokens[item.first].start...tokens[item.last].finish].match?(Document::FILE_NAME)
      end

      def span?(index) = tokens[index]&.text == CODE_SPAN

      # An operator written inside a code span, between two operands that
      # aren't prose words.
      def written_in_span?(item, left_item, right_item)
        @span_operators.include?(tokens[item.first].start) && left_item && !prose_operand?(left_item) && !prose_operand?(right_item)
      end

      def own_name?(item)
        item.first == item.last && @names.include?(tokens[item.first].text)
      end

      # if, elif and while with a condition and a colon. A one-word
      # condition counts only at the start of a line or after code.
      def condition_headers
        tokens.each_index.filter_map do |i|
          next unless PythonLexer::CONDITION_HEADERS.include?(keyword_at(i))

          last, compound = condition_end(i + 1)
          [ i, last + 1 ] if last && colon_after?(last) && (compound || line_start?(i) || after_code?(i))
        end
      end

      # Operands joined by operators or by and, or, in, is and not. Returns
      # the last index, and whether there was more than one operand.
      def condition_end(index)
        compound = false
        loop do
          while unary_at?(index)
            compound = true
            index += 1
          end
          last = operand_end(index, after_operator: true) or return
          compound ||= last > index
          following = last + 1
          if tokens[following]&.type == :op && OPERATORS.include?(tokens[following].text)
            index = following + 1
          elsif (operator_end = PythonLexer.keyword_operator_end(tokens, following))
            index = operator_end + 1
          else
            return [ last, compound ]
          end
          compound = true
        end
      end

      def unary_at?(index)
        keyword_at(index) == "not" || (tokens[index]&.type == :op && %w[- + ~].include?(tokens[index].text) && tokens[index + 1])
      end

      def for_headers
        tokens.each_index.filter_map do |i|
          next unless keyword_at(i) == "for" && (targets = target_end(i + 1))
          next unless keyword_at(targets + 1) == "in" && (last = operand_end(targets + 2, after_operator: true))

          [ i, last + 1 ] if colon_after?(last)
        end
      end

      def target_end(index)
        if tokens[index]&.type == :name
          last = index
          last += 2 while tokens[last + 1]&.text == "," && tokens[last + 2]&.type == :name
          last
        elsif tokens[index]&.text == "("
          matching(index)
        end
      end

      # A line that starts with a capitalized word after "else:" starts a
      # sentence ("`else:`" then "This catches the rest").
      def bare_headers(code_starts)
        tokens.each_index.filter_map do |i|
          next unless PythonLexer::BARE_HEADERS.include?(keyword_at(i)) && colon_after?(i) && (line_start?(i) || after_code?(i))

          body = i + 2
          [ i, i + 1 ] if tokens[body].nil? || (line_start?(body) && !tokens[body].text.match?(/\A[A-Z][a-z]/)) || code_starts.include?(body) ||
                          Statements::SIMPLE.include?(keyword_at(body)) || Statements::WORDS.include?(keyword_at(body))
        end
      end

      def merge(found)
        found.sort.each_with_object([]) do |(first, last), merged|
          if merged.any? && first <= merged.last[1]
            merged.last[1] = [ merged.last[1], last ].max
          else
            merged << [ first, last ]
          end
        end
      end

      def items
        found = []
        index = 0
        while index < tokens.size
          if (last = operand_end(index, after_operator: found.last&.kind == :op))
            found << Item.new(kind: :operand, first: index, last:, code: code_operand?(index, last))
            index = last + 1
          elsif (last = PythonLexer.keyword_operator_end(tokens, index, PythonLexer::KEYWORD_JOINERS) || span_not(index))
            found << Item.new(kind: :op, first: index, last:, code: false)
            index = last + 1
          else
            kind = tokens[index].type == :op && OPERATORS.include?(tokens[index].text) ? :op : :other
            found << Item.new(kind:, first: index, last: index, code: false)
            index += 1
          end
        end
        found
      end

      # A "not" written at the end of a span joins the operand after it
      # ("`return not` is_busy").
      def span_not(index)
        index if keyword_at(index) == "not" && @span_operators.include?(tokens[index].start)
      end

      # Splits the items into operand (op operand)* chains, then marks the
      # operators that make a chain code. A chain may start with an
      # operator: "= total + price".
      def chains
        result = [ [] ]
        items.each do |item|
          current = result.last
          joins = item.kind == :operand ? current.empty? || current.last.kind == :op : item.kind == :op && current.last&.kind == :operand
          if joins
            current << item
          else
            result << (item.kind == :other ? [] : [ item ])
          end
        end
        result.reject(&:empty?).map { |chain| mark_operators(chain) }
      end

      def mark_operators(chain)
        trailing = []
        trailing.unshift(chain.pop) while chain.last&.kind == :op
        named = chain.any? { |item| item.kind == :op && @span_operators.include?(tokens[item.first].start) }
        joining = chain.each_index.select { |i| chain[i].kind == :op && i.positive? && joins?(chain, i, named) }
        marked = chain.each_with_index.map do |item, i|
          next item unless item.kind == :op

          left = chain[i - 1] if i.positive?
          right = chain[i + 1]
          next item if (joining.empty? || joining == [ i ]) && alone?(item, left, right)

          item.with(code: code_operator?(item.first, left, right) || written_in_span?(item, left, right))
        end
        # A dangling assignment ("set total =") is still code, unless it
        # names the operator ("Python uses = for that").
        dangling = trailing.first
        named = dangling && joining.empty? && alone?(dangling, chain.last, nil)
        dangling && !named && ALWAYS_CODE.include?(tokens[dangling.first].text) ? marked + [ dangling.with(code: true) ] : marked
      end

      # Whether the operator at index joins two operands that aren't prose
      # words, as code does ("ok = ready and done"). Beside an operator in
      # backticks (named), "and" or "or" between two plain words pairs
      # them, as a question does ("is `<=` true or false?", "Does `>=`
      # include or exclude them?"), and a hyphen or slash that isn't code
      # there is a dash ("floor-divide"), so neither makes it code.
      def joins?(chain, index, named)
        left = chain[index - 1]
        right = chain[index + 1]
        return false if prose_operand?(left) || prose_operand?(right)
        return true unless named
        return !(%w[and or].include?(keyword_at(chain[index].first)) && plain_word?(left) && plain_word?(right)) if tokens[chain[index].first].type == :keyword

        code_operator?(chain[index].first, left, right)
      end

      def code_operator?(index, left_item, right_item)
        text = tokens[index].text
        right = right_item.first
        return false if tokens[index].type == :keyword
        return true if ALWAYS_CODE.include?(text)
        return !plain_word?(left_item) && (left_item.code || right_item.code) if left_item && CONTINUING.include?(text)
        return LEADING_CODE.include?(text) || (%w[< >].include?(text) && tokens[right].type == :number) if left_item.nil?

        left = left_item.last
        spaced_left = !adjacent?(left, index)
        spaced_right = !adjacent?(index, right)
        # "2+ more", "5* rating", "A+ work" and "50% of": a count or a grade.
        return !(text.match?(/[+*]/) && !spaced_left && spaced_right && count_or_grade?(left)) if TIGHT_CODE.include?(text)
        return spaced_left || tokens[left].type != :number if text == "%"
        return !prose_operand?(right_item) && ((spaced_left && spaced_right) || division?(left_item, right_item)) if text == "/"

        subtraction?(left_item, right_item, spaced_left && spaced_right)
      end

      # An operator stands alone, and names the operator as a mention names
      # a keyword (the lead ruling after round 8), when no other operator in
      # its chain joins two operands that aren't prose words ("ok = ready
      # and done" is code, "Prefer is over == here" isn't) and nothing only
      # code has is beside it: a number, a string, a call, a code span, one
      # of the student's names or another operator ("-->=<!--"). Written in
      # a span, the words on either side are then prose ("A single `=`
      # stores a value"); written plainly, a prose word or nothing must be
      # on one side ("Use == to compare", "Does <= include equal values?",
      # "== compares, = assigns", "(==)"), since "a = b" is how code is
      # written in a sentence. "total `+=` price" and "Write += price" are
      # code, and so is one after a closing bracket ("(total) = new_val")
      # or in a return ("return a `==` b").
      def alone?(item, left_item, right_item)
        sides = [ left_item, right_item ]
        return false if [ item.first - 1, item.last + 1 ].any? { |near| operator_symbol?(near) } || sides.any? { |side| side && code_side?(side) }
        return false if @openers.key?(item.first - 1) || (left_item && Statements::SIMPLE.include?(keyword_at(left_item.first - 1)))

        @span_operators.include?(tokens[item.first].start) || sides.any? { |side| side.nil? || prose_operand?(side) }
      end

      def operator_symbol?(index)
        index >= 0 && tokens[index]&.type == :op && !NAMING_MARKS.include?(tokens[index].text)
      end

      def code_side?(item)
        item.code || item.last > item.first || own_name?(item) || tokens[item.first].type == :number ||
          PythonLexer::LITERAL_KEYWORDS.include?(tokens[item.first].text)
      end

      # A hyphen subtracts when spaced like arithmetic before a number ("x -
      # 1"), written between a letter and a number ("n-1"), or next to code
      # or one of the student's names ("price - discount"). After a line
      # number ("lines 3 - 5", "line 3 - total = price"), before a prose
      # word ("total - it resets"), spaced after a plain word ("the issue -
      # total = price") or inside a word ("running-total", "full-price") it
      # is a dash.
      def subtraction?(left_item, right_item, spaced)
        return false if line_number?(left_item) || prose_operand?(right_item)
        return true if spaced && tokens[right_item.first].type == :number

        pair = [ tokens[left_item.last], tokens[right_item.first] ]
        return true if !spaced && pair.map(&:type).sort == %i[name number] && pair.any? { |token| token.type == :name && token.text.size == 1 }
        return false if plain_word?(left_item) && (spaced || plain_word?(right_item) || !own_name?(right_item))
        return own_name?(left_item) && own_name?(right_item) if !spaced && pair.all? { |token| token.type == :name } && [ left_item, right_item ].none?(&:code)

        [ left_item, right_item ].any? { |item| item.code || own_name?(item) }
      end

      # A lone word that isn't code or one of the student's names.
      def plain_word?(item)
        item.first == item.last && tokens[item.first].type == :name && !item.code && !own_name?(item)
      end

      def line_number?(item)
        item.first == item.last && tokens[item.first].type == :number && item.first.positive? && LINE_WORDS.include?(tokens[item.first - 1].text)
      end

      def count_or_grade?(index)
        tokens[index].type == :number || tokens[index].text.match?(/\A[A-Z]\z/)
      end

      # An unspaced slash between a name and a number, or next to a call,
      # subscript or one of the student's names, divides: "price/2",
      # "len(xs)/2", "total/count". Between two words or two numbers it
      # doesn't ("input/output", "1/2"), and neither does one before a
      # prose word ("`total = price` / the line inside it").
      def division?(left_item, right_item)
        types = [ left_item, right_item ].map { |item| tokens[item.last].type }
        return true if types.sort == %i[name number]

        [ left_item, right_item ].any? { |item| item.code || own_name?(item) }
      end

      def operand_end(index, after_operator:)
        index += 1 while after_operator && UNARY.include?(tokens[index]&.text) && tokens[index + 1]
        token = tokens[index]
        return unless token

        last =
          if %i[name number].include?(token.type) || PythonLexer::LITERAL_KEYWORDS.include?(token.text) || span?(index)
            index
          elsif PythonLexer::QUOTES.include?(token.text) && (after_operator || !apostrophe?(index))
            quote_end(index, after_operator)
          elsif LITERAL_OPENERS.include?(token.text) || (token.text == "(" && (after_operator || group_called?(index)))
            matching(index)
          end
        last && with_postfix(last)
      end

      # A quoted operand: after an operator, or before one ('"Total: $" +
      # total') or a method ('"Kai" .lower()'). A quoted phrase in a
      # sentence stays prose.
      def quote_end(index, after_operator)
        close = ((index + 1)...[ tokens.size, index + QUOTE_REACH ].min).find { |i| tokens[i].text == tokens[index].text }
        close if close && (after_operator || OPERATORS.include?(tokens[close + 1]&.text) || attribute_at?(close + 1))
      end

      # "(print)(total)" and "(print) (total)": a parenthesized group called
      # like a function.
      def group_called?(index)
        close = matching(index)
        close && tokens[close + 1]&.text == "(" && (adjacent?(close, close + 1) || spaced_call?(close, close + 1))
      end

      # Extends an operand over calls, subscripts and attributes written
      # against it: print(total), names[0], names.append(x). An attribute
      # follows a receiver across a space too (#receiver?).
      def with_postfix(last)
        loop do
          following = last + 1
          if POSTFIX_OPENERS.include?(tokens[following]&.text) && (adjacent?(last, following) || spaced_call?(last, following)) &&
             !plural?(last, following) && (close = matching(following))
            last = close
          elsif attribute_at?(following) && (adjacent?(last, following) || receiver?(last))
            last = following + 1
          else
            return last
          end
        end
      end

      # A dot written against a name: ".strip".
      def attribute_at?(index)
        tokens[index]&.text == "." && tokens[index + 1]&.type == :name && adjacent?(index, index + 1)
      end

      # What a method written after it, spaced or not, is called on: a code
      # span, a closing bracket, a string, one of the student's names or a
      # name no English word is spelled like ("name .strip()", "`clean =
      # name` .strip()", 'input("Name: ") .strip()', '"Kai" .lower()',
      # "user_name .strip()"). After any other word a spaced method is
      # named, not called ("use .strip()", "Try `.strip()`").
      def receiver?(last)
        token = tokens[last]
        span?(last) || AFTER_CODE.include?(token.text) || PythonLexer::QUOTES.include?(token.text) ||
          (token.type == :name && (@names.include?(token.text) || token.text.match?(/[_\d]/)))
      end

      # A method named with empty parentheses and no receiver (".upper()")
      # names the method, as a mention does.
      def code_operand?(first, last)
        return false if method_name?(first, last)

        span?(first) || (LITERAL_OPENERS.include?(tokens[first].text) && last > first + 1) || call_or_subscript?(first, last)
      end

      # A receiver before the dot has already taken the method
      # (#with_postfix), and anything else written against the dot makes it
      # a call.
      def method_name?(first, last)
        last == first + 2 && first.positive? && tokens[first - 1].text == "." && adjacent?(first - 1, first) &&
          !(first > 1 && adjacent?(first - 2, first - 1)) && tokens[first + 1].text == "(" && tokens[last].text == ")" && adjacent?(first, first + 1)
      end

      def call_or_subscript?(first, last)
        (first...last).any? do |i|
          %i[name op].include?(tokens[i].type) && POSTFIX_OPENERS.include?(tokens[i + 1].text) && (adjacent?(i, i + 1) || spaced_call?(i, i + 1)) &&
            (tokens[i].type == :name || POSTFIX_CLOSERS.include?(tokens[i].text)) && !plural?(i, i + 1)
        end
      end

      # "print (total)", "name.strip ()" and "(print) (total)" are still
      # calls. A spaced bracket reads as one after a built-in, an attribute,
      # a parenthesized name or one of the student's functions, when it
      # holds code, not words: "the sum (of all prices)", "the len (in
      # characters)" and "the first price (4.50)" stay prose. Keywords join
      # code ("sum (p for p in prices)"), and words inside a string don't
      # count ('print ("Total is:", total)').
      def spaced_call?(name, opener)
        close = tokens[opener].text == "(" && callable?(name) && matching(opener)
        return false unless close

        inside = unquoted((opener + 1)...close)
        return true if inside.empty?

        !NOT_STARTS.include?(keyword_at(inside.first)) && inside.each_cons(2).none? { |a, b| word?(a) && word?(b) }
      end

      def callable?(index)
        token = tokens[index]
        if token.type == :name
          PythonLexer::BUILTINS.include?(token.text) || @functions.include?(token.text) ||
            (index.positive? && tokens[index - 1].text == "." && adjacent?(index - 1, index))
        elsif token.text == ")"
          opener = @openers[index]
          opener == index - 2 && tokens[index - 1].type == :name
        end
      end

      def unquoted(range)
        quote = nil
        range.reject do |i|
          text = tokens[i].text
          if quote
            quote = nil if text == quote
            true
          elsif PythonLexer.opening_quote?(tokens, i)
            quote = text
            true
          end
        end
      end

      # Two of these side by side are words, not code.
      def word?(index) = %i[name number].include?(tokens[index].type)

      def apostrophe?(index)
        !PythonLexer.opening_quote?(tokens, index)
      end

      # "line(s)" and "box(es)", but not a call to a built-in or to one of
      # the student's functions ("calc(s)").
      def plural?(name, opener)
        tokens[opener].text == "(" && tokens[name].type == :name && !PythonLexer::BUILTINS.include?(tokens[name].text) &&
          !@functions.include?(tokens[name].text) && PLURALS.include?(tokens[opener + 1]&.text) && tokens[opener + 2]&.text == ")"
      end

      def keyword_at(index)
        tokens[index].text if index >= 0 && tokens[index]&.type == :keyword
      end

      def colon_after?(last)
        tokens[last + 1]&.text == ":"
      end

      def line_start?(index)
        index.zero? || @text.nil? || @text[tokens[index - 1].finish...tokens[index].start].include?("\n")
      end

      def after_code?(index)
        index.positive? && (tokens[index - 1].type == :number || AFTER_CODE.include?(tokens[index - 1].text))
      end

      def matching(index)
        @matches[index]
      end

      def adjacent?(left, right)
        tokens[right] && tokens[left].finish == tokens[right].start
      end
    end
  end
end
