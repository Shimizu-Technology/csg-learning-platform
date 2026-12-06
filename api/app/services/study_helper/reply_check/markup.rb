module StudyHelper
  class ReplyCheck
    # Reads the inline markup the panel interprets in a paragraph of canonical
    # text (Canonical): backtick code spans, which may run across the
    # paragraph's lines, as in CommonMark. Everything else is plain text the
    # student sees as written: HTML tags and their attributes, comments,
    # emphasis markers and link syntax are characters, not markup.
    module Markup
      START = /`+/
      # An emphasis-shaped pair: the markers touch the text on their inner
      # side and not a word on their outer side. The panel shows them as
      # asterisks, so they are only skipped while searching a sentence for
      # code ("**Hint:**" isn't an operator), never removed from the text.
      EMPHASIS = /(?<![[:alnum:]*_])(\*{1,3}|_{1,3})(?![\s*_])([\s\S]{1,200}?)(?<![\s*_])\1(?![[:alnum:]*_])/

      module_function

      # Splits a paragraph into [:text, string] and [:code, string] pieces.
      def inline_pieces(text)
        pieces = []
        position = 0
        code_ranges(text).each do |range|
          pieces << [ :text, text[position...range.begin] ] if range.begin > position
          ticks = text[range][START].size
          pieces << [ :code, span_content(text[(range.begin + ticks)...(range.end - ticks)]) ]
          position = range.end
        end
        pieces << [ :text, text[position..] ] if position < text.size
        pieces
      end

      # The character ranges of the paragraph's code spans, backticks
      # included. A backtick run with no closing run of the same length is
      # text.
      def code_ranges(text)
        ranges = []
        ticks = tick_runs(text)
        position = 0
        while (match = START.match(text, position))
          start = match.begin(0)
          position = start + match[0].size
          next unless (close = next_run(ticks, match[0].size, position))

          position = close + match[0].size
          ranges << (start...position)
        end
        ranges
      end

      # The text with emphasis-shaped pairs read as their inner text, for the
      # code search only. Asterisks with a number or bracket on both sides
      # are operators: "2 **(3)** 4".
      def without_emphasis(text)
        3.times do
          stripped = text.gsub(EMPHASIS) { operators?(text, Regexp.last_match) ? Regexp.last_match(0) : Regexp.last_match(2) }
          break if stripped == text

          text = stripped
        end
        text
      end

      def operators?(text, match)
        return false unless match[1].start_with?("*") && match.begin(0).positive?

        before = text.rindex(/\S/, match.begin(0) - 1)
        after = text.index(/\S/, match.end(0))
        before && after && text[before].match?(/[\d)\]]/) && text[after].match?(/[\d(\[]/)
      end

      # A span's content keeps its line breaks, so its size in lines can be
      # counted; Document reads them as spaces, as CommonMark does.
      def span_content(content)
        content.match?(/\A[ \n]/) && content.match?(/[ \n]\z/) && content.strip != "" ? content[1...-1] : content
      end

      # Backtick runs by length, so the closing run of a code span is found
      # without rescanning the paragraph.
      def tick_runs(text)
        runs = Hash.new { |hash, key| hash[key] = [] }
        text.scan(/`+/) { runs[Regexp.last_match(0).size] << Regexp.last_match.begin(0) }
        runs
      end

      def next_run(ticks, size, after)
        starts = ticks.fetch(size, [])
        starts[starts.bsearch_index { |start| start >= after } || starts.size]
      end
    end
  end
end
