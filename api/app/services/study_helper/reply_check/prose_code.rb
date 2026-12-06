module StudyHelper
  class ReplyCheck
    # Finds code written plainly inside a sentence, such as "change it to
    # total = total + price" or "try print(total)".
    #
    # Prose tokens are read as chains of operands joined by operators. A
    # chain is code when it has a call or subscript, or an operator that
    # prose doesn't use the same way. A hyphen, or a slash without spaces,
    # only continues a chain that is already code, so "2-3 hints", "and/or"
    # and "the loop - it runs" stay prose.
    class ProseCode
      Item = Data.define(:kind, :first, :last, :code)

      ALWAYS_CODE = %w[= == != <= >= += -= *= /= //= %= **= := ** //].to_set.freeze
      SYMMETRIC_CODE = %w[+ * % < >].to_set.freeze
      CONTINUES = %w[- /].to_set.freeze
      OPERATORS = ALWAYS_CODE | SYMMETRIC_CODE | CONTINUES
      QUOTES = %w[" '].freeze
      CLOSERS = { "(" => ")", "[" => "]", "{" => "}" }.freeze
      POSTFIX_OPENERS = [ "(", "[" ].freeze
      POSTFIX_CLOSERS = [ ")", "]" ].freeze
      LITERAL_OPENERS = [ "[", "{" ].freeze
      QUOTE_REACH = 40

      # Returns [first, last] token index pairs, one for each code run.
      def self.spans(tokens)
        new(tokens).spans
      end

      def initialize(tokens)
        @tokens = tokens
      end

      def spans
        chains.filter_map do |chain|
          [ chain.first.first, chain.last.last ] if chain.any?(&:code)
        end
      end

      private

      attr_reader :tokens

      def items
        found = []
        index = 0
        while index < tokens.size
          if (last = operand_end(index, expecting: found.last&.kind == :op))
            found << Item.new(kind: :operand, first: index, last:, code: call_or_subscript?(index, last))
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
        result.map { |chain| mark_operators(chain) }
      end

      def mark_operators(chain)
        chain = chain[0...-1] while chain.last&.kind == :op
        chain.each_with_index.map do |item, i|
          item.kind == :op ? item.with(code: code_operator?(item.first, chain[i - 1].last, chain[i + 1].first)) : item
        end
      end

      def code_operator?(index, left, right)
        text = tokens[index].text
        spaced_left = !adjacent?(left, index)
        spaced_right = !adjacent?(index, right)
        return true if ALWAYS_CODE.include?(text)
        return spaced_left == spaced_right if SYMMETRIC_CODE.include?(text)
        return spaced_left && spaced_right if text == "/"

        spaced_left && spaced_right && [ tokens[left], tokens[right] ].any? { |t| t.type == :number }
      end

      def operand_end(index, expecting:)
        token = tokens[index]
        last =
          if %i[name number].include?(token.type) || PythonLexer::LITERAL_KEYWORDS.include?(token.text)
            index
          elsif QUOTES.include?(token.text)
            ((index + 1)...[ tokens.size, index + QUOTE_REACH ].min).find { |i| tokens[i].text == token.text }
          elsif LITERAL_OPENERS.include?(token.text) || (token.text == "(" && expecting)
            matching(index)
          elsif token.text == "-" && expecting && adjacent?(index, index + 1)
            operand_end(index + 1, expecting: false)
          end
        last && with_postfix(last)
      end

      # Extends an operand over calls, subscripts and attributes written
      # against it: print(total), names[0], names.append(x).
      def with_postfix(last)
        loop do
          following = last + 1
          if POSTFIX_OPENERS.include?(tokens[following]&.text) && adjacent?(last, following) && (close = matching(following))
            last = close
          elsif tokens[following]&.text == "." && tokens[following + 1]&.type == :name &&
                adjacent?(last, following) && adjacent?(following, following + 1)
            last = following + 1
          else
            return last
          end
        end
      end

      def call_or_subscript?(first, last)
        (first...last).any? do |i|
          %i[name op].include?(tokens[i].type) && POSTFIX_OPENERS.include?(tokens[i + 1].text) && adjacent?(i, i + 1) &&
            (tokens[i].type == :name || POSTFIX_CLOSERS.include?(tokens[i].text))
        end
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
