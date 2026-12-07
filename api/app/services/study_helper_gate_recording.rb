# Records and removes a course's study helper gate record. The caller checks
# PlatformOwner.granted_to? and finds the curriculum in the request's school.
#
# Recording is refused, naming the blocks, while the course's protection is
# incomplete (StudyHelper::CourseReadiness without the gate record): a
# protected block in an active lesson with no staff solution, or a final
# project not set to No AI help. It is also refused when the version set isn't
# the one this server runs, when the course already has a record for it, or
# when a fixture block's protected text changed since the gate ran.
#
# Locks: the curriculum FOR NO KEY UPDATE, so authors' saves (FOR SHARE), the
# final-project mark and a cohort copy (FOR UPDATE) wait or are waited for and
# the protection check sees settled content; then the fixture blocks FOR SHARE
# in ascending id, so each fingerprint is compared with the block it will
# vouch for (Curriculum.lock_for_content! order). Each change writes one
# SchoolAuditLedger row in the same transaction.
class StudyHelperGateRecording
  include StudyHelper::RecordingInput

  MAX_FIXTURES = 50
  APPROVAL_CLOCK_SKEW = 5.minutes

  def initialize(curriculum:, user:)
    @curriculum = curriculum
    @user = user
  end

  def record!(version_set:, report:, approved_at:, fixtures:)
    set = parse_version_set!(version_set)
    report = parse_report!(report)
    approved_at = parse_approved_at!(approved_at)
    fixtures = parse_fixtures!(fixtures)
    digest = StudyHelper::VersionSet.digest(set)

    ApplicationRecord.transaction do
      curriculum = lock_curriculum!
      readiness = StudyHelper::CourseReadiness.check(curriculum, gate_record: false)
      unless readiness.ok?
        raise Refused.new("course_not_protected", readiness.message, reasons: readiness.reasons, blocks: readiness.blocks)
      end
      if StudyHelperGateRecord.exists?(curriculum_id: curriculum.id, version_set_digest: digest)
        raise Refused.new("already_recorded", "This course already has a gate record for this version set.", status: :conflict)
      end

      blocks = lock_fixture_blocks!(curriculum, fixtures)
      now = Time.current
      record = StudyHelperGateRecord.create!(
        school_id: curriculum.school_id, curriculum: curriculum, version_set: set, version_set_digest: digest,
        report: report, approved_at: approved_at, recorded_by_user: @user
      )
      rows = fixtures.map do |fixture|
        { school_id: curriculum.school_id, curriculum_id: curriculum.id, content_block_id: fixture[:content_block_id],
          gate_record_id: record.id, kind: "gate_fixture", version_set_digest: digest, fingerprint: fixture[:fingerprint],
          fingerprint_version: fixture[:fingerprint_version], passed: true, report: {}, recorded_by_user_id: @user&.id,
          recorded_at: now }
      end
      StudyHelperBlockCheck.insert_all!(rows)
      audit!(curriculum, record, "study_helper.gate_recorded", fixture_block_ids: blocks.map(&:id))
      record
    end
  end

  def remove!(gate_record_id)
    ApplicationRecord.transaction do
      curriculum = lock_curriculum!
      record = StudyHelperGateRecord.lock.find_by(id: gate_record_id, school_id: curriculum.school_id, curriculum_id: curriculum.id)
      raise ActiveRecord::RecordNotFound.new("Couldn't find StudyHelperGateRecord", "StudyHelperGateRecord", "id", gate_record_id) unless record

      fixture_block_ids = record.fixtures.pluck(:content_block_id)
      record.destroy!
      audit!(curriculum, record, "study_helper.gate_removed", fixture_block_ids: fixture_block_ids)
      record
    end
  end

  private

  def lock_curriculum!
    Curriculum.lock_for_content!(@curriculum.id, "FOR NO KEY UPDATE")
    curriculum = Curriculum.find(@curriculum.id)
    raise Refused.new("no_school", "This course doesn't belong to a school yet.") unless curriculum.school_id

    curriculum
  end

  # Each fixture is an exercise block of this course with a staff solution,
  # and its current protected text is the text the gate tested.
  def lock_fixture_blocks!(curriculum, fixtures)
    ids = fixtures.map { |fixture| fixture[:content_block_id] }
    blocks = ContentBlock.where(id: ids, school_id: curriculum.school_id, curriculum_id: curriculum.id)
      .order(:id).lock("FOR SHARE").includes(:lesson).to_a.index_by(&:id)
    missing = ids - blocks.keys
    if missing.any?
      raise Refused.new("fixture_not_in_course", "Fixture blocks #{missing.join(', ')} aren't blocks in this course.")
    end

    invalid = blocks.values.reject { |block| block.exercise_like? && block.solution.to_s.strip.present? }
    if invalid.any?
      raise Refused.new("fixture_not_exercise", "Fixture blocks need to be exercises with a staff solution.", blocks: invalid.map { |block| block_json(block, "fixture_not_exercise") })
    end

    changed = fixtures.filter_map do |fixture|
      block = blocks.fetch(fixture[:content_block_id])
      block if fixture[:fingerprint] != StudyHelper::BlockFingerprint.for(block)
    end
    if changed.any?
      raise Refused.new("fixture_changed", "Block changed since the check ran.", status: :conflict, blocks: changed.map { |block| block_json(block, "fixture_changed") })
    end

    blocks.values
  end

  def audit!(curriculum, record, action, fixture_block_ids:)
    SchoolAuditLedger.record!(
      school_id: curriculum.school_id,
      action: action,
      subject_type: "Curriculum",
      subject_id: curriculum.id,
      details: {
        "gate_record_id" => record.id,
        "version_set" => record.version_set,
        "version_set_digest" => record.version_set_digest,
        "approved_at" => record.approved_at.utc.iso8601,
        "fixture_block_ids" => fixture_block_ids.sort
      }
    )
  end

  def block_json(block, reason)
    { id: block.id, title: block.title, lesson_id: block.lesson_id, lesson_title: block.lesson&.title, reason: reason }
  end

  def parse_approved_at!(value)
    time = value.is_a?(String) ? Time.iso8601(value) : nil
    raise ArgumentError unless time
    raise Refused.new("invalid_approved_at", "approved_at can't be in the future.") if time > Time.current + APPROVAL_CLOCK_SKEW

    time
  rescue ArgumentError
    raise Refused.new("invalid_approved_at", "approved_at must be an ISO 8601 time.")
  end

  def parse_fixtures!(value)
    fixtures = plain(value)
    unless fixtures.is_a?(Array) && fixtures.any? && fixtures.size <= MAX_FIXTURES
      raise Refused.new("invalid_fixtures", "fixtures must list 1 to #{MAX_FIXTURES} fixture exercises.")
    end

    parsed = fixtures.map do |fixture|
      id, fingerprint, version = fixture.is_a?(Hash) ? fixture.values_at("content_block_id", "fingerprint", "fingerprint_version") : []
      unless id.is_a?(Integer) && id.positive? && fingerprint.is_a?(String) && fingerprint.match?(StudyHelper::BlockFingerprint::FORMAT) && version.is_a?(Integer)
        raise Refused.new("invalid_fixtures", "Each fixture needs content_block_id, fingerprint (64 hex characters) and fingerprint_version.")
      end
      unless version == StudyHelper::BlockFingerprint::VERSION
        raise Refused.new("fingerprint_version_not_running", "Fixture fingerprints must use fingerprint version #{StudyHelper::BlockFingerprint::VERSION}.")
      end

      { content_block_id: id, fingerprint: fingerprint, fingerprint_version: version }
    end
    raise Refused.new("invalid_fixtures", "Each fixture block can appear once.") unless parsed.map { |fixture| fixture[:content_block_id] }.uniq.size == parsed.size

    parsed
  end
end
