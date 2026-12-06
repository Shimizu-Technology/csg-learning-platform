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
      # A string's inside is read as code of its own (#pieces) when it has
      # this many tokens: the fewest a whole protected snippet can have.
      INNER_MIN = 6

      def initialize(text)
        @text = text
        @tokens = unwrap(PythonLexer.join_spelled(PythonLexer.flat(text)))
      end

      def raw = @raw ||= tokens.map(&:text)
      def parser = @parser ||= Statements.new(tokens, text)
      def structural = @structural ||= Structural.form(parser.canonical_stream, text)

      # This stream and the inside of each of its string literals long
      # enough to hold code, as streams of their own. The structural form
      # reads a string as one placeholder, so rule 2 reads what is written
      # inside one this way: a solution can't hide in a string.
      def pieces
        @pieces ||= [ self, *Structural.contents(tokens, text).filter_map do |first, last, formatted|
          next if last - first + 1 < INNER_MIN

          inside = text[tokens[first].start...tokens[last].finish]
          Stream.new(formatted ? inside.tr("{}", "  ") : inside).pieces
        end.flatten ]
      end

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
    # becomes LIT, a string literal becomes one placeholder whatever its
    # quotes, prefix and text (#literals), every comparison becomes CMP,
    # grouping parentheses go, and a run of IDs becomes one, so prose
    # between code tokens doesn't change the form. A literal written before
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
      QUOTE = '"'.freeze
      STRING = "STR".freeze

      module_function

      # text: what the tokens were read from, so a quote pairs only with
      # one on its line (PythonLexer.string_end).
      def form(tokens, text = nil)
        collapse(ungroup(commute(without_identities(literals(tokens, text)).map { |token| symbol(token) })))
      end

      # Every quote reads as one quote mark, so a quote that pairs with no
      # other doesn't depend on its style either.
      def symbol(token)
        case token.type
        when :name then PythonLexer::BUILTINS.include?(token.text) ? token.text : "ID"
        when :number then "LIT"
        when :keyword then PythonLexer::LITERAL_KEYWORDS.include?(token.text) ? "LIT" : token.text
        else
          if COMPARISONS.include?(token.text) then "CMP"
          elsif PythonLexer::QUOTES.include?(token.text) then QUOTE
          else token.text
          end
        end
      end

      # Each string literal as one placeholder, '" STR "', whatever its
      # quotes ('...', "...", triple quotes), prefix and text, so a renamed
      # copy with other data or the other quote still matches. The
      # placeholder is as wide as a one-word string was when the form kept
      # a string's quotes and words, so the run and size thresholds mean
      # what they did, and an empty string is its two quotes, as it was.
      # An f-string keeps each field's expression, in braces and read like
      # any code, after the STR: f"Over by ${total - budget}" reads '" STR {
      # ID - ID } "'.
      def literals(tokens, text)
        read = []
        position = 0
        strings(tokens, text).each do |open, close|
          read.concat(tokens[position...open])
          read.pop if PythonLexer.string_prefix?(tokens, open)
          read << tokens[open]
          read << tokens[open].with(type: :other, text: STRING) if inside(tokens, open, close)
          read.concat(fields(tokens, open, close, text)) if formatted?(tokens, open)
          read << tokens[close]
          position = close + 1
        end
        read.concat(tokens[position..])
      end

      # The [first, last] token indexes of what is inside each string
      # literal that isn't empty, and whether it is an f-string.
      def contents(tokens, text)
        strings(tokens, text).filter_map do |open, close|
          first, last = inside(tokens, open, close)
          [ first, last, formatted?(tokens, open) ] if first
        end
      end

      # The index of each string literal's opening quote and of its closing
      # one (the last quote of a triple quote).
      def strings(tokens, text)
        found = []
        index = 0
        while index < tokens.size
          close = PythonLexer.opening_quote?(tokens, index) && PythonLexer.string_end(tokens, index, text)
          found << [ index, close ] if close
          index = close ? close + 1 : index + 1
        end
        found
      end

      def inside(tokens, open, close)
        quote = PythonLexer.triple?(tokens, open) ? 3 : 1
        [ open + quote, close - quote ] if close - quote >= open + quote
      end

      def formatted?(tokens, index)
        PythonLexer.string_prefix?(tokens, index) && tokens[index - 1].text.downcase.include?("f")
      end

      # Each field's expression in the f-string from open to close, in
      # braces, without its format spec (Fixes::FString finds them), and
      # with the strings inside it read as placeholders too.
      def fields(tokens, open, close, text)
        string = Fixes::FString.new(tokens, open)
        runs = [ [] ]
        ((open + 1)...close).each do |index|
          inner = string.inner?
          if string.in_field?(tokens, index) || inner || string.inner?
            runs.last << tokens[index]
          elsif runs.last.any?
            runs << []
          end
        end
        runs.reject(&:empty?).flat_map { |run| [ run.first.with(type: :op, text: "{"), *literals(run, text), run.last.with(type: :op, text: "}") ] }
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
      # count there, and a string literal's words are already its
      # placeholder. A literal keyword is already LIT.
      def signals(symbols, keywords: false)
        symbols.each_with_index.count do |symbol, index|
          SIGNAL.include?(symbol) || (PythonLexer::BUILTINS.include?(symbol) && symbols[index + 1] == "(") ||
            (keywords && (symbol == ":" || PythonLexer::KEYWORDS.include?(symbol)))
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
