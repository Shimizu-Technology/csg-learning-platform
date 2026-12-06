module StudyHelper
  class ReplyCheck
    # Token-level views of one line of code, used by rules 3 and 4.
    module Statements
      HEADS = %w[if elif else while for with def class try except finally].to_set.freeze
      OPENERS = [ "(", "[", "{" ].to_set.freeze
      CLOSERS = [ ")", "]", "}" ].to_set.freeze

      module_function

      # The statements on a line: "if x: y = 1" is two, and so is "a = 1; b = 2".
      def split(tokens)
        top_level(tokens, ";").flat_map do |segment|
          colon = HEADS.include?(segment.first&.text) && segment.first.type == :keyword && index(segment) { |t| t.text == ":" }
          colon && colon < segment.size - 1 ? [ segment[0..colon], *split(segment[(colon + 1)..]) ] : [ segment ]
        end.reject(&:empty?)
      end

      # The line, its statements, and the code inside a wrapping bracket or
      # before a comprehension's for, so "[total = total + 1]" still reads as
      # an assignment to total.
      def expand(tokens)
        found = [ tokens, *split(tokens) ]
        inner = unwrap(tokens)
        found += expand(inner) if inner
        found.reject(&:empty?).uniq { |candidate| PythonLexer.raw(candidate) }
      end

      def unwrap(tokens)
        return unless tokens.size > 2 && OPENERS.include?(tokens.first.text) && matching(tokens, 0) == tokens.size - 1

        inner = tokens[1...-1]
        comprehension = index(inner) { |t| t.text == "for" && t.type == :keyword }
        comprehension&.positive? ? inner[0...comprehension] : inner
      end

      # x += y reads as x = x + y, so either spelling of a line matches.
      def canonical(tokens)
        at = index(tokens) { |t| t.type == :op && PythonLexer::AUGMENTED.include?(t.text) }
        return tokens unless at&.positive?

        op = tokens[at]
        target = tokens[0...at]
        target + [ op.with(text: "=") ] + target + [ op.with(text: op.text.delete_suffix("=")) ] + tokens[(at + 1)..]
      end

      # What a line is about: the tokens it assigns to (without a type
      # annotation), or its first token.
      def anchor(tokens)
        at = index(tokens) { |t| t.type == :op && (t.text == "=" || PythonLexer::AUGMENTED.include?(t.text)) }
        return [ :head, tokens.first&.text ] unless at

        target = tokens[0...at]
        annotation = index(target) { |t| t.text == ":" }
        [ :assign, annotation ? target[0...annotation] : target ]
      end

      def header?(tokens)
        HEADS.include?(tokens.first&.text) && tokens.first.type == :keyword
      end

      # The first token outside any brackets that matches the block.
      def index(tokens)
        depth = 0
        tokens.each_with_index do |token, i|
          return i if depth.zero? && yield(token)

          depth += 1 if OPENERS.include?(token.text)
          depth = [ depth - 1, 0 ].max if CLOSERS.include?(token.text)
        end
        nil
      end

      def top_level(tokens, separator)
        parts = [ [] ]
        depth = 0
        tokens.each do |token|
          if depth.zero? && token.text == separator
            parts << []
            next
          end
          depth += 1 if OPENERS.include?(token.text)
          depth = [ depth - 1, 0 ].max if CLOSERS.include?(token.text)
          parts.last << token
        end
        parts
      end

      def matching(tokens, start)
        depth = 0
        (start...tokens.size).each do |i|
          depth += 1 if OPENERS.include?(tokens[i].text)
          depth -= 1 if CLOSERS.include?(tokens[i].text)
          return i if depth.zero?
        end
        nil
      end
    end
  end
end
