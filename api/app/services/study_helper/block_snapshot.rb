require "digest"
require "json"

module StudyHelper
  # One turn's copy of its exercise block, read once when the turn is made.
  # The payload and the reply check both read this copy, never the block
  # again, and its digest is saved on the turn (study_helper_turns
  # .block_fingerprint holds the turn digest, not BlockFingerprint.for).
  # Dispatch and serve go ahead only while the block's current digest still
  # equals it, so a turn can't send one version's text and check the reply
  # against another's, even when the newer version has its own passing block
  # check.
  #
  # The digest covers every content field the copy holds: the title the
  # payload shows, the visible text, the starter code, the staff solution and
  # the protected text. It leaves out the block's id, so a cohort copy of the
  # curriculum, which moves the learner to an identical block with a new id,
  # doesn't count as a change; the recorder resolves the copied block through
  # the cohort's content redirect and Availability checks it, which is where
  # identity is checked. BlockFingerprint stays the gate and block-check
  # fingerprint; it leaves out the instructions before the first box, which
  # the payload sends.
  #
  # Bump DIGEST_VERSION with any change to the fields or how they are
  # normalized: digests saved by in-flight turns of the old version then stop
  # matching, and those turns end as a block change.
  BlockSnapshot = Data.define(:id, :title, :visible_text, :protected_text, :solution, :starter_code, :digest) do
    def self.read(block)
      from_block(ContentBlock.uncached { ContentBlock.find(block.id) })
    end

    def self.from_block(block)
      fields = {
        id: block.id, title: block.display_title(fallback: "Exercise"), visible_text: ExerciseText.visible(block.body),
        protected_text: ExerciseText.protected_text(block.body), solution: block.solution.to_s,
        starter_code: block.submission_config.to_h.dig("runner", "starter_code").to_s
      }
      new(**fields, digest: digest_of(fields.except(:id)))
    end

    def self.digest_of(fields)
      Digest::SHA256.hexdigest(JSON.generate({ "version" => BlockSnapshot::DIGEST_VERSION }.merge(fields.transform_keys(&:to_s))))
    end

    # Whether a block (read fresh by the caller) still has this copy's digest.
    # A missing block never does.
    def self.matches?(block, digest) = block.present? && from_block(block).digest == digest

    def taught_names = ExerciseText.code_names(visible_text)
  end
  BlockSnapshot::DIGEST_VERSION = 2
end
