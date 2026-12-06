module StudyHelper
  class ReplyCheck
    # Rule 4: finds lines in a reply that are changed versions of the
    # student's lines. Lines are compared whole, never as a part of a line,
    # so a deleted, added or swapped character, a different indentation or a
    # different order all count as changes.
    class Fixes
      # A small edit: at most this share of the line's characters, and at
      # least one character.
      CHAR_SHARE = 0.15

      def initialize(lines)
        @lines = lines
        @keys = lines.map(&:raw)
        @targets = lines.flat_map { |line| Statements.expand(line.tokens) }.uniq { |tokens| PythonLexer.raw(tokens) }
        @known = (@keys + @targets.map { |tokens| PythonLexer.raw(tokens) }).to_set
        @names = lines.flat_map { |line| names(line.tokens) }.to_set
      end

      def any?(runs)
        runs.any? { |run| moved?(run.lines) || run.lines.any? { |line| changed?(line.tokens) } }
      end

      private

      def changed?(tokens)
        Statements.expand(tokens).any? do |candidate|
          !@known.include?(PythonLexer.raw(candidate)) && @targets.any? { |target| changed_version?(candidate, target) }
        end
      end

      # Two neighbouring reply lines that are both the student's lines must
      # be neighbours in the student's code too, with the same step in
      # indentation. Anything else moves, re-indents or drops a line.
      def moved?(lines)
        lines.each_cons(2).any? do |above, below|
          starts = positions(above)
          follows = positions(below)
          next false if starts.empty? || follows.empty?

          starts.none? do |i|
            follows.include?(i + 1) && step(above, below) == step(@lines[i], @lines[i + 1])
          end
        end
      end

      def positions(line)
        raw = line.raw
        @keys.each_index.select { |i| @keys[i] == raw }
      end

      def step(above, below) = below.indent <=> above.indent

      # A changed version is a small edit that brings in no name the student
      # hasn't used, or a line about the same thing as the student's line:
      # an assignment to one of the same student variables, or a line that
      # starts the same way and uses only the student's names. A fresh
      # example ("n = 0" next to "x = 0") is neither.
      def changed_version?(candidate, target)
        return true if small_edit?(candidate, target) && (names(candidate) - names(target)).all? { |name| @names.include?(name) }

        kind, anchor = Statements.anchor(candidate)
        target_kind, target_anchor = Statements.anchor(target)
        return false unless kind == target_kind

        if kind == :assign
          (names(anchor) & names(target_anchor)).any? { |name| @names.include?(name) }
        else
          own = names(candidate)
          anchor == target_anchor && own.any? && own.all? { |name| @names.include?(name) }
        end
      end

      def small_edit?(candidate, target)
        a = PythonLexer.raw(candidate).join
        b = PythonLexer.raw(target).join
        limit = [ 1, ([ a.size, b.size ].max * CHAR_SHARE).floor ].max
        (a.size - b.size).abs <= limit && Distance.within?(a.chars, b.chars, limit)
      end

      # The student's own names in a line. An attribute after a dot is the
      # language's or a library's, not the student's.
      def names(tokens)
        tokens.each_with_index.filter_map do |token, i|
          attribute = i.positive? && tokens[i - 1].text == "."
          token.text if token.type == :name && !attribute && PythonLexer.own_name?(token.text)
        end.uniq
      end
    end
  end
end
