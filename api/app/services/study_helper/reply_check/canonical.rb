module StudyHelper
  class ReplyCheck
    # The one form of a text that every rule reads. ReplyCheck passes each
    # input through #text before anything else looks at it, so no rule ever
    # sees the raw reply. The student is shown the same text with its
    # letters as written (#shown): Håfa stays Håfa, while the rules read
    # Hafa. That is the only difference, so what the check judged is what
    # the student sees:
    #
    # 1. HTML entities and Markdown backslash escapes are decoded, again and
    #    again, until nothing changes ("&amp;lt;" is "<"), outside code
    #    only. Code spans and code blocks (Document.code_ranges) are shown
    #    exactly as written, as in CommonMark, so 'It\'s' in an example
    #    stays 'It\'s'. Code text (format :code: the student's code, starter
    #    code, error output) isn't decoded at all.
    # 2. Unicode compatibility forms are folded (NFKD), so fullwidth and
    #    styled letters become plain ones and accents come off.
    # 3. Only a closed set of characters is kept: tab, newline, printable
    #    ASCII, and letters, digits, punctuation and symbols that print.
    #    Spaces of every width become a plain space. Everything else is
    #    deleted: combining marks, format and private-use characters,
    #    unassigned code points, line and paragraph separators, and
    #    characters that print as nothing (variation selectors, the Hangul
    #    fillers, the blank Braille pattern, the null notehead).
    # 4. Letters and symbols that look like ASCII ones become those ASCII
    #    characters.
    #
    # The steps repeat until the text stops changing, so an entity that
    # decodes to a lookalike, or a fullwidth "&lt;", ends up in the same form
    # as the plain character. A text still changing after PASSES passes
    # isn't settled (#read), and ReplyCheck blocks it, so a reply that is
    # shown is always a fixed point. En and em dashes stay dashes, so prose
    # can tell them from a minus sign. Markup is not removed: the panel shows the
    # text as plain text and interprets only code spans and fenced code
    # blocks, so an HTML tag and its attributes, emphasis markers, link
    # syntax and an entity outside ENTITIES stay as the characters the
    # student will see, and are checked as those characters (Document).
    module Canonical
      ENTITIES = {
        "lt" => "<", "gt" => ">", "amp" => "&", "quot" => '"', "apos" => "'", "LT" => "<", "GT" => ">", "AMP" => "&",
        "QUOT" => '"', "nbsp" => " ", "ensp" => " ", "emsp" => " ", "thinsp" => " ", "hairsp" => " ",
        "MediumSpace" => " ", "Tab" => "\t", "NewLine" => "\n", "equals" => "=", "plus" => "+", "minus" => "-",
        "ast" => "*", "midast" => "*", "lowast" => "*", "times" => "*", "sdot" => "*", "divide" => "/", "div" => "/",
        "sol" => "/", "bsol" => "\\", "setminus" => "\\", "lpar" => "(", "rpar" => ")", "lsqb" => "[", "lbrack" => "[",
        "rsqb" => "]", "rbrack" => "]", "lcub" => "{", "lbrace" => "{", "rcub" => "}", "rbrace" => "}", "colon" => ":",
        "ratio" => ":", "semi" => ";", "comma" => ",", "period" => ".", "excl" => "!", "quest" => "?", "num" => "#",
        "percnt" => "%", "dollar" => "$", "lowbar" => "_", "UnderBar" => "_", "verbar" => "|", "vert" => "|",
        "VerticalLine" => "|", "mid" => "|", "Hat" => "^", "grave" => "`", "DiacriticalGrave" => "`", "commat" => "@",
        "tilde" => "~", "sim" => "~", "Tilde" => "~", "hyphen" => "-", "dash" => "-", "ndash" => "\u2013", "mdash" => "\u2014",
        "le" => "<=", "leq" => "<=", "ge" => ">=", "geq" => ">=", "ne" => "!=", "coloneq" => ":=", "colone" => ":=",
        "Equal" => "==", "lsquo" => "'", "rsquo" => "'", "sbquo" => ",", "ldquo" => '"', "rdquo" => '"', "bdquo" => '"',
        "prime" => "'", "Prime" => '"', "laquo" => '"', "raquo" => '"', "lsaquo" => "<", "rsaquo" => ">",
        "lang" => "<", "rang" => ">", "middot" => ".", "centerdot" => ".", "bull" => "*", "hellip" => "...",
        "shy" => "", "zwj" => "", "zwnj" => "", "lrm" => "", "rlm" => "", "NoBreak" => "", "ZeroWidthSpace" => "",
        "NegativeVeryThinSpace" => "", "NegativeThinSpace" => "", "NegativeMediumSpace" => "",
        "NegativeThickSpace" => "", "InvisibleTimes" => "", "it" => "", "InvisibleComma" => "", "ic" => "",
        "ApplyFunction" => "", "af" => ""
      }.freeze
      # Browsers decode these few without the semicolon too ("x &lt 5").
      LEGACY = %w[lt gt amp quot nbsp LT GT AMP QUOT].freeze
      # A numeric entity longer than CommonMark's 7 decimal or 6 hex digits
      # stays as written.
      ENTITY = /&(?:#(\d{1,7})(?!\d);?|#[xX](\h{1,6})(?!\h);?|([A-Za-z][A-Za-z0-9]{1,31});|(#{LEGACY.join("|")})(?![A-Za-z0-9;]))/
      ESCAPE = /\\([!-\/:-@\[-`{-~])/

      # Kept: tab, newline, printable ASCII, and letters, digits, punctuation
      # and symbols. Any other character is deleted, and so is a kept one
      # that prints as nothing.
      NOT_KEPT = /[^\t\n\x20-\x7E\p{L}\p{N}\p{P}\p{S}\p{Zs}\v\f]|[\p{DI}\u2800\u{1D159}]/
      SPACE = /[\p{Zs}\v\f]/

      LOOKALIKES = {
        '"' => "\u00AB\u00BB\u02BA\u02DD\u02EE\u05F4\u201C\u201D\u201E\u201F\u2033\u2036\u275D\u275E\u2E42\u301D\u301E\u301F",
        "'" => "\u02B9\u02BB\u02BC\u02BD\u02BE\u02C8\u02CA\u02CB\u05F3\u2018\u2019\u201B\u2032\u2035\u275B\u275C\uA78C",
        "," => "\u060C\u066B\u201A\u3001\uA4F9\u02CF\u0375\u2E32\u2E34\u2E41",
        "." => "\u00B7\u0387\u0701\u0702\u2027\u2E31\u30FB\uA4F8",
        ":" => "\u02D0\u02F8\u0589\u05C3\u0703\u0704\u16EC\u1803\u1809\u205A\u2236\uA4FD\uA789",
        ";" => "\u061B\u204F\u2E35",
        "!" => "\u01C3\u2D51",
        "=" => "\u1400\u2550\u268C\u30A0\uA4FF\uA78A\u2E40",
        "+" => "\u16ED\u2795\u271A\u271B\u271C",
        "-" => "\u2010\u2043\u2212\u02D7\u2796\u2CBA\u30FC\u2500\u2501\u23AF",
        "\u2013" => "\u2012", "\u2014" => "\u2015\u2E3A\u2E3B",
        "*" => "\u066D\u204E\u2217\u22C6\u2731\u2732\u2733\u273A\u273B\u273C\u273D\u2743\u2749\u274A\u274B\u2055" \
               "\u26B9\u00D7\u2715\u2716\u2A09\u2A2F\u22C5\u2219",
        "/" => "\u2044\u2215\u2571\u29F8\u1735\u00F7",
        "\\" => "\u2216\u29F5\u29F9\u2572",
        "%" => "\u066A\u2052",
        "<" => "\u02C2\u1438\u16B2\u2039\u276E\u27E8\u3008",
        ">" => "\u02C3\u1433\u203A\u276F\u27E9\u3009",
        "(" => "\u2768\u276A\u27EE\u2E28\uFD3E",
        ")" => "\u2769\u276B\u27EF\u2E29\uFD3F",
        "[" => "\u2772\u27E6\u3014\u3010\u3016\u3018\u301A\u2045",
        "]" => "\u2773\u27E7\u3015\u3011\u3017\u3019\u301B\u2046",
        "{" => "\u2774\u2983",
        "}" => "\u2775\u2984",
        "|" => "\u01C0\u05C0\u0964\u2223\u23D0\u2502\u2503\u2758",
        "_" => "\u02CD\u07FA",
        "#" => "\u266F",
        "^" => "\u02C4\u02C6",
        "~" => "\u2053\u223C\u301C",
        # Letters from other scripts that look like Latin ones, so a name
        # can't be respelled to dodge a comparison.
        "a" => "\u0430\u0251\u03B1\u237A\u1D00", "c" => "\u0441\u03F2\u1D04\uABAF", "d" => "\u0501\uA4D2",
        "e" => "\u0435\u04BD\u212E\u03B5\u1D07", "g" => "\u0261\u0581", "h" => "\u04BB\u0570\u13C2",
        "i" => "\u0456\u0131\u0269\u03B9\uA647\u026A", "j" => "\u0458\u03F3", "k" => "\u043A\u03BA", "l" => "\u04CF\u029F",
        "m" => "\u043C", "n" => "\u0578\u057C\u043F\u03B7\u0274",
        "o" => "\u043E\u03BF\u0585\u03C3\u1D0F\u2C9F\u0966\u09E6\u0A66\u0AE6\u0B66\u0BE6\u0C66\u0CE6\u0D66\u0E50\u0665",
        "p" => "\u0440\u03C1\u2CA3", "q" => "\u051B", "r" => "\u0433\u0280", "s" => "\u0455\uA731", "t" => "\u0442\u03C4\u1D1B",
        "u" => "\u03C5\u057D\u028B\u1D1C", "v" => "\u03BD\u0475\u1D20", "w" => "\u051D\u0461\u0561", "x" => "\u0445\u03C7",
        "y" => "\u0443\u04AF\u03B3\u028F", "z" => "\u1D22",
        "A" => "\u0410\u0391\u13AA\uA4EE", "B" => "\u0412\u0392\u13F4\uA4D0", "C" => "\u0421\u03F9\u13DF\uA4DA",
        "D" => "\u13A0\uA4D3", "E" => "\u0415\u0395\u13AC\uA4F0", "F" => "\uA4DD", "G" => "\u050C\u13C0\uA4D6",
        "H" => "\u041D\u0397\u13BB\uA4E7", "I" => "\u0406\u0399\uA4F2", "J" => "\u0408\u13AB\uA4D9",
        "K" => "\u041A\u039A\u13E6\uA4D7", "L" => "\u13DE\uA4E1", "M" => "\u041C\u039C\u13B7\uA4DF",
        "N" => "\u039D\uA4E0", "O" => "\u041E\u039F\u13EB\uA4F3", "P" => "\u0420\u03A1\u13E2\uA4D1", "R" => "\uA4E3",
        "S" => "\u0405\u13DA\uA4E2", "T" => "\u0422\u03A4\u13A2\uA4D4", "U" => "\uA4F4", "V" => "\u13D9\uA4E6",
        "W" => "\u051C\u13B3\uA4EA", "X" => "\u0425\u03A7\uA4EB", "Y" => "\u04AE\u03A5\uA4EC", "Z" => "\u0396\u13C3\uA4DC"
      }.each_with_object({}) { |(ascii, chars), map| chars.each_char { |char| map[char] = ascii } }.merge(
        "\u2264" => "<=", "\u2266" => "<=", "\u2A7D" => "<=", "\u2265" => ">=", "\u2267" => ">=", "\u2A7E" => ">=",
        "\u2260" => "!=", "\u2254" => ":="
      ).freeze
      LOOKALIKE = Regexp.union(LOOKALIKES.keys)

      PASSES = 8

      module_function

      # format: :markdown (a reply or authored text), :code (code
      # throughout, so nothing is decoded), :auto (:markdown when the text
      # has a fence) or :decoded (code decoded too: how a student could read
      # the code's entities and escapes, which ReplyCheck also judges).
      def text(value, format: :markdown) = read(value, format:).first

      # [text, settled]: settled is false when the text still changed on its
      # last pass, so it isn't a fixed point (contrived nesting: hundreds of
      # backslashes or entities inside entities, eight levels deep). keep:
      # for :decoded, says which code spans and blocks stay as shown.
      # letters: keep letters as written (#lettered) instead of folding them.
      # An unsettled text still gets the character steps once more, since
      # its last pass ended on a decode: it never holds a character outside
      # the kept set (a NUL decoded from "&amp;#0;" nested past PASSES).
      def read(value, format: :markdown, keep: nil, letters: false)
        text = utf8(value).gsub(/\r\n?/, "\n")
        PASSES.times do
          changed = pass(text, format, keep, letters)
          return [ text, true ] if changed == text

          text = changed
        end
        return [ text, true ] if pass(text, format, keep, letters) == text

        [ letters ? lettered(text) : characters(text), false ]
      end

      # A text for staff to read as it came (a reply without its structure):
      # valid UTF-8, line breaks as newlines, and no control character but
      # tab and newline, so it can always be saved. Nothing else changes.
      def readable(value)
        utf8(value).gsub(/\r\n?/, "\n").gsub(/[\x00-\x08\x0B-\x1F\x7F-\u009F]/, "")
      end

      # The reply as the student is shown it: checked (the reply's canonical
      # text) with each letter as the reply wrote it, accents and other
      # scripts included. Folding that text's letters, and nothing else, must
      # give back checked exactly; when it doesn't (a letter written inside
      # an entity, so the two readings decode differently), the student is
      # shown checked itself.
      def shown(value, checked)
        text, settled = read(value, letters: true)
        settled && characters(text) == checked ? text : checked
      end

      def pass(text, format, keep = nil, letters = false)
        folded = letters ? lettered(text) : characters(text)
        format = Document.fenced?(folded) ? :markdown : :code if format == :auto
        case format
        when :code then folded
        when :decoded then decode(folded) { |code| keep&.call(code) ? code : decode_code(code) }
        else decode(folded)
        end
      end

      # Text tagged as binary is read as UTF-8, and text in any other encoding
      # is converted, so normalizing never raises.
      def utf8(value)
        text = value.to_s
        text = text.dup.force_encoding(Encoding::UTF_8) if text.encoding == Encoding::BINARY
        text = text.encode(Encoding::UTF_8, invalid: :replace, undef: :replace, replace: "") unless text.encoding == Encoding::UTF_8
        text.scrub("")
      end

      # Decodes everything outside the code the check reads as code, so a
      # sentence is never read with its escapes still in it. Each piece of
      # code is kept as written, or passed to the block.
      def decode(text)
        decoded = +""
        position = 0
        Document.code_ranges(text).each do |range|
          code = text[range]
          decoded << decode_prose(text[position...range.begin]) << (block_given? ? yield(code) : code)
          position = range.end
        end
        decoded << decode_prose(text[position..].to_s)
      end

      # Code decoded as a student could read it, except inside a string
      # literal, where an escape or an entity is the string's own text
      # ('It\'s', "&lt;"). An f-string's entities are decoded, since a field
      # written with entity braces is code.
      def decode_code(code)
        decoded = +""
        position = 0
        PythonLexer.tokens(code).each do |token|
          next unless token.type == :string

          literal = token.text.match?(/\A[rRbBuU]?[fF]/) ? token.text.gsub(ENTITY) { entity(Regexp.last_match) || Regexp.last_match(0) } : token.text
          decoded << decode_prose(code[position...token.start]) << literal
          position = token.finish
        end
        decoded << decode_prose(code[position..].to_s)
      end

      def decode_prose(text)
        text.gsub(ENTITY) { entity(Regexp.last_match) || Regexp.last_match(0) }.gsub(ESCAPE, '\1')
      end

      def characters(text)
        text.unicode_normalize(:nfkd).gsub(NOT_KEPT, "").gsub(SPACE, " ").gsub(LOOKALIKE, LOOKALIKES).unicode_normalize(:nfc)
      end

      # #characters, except that a letter that is only itself plus accents
      # stays as written: its compatibility and canonical forms agree (no
      # fullwidth, styled or ligature letter), and its base letter isn't a
      # lookalike, which is shown as the ASCII letter it reads as. Every
      # other character, an accent left over on a symbol or a digit
      # included, is folded, and so is every ASCII control character but tab
      # and newline (deleted, or a space for a vertical tab or form feed).
      def lettered(text)
        text.unicode_normalize(:nfc).gsub(/[^\t\n\x20-\x7E]/) { |char| written_letter?(char) ? char : characters(char) }
      end

      def written_letter?(char)
        return false unless char.match?(/\A\p{L}\z/)

        decomposed = char.unicode_normalize(:nfd)
        decomposed == char.unicode_normalize(:nfkd) && !LOOKALIKES.key?(decomposed[0]) && !decomposed.match?(/\p{DI}/)
      end

      def entity(match)
        if match[1] then codepoint(match[1].to_i)
        elsif match[2] then codepoint(match[2].to_i(16))
        else ENTITIES[match[3] || match[4]]
        end
      end

      def codepoint(number)
        number.chr(Encoding::UTF_8)
      rescue RangeError
        nil
      end
    end
  end
end
