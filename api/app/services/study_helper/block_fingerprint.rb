require "cgi"
require "digest"
require "json"

module StudyHelper
  # The fingerprint of an exercise block's protected text: its staff solution
  # and the stretch of its body holding its Stuck? boxes. A Stuck? box is a
  # <details> box whose <summary> starts with "Stuck?" (any case, after any
  # tags or Markdown emphasis), with or without the open attribute. A gate
  # record or block check stores the fingerprint the runner tested, and a pass
  # counts only while the block's current fingerprint matches it, so a change
  # to the solution or a Stuck? box needs a rerun.
  #
  # The stretch runs from the first Stuck? box's opening tag to the last
  # </details> in the body, or to the end of the body when a Stuck? box opens
  # after that. A box's real closing tag can't come later, so no reading of
  # the markup (code examples, fences, malformed tags) can leave protected
  # text out. Edits before the first Stuck? box don't change the fingerprint;
  # edits between or after boxes may, which only asks for a rerun.
  #
  # Bump VERSION with any change to what is read or how it is normalized:
  # stored fingerprints of the old version then stop matching.
  module BlockFingerprint
    VERSION = 2
    FORMAT = /\A[0-9a-f]{64}\z/
    # Two readings of a tag: plainly, it ends at its first ">"; carefully, a
    # quoted attribute value may hold ">". An opening tag either finds counts.
    TAG_REST = { plain: %q([^>]*), careful: %q{(?:[^>"']|"[^"]*"|'[^']*')*} }.freeze
    OPENING_TAGS = TAG_REST.values.map { |rest| %r{<details\b#{rest}>}i }.freeze
    CLOSING_TAG = %r{</details\b[^>]*>}i
    SUMMARY_OPEN = /\A\s*<summary\b/i
    SUMMARIES = TAG_REST.values.map { |rest| %r{\A\s*<summary\b#{rest}>(.*?)</summary\s*>}im }.freeze
    ANY_TAGS = TAG_REST.values.map { |rest| %r{<#{rest}>} }.freeze
    # How far past a box's opening tag its summary is read.
    SUMMARY_WINDOW = 500
    STUCK = /\Astuck\?/i
    QUOTE_MARKERS = /^[ \t]*(?:>[ \t]?)+/

    module_function

    def for(block)
      payload = { "version" => VERSION, "solution" => normalize(block.solution), "stuck_text" => stuck_text(block.body) }
      Digest::SHA256.hexdigest(JSON.generate(payload))
    end

    # The stretch of the body holding its Stuck? boxes, as written, or nil
    # when it has none.
    def stuck_text(body)
      text = body.to_s.gsub("\r\n", "\n")
      openings = OPENING_TAGS.flat_map { |tag| matches(text, tag) }.select { |match| stuck_summary?(text, match.end(0)) }
      return if openings.empty?

      first = openings.map { |match| match.begin(0) }.min
      last_open = openings.map { |match| match.end(0) }.max
      last_close = matches(text, CLOSING_TAG).last&.end(0)
      normalize(text[first...(last_close && last_close > last_open ? last_close : text.size)])
    end

    def matches(text, pattern)
      found = []
      text.scan(pattern) { found << Regexp.last_match }
      found
    end

    # Whether the box whose opening tag ends at from has a Stuck? summary.
    # Tags and Markdown emphasis before the word don't count: <b>Stuck?</b>
    # and **Stuck?** are both Stuck? boxes, and either reading of the tags
    # counts, inside a Markdown quote too. A summary that doesn't close
    # within the window counts as well.
    def stuck_summary?(text, from)
      inner = text[from, SUMMARY_WINDOW].gsub(QUOTE_MARKERS, "")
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
