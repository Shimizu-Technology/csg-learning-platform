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
        buffer = +""
        ticks = tick_runs(text)
        position = 0
        while (match = START.match(text, position))
          buffer << text[position...match.begin(0)]
          position = read_span(text, match, ticks, pieces, buffer)
        end
        buffer << text[position..].to_s
        flush(pieces, buffer)
        pieces
      end

      # Reads the code span that opens at match and returns where reading
      # continues. A backtick run with no closing run of the same length is
      # text.
      def read_span(text, match, ticks, pieces, buffer)
        start = match.begin(0)
        marker = match[0]
        close = next_run(ticks, marker.size, start + marker.size)
        unless close
          buffer << marker
          return start + marker.size
        end

        flush(pieces, buffer)
        pieces << [ :code, span_content(text[(start + marker.size)...close]) ]
        close + marker.size
      end

      # The text with emphasis-shaped pairs read as their inner text, for the
      # code search only.
      def without_emphasis(text)
        3.times do
          stripped = text.gsub(EMPHASIS, '\2')
          break if stripped == text

          text = stripped
        end
        text
      end

      def flush(pieces, buffer)
        return if buffer.empty?

        pieces << [ :text, buffer.dup ]
        buffer.clear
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
