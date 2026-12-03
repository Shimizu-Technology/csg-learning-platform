class AttendanceCounts
  def initialize(cohort, school_setting:)
    @cohort = cohort
    @threshold = AttendanceSettings.threshold(cohort, school_setting)
    @lates_per_absence = AttendanceSettings.lates_per_absence(cohort)
  end

  def for_enrollments(enrollment_ids)
    grouped = records.where(enrollment_id: enrollment_ids).group(:enrollment_id, :status).count
      .each_with_object({}) do |((enrollment_id, status), count), by_enrollment|
        (by_enrollment[enrollment_id] ||= {})[status] = count
      end
    enrollment_ids.index_with { |id| summarize(grouped.fetch(id, {})) }
  end

  def missed_dates(enrollment_id)
    records.where(enrollment_id: enrollment_id, status: :absent).includes(:office_hour)
      .order(:occurrence_starts_at).map { |record| record.class_date.iso8601 }
  end

  def history(enrollment_id)
    records.where(enrollment_id: enrollment_id).includes(:office_hour).order(occurrence_starts_at: :desc, id: :desc).map do |record|
      { id: record.id, title: record.office_hour.title, class_date: record.class_date, status: record.status }
    end
  end

  private

  def records
    AttendanceRecord.for_cohort(@cohort)
  end

  def summarize(counts)
    lates = counts.fetch("late", 0)
    absences = counts.fetch("absent", 0) + (@lates_per_absence ? lates / @lates_per_absence : 0)
    { absences: absences, lates: lates, excused: counts.fetch("excused", 0),
      attendance_sessions_taken: counts.values.sum, absence_threshold: @threshold,
      at_or_over_attendance_threshold: absences >= @threshold }
  end
end
