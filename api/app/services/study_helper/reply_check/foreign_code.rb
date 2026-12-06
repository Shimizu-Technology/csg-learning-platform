module StudyHelper
  class ReplyCheck
    # Finds code in a language other than the course's (Python in v1): a
    # line that can't be Python because it is written the way JavaScript,
    # C, Java, Ruby, PHP, Go, Rust or a shell writes it. Rule 1 blocks such
    # a run at every step, so a step-3 example has to be Python.
    module ForeignCode
      LINE = %r{
        \A\s*(?:
          (?:let|const|var)\s+[A-Za-z_$][\w$]*\s*=
          | function\s+\w+\s*\(
          | (?:console\.log|printf|System\.out\.\w+)\s*\(
          | (?:int|float|double|char|long|bool|void|String)\s+[A-Za-z_]\w*\s*[=;(\[]
          | public\s+(?:static\s+)?\w
          | (?:fn|func)\s+\w+\s*\(
          | (?:puts|echo)\s+\S
          | end\s*\z
          | elsif\b
          | //
          | /\*
          | <\?php
        )
      }x
      ANYWHERE = /&&|\|\||===|!==|\w\+\+|\+\+\w|\)\s*\{|=>|\bdo\s*\||\$\w+\s*=/

      module_function

      def in?(run)
        run.lines.any? do |line|
          code = without_strings(line)
          code.match?(LINE) || code.match?(ANYWHERE)
        end
      end

      # The line with each string literal emptied, so "a && b" in a string
      # doesn't count.
      def without_strings(line)
        line.tokens.select { |token| token.type == :string }.reverse.each_with_object(line.source.dup) do |token, code|
          code[token.start...token.finish] = '""' if token.finish <= code.size
        end
      end
    end
  end
end
