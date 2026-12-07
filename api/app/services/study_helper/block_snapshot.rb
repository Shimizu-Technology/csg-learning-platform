module StudyHelper
  # One turn's copy of its exercise block, read once when the turn is made.
  # The payload and the reply check both read this copy, never the block
  # again, and its fingerprint is saved on the turn. Dispatch and serve go
  # ahead only while the block's current fingerprint still equals it, so a
  # turn can't send one version's text and check the reply against another's,
  # even when the newer version has its own passing block check.
  BlockSnapshot = Data.define(:id, :title, :visible_text, :protected_text, :solution, :starter_code, :fingerprint) do
    def self.read(block)
      block = ContentBlock.uncached { ContentBlock.find(block.id) }
      new(
        id: block.id, title: block.display_title(fallback: "Exercise"), visible_text: ExerciseText.visible(block.body),
        protected_text: ExerciseText.protected_text(block.body), solution: block.solution.to_s,
        starter_code: block.submission_config.to_h.dig("runner", "starter_code").to_s, fingerprint: BlockFingerprint.for(block)
      )
    end

    # Whether a block (read fresh by the caller) still has this copy's
    # protected text. A missing block never does.
    def self.matches?(block, fingerprint) = block.present? && BlockFingerprint.for(block) == fingerprint

    def taught_names = ExerciseText.code_names(visible_text)
  end
end
