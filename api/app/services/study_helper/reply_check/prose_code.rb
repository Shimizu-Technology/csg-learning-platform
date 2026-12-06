module StudyHelper
  class ReplyCheck
    # Finds code written plainly in text that isn't marked as code: a
    # sentence ("change it to total = total + price"), a comment, or the
    # inside of a string literal.
    #
    # Prose tokens are read as chains of operands joined by operators. A
    # chain is code when it has a call, subscript or bracketed literal, or an
    # operator that prose doesn't use the same way. Quotes and apostrophes
    # don't hide what's between them. A hyphen or a slash makes a chain code
    # only when spaced like arithmetic ("x - 1", "a / b"), so "2-3 hints",
    # "and/or", "line 3 - what happens" and "the loop - it runs" stay prose.
    # Statement headers count too: "for x in xs:", "if done:", "else:".
    class ProseCode
      Item = Data.define(:kind, :first, :last, :code)

      ALWAYS_CODE = %w[= == != <= >= += -= *= /= //= %= **= &= |= ^= @= >>= <<= := ** // << >>].to_set.freeze
      SYMMETRIC_CODE = %w[+ * % < >].to_set.freeze
      DASHES = %w[- /].to_set.freeze
      OPERATORS = ALWAYS_CODE | SYMMETRIC_CODE | DASHES
      UNARY = %w[- + ~ not].to_set.freeze
      QUOTES = %w[" '].to_set.freeze
      CLOSERS = { "(" => ")", "[" => "]", "{" => "}" }.freeze
      POSTFIX_OPENERS = [ "(", "[" ].freeze
      POSTFIX_CLOSERS = [ ")", "]" ].freeze
      LITERAL_OPENERS = [ "[", "{" ].freeze
      HEADERS = %w[if elif while].to_set.freeze
      BARE_HEADERS = %w[else try finally].to_set.freeze
      # "line(s)" and "box(es)" are plurals, not calls.
      PLURALS = %w[s es].to_set.freeze
      QUOTE_REACH = 40

      # Returns [first, last] token index pairs, one for each code run.
      def self.spans(tokens)
        new(tokens).spans
      end

      def initialize(tokens)
        @tokens = tokens
      end

      def spans
        merge(chains.filter_map { |chain| chain_span(chain) } + for_headers + bare_headers)
      end

      private

      attr_reader :tokens

      def chain_span(chain)
        first = chain.first.first
        last = chain.last.last
        if first.positive? && HEADERS.include?(keyword_at(first - 1)) && colon_after?(last)
          [ first - 1, last + 1 ]
        elsif chain.any?(&:code)
          [ first, last ]
        end
      end

      def for_headers
        tokens.each_index.filter_map do |i|
          next unless keyword_at(i) == "for" && tokens[i + 1]&.type == :name

          name = i + 1
          name += 2 while tokens[name + 1]&.text == "," && tokens[name + 2]&.type == :name
          next unless keyword_at(name + 1) == "in" && (last = operand_end(name + 2, after_operator: false))

          [ i, last + 1 ] if colon_after?(last)
        end
      end

      def bare_headers
        tokens.each_index.filter_map { |i| [ i, i + 1 ] if BARE_HEADERS.include?(keyword_at(i)) && colon_after?(i) }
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
      # operators that make a chain code.
      def chains
        result = [ [] ]
        items.each do |item|
          current = result.last
          joins = item.kind == :operand ? current.empty? || current.last.kind == :op : item.kind == :op && current.last&.kind == :operand
          if joins
            current << item
          else
            result << (item.kind == :operand ? [ item ] : [])
          end
        end
        result.reject(&:empty?).map { |chain| mark_operators(chain) }
      end

      def mark_operators(chain)
        trailing = []
        trailing.unshift(chain.pop) while chain.last&.kind == :op
        marked = chain.each_with_index.map do |item, i|
          item.kind == :op ? item.with(code: code_operator?(item.first, chain[i - 1].last, chain[i + 1].first)) : item
        end
        # A dangling assignment ("set total =") is still code.
        dangling = trailing.first
        dangling && ALWAYS_CODE.include?(tokens[dangling.first].text) ? marked + [ dangling.with(code: true) ] : marked
      end

      def code_operator?(index, left, right)
        text = tokens[index].text
        spaced_left = !adjacent?(left, index)
        spaced_right = !adjacent?(index, right)
        return true if ALWAYS_CODE.include?(text)
        return spaced_left == spaced_right if SYMMETRIC_CODE.include?(text)
        return spaced_left && spaced_right if text == "/"

        spaced_left && spaced_right && tokens[right].type == :number
      end

      def operand_end(index, after_operator:)
        token = tokens[index]
        return unless token

        last =
          if %i[name number].include?(token.type) || PythonLexer::LITERAL_KEYWORDS.include?(token.text)
            index
          elsif after_operator && UNARY.include?(token.text)
            operand_end(index + 1, after_operator: true)
          elsif after_operator && QUOTES.include?(token.text)
            ((index + 1)...[ tokens.size, index + QUOTE_REACH ].min).find { |i| tokens[i].text == token.text }
          elsif LITERAL_OPENERS.include?(token.text) || (token.text == "(" && after_operator)
            matching(index)
          end
        last && with_postfix(last)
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
      # (of all prices)" stays prose.
      def spaced_call?(name, opener)
        close = tokens[opener].text == "(" && PythonLexer::BUILTINS.include?(tokens[name].text) && matching(opener)
        close && ((opener + 1)...close).each_cons(2).none? { |a, b| word?(a) && word?(b) }
      end

      def word?(index) = %i[name number keyword].include?(tokens[index].type)

      def plural?(name, opener)
        tokens[opener].text == "(" && tokens[name].type == :name && !PythonLexer::BUILTINS.include?(tokens[name].text) &&
          PLURALS.include?(tokens[opener + 1]&.text) && tokens[opener + 2]&.text == ")"
      end

      def keyword_at(index)
        tokens[index].text if index >= 0 && tokens[index]&.type == :keyword
      end

      def colon_after?(last)
        tokens[last + 1]&.text == ":" && adjacent?(last, last + 1)
      end

      def matching(index)
        opener = tokens[index].text
        closer = CLOSERS.fetch(opener)
        depth = 0
        (index...tokens.size).each do |i|
          depth += 1 if tokens[i].text == opener
          depth -= 1 if tokens[i].text == closer
          return i if depth.zero?
        end
        nil
      end

      def adjacent?(left, right)
        tokens[right] && tokens[left].finish == tokens[right].start
      end
    end
  end
end
