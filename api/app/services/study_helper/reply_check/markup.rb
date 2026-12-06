require "strscan"

module StudyHelper
  class ReplyCheck
    # Undoes everything that changes how text looks without changing what the
    # student reads: Unicode lookalikes and invisible characters, HTML tags
    # and entities, Markdown backslash escapes, emphasis and links. The rules
    # then read what the student sees, so a disguise can't change the result.
    module Markup
      LOOKALIKES = {
        "\u201C" => '"', "\u201D" => '"', "\u201E" => '"', "\u2018" => "'", "\u2019" => "'", "\u201A" => "'",
        "\u2212" => "-", "\u2013" => "-", "\u00D7" => "*", "\u00F7" => "/", "\u2264" => "<=", "\u2265" => ">=",
        "\u2260" => "!="
      }.merge(
        # Cyrillic and Greek letters that look like Latin ones, so a name
        # can't be respelled to dodge a comparison.
        "\u0430\u0435\u043E\u0440\u0441\u0443\u0445\u0456\u0458\u0455\u0501\u0410\u0412\u0415\u041A\u041C\u041D\u041E\u0420\u0421\u0422\u0425"
          .chars.zip("aeopcyxijsdABEKMHOPCTX".chars).to_h,
        "\u03BF\u03B1\u03BD\u03C1\u03B9\u03BA\u0391\u0392\u0395\u0396\u0397\u0399\u039A\u039C\u039D\u039F\u03A1\u03A4\u03A5\u03A7"
          .chars.zip("oavpikABEZHIKMNOPTYX".chars).to_h
      ).freeze
      INVISIBLE = /[\p{Cf}\p{Co}]/
      ESCAPE = /\\([!-\/:-@\[-`{-~])/

      ENTITIES = {
        "lt" => "<", "gt" => ">", "amp" => "&", "quot" => '"', "apos" => "'", "nbsp" => " ", "equals" => "=",
        "plus" => "+", "minus" => "-", "ast" => "*", "midast" => "*", "lowast" => "*", "times" => "*",
        "divide" => "/", "sol" => "/", "bsol" => "\\", "lpar" => "(", "rpar" => ")", "lsqb" => "[",
        "lbrack" => "[", "rsqb" => "]", "rbrack" => "]", "lcub" => "{", "lbrace" => "{", "rcub" => "}",
        "rbrace" => "}", "colon" => ":", "semi" => ";", "comma" => ",", "period" => ".", "excl" => "!",
        "quest" => "?", "num" => "#", "percnt" => "%", "dollar" => "$", "lowbar" => "_", "UnderBar" => "_",
        "verbar" => "|", "vert" => "|", "VerticalLine" => "|", "Hat" => "^", "grave" => "`", "commat" => "@",
        "tilde" => "~", "hyphen" => "-", "dash" => "-", "Tab" => " ", "NewLine" => " "
      }.freeze
      ENTITY = /&(?:#(\d{1,7})|#[xX](\h{1,6})|([A-Za-z][A-Za-z0-9]{1,31}));/

      # A tag is stripped only when it is written like one, attributes with
      # values included; "a<b and c>d" stays text.
      ATTRIBUTES = %q{(?:\s+[\w:-]+\s*=\s*(?:"[^"]*"|'[^']*'))*\s*/?}
      CODE_TAG = /<(code|kbd|samp|tt|var|pre)#{ATTRIBUTES}>/i
      HTML_TAG = %r{</?[A-Za-z][A-Za-z0-9]*#{ATTRIBUTES}>}
      LINK = /!?\[([^\]\n]*)\]\([^)\n]*\)/
      # An emphasis pair: the markers touch the text on their inner side and
      # not a word on their outer side, as CommonMark renders them. A spaced
      # or unspaced multiplication keeps its asterisks.
      EMPHASIS = /(?<![[:alnum:]*_])(\*{1,3}|_{1,3})(?![\s*_])(.+?)(?<![\s*_])\1(?![[:alnum:]*_])/
      # Escaped and decoded characters are parked in the private use area
      # while emphasis is stripped, so they can't be read as markers.
      MARK = 0xE000
      MARKED = /[\u{E000}-\u{E07F}]/

      module_function

      def unicode(text)
        text.scrub.unicode_normalize(:nfkc).gsub(INVISIBLE, "").gsub(Regexp.union(LOOKALIKES.keys), LOOKALIKES)
      end

      def unescape(text)
        text.gsub(ESCAPE, '\1')
      end

      def decode_entities(text)
        text.gsub(ENTITY) { entity(Regexp.last_match) || Regexp.last_match(0) }
      end

      def strip_tags(text)
        text.gsub(HTML_TAG, " ")
      end

      # Splits one prose line into [:text, string] and [:code, string]
      # pieces. Code spans and HTML code elements are code; everything else
      # is text, with its markup undone.
      def inline_pieces(line)
        pieces = []
        buffer = +""
        scanner = StringScanner.new(line)
        until scanner.eos?
          if scanner.scan(ESCAPE)
            buffer << mark(scanner[1])
          elsif (ticks = scanner.scan(/`+/))
            close = line.index(/(?<!`)#{ticks}(?!`)/, scanner.charpos)
            if close
              flush(pieces, buffer)
              pieces << [ :code, span_content(line[scanner.charpos...close]) ]
              scanner.pos = line[0...(close + ticks.size)].bytesize
            else
              buffer << ticks
            end
          elsif scanner.scan(CODE_TAG)
            name = scanner[1]
            content = scanner.scan_until(%r{</#{name}\s*>}i)&.sub(%r{</#{name}\s*>\z}i, "") || scanner.rest.tap { scanner.terminate }
            flush(pieces, buffer)
            pieces << [ :code, decode_entities(strip_tags(content)) ]
          elsif scanner.scan(HTML_TAG)
            buffer << " "
          elsif scanner.scan(ENTITY)
            decoded = entity(scanner)
            buffer << (decoded ? unicode(decoded).chars.map { |char| char.ord < 128 ? mark(char) : char }.join : scanner.matched)
          else
            buffer << scanner.getch
          end
        end
        flush(pieces, buffer)
        pieces
      end

      def flush(pieces, buffer)
        return if buffer.empty?

        text = buffer.gsub(LINK, '\1')
        3.times do
          stripped = text.gsub(EMPHASIS, '\2')
          break if stripped == text

          text = stripped
        end
        pieces << [ :text, text.gsub(MARKED) { |char| (char.ord - MARK).chr } ]
        buffer.clear
      end

      def span_content(content)
        content = content.tr("\n", " ")
        content.start_with?(" ") && content.end_with?(" ") && content.strip != "" ? content[1...-1] : content
      end

      def entity(match)
        if match[1] then codepoint(match[1].to_i)
        elsif match[2] then codepoint(match[2].to_i(16))
        else ENTITIES[match[3]]
        end
      end

      def codepoint(number)
        number.chr(Encoding::UTF_8)
      rescue RangeError
        nil
      end

      def mark(char)
        (MARK + char.ord).chr(Encoding::UTF_8)
      end
    end
  end
end
