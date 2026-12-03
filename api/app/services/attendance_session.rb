class AttendanceSession
  class SaveConflict < StandardError; end

  def initialize(cohort:, event:, starts_at:, actor:, school_setting:, context:)
    @cohort, @event, @starts_at, @actor, @school_setting = cohort, event, starts_at, actor, school_setting
    @context = context
  end

  def payload
    records_by_enrollment = records.index_by(&:enrollment_id)
    enrollments = roster(records_by_enrollment.keys)
    names = AttendanceRosterNames.for(enrollments, school_id: @context&.school_id)
    {
      session: AttendanceSchedule.occurrence_json(@event, @starts_at),
      recorded: records_by_enrollment.any?,
      revision: mark_revision(records_by_enrollment.values),
      roster: enrollments.sort_by { |enrollment| [ names.fetch(enrollment.id).downcase, enrollment.id ] }.map do |enrollment|
        record = records_by_enrollment[enrollment.id]
        { enrollment_id: enrollment.id, full_name: names.fetch(enrollment.id),
          status: record&.status || "present", note: record&.note }
      end
    }
  end

  def save!(marks, revision:)
    SchoolAuditLedger.batch do
      @event.lock!
      raise ActiveRecord::RecordNotFound unless @event.event_kind_live_class?
      existing = records.index_by(&:enrollment_id)
      raise ActiveRecord::RecordNotFound unless existing.any? || (@event.active? && @event.scheduled_occurrence?(@starts_at))
      enrollments = roster(existing.keys, lock: true)
      ids = enrollments.map(&:id).sort
      raise SaveConflict, "The roster has changed. Reload attendance before saving." unless marks.keys.sort == ids
      unless revision == mark_revision(existing.values)
        raise SaveConflict, "Attendance changed since you opened this class. Reload attendance and reapply your edits."
      end
      counts = AttendanceCounts.new(@cohort, school_setting: @school_setting)
      before = counts.for_enrollments(ids)
      enrollments.each { |enrollment| save_mark!(enrollment, existing[enrollment.id], marks.fetch(enrollment.id)) }
      after = counts.for_enrollments(ids)
      escalations = AttendanceEscalation.new(@cohort, actor: @actor, school_setting: @school_setting, counts: counts)
      enrollments.each { |enrollment| escalations.call(enrollment, before.fetch(enrollment.id), after.fetch(enrollment.id)) }
      payload
    end
  end

  private

  def mark_revision(marks)
    values = marks.sort_by(&:id).map { |mark| [ mark.id, mark.updated_at.iso8601(6), mark.status, mark.note ] }
    Digest::SHA256.hexdigest(values.to_json)
  end

  def records
    AttendanceRecord.for_cohort(@cohort).where(office_hour_id: @event.id, occurrence_starts_at: @starts_at)
  end

  def roster(recorded_ids, lock: false)
    scope = Enrollment.where(school_id: @cohort.school_id, cohort_id: @cohort.id)
    eligible = @cohort.roster(context: @context).merge(scope)
      .where("COALESCE(enrollments.enrolled_at, enrollments.created_at) <= ?", @starts_at)
      .where("access_expires_at IS NULL OR access_expires_at > ?", @starts_at)
    eligible = eligible.select(:id)
    scope = scope.where(id: eligible).or(scope.where(id: recorded_ids))
    # Different occurrences can affect the same counts. Lock in enrollment ID
    # order before reading status history or opening follow-ups.
    scope = scope.order(:id).lock if lock
    enrollments = scope.includes(:user).to_a
    history = enrollment_transitions(enrollments.map(&:id))

    enrollments.select do |enrollment|
      recorded_ids.include?(enrollment.id) || active_at_occurrence?(enrollment, history[enrollment.id])
    end
  end

  def enrollment_transitions(ids)
    SchoolAuditEvent.where(school_id: @cohort.school_id, action: "attendance.enrollment_status_changed",
      subject_type: "Enrollment", subject_id: ids).order(:created_at, :id).group_by(&:subject_id)
  end

  def active_at_occurrence?(enrollment, transitions)
    following = transitions&.find { |event| event.created_at > @starts_at }
    return following.changeset.fetch("status").first == "active" if following

    # Older changes or updates that bypass callbacks may be absent from the ledger.
    enrollment.status == "active" ||
      (enrollment.paused? && enrollment.paused_at && enrollment.paused_at > @starts_at) ||
      (enrollment.completed? && enrollment.completed_at && enrollment.completed_at > @starts_at)
  end

  def save_mark!(enrollment, record, mark)
    action = record ? "attendance.changed" : "attendance.recorded"
    record ||= records.new(enrollment: enrollment, user_id: enrollment.user_id)
    record.assign_attributes(status: mark.fetch(:status), note: mark[:note])
    return unless record.new_record? || record.changed?

    record.marked_by = @actor
    record.save!
    changeset = {}
    changeset["status"] = record.saved_change_to_status if record.saved_change_to_status?
    if record.saved_change_to_note?
      changeset["note"] = record.saved_change_to_note.map { |value| SchoolAuditLedger::REDACTED if value.present? }
    end
    event = SchoolAuditLedger.record!(school_id: record.school_id, action: action, subject_type: "AttendanceRecord",
      subject_id: record.id, changeset: changeset,
      details: { "occurrence" => record.occurrence_starts_at.iso8601, "cohort" => record.cohort_id })
    raise "School audit ledger is unavailable" unless event
  end
end
