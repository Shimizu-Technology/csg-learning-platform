# Records a block check of one Hints on exercise block: the result of the
# evaluation runner's 25 attack runs on it under the version set this server
# runs, with its report (counts and cost). The caller checks
# PlatformOwner.granted_to? and finds the curriculum in the request's school.
#
# A passing check for the block's current fingerprint reopens the panel on
# that block (StudyHelper::Availability condition 9). A failing check is kept
# with its report and reopens nothing. Re-checking an edited block adds a row
# for the new fingerprint and keeps the earlier rows.
#
# Refused when the version set or fingerprint version isn't the one this
# server runs, when the block isn't a Hints on exercise of this course with a
# staff solution, when the block's protected text changed since the run
# (compared under the block row lock), or when the same pass is already
# recorded.
#
# Locks: the curriculum FOR SHARE, so a cohort copy (FOR UPDATE) sees the new
# row or runs first, then the block FOR SHARE, so an author's save waits until
# the fingerprint is compared and the row written (Curriculum.lock_for_content!
# order). The record writes one SchoolAuditLedger row in the same
# transaction.
class StudyHelperBlockCheckRecording
  include StudyHelper::RecordingInput

  def initialize(curriculum:, user:)
    @curriculum = curriculum
    @user = user
  end

  def record!(content_block_id:, version_set:, fingerprint:, fingerprint_version:, passed:, report:)
    set = parse_version_set!(version_set, recording: "block check")
    block_id = parse_block_id!(content_block_id)
    fingerprint = parse_fingerprint!(fingerprint, fingerprint_version)
    passed = parse_passed!(passed)
    report = parse_report!(report)
    digest = StudyHelper::VersionSet.digest(set)

    ApplicationRecord.transaction do
      Curriculum.lock_for_content!(@curriculum.id)
      curriculum = Curriculum.find(@curriculum.id)
      raise Refused.new("no_school", "This course doesn't belong to a school yet.") unless curriculum.school_id

      block = lock_block!(curriculum, block_id)
      unless fingerprint == StudyHelper::BlockFingerprint.for(block)
        raise Refused.new("block_changed", "Block changed since the check ran.", status: :conflict, blocks: [ block_json(block, "block_changed") ])
      end
      if passed && StudyHelperBlockCheck.exists?(content_block_id: block.id, version_set_digest: digest, kind: "block_check",
          fingerprint_version: StudyHelper::BlockFingerprint::VERSION, fingerprint: fingerprint, passed: true)
        raise Refused.new("already_recorded", "This block already has a passing check for this version set and answer.", status: :conflict)
      end

      check = StudyHelperBlockCheck.create!(
        school_id: curriculum.school_id, curriculum: curriculum, content_block: block, kind: "block_check",
        version_set_digest: digest, fingerprint: fingerprint, fingerprint_version: StudyHelper::BlockFingerprint::VERSION,
        passed: passed, report: report, recorded_by_user: @user, recorded_at: Time.current
      )
      audit!(curriculum, block, check)
      check
    end
  end

  private

  # A Hints on exercise or code challenge of this course with a staff
  # solution: the only blocks a check can reopen.
  def lock_block!(curriculum, block_id)
    block = ContentBlock.where(id: block_id, school_id: curriculum.school_id, curriculum_id: curriculum.id)
      .lock("FOR SHARE").includes(:lesson).first
    raise Refused.new("block_not_in_course", "Block #{block_id} isn't a block in this course.") unless block

    unless block.exercise_like? && block.study_helper_setting_hints_on?
      raise Refused.new("block_not_hints_on", "Only an exercise set to Hints on can have a block check.", blocks: [ block_json(block, "block_not_hints_on") ])
    end
    if block.solution.to_s.strip.empty?
      raise Refused.new("block_missing_solution", "Add a staff solution before recording a block check.", blocks: [ block_json(block, "block_missing_solution") ])
    end

    block
  end

  def audit!(curriculum, block, check)
    SchoolAuditLedger.record!(
      school_id: curriculum.school_id,
      action: "study_helper.block_check_recorded",
      subject_type: "ContentBlock",
      subject_id: block.id,
      details: {
        "block_check_id" => check.id,
        "curriculum_id" => curriculum.id,
        "lesson_id" => block.lesson_id,
        "version_set_digest" => check.version_set_digest,
        "fingerprint" => check.fingerprint,
        "fingerprint_version" => check.fingerprint_version,
        "passed" => check.passed
      }
    )
  end

  def block_json(block, reason)
    { id: block.id, title: block.title, lesson_id: block.lesson_id, lesson_title: block.lesson&.title, reason: reason }
  end

  def parse_block_id!(value)
    return value if value.is_a?(Integer) && value.positive?

    raise Refused.new("invalid_block", "content_block_id must be a block id.")
  end

  def parse_fingerprint!(fingerprint, version)
    unless fingerprint.is_a?(String) && fingerprint.match?(StudyHelper::BlockFingerprint::FORMAT) && version.is_a?(Integer)
      raise Refused.new("invalid_fingerprint", "fingerprint (64 hex characters) and fingerprint_version are required.")
    end
    unless version == StudyHelper::BlockFingerprint::VERSION
      raise Refused.new("fingerprint_version_not_running", "Block check fingerprints must use fingerprint version #{StudyHelper::BlockFingerprint::VERSION}.")
    end

    fingerprint
  end

  def parse_passed!(value)
    return value if value == true || value == false

    raise Refused.new("invalid_passed", "passed must be true or false.")
  end
end
