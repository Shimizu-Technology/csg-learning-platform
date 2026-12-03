class AttendanceEscalation
  def initialize(cohort, actor:, school_setting:, counts:)
    @cohort, @actor, @school_setting, @counts = cohort, actor, school_setting, counts
  end

  def call(enrollment, before, after)
    return if before == after

    cases = Intervention.where(school_id: @cohort.school_id, enrollment_id: enrollment.id, trigger_type: :attendance)
    active = cases.active.lock.first
    increased = after.fetch(:absences) > before.fetch(:absences)
    urgent = after.fetch(:absences) >= after.fetch(:absence_threshold) + 2
    if active
      notify = increased && urgent && !active.evidence_snapshot["attendance_urgent_notified"]
      snapshot = evidence(enrollment, after).merge("attendance_urgent_notified" => notify || active.evidence_snapshot["attendance_urgent_notified"] == true)
      active.update!(evidence_snapshot: snapshot, severity: (urgent ? :urgent : active.severity))
      NotificationDeliveryService.attendance_escalation(active, urgent_update: true, notify_observers: notify_observers?) if notify
    elsif increased && after.fetch(:at_or_over_attendance_threshold)
      owner = owner_for(enrollment)
      return unless owner

      intervention = cases.create!(enrollment: enrollment, owner: owner, created_by: @actor,
        severity: urgent ? :urgent : :normal, next_follow_up_at: 1.week.from_now,
        evidence_snapshot: evidence(enrollment, after).merge("attendance_urgent_notified" => urgent))
      NotificationDeliveryService.attendance_escalation(intervention, notify_observers: notify_observers?)
    end
  end

  private

  def evidence(enrollment, counts)
    counts.except(:at_or_over_attendance_threshold).stringify_keys.merge("missed_session_dates" => @counts.missed_dates(enrollment.id))
  end

  def notify_observers?
    AttendanceSettings.notify_observers?(@school_setting)
  end

  def owner_for(enrollment)
    instructors = SchoolRecipients.cohort_staff(cohort: @cohort, school: @cohort.school_id, roles: :instructor).where.not(id: enrollment.user_id)
    instructors.find_by(id: @cohort.support_instructor_id) ||
      instructors.order(:id).first ||
      SchoolRecipients.admins(school: @cohort.school_id).where.not(id: enrollment.user_id).order(:id).first
  end
end
