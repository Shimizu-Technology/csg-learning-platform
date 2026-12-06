require "set"

module StudyHelper
  class ReplyCheck
    # A whole text as one flat token stream: the reply, a piece of protected
    # text or exempt text, with markup gone and line breaks no more than
    # spaces (Document builds the text). Rules 2, 3 and 4 read it whole, so
    # where code sits, how it is formatted and how it is split across lines
    # can't hide it.
    class Stream
      attr_reader :text, :tokens

      # Letters spelled out with spaces between them read as the word they
      # spell: "p r i n t" is print.
      SPELLED = 3

      def initialize(text)
        @text = text
        @tokens = join_spelled(PythonLexer.flat(text))
      end

      def raw = @raw ||= tokens.map(&:text)
      def parser = @parser ||= Statements.new(tokens, text)
      def structural = @structural ||= Structural.form(parser.canonical_stream)

      # Each statement in canonical form (see Statements#canonical_stream).
      def statements
        @statements ||= parser.segments.map { |first, last| Statements.new(tokens[first..last], text).canonical_stream }
      end

      private

      def join_spelled(tokens)
        tokens.slice_when { |left, right| !(letter?(left) && letter?(right) && right.start - left.finish == 1) }.flat_map do |run|
          next run if run.size < SPELLED || !letter?(run.first)

          word = run.map(&:text).join
          [ run.first.with(type: PythonLexer.name_type(word), text: word, finish: run.last.finish) ]
        end
      end

      def letter?(token)
        token.text.size == 1 && token.text.match?(/[[:alnum:]_]/)
      end
    end

    # The structural form compares code with names and literal values
    # ignored: a name becomes ID (a built-in keeps its spelling, since
    # renaming it would break the program), a number or True/False/None
    # becomes LIT, grouping parentheses go, and a run of IDs becomes one, so
    # the words of a string, or prose between code tokens, don't change the
    # form.
    module Structural
      # Tokens that only code uses. A structural n-gram is compared only
      # when it has at least two of these (a built-in call counts too), so
      # two sentences with the same shape never match.
      SIGNAL = %w[= == != < > <= >= + - * / // % ** [ ] { } @ & | ^ ~ << >> :=].to_set.freeze
      CALL_BEFORE = [ "ID", ")", "]" ].to_set.freeze

      module_function

      def form(tokens)
        collapse(ungroup(tokens.map { |token| symbol(token) }))
      end

      def symbol(token)
        case token.type
        when :name then PythonLexer::BUILTINS.include?(token.text) ? token.text : "ID"
        when :number then "LIT"
        when :keyword then PythonLexer::LITERAL_KEYWORDS.include?(token.text) ? "LIT" : token.text
        else token.text
        end
      end

      def signals(symbols)
        symbols.each_with_index.count do |symbol, index|
          SIGNAL.include?(symbol) || (PythonLexer::BUILTINS.include?(symbol) && symbols[index + 1] == "(")
        end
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
