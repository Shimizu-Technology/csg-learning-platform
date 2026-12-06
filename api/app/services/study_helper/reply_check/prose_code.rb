module StudyHelper
  class ReplyCheck
    # Finds code written plainly in text that isn't marked as code: a
    # paragraph ("change it to total = total + price"), a comment, or the
    # inside of a string literal. Line breaks are spaces here, so a
    # statement split across lines is still one run.
    #
    # Prose tokens are read as chains of operands joined by operators. A
    # chain is code when it has a call, subscript or bracketed literal, or an
    # operator that prose doesn't use the same way. Quotes don't hide what's
    # between them. A hyphen or a slash makes a chain code only when spaced
    # like arithmetic ("x - 1", "a / b"), so "2-3 hints", "and/or", "line 3 -
    # what happens" and "the loop - it runs" stay prose, and so does "50% of".
    # Statement headers count too: "for x in xs:", "if not done:", "else:".
    # A header that is one keyword and a colon, or "if" with a single word
    # ("else:", "if done:"), counts only at the start of a line or right
    # after code, so "here's what to try:" and "if so:" stay prose.
    class ProseCode
      Item = Data.define(:kind, :first, :last, :code)

      ALWAYS_CODE = %w[= == != <= >= += -= *= /= //= %= **= &= |= ^= @= >>= <<= := ** // << >>].to_set.freeze
      # Code between two operands however they are spaced, except "2+ more"
      # and "5* rating".
      TIGHT_CODE = %w[+ * < >].to_set.freeze
      DASHES = %w[- /].to_set.freeze
      OPERATORS = ALWAYS_CODE | TIGHT_CODE | DASHES | [ "%" ]
      # Operators that make code even with nothing before them: "+ price",
      # "* 0.9". "<" and ">" do only before a number, so "<module>" stays.
      LEADING_CODE = %w[+ *].to_set.freeze
      UNARY = %w[- + ~ not].to_set.freeze
      QUOTES = %w[" '].to_set.freeze
      CLOSERS = { "(" => ")", "[" => "]", "{" => "}" }.freeze
      POSTFIX_OPENERS = [ "(", "[" ].freeze
      POSTFIX_CLOSERS = [ ")", "]" ].freeze
      LITERAL_OPENERS = [ "[", "{" ].freeze
      HEADERS = %w[if elif while].to_set.freeze
      BARE_HEADERS = %w[else try finally].to_set.freeze
      CONDITION_KEYWORDS = %w[and or in is].to_set.freeze
      AFTER_CODE = [ ")", "]", "}" ].to_set.freeze
      # "line(s)" and "box(es)" are plurals, not calls.
      PLURALS = %w[s es].to_set.freeze
      QUOTE_REACH = 40

      # Returns [first, last] token index pairs, one for each code run.
      def self.spans(tokens, text = nil)
        new(tokens, text).spans
      end

      def initialize(tokens, text)
        @tokens = tokens
        @text = text
        @matches = {}
        pair_brackets
      end

      def spans
        merge(chains.filter_map { |chain| chain_span(chain) } + condition_headers + for_headers + bare_headers)
      end

      private

      attr_reader :tokens

      def chain_span(chain)
        [ chain.first.first, chain.last.last ] if chain.any?(&:code)
      end

      # if, elif and while with a condition and a colon. A one-word
      # condition counts only at the start of a line or after code.
      def condition_headers
        tokens.each_index.filter_map do |i|
          next unless HEADERS.include?(keyword_at(i))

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
          elsif CONDITION_KEYWORDS.include?(keyword_at(following))
            index = following + 1
            index += 1 if keyword_at(index) == "not"
          elsif keyword_at(following) == "not" && keyword_at(following + 1) == "in"
            index = following + 2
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
          next unless keyword_at(targets + 1) == "in" && (last = operand_end(targets + 2, after_operator: false))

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

      def bare_headers
        tokens.each_index.filter_map do |i|
          [ i, i + 1 ] if BARE_HEADERS.include?(keyword_at(i)) && colon_after?(i) && (line_start?(i) || after_code?(i))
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
          else
            kind = tokens[index].type == :op && OPERATORS.include?(tokens[index].text) ? :op : :other
            found << Item.new(kind:, first: index, last: index, code: false)
            index += 1
          end
        end
        found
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
        marked = chain.each_with_index.map do |item, i|
          next item unless item.kind == :op

          item.with(code: code_operator?(item.first, i.positive? ? chain[i - 1].last : nil, chain[i + 1].first))
        end
        # A dangling assignment ("set total =") is still code.
        dangling = trailing.first
        dangling && ALWAYS_CODE.include?(tokens[dangling.first].text) ? marked + [ dangling.with(code: true) ] : marked
      end

      def code_operator?(index, left, right)
        text = tokens[index].text
        return true if ALWAYS_CODE.include?(text)
        return LEADING_CODE.include?(text) || (%w[< >].include?(text) && tokens[right].type == :number) if left.nil?

        spaced_left = !adjacent?(left, index)
        spaced_right = !adjacent?(index, right)
        return !(text.match?(/[+*]/) && !spaced_left && spaced_right) if TIGHT_CODE.include?(text)
        return spaced_left == spaced_right if text == "%"
        return spaced_left && spaced_right if text == "/"

        spaced_left && spaced_right && tokens[right].type == :number
      end

      def operand_end(index, after_operator:)
        index += 1 while after_operator && UNARY.include?(tokens[index]&.text) && tokens[index + 1]
        token = tokens[index]
        return unless token

        last =
          if %i[name number].include?(token.type) || PythonLexer::LITERAL_KEYWORDS.include?(token.text)
            index
          elsif QUOTES.include?(token.text) && (after_operator || !apostrophe?(index))
            quote_end(index, after_operator)
          elsif LITERAL_OPENERS.include?(token.text) || (token.text == "(" && (after_operator || group_called?(index)))
            matching(index)
          end
        last && with_postfix(last)
      end

      # A quoted operand: after an operator, or before one ('"Total: $" +
      # total'). A quoted phrase in a sentence stays prose.
      def quote_end(index, after_operator)
        close = ((index + 1)...[ tokens.size, index + QUOTE_REACH ].min).find { |i| tokens[i].text == tokens[index].text }
        close if close && (after_operator || OPERATORS.include?(tokens[close + 1]&.text))
      end

      # "(print)(total)": a parenthesized group called like a function.
      def group_called?(index)
        close = matching(index)
        close && tokens[close + 1]&.text == "(" && adjacent?(close, close + 1)
      end

      # Extends an operand over calls, subscripts and attributes written
      # against it: print(total), names[0], names.append(x).
      def with_postfix(last)
        loop do
          following = last + 1
          if POSTFIX_OPENERS.include?(tokens[following]&.text) && (adjacent?(last, following) || spaced_call?(last, following)) &&
             !plural?(last, following) && (close = matching(following))
            last = close
          elsif tokens[following]&.text == "." && tokens[following + 1]&.type == :name &&
                adjacent?(last, following) && adjacent?(following, following + 1)
            last = following + 1
          else
            return last
          end
        end
      end

      def code_operand?(first, last)
        (LITERAL_OPENERS.include?(tokens[first].text) && last > first + 1) || call_or_subscript?(first, last)
      end

      def call_or_subscript?(first, last)
        (first...last).any? do |i|
          %i[name op].include?(tokens[i].type) && POSTFIX_OPENERS.include?(tokens[i + 1].text) && (adjacent?(i, i + 1) || spaced_call?(i, i + 1)) &&
            (tokens[i].type == :name || POSTFIX_CLOSERS.include?(tokens[i].text)) && !plural?(i, i + 1)
        end
      end

      # "print (total)" is still a call. A built-in followed by a spaced
      # bracket reads as one when the bracket holds code, not words: "the sum
      # (of all prices)" stays prose. Words inside a string don't count:
      # 'print ("Total is:", total)' is a call.
      def spaced_call?(name, opener)
        close = tokens[opener].text == "(" && PythonLexer::BUILTINS.include?(tokens[name].text) && matching(opener)
        close && unquoted((opener + 1)...close).each_cons(2).none? { |a, b| word?(a) && word?(b) }
      end

      def unquoted(range)
        quote = nil
        range.reject do |i|
          text = tokens[i].text
          if quote
            quote = nil if text == quote
            true
          elsif QUOTES.include?(text) && !apostrophe?(i)
            quote = text
            true
          end
        end
      end

      def word?(index) = %i[name number keyword].include?(tokens[index].type)

      def apostrophe?(index)
        index.positive? && %i[name number].include?(tokens[index - 1].type) && adjacent?(index - 1, index)
      end

      def plural?(name, opener)
        tokens[opener].text == "(" && tokens[name].type == :name && !PythonLexer::BUILTINS.include?(tokens[name].text) &&
          PLURALS.include?(tokens[opener + 1]&.text) && tokens[opener + 2]&.text == ")"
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

      def pair_brackets
        open = Hash.new { |hash, key| hash[key] = [] }
        tokens.each_with_index do |token, index|
          if CLOSERS.key?(token.text)
            open[token.text] << index
          elsif (opener = CLOSERS.key(token.text)) && (start = open[opener].pop)
            @matches[start] = index
          end
        end
      end

      def adjacent?(left, right)
        tokens[right] && tokens[left].finish == tokens[right].start
      end
    end
  end
end
