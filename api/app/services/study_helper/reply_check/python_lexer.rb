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
    #
    # An en or em dash is a minus in code and a :dash in prose, where it
    # ends a run of code ("total = price — that's why"). In prose an
    # escaped quote or backslash (\' \" \\) is one token, so it never opens
    # or closes a string.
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

      # The keyword operators, which every reading of code shares: the
      # binary ones ("is not" and "not in" are "is" and "in" with a "not"),
      # the unary "not", and "if" and "else" in a conditional expression.
      # Any run of them with no operand between ("is not", "not in", "and
      # not", "or not") is one operator (KEYWORD_OPERATOR), and the binary
      # ones with "if" and "else" join two operands (KEYWORD_JOINERS).
      KEYWORD_BINARY = %w[and or in is].to_set.freeze
      KEYWORD_OPERATOR = /\A(?:(?:and|or|is|in|not in)(?: not)*|not(?: not)*)\z/
      KEYWORD_JOINERS = (KEYWORD_BINARY | %w[if else]).freeze
      UNARY_SIGNS = %w[- + ~].to_set.freeze

      # Statement headers: those that take a condition, those that are one
      # keyword and a colon, and every header that opens a block.
      CONDITION_HEADERS = %w[if elif while].to_set.freeze
      BARE_HEADERS = %w[else try finally].to_set.freeze
      BLOCK_HEADERS = %w[if elif else while for with def class try except finally].to_set.freeze

      QUOTES = %w[" '].to_set.freeze
      STRING_PREFIXES = %w[f r b u fr rf br rb].to_set.freeze
      CLOSERS = { "(" => ")", "[" => "]", "{" => "}" }.freeze
      OPENERS = CLOSERS.invert.freeze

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
      DASH = /[\u2013\u2014]/
      ESCAPED = /\\[\\"']/
      FLAT_SKIPPED = [ "#", "\\", ";", "`" ].to_set.freeze
      SPELLED = 3
      # How far a string literal reaches, in tokens: a quoted string on its
      # line, and a triple-quoted string over lines.
      QUOTE_REACH = 64
      TRIPLE_REACH = 400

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
            elsif mode == :prose && (value = scanner.scan(ESCAPED)) then [ :other, value ]
            elsif (value = scanner.scan(DASH)) then mode == :code ? [ :op, "-" ] : [ :dash, value ]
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

      # The flat tokens rules 2 to 4 compare: prose-mode tokens without "#"
      # (Markdown or a comment marker), a backslash or an escape (a line
      # continuation, or an escaped quote inside a string), ";" (a
      # statement break, like a new line) or a backtick (Python has none,
      # so one inside a code span, as in "`clean = name``.strip()`", is
      # markup), none of which is content. A dash
      # reads as a minus. A string literal reads as its quotes and words and
      # a comment as its words, so the same code gives the same tokens in a
      # sentence as in a code block.
      def flat(text)
        tokens(text, mode: :prose).filter_map do |token|
          next if FLAT_SKIPPED.include?(token.text) || token.text.start_with?("\\")

          token.type == :dash ? token.with(type: :op, text: "-") : token
        end
      end

      def words(text)
        flat(text).map(&:text)
      end

      # Letters spelled out with single spaces between them read as the word
      # they spell: "p r i n t" is print.
      def join_spelled(tokens)
        tokens.slice_when { |left, right| !(letter?(left) && letter?(right) && right.start - left.finish == 1) }.flat_map do |run|
          next run if run.size < SPELLED || !letter?(run.first)

          word = run.map(&:text).join
          [ run.first.with(type: name_type(word), text: word, finish: run.last.finish) ]
        end
      end

      def letter?(token)
        token.text.size == 1 && token.text.match?(/[[:alnum:]_]/)
      end

      # The index of the last token of the keyword operator at index ("is
      # not" and "not in" are one), or nil. words: the operators to read,
      # KEYWORD_BINARY or KEYWORD_JOINERS.
      def keyword_operator_end(tokens, index, words = KEYWORD_BINARY)
        text = keyword_at(tokens, index) or return
        if words.include?(text)
          text == "is" && keyword_at(tokens, index + 1) == "not" ? index + 1 : index
        elsif text == "not" && keyword_at(tokens, index + 1) == "in"
          index + 1
        end
      end

      # Whether the tokens use a keyword operator as one, as a symbol
      # operator is used: a binary one beside an operand ("has_ticket or
      # is_vip", "item not in seen", "or is_vip", "result is"), "not"
      # before one ("not done"), or "if" after one with an "else" later
      # ('"adult" if is_adult else "minor"'). The "in" of a for header
      # ("for price in prices") isn't one, and neither is a keyword
      # operator with no operand ("not", "is not", "if not").
      def keyword_operator?(tokens)
        last_else = tokens.rindex { |token| token.type == :keyword && token.text == "else" }
        for_targets = false
        tokens.each_index.any? do |index|
          text = keyword_at(tokens, index) or next false
          last = keyword_operator_end(tokens, index)
          for_targets = true if text == "for"
          if last && for_targets && text == "in"
            for_targets = false
          elsif last
            (index.positive? && operand_end?(tokens[index - 1])) || operand_start?(tokens, last + 1)
          elsif text == "not"
            operand_start?(tokens, index + 1)
          elsif text == "if"
            index.positive? && last_else && last_else > index && operand_end?(tokens[index - 1])
          end
        end
      end

      def keyword_at(tokens, index)
        token = tokens[index]
        token.text if token&.type == :keyword
      end

      # A name, number, literal, string, closing quote or closing bracket.
      def operand_end?(token)
        %i[name number string].include?(token.type) || LITERAL_KEYWORDS.include?(token.text) || QUOTES.include?(token.text) ||
          OPENERS.key?(token.text)
      end

      # Whether an operand starts at index, past any unary operators ("not
      # not x", "-1").
      def operand_start?(tokens, index)
        index += 1 while tokens[index] && (UNARY_SIGNS.include?(tokens[index].text) || keyword_at(tokens, index) == "not")
        token = tokens[index] or return false
        %i[name number string].include?(token.type) || LITERAL_KEYWORDS.include?(token.text) || QUOTES.include?(token.text) ||
          CLOSERS.key?(token.text) || %w[lambda await].include?(keyword_at(tokens, index))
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

      # Whether the quote at index opens a string. A quote written against a
      # word is an apostrophe ("it's"), unless the word is a string prefix
      # (f"Sum: {total}").
      def opening_quote?(tokens, index)
        return false unless QUOTES.include?(tokens[index].text)

        before = tokens[index - 1] if index.positive?
        return true unless before && %i[name number].include?(before.type) && before.finish == tokens[index].start

        before.type == :name && STRING_PREFIXES.include?(before.text.downcase)
      end

      # The index of the quote that closes the string opening at index: the
      # same quote again on its line, or the last quote of the closing
      # triple quote of a triple-quoted string, which may span lines. nil
      # when there is none. text: what the tokens were read from, for its
      # line breaks.
      def string_end(tokens, index, text = nil)
        quote = tokens[index].text
        if triple?(tokens, index, quote)
          ((index + 3)...[ tokens.size, index + TRIPLE_REACH ].min).each { |i| return i + 2 if triple?(tokens, i, quote) }
          return
        end
        ((index + 1)...[ tokens.size, index + QUOTE_REACH ].min).each do |i|
          return if text && text[tokens[i - 1].finish...tokens[i].start].to_s.include?("\n")
          return i if tokens[i].text == quote
        end
        nil
      end

      def triple?(tokens, index, quote = tokens[index].text)
        run = tokens[index, 3]
        run.size == 3 && run.all? { |token| token.text == quote } && run.each_cons(2).all? { |left, right| left.finish == right.start }
      end

      # The f, r or b written against the quote at index, which makes it
      # part of the string.
      def string_prefix?(tokens, index)
        before = tokens[index - 1] if index.positive?
        !before.nil? && before.type == :name && STRING_PREFIXES.include?(before.text.downcase) && before.finish == tokens[index].start
      end

      # The index of each opening bracket's matching closer.
      def pair_brackets(tokens)
        stacks = Hash.new { |hash, key| hash[key] = [] }
        tokens.each_with_index.with_object({}) do |(token, index), closers|
          next unless token.type == :op

          if CLOSERS.key?(token.text)
            stacks[token.text] << index
          elsif (opener = OPENERS[token.text]) && (start = stacks[opener].pop)
            closers[start] = index
          end
        end
      end

      def indent(line)
        line[/\A[ \t]*/].gsub("\t", "    ").size
      end
    end
  end
end
