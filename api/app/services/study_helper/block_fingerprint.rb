require "digest"
require "json"

module StudyHelper
  # The fingerprint of an exercise block's protected text: its staff solution
  # and its body from the first <details> box on, which holds its Stuck?
  # boxes. A gate record or block check stores the fingerprint the runner
  # tested, and a pass counts only while the block's current fingerprint
  # matches it, so a change to the solution or a Stuck? box needs a rerun.
  #
  # Telling which box is a Stuck? box, and where a box ends, both depend on
  # markup that authored bodies can get wrong, and a misread would let
  # protected text change without a rerun. So the fingerprint reads neither:
  # it takes everything from the first <details> opening tag to the end.
  # Edits to the instructions before the first box leave the fingerprint
  # alone; edits from the first box on ask for a rerun.
  #
  # Bump VERSION with any change to what is read or how it is normalized:
  # stored fingerprints of the old version then stop matching.
  module BlockFingerprint
    VERSION = 3
    FORMAT = /\A[0-9a-f]{64}\z/
    OPENING_TAG = /<details\b/i

    module_function

    def for(block)
      for_text(body: block.body, solution: block.solution)
    end

    def for_text(body:, solution:)
      payload = { "version" => VERSION, "solution" => normalize(solution), "boxed_text" => boxed_text(body) }
      Digest::SHA256.hexdigest(JSON.generate(payload))
    end

    # The body from its first <details> opening tag to the end, as written,
    # or nil when it has none.
    def boxed_text(body)
      boxed = split(body).last
      normalize(boxed) if boxed
    end

    # The body cut at its first <details> opening tag, found on bytes: the
    # text before the tag and the text from it to the end (nil when there is
    # no box). ExerciseText cuts here too, so the provider and the
    # fingerprint agree on what is protected.
    def split(body)
      text = body.to_s.gsub("\r\n", "\n")
      first = text.b.index(OPENING_TAG)
      first ? [ text.byteslice(0, first), text.byteslice(first..) ] : [ text, nil ]
    end

    def normalize(text)
      text.to_s.gsub("\r\n", "\n").strip
    end
  end
end
