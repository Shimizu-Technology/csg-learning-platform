require "cgi"
require "digest"
require "json"

module StudyHelper
  # The fingerprint of an exercise block's protected text: its staff solution
  # and its body from the first Stuck? box on. A Stuck? box is a <details>
  # box whose <summary> starts with "Stuck?", with or without the open
  # attribute. A gate record or block check stores the fingerprint the runner
  # tested, and a pass counts only while the block's current fingerprint
  # matches it, so a change to the solution or a Stuck? box needs a rerun.
  #
  # Authored bodies can be malformed, and a misread here would let protected
  # text change without a rerun, so every reading errs toward reading more:
  # - Where a box ends isn't looked for: the fingerprint takes the body from
  #   the first Stuck? box's opening tag to the end.
  # - A <details> box counts as a Stuck? box unless the stretch after its
  #   opening tag (up to the next <details> or </details> tag, at most
  #   SUMMARY_WINDOW bytes) holds a <summary> tag and doesn't say "stuck"
  #   anywhere, read as written, without tags, or with entities decoded.
  # Edits before the first Stuck? box leave the fingerprint alone; edits
  # after it ask for a rerun.
  #
  # Bump VERSION with any change to what is read or how it is normalized:
  # stored fingerprints of the old version then stop matching.
  module BlockFingerprint
    VERSION = 3
    FORMAT = /\A[0-9a-f]{64}\z/
    OPENING_TAG = /<details\b/i
    DETAILS_TAG = %r{</?details\b}i
    SUMMARY_TAG = /<summary\b/i
    # Tags read plainly (ending at the first ">") and carefully (a quoted
    # attribute value may hold ">").
    TAGS = [ /<[^>]*>/, /<(?:[^>"']|"[^"]*"|'[^']*')*>/ ].freeze
    NAMED_ENTITY = /&[a-z][a-z0-9]*;?/i
    STUCK = /stuck/i
    SUMMARY_WINDOW = 500

    module_function

    def for(block)
      payload = { "version" => VERSION, "solution" => normalize(block.solution), "stuck_text" => stuck_text(block.body) }
      Digest::SHA256.hexdigest(JSON.generate(payload))
    end

    # The body from the first Stuck? box's opening tag to the end, as
    # written, or nil when it has no Stuck? box. Offsets are bytes, so long
    # non-ASCII bodies stay linear.
    def stuck_text(body)
      text = body.to_s.gsub("\r\n", "\n")
      bytes = text.b
      bytes.scan(OPENING_TAG) do
        match = Regexp.last_match
        return normalize(bytes.byteslice(match.begin(0)..).force_encoding(text.encoding)) if stuck_box?(bytes, match.end(0))
      end
      nil
    end

    def stuck_box?(bytes, from)
      window = bytes.byteslice(from, SUMMARY_WINDOW)
      window = window.byteslice(0, window.index(DETAILS_TAG) || window.bytesize)
      return true unless window.match?(SUMMARY_TAG)

      text = window.force_encoding(Encoding::UTF_8).scrub("")
      readings = [ text ] + TAGS.map { |tags| text.gsub(tags, "") }
      readings.any? { |reading| reading.match?(STUCK) || CGI.unescapeHTML(reading).gsub(NAMED_ENTITY, "").match?(STUCK) }
    end

    def normalize(text)
      text.to_s.gsub("\r\n", "\n").strip
    end
  end
end
