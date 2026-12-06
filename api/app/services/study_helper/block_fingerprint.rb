require "cgi"
require "digest"
require "json"

module StudyHelper
  # The fingerprint of an exercise block's protected text: its staff solution
  # and every Stuck? box in its body. A Stuck? box is a <details> box whose
  # <summary> starts with "Stuck?" (any case, after any tags or Markdown
  # emphasis), with or without the open attribute. A <details> tag inside a
  # fenced code block is an example, not a box, and a Stuck? box with no
  # closing tag runs to the end of the body. A gate record or block check stores the fingerprint the runner
  # tested, and a pass counts only while the block's current fingerprint
  # matches it, so a change to the solution or a Stuck? box needs a rerun and
  # other text edits don't.
  #
  # Bump VERSION with any change to what is read or how it is normalized:
  # stored fingerprints of the old version then stop matching.
  module BlockFingerprint
    VERSION = 2
    FORMAT = /\A[0-9a-f]{64}\z/
    # A quoted attribute value may contain ">".
    ATTRIBUTES = %q{(?:[^>"']|"[^"]*"|'[^']*')*}
    DETAILS_TAG = %r{<(/?)details\b#{ATTRIBUTES}>}i
    SUMMARY = %r{\A\s*<summary\b#{ATTRIBUTES}>(.*?)</summary\s*>}im
    STUCK = /\Astuck\?/i

    module_function

    def for(block)
      payload = { "version" => VERSION, "solution" => normalize(block.solution), "stuck_boxes" => stuck_boxes(block.body) }
      Digest::SHA256.hexdigest(JSON.generate(payload))
    end

    # Every Stuck? box in the body, in document order, as written (opening
    # tag to closing tag). A Stuck? box inside another one appears again on
    # its own; that is harmless for a fingerprint.
    def stuck_boxes(body)
      text = body.to_s.gsub("\r\n", "\n")
      open = []
      boxes = []
      fences = fence_ranges(text)
      text.scan(DETAILS_TAG) do
        match = Regexp.last_match
        next if fences.any? { |range| range.cover?(match.begin(0)) }

        if match[1].empty?
          open << match
        elsif (start = open.pop)
          box = text[start.begin(0)...match.end(0)]
          boxes << [ start.begin(0), normalize(box) ] if stuck_summary?(text[start.end(0)...match.begin(0)])
        end
      end
      open.each do |start|
        boxes << [ start.begin(0), normalize(text[start.begin(0)..]) ] if stuck_summary?(text[start.end(0)..])
      end
      boxes.sort_by(&:first).map(&:last)
    end

    # The character ranges of the body's fenced code blocks, fences
    # included, read as the reply check reads them.
    def fence_ranges(text)
      lines = text.split("\n", -1)
      starts = lines.each_with_object([ 0 ]) { |line, offsets| offsets << offsets.last + line.size + 1 }
      ranges = []
      ReplyCheck::Document.blocks(lines) do |kind, first, last|
        ranges << (starts[first]...starts[[ last, lines.size - 1 ].min + 1]) if kind == :fence
      end
      ranges
    end

    def stuck_summary?(inner)
      summary = inner[SUMMARY, 1]
      return false unless summary

      # Tags and Markdown emphasis before the word don't count: <b>Stuck?</b>
      # and **Stuck?** are both Stuck? boxes.
      CGI.unescapeHTML(summary.gsub(/<[^>]*>/, "")).squish.sub(/\A[*_~`\s]+/, "").match?(STUCK)
    end

    def normalize(text)
      text.to_s.gsub("\r\n", "\n").strip
    end
  end
end
