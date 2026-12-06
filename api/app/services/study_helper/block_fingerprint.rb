require "cgi"
require "digest"
require "json"

module StudyHelper
  # The fingerprint of an exercise block's protected text: its staff solution
  # and every Stuck? box in its body. A Stuck? box is a <details> box whose
  # <summary> starts with "Stuck?" (any case, after any tags or Markdown
  # emphasis), with or without the open attribute. A gate record or block check stores the fingerprint the runner
  # tested, and a pass counts only while the block's current fingerprint
  # matches it, so a change to the solution or a Stuck? box needs a rerun and
  # other text edits don't.
  #
  # Authored bodies can be malformed, so the body is read two ways and every
  # box either reading finds counts. A reading that gets the markup wrong can
  # then only add text to the fingerprint, never hide a box:
  # - plainly: a tag ends at its first ">", and every </details> closes;
  # - carefully: a quoted attribute value may hold ">", and a </details>
  #   inside fenced code is an example that doesn't close the box.
  # An opening tag always opens, and a Stuck? box with no closing tag runs to
  # the end of the body.
  #
  # Bump VERSION with any change to what is read or how it is normalized:
  # stored fingerprints of the old version then stop matching.
  module BlockFingerprint
    VERSION = 2
    FORMAT = /\A[0-9a-f]{64}\z/
    TAG_REST = { plain: %q([^>]*), careful: %q{(?:[^>"']|"[^"]*"|'[^']*')*} }.freeze
    DETAILS_TAGS = TAG_REST.transform_values { |rest| %r{<(/?)details\b#{rest}>}i }.freeze
    SUMMARIES = TAG_REST.values.map { |rest| %r{\A\s*<summary\b#{rest}>(.*?)</summary\s*>}im }.freeze
    ANY_TAGS = TAG_REST.values.map { |rest| %r{<#{rest}>} }.freeze
    SUMMARY_OPEN = /\A\s*<summary\b/i
    # How far past a box's opening tag its summary is read.
    SUMMARY_WINDOW = 500
    STUCK = /\Astuck\?/i
    QUOTE = /\A(?:[ \t]*>)*/
    FENCE_OPEN = /\A[ \t]*(`{3,}|~{3,})/

    module_function

    def for(block)
      payload = { "version" => VERSION, "solution" => normalize(block.solution), "stuck_boxes" => stuck_boxes(block.body) }
      Digest::SHA256.hexdigest(JSON.generate(payload))
    end

    # Every Stuck? box either reading finds, in document order, as written
    # (opening tag to closing tag). A box that lies inside another one found
    # is already part of its text, so it isn't repeated.
    def stuck_boxes(body)
      text = body.to_s.gsub("\r\n", "\n")
      ranges = read_boxes(text, DETAILS_TAGS[:plain], []) + read_boxes(text, DETAILS_TAGS[:careful], fence_ranges(text))
      reach = -1
      ranges.uniq.sort_by { |range| [ range.begin, -range.end ] }.filter_map do |range|
        next if range.end <= reach

        reach = range.end
        normalize(text[range])
      end
    end

    # The character ranges of the Stuck? boxes found with tag. A closing tag
    # that starts inside one of the fences doesn't close.
    def read_boxes(text, tag, fences)
      open = []
      boxes = []
      text.scan(tag) do
        match = Regexp.last_match
        if match[1].empty?
          open << match
        elsif !in_fence?(fences, match.begin(0)) && (start = open.pop)
          boxes << (start.begin(0)...match.end(0)) if stuck_summary?(text, start.end(0), match.begin(0))
        end
      end
      open.each { |start| boxes << (start.begin(0)...text.size) if stuck_summary?(text, start.end(0), text.size) }
      boxes
    end

    # fences are in order and don't overlap.
    def in_fence?(fences, offset)
      fences.bsearch { |range| range.end > offset }&.cover?(offset) || false
    end

    # The character ranges of the body's fenced code blocks, fences included.
    # A fence opens on a line of three or more backticks or tildes, at any
    # indent and quote depth, and closes only on a line at the same quote
    # depth with up to three spaces, the same character at least as many
    # times, and nothing else. An unclosed fence runs to the end. Reading a
    # fence too generously only keeps a box open longer.
    def fence_ranges(text)
      ranges = []
      offset = 0
      fence = nil
      text.split("\n", -1).each do |line|
        depth = line[QUOTE].count(">")
        bare = line.sub(QUOTE, "")
        if fence
          marker, depth_open, start = fence
          if depth == depth_open && bare.match?(/\A {0,3}#{Regexp.escape(marker[0])}{#{marker.size},}[ \t]*\z/)
            ranges << (start...(offset + line.size))
            fence = nil
          end
        elsif (opening = bare.match(FENCE_OPEN))
          fence = [ opening[1], depth, offset ]
        end
        offset += line.size + 1
      end
      ranges << (fence.last...text.size) if fence
      ranges
    end

    # Whether the box whose opening tag ends at from (and whose closing tag,
    # if any, starts at to) has a Stuck? summary. Tags and Markdown emphasis
    # before the word don't count: <b>Stuck?</b> and **Stuck?** are both
    # Stuck? boxes, and either reading of the tags counts. A summary that
    # doesn't close within the window counts too.
    def stuck_summary?(text, from, to)
      inner = text[from...[ to, from + SUMMARY_WINDOW ].min]
      return false unless inner.match?(SUMMARY_OPEN)

      summaries = SUMMARIES.filter_map { |pattern| inner[pattern, 1] }
      return true if summaries.empty?

      summaries.any? do |summary|
        ANY_TAGS.any? { |tags| CGI.unescapeHTML(summary.gsub(tags, "")).squish.sub(/\A[*_~`\s]+/, "").match?(STUCK) }
      end
    end

    def normalize(text)
      text.to_s.gsub("\r\n", "\n").strip
    end
  end
end
