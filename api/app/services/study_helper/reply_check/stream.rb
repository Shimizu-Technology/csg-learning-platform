require "set"

module StudyHelper
  class ReplyCheck
    # A text as one flat token stream, with line breaks no more than spaces:
    # a whole reply, piece of protected text or exempt text for rule 2, or
    # one piece of code for rules 3 and 4 (Document builds both). Code span
    # and fence markers are gone and everything else reads as written, so
    # where code sits, how it is formatted and how it is split across lines
    # can't hide it.
    class Stream
      attr_reader :text, :tokens

      UNWRAP_PASSES = 4

      def initialize(text)
        @text = text
        @tokens = unwrap(PythonLexer.join_spelled(PythonLexer.flat(text)))
      end

      def raw = @raw ||= tokens.map(&:text)
      def parser = @parser ||= Statements.new(tokens, text)
      def structural = @structural ||= Structural.form(parser.canonical_stream)

      # Each statement in canonical form (see Statements#canonical_stream).
      def statements
        @statements ||= parser.segments.map { |first, last| Statements.new(tokens[first..last], text).canonical_stream }
      end

      private

      # Parentheses around a single name or number, other than a call's,
      # are dropped: "(print) (total)" reads as print (total), and
      # "print((total))" as print(total).
      def unwrap(tokens)
        UNWRAP_PASSES.times do
          dropped = Set.new
          tokens.each_cons(3).with_index do |(open, inner, close), index|
            next unless open.text == "(" && close.text == ")" && %i[name number keyword].include?(inner.type)
            next if index.positive? && called?(tokens[index - 1])

            dropped << index << (index + 2) unless dropped.include?(index)
          end
          return tokens if dropped.empty?

          tokens = tokens.reject.with_index { |_, index| dropped.include?(index) }
        end
        tokens
      end

      # A parenthesis after a name or a closing bracket is a call's.
      def called?(token)
        token.type == :name || [ ")", "]" ].include?(token.text)
      end
    end

    # The structural form compares code with names and literal values
    # ignored: a name becomes ID (a built-in keeps its spelling, since
    # renaming it would break the program), a number or True/False/None
    # becomes LIT, every comparison becomes CMP, grouping parentheses go,
    # and a run of IDs becomes one, so the words of a string, or prose
    # between code tokens, don't change the form. A literal written before
    # a name in a sum or product moves after it ("0.9 * item" is "item *
    # 0.9"), and an operation that changes nothing ("+ 0", "and True") is
    # dropped, so a flipped condition or reordered operands still match.
    module Structural
      # Tokens that only code uses. A structural n-gram is compared only
      # when it has at least two of these (a built-in call counts too, and
      # in code its keywords and colons: #signals), so two sentences with
      # the same shape never match.
      SIGNAL = %w[= CMP + - * / // % ** [ ] { } @ & | ^ ~ << >> :=].to_set.freeze
      CALL_BEFORE = [ "ID", ")", "]" ].to_set.freeze
      COMPARISONS = %w[== != < > <= >=].to_set.freeze
      COMMUTATIVE = %w[+ *].to_set.freeze
      # Operators that bind tighter than the one being moved past, so "a /
      # 2 * b" keeps its order.
      TIGHTER = [ "*", "/", "//", "%", "**", "@", ".", "(", "[" ].to_set.freeze
      IDENTITIES = { "+" => %w[0 0.0], "-" => %w[0 0.0], "*" => %w[1 1.0], "/" => %w[1 1.0], "and" => %w[True], "or" => %w[False] }.freeze

      module_function

      def form(tokens)
        collapse(ungroup(commute(without_identities(tokens).map { |token| symbol(token) })))
      end

      def symbol(token)
        case token.type
        when :name then PythonLexer::BUILTINS.include?(token.text) ? token.text : "ID"
        when :number then "LIT"
        when :keyword then PythonLexer::LITERAL_KEYWORDS.include?(token.text) ? "LIT" : token.text
        else COMPARISONS.include?(token.text) ? "CMP" : token.text
        end
      end

      # Drops "+ 0", "* 1", "and True" and the like where nothing tighter
      # follows and an operand comes before, however many in a row ("+ 0 +
      # 0").
      def without_identities(tokens)
        dropped = Set.new
        kept = nil
        tokens.each_with_index do |op, index|
          value = tokens[index + 1]
          if value && kept && operand?(kept) && IDENTITIES.fetch(op.text, []).include?(value.text) && !dropped.include?(index) &&
             !TIGHTER.include?(tokens[index + 2]&.text)
            dropped << index << (index + 1)
          end
          kept = op unless dropped.include?(index)
        end
        dropped.empty? ? tokens : tokens.reject.with_index { |_, index| dropped.include?(index) }
      end

      def operand?(token)
        %i[name number].include?(token.type) || PythonLexer::LITERAL_KEYWORDS.include?(token.text) || [ ")", "]", "}" ].include?(token.text)
      end

      # LIT + ID and LIT * ID become ID + LIT and ID * LIT when nothing
      # tighter sits on either side.
      def commute(symbols)
        symbols = symbols.dup
        index = 0
        while index + 2 < symbols.size
          literal, op, name = symbols[index, 3]
          if literal == "LIT" && COMMUTATIVE.include?(op) && name == "ID" &&
             !(index.positive? && TIGHTER.include?(symbols[index - 1])) && !TIGHTER.include?(symbols[index + 3])
            symbols[index] = "ID"
            symbols[index + 2] = "LIT"
            index += 3
          else
            index += 1
          end
        end
        symbols
      end

      # keywords: the symbols are code, so its statement keywords (def,
      # elif, return and the rest), keyword operators and colons count too,
      # and code built on them ("def ID ( ID ) : return not ID") has a
      # shape. Prose uses these as words and punctuation, so they never
      # count there, nor inside a string literal where inside (#in_strings)
      # marks one. A literal keyword is already LIT.
      def signals(symbols, keywords: false, inside: nil)
        symbols.each_with_index.count do |symbol, index|
          SIGNAL.include?(symbol) || (PythonLexer::BUILTINS.include?(symbol) && symbols[index + 1] == "(") ||
            (keywords && !inside&.[](index) && (symbol == ":" || PythonLexer::KEYWORDS.include?(symbol)))
        end
      end

      # Whether each symbol is inside a string literal (its quotes
      # included): from an opening quote to the same quote again.
      def in_strings(symbols)
        quote = nil
        symbols.map do |symbol|
          if PythonLexer::QUOTES.include?(symbol) && (quote.nil? || quote == symbol)
            quote = quote ? nil : symbol
            true
          else
            !quote.nil?
          end
        end
      end

      # A single header line and nothing else: "def ID ( ID ) :".
      def header?(symbols)
        PythonLexer::BLOCK_HEADERS.include?(symbols.first) && symbols.index(":") == symbols.size - 1
      end

      # Drops grouping parentheses and keeps a call's: "(price * 0.9)" and
      # "price * 0.9" have the same form.
      def ungroup(symbols)
        dropped = Set.new
        open = []
        symbols.each_with_index do |symbol, index|
          if symbol == "("
            before = symbols[index - 1] if index.positive?
            open << [ index, CALL_BEFORE.include?(before) || PythonLexer::BUILTINS.include?(before) ]
          elsif symbol == ")" && (pair = open.pop)
            dropped << pair.first << index unless pair.last
          end
        end
        dropped.empty? ? symbols : symbols.reject.with_index { |_, index| dropped.include?(index) }
      end

      def collapse(symbols)
        symbols.chunk_while { |left, right| left == "ID" && right == "ID" }.map(&:first)
      end
    end
  end
end
