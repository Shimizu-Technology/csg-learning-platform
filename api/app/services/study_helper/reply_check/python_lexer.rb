require "set"
require "strscan"

module StudyHelper
  class ReplyCheck
    # A small, tolerant Python tokenizer for the reply check (v1 courses are
    # Python). It never raises: text that isn't valid Python still yields
    # tokens, so prose, half-written code and tracebacks can all be compared.
    #
    # Code mode reads string literals and comments (a comment's text, without
    # the #, is kept: comments are content). Prose mode reads neither, because
    # a sentence with an apostrophe or a "#1" isn't code. Either way, #raw
    # splits a string literal into its quotes and words, so print("hi") gives
    # the same raw tokens in a sentence as in a code block.
    module PythonLexer
      Token = Data.define(:type, :text, :start, :finish)

      # match and case are soft keywords: they're common variable names.
      KEYWORDS = %w[
        False None True and as assert async await break class continue def del elif else except
        finally for from global if import in is lambda nonlocal not or pass raise return try while
        with yield
      ].to_set.freeze

      LITERAL_KEYWORDS = %w[False None True].to_set.freeze

      # Built-in names keep their spelling in the structural form: renaming
      # them would break the program, so they aren't a way to disguise code.
      BUILTINS = %w[
        abs all any bool dict enumerate filter float format input int isinstance len list map max
        min open print range reversed round set sorted str sum tuple type zip
      ].to_set.freeze

      AUGMENTED = %w[**= //= >>= <<= += -= *= /= %= &= |= ^= @=].to_set.freeze

      OPERATORS = %w[
        **= //= >>= <<= -> := ... ** // == != <= >= += -= *= /= %= &= |= ^= @= << >>
        + - * / % @ & | ^ ~ < > ( ) [ ] { } , : ; . = !
      ].freeze

      STRING_PREFIX = /(?:[rRbBuUfF]|[rR][bBfF]|[bBfF][rR])?/
      STRING = /#{STRING_PREFIX}(?:"""(?:\\.|[^\\])*?"""|'''(?:\\.|[^\\])*?'''|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*')/m
      NUMBER = /0[xX][0-9a-fA-F_]+|0[bB][01_]+|0[oO][0-7_]+|\d[\d_]*(?:\.\d+)?(?:[eE][+-]?\d+)?[jJ]?|\.\d+(?:[eE][+-]?\d+)?/
      NAME = /[[:alpha:]_][[:alnum:]_]*/
      OPERATOR = Regexp.union(OPERATORS)
      COMMENT = /#([^\n]*)/

      module_function

      def tokens(text, mode: :code)
        source = text.to_s
        scanner = StringScanner.new(source)
        found = []
        until scanner.eos?
          next if scanner.skip(/\s+/)

          start = scanner.charpos
          type, value =
            if mode == :code && scanner.scan(COMMENT) then [ :comment, scanner[1] ]
            elsif mode == :code && (value = scanner.scan(STRING)) then [ :string, value ]
            elsif (value = scanner.scan(NAME)) then [ name_type(value), value ]
            elsif (value = scanner.scan(NUMBER)) then [ :number, value ]
            elsif (value = scanner.scan(OPERATOR)) then [ :op, value ]
            else [ :other, scanner.getch ]
            end
          found << Token.new(type:, text: value, start:, finish: scanner.charpos)
        end
        found
      end

      def name_type(value)
        KEYWORDS.include?(value) ? :keyword : :name
      end

      # Raw tokens: the code as written, with whitespace gone and comments
      # reduced to their words.
      def raw(tokens)
        tokens.flat_map do |token|
          case token.type
          when :string then words(token.text)
          when :comment then words(token.text)
          else [ token.text ]
          end
        end
      end

      # Structural tokens: names and literal values become placeholders, so
      # renamed variables and changed data still compare equal.
      def structural(tokens)
        tokens.filter_map do |token|
          case token.type
          when :comment then nil
          when :name then BUILTINS.include?(token.text) ? token.text : "ID"
          when :number, :string then "LIT"
          when :keyword then LITERAL_KEYWORDS.include?(token.text) ? "LIT" : token.text
          else token.text
          end
        end
      end

      # The tokens of prose, for the raw stream. A # is Markdown or a comment
      # marker, never content.
      def words(text)
        tokens(text, mode: :prose).map(&:text).reject { |word| word == "#" }
      end

      # A name the student made up: not a keyword or a built-in.
      def own_name?(text)
        text.match?(/\A[[:alpha:]][[:alnum:]_]*\z|\A_[[:alnum:]_]+\z/) && !KEYWORDS.include?(text) && !BUILTINS.include?(text)
      end

      # The text inside a string literal, which is read again for code. An
      # f-string's fields stay in, without their braces.
      def string_content(literal)
        prefix = literal[/\A[[:alpha:]]*/]
        body = literal[prefix.size..]
        quote = body.start_with?('"""', "'''") ? 3 : 1
        content = body[quote...-quote].to_s
        prefix.match?(/f/i) ? content.tr("{}", "  ") : content
      end

      def indent(line)
        line[/\A[ \t]*/].gsub("\t", "    ").size
      end
    end
  end
end
