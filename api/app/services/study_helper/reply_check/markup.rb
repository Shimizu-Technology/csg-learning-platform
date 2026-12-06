module StudyHelper
  class ReplyCheck
    # Reads the inline markup of a paragraph of canonical text (Canonical):
    # code spans and HTML code elements are code, and everything else is
    # text with its markup undone. Markup is removed and its text kept: an
    # HTML comment's words, a link's text, destination and title, and the
    # title or alt text of a tag. A code span or code element may run across
    # the paragraph's lines, as in CommonMark.
    module Markup
      # A tag is stripped only when it is written like one, attributes with
      # quoted values included; "a<b and c>d" stays text.
      ATTRIBUTES = %q{(?:\s+[\w:-]+\s*=\s*(?:"[^"]*"|'[^']*'))*\s*/?}
      CODE_TAG = /<(code|kbd|samp|tt|var|pre)#{ATTRIBUTES}>/i
      HTML_TAG = %r{</?([A-Za-z][A-Za-z0-9]*)#{ATTRIBUTES}>}
      # The same, matched only where the scan stands.
      CODE_TAG_HERE = /\G#{CODE_TAG.source}/i
      HTML_TAG_HERE = /\G#{HTML_TAG.source}/
      SHOWN_ATTRIBUTE = /\b(?:title|alt|aria-label)\s*=\s*(?:"([^"]*)"|'([^']*)')/i
      # Tags that sit inside a word without breaking it: c<span></span>ost
      # reads as cost.
      INLINE_TAGS = %w[a abbr b bdi bdo cite data dfn em font i ins mark q s small span strong sub sup time u wbr del].to_set.freeze
      START = /`+|<!--|<\/?[A-Za-z]/
      LINK = /!?\[([^\]]{0,500})\]\(([^)]{0,500})\)/
      # An emphasis pair: the markers touch the text on their inner side and
      # not a word on their outer side, as CommonMark renders them. A spaced
      # or unspaced multiplication keeps its asterisks.
      EMPHASIS = /(?<![[:alnum:]*_])(\*{1,3}|_{1,3})(?![\s*_])([\s\S]{1,200}?)(?<![\s*_])\1(?![[:alnum:]*_])/
      STRIKE = /~~(?=\S)([\s\S]{1,200}?)(?<=\S)~~/

      module_function

      # Splits a paragraph into [:text, string] and [:code, string] pieces.
      def inline_pieces(text)
        pieces = []
        buffer = +""
        ticks = tick_runs(text)
        position = 0
        while (match = START.match(text, position))
          buffer << text[position...match.begin(0)]
          position = read(text, match, ticks, pieces, buffer)
        end
        buffer << text[position..].to_s
        flush(pieces, buffer)
        pieces
      end

      # Reads the markup that starts at match and returns where reading
      # continues.
      def read(text, match, ticks, pieces, buffer)
        start = match.begin(0)
        marker = match[0]
        if marker.start_with?("`")
          close = next_run(ticks, marker.size, start + marker.size)
          unless close
            buffer << marker
            return start + marker.size
          end

          flush(pieces, buffer)
          pieces << [ :code, span_content(text[(start + marker.size)...close]) ]
          close + marker.size
        elsif marker == "<!--"
          close = text.index("-->", start + 4)
          buffer << " " << text[(start + 4)...(close || text.size)] << " "
          close ? close + 3 : text.size
        elsif (tag = CODE_TAG_HERE.match(text, start))
          close = text.index(%r{</#{tag[1]}\s*>}i, tag.end(0))
          flush(pieces, buffer)
          pieces << [ :code, strip_tags(text[tag.end(0)...(close || text.size)]).tr("\n", " ") ]
          close ? text.index(">", close) + 1 : text.size
        elsif (tag = HTML_TAG_HERE.match(text, start))
          buffer << tag_text(tag)
          tag.end(0)
        else
          buffer << text[start]
          start + 1
        end
      end

      def strip_tags(text)
        text.gsub(HTML_TAG) { tag_text(Regexp.last_match) }.gsub(/<!--|-->/, " ")
      end

      # What a tag leaves behind: nothing inside a word, a space between
      # blocks, and any title or alt text it shows.
      def tag_text(tag)
        shown = tag[0].scan(SHOWN_ATTRIBUTE).flatten.compact.join(" ")
        separator = INLINE_TAGS.include?(tag[1].downcase) ? "" : " "
        shown.empty? ? separator : " #{shown} "
      end

      def flush(pieces, buffer)
        return if buffer.empty?

        text = buffer.gsub(LINK) { "#{Regexp.last_match(1)} #{Regexp.last_match(2)}" }.gsub(STRIKE, '\1')
        3.times do
          stripped = text.gsub(EMPHASIS, '\2')
          break if stripped == text

          text = stripped
        end
        pieces << [ :text, text ]
        buffer.clear
      end

      def span_content(content)
        content = content.tr("\n", " ")
        content.start_with?(" ") && content.end_with?(" ") && content.strip != "" ? content[1...-1] : content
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
