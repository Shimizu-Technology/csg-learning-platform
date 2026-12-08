require "digest"
require "json"

module StudyHelper
  # The protected text of every other protected block in a turn's course,
  # for the reply check only (spec "The reply check"): the staff solution and
  # the Stuck? boxes of each No AI help exercise and graded checkpoint in
  # the course's active lessons (CourseProtection, the same scope cohort
  # opt-in requires). None of it goes into the payload; the model sees only
  # its own exercise (Payload).
  #
  # A block's boxes are read by the helper's one rule (ExerciseText, the cut
  # BlockFingerprint makes): everything from its first <details> opening tag
  # to the end of the body. Nothing reads where a box ends, so no markup
  # (code, fences, quotes, lists, attributes) can cut a box short.
  module ProtectedText
    # blocks: [{ key:, solution:, stuck_boxes: }] in block id order, for the
    # reply check. digest: what serving a reply checked against them
    # compares (#digest).
    Read = Data.define(:blocks, :digest)

    module_function

    # Every protected block of the curriculum other than the turn's own
    # (except_id).
    def read(curriculum, except_id:)
      others = other_blocks(curriculum, except_id)
      blocks = others.map do |block|
        { key: "block_#{block.id}", solution: block.solution.to_s, stuck_boxes: ExerciseText.protected_text(block.body) }
      end
      Read.new(blocks: blocks, digest: digest_of(others))
    end

    # The digest of the other blocks' protected text as it is now: each
    # block's BlockFingerprint (its staff solution and everything from its
    # first box on), sorted. A block added to or taken out of the protected
    # set, or a changed solution or box, changes it; a cohort copy, which
    # gives the same content new ids, doesn't.
    def digest(curriculum, except_id:)
      digest_of(other_blocks(curriculum, except_id))
    end

    def other_blocks(curriculum, except_id)
      return [] unless curriculum

      ContentBlock.uncached { CourseProtection.protected_blocks(curriculum) }.reject { |block| block.id == except_id }
    end

    def digest_of(blocks)
      Digest::SHA256.hexdigest(JSON.generate(blocks.map { |block| BlockFingerprint.for(block) }.sort))
    end
  end
end
