module StudyHelper
  # Where each Hints on exercise block stands against its passing block
  # checks (and gate fixture rows) under the running version set and
  # fingerprint version, the same rows availability condition 9 reads:
  # - passed: a passing check matches the block's current fingerprint;
  # - not_yet_checked: no passing check yet, so the panel is paused on it
  #   (a block newly set to Hints on, or a new version set);
  # - answer_changed: passing checks exist, but the solution or the text from
  #   the first <details> box on changed since, so the panel is paused until
  #   a rerun.
  # The lesson editor shows the paused states; the owner's block check
  # listing shows all three.
  module BlockCheckStatus
    PASSED = "passed".freeze
    NOT_YET_CHECKED = "not_yet_checked".freeze
    ANSWER_CHANGED = "answer_changed".freeze
    STATUSES = [ PASSED, NOT_YET_CHECKED, ANSWER_CHANGED ].freeze

    module_function

    # { block id => status } for the Hints on exercise blocks among blocks,
    # with one query.
    def for_blocks(blocks, version_set_digest: VersionSet.current_digest)
      hinted = Array(blocks).select { |block| block.exercise_like? && block.study_helper_setting_hints_on? }
      return {} if hinted.empty?

      passing = StudyHelperBlockCheck.where(
        content_block_id: hinted.map(&:id), passed: true, version_set_digest: version_set_digest,
        fingerprint_version: BlockFingerprint::VERSION
      ).distinct.pluck(:school_id, :curriculum_id, :content_block_id, :fingerprint)
        .group_by { |school_id, curriculum_id, block_id, _| [ school_id, curriculum_id, block_id ] }
        .transform_values { |rows| rows.map(&:last) }
      hinted.to_h do |block|
        fingerprints = passing.fetch([ block.school_id, block.curriculum_id, block.id ], [])
        [ block.id, status(fingerprints, BlockFingerprint.for(block)) ]
      end
    end

    def status(passing_fingerprints, current_fingerprint)
      return NOT_YET_CHECKED if passing_fingerprints.empty?

      passing_fingerprints.include?(current_fingerprint) ? PASSED : ANSWER_CHANGED
    end
  end
end
