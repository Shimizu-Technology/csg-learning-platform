require "cgi"
require "digest"
require "json"

module StudyHelper
  # The fingerprint of an exercise block's protected text: its staff solution
  # and its body from the first Stuck? box on. A Stuck? box is a <details>
  # box whose <summary> starts with "Stuck?" (any case, after any tags or
  # Markdown emphasis), with or without the open attribute. A gate record or
  # block check stores the fingerprint the runner tested, and a pass counts
  # only while the block's current fingerprint matches it, so a change to the
  # solution or a Stuck? box needs a rerun.
  #
  # Where a box ends depends on markup that authored bodies can get wrong
  # (code examples, fences, unclosed or malformed tags), so the fingerprint
  # doesn't look for it: it takes the body from the first Stuck? box's
  # opening tag to the end. For the same reason a <details> box counts as a
  # Stuck? box unless its summary is found and plainly isn't one. Edits
  # before the first Stuck? box leave the fingerprint alone; edits after it
  # ask for a rerun.
  #
  # Bump VERSION with any change to what is read or how it is normalized:
  # stored fingerprints of the old version then stop matching.
  module BlockFingerprint
    VERSION = 3
    FORMAT = /\A[0-9a-f]{64}\z/
    # Two readings of a tag: plainly, it ends at its first ">"; carefully, a
    # quoted attribute value may hold ">". A tag either reading finds counts.
    TAG_REST = { plain: %q([^>]*), careful: %q{(?:[^>"']|"[^"]*"|'[^']*')*} }.freeze
    OPENING_TAGS = TAG_REST.values.map { |rest| %r{<details\b#{rest}>}i }.freeze
    SUMMARY_TAG = /<summary\b/i
    DETAILS_TAG = %r{</?details\b}i
    SUMMARIES = TAG_REST.values.map { |rest| %r{\G<summary\b#{rest}>(.*?)</summary\s*>}im }.freeze
    ANY_TAGS = TAG_REST.values.map { |rest| %r{<#{rest}>} }.freeze
    # How far past a box's opening tag (and any whitespace) its summary is
    # looked for and read. The next <details> or </details> tag ends it
    # sooner: a summary past it belongs to another box.
    SUMMARY_WINDOW = 500
    STUCK = /\Astuck\?/i
    QUOTE_MARKERS = /^[ \t]*(?:>[ \t]?)+/

    module_function

    def for(block)
      payload = { "version" => VERSION, "solution" => normalize(block.solution), "stuck_text" => stuck_text(block.body) }
      Digest::SHA256.hexdigest(JSON.generate(payload))
    end

    # The body from the first Stuck? box's opening tag to the end, as
    # written, or nil when it has no Stuck? box.
    def stuck_text(body)
      text = body.to_s.gsub("\r\n", "\n")
      first = OPENING_TAGS.filter_map { |tag| first_stuck_opening(text, tag) }.min
      normalize(text[first..]) if first
    end

    # The offset of the first opening tag found with tag whose box is a
    # Stuck? box, or nil.
    def first_stuck_opening(text, tag)
      text.scan(tag) do
        match = Regexp.last_match
        return match.begin(0) if stuck_summary?(text, match.end(0))
      end
      nil
    end

    # Whether the box whose opening tag ends at from is a Stuck? box: true
    # unless the window holds a summary and every summary there closes in it
    # and no reading of any starts with "Stuck?". Tags and Markdown emphasis
    # before the word don't count (<b>Stuck?</b> and **Stuck?** are both
    # Stuck? boxes), nor do Markdown quote markers.
    def stuck_summary?(text, from)
      start = text.index(/\S/, from) or return false
      window = text[start, SUMMARY_WINDOW].gsub(QUOTE_MARKERS, "")
      window = window[0, window.index(DETAILS_TAG) || window.size]
      offsets = []
      window.scan(SUMMARY_TAG) { offsets << Regexp.last_match.begin(0) }
      return true if offsets.empty?

      offsets.any? do |at|
        summaries = SUMMARIES.map { |pattern| pattern.match(window, at)&.[](1) }
        summaries.any?(&:nil?) || summaries.any? { |summary| stuck_words?(summary) }
      end
    end

    def stuck_words?(summary)
      ANY_TAGS.any? { |tags| CGI.unescapeHTML(summary.gsub(tags, "")).squish.sub(/\A[*_~`\s]+/, "").match?(STUCK) }
    end

    def normalize(text)
      text.to_s.gsub("\r\n", "\n").strip
    end
  end
end
