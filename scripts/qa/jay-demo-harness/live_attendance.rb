# Jay demo v4 (up.sh --live-cohort --attendance): attendance for Spring Cohort, recorded through the app's own
# AttendanceSession service (as Instructor 2 saving each class), so counts, audit rows and any escalation are real.
# The school switch goes on; "Notify observers of attendance escalations" stays off (Leon's default).
module JayLiveAttendance
  THRESHOLD = 3
  # Classes already taken, oldest first; anything not listed is Present. The most recent class (Tuesday) is
  # left untaken for the video, where marking Jonah Absent takes him to 3 of 3.
  MARKS = [
    { "jonah" => "present", "priya" => "absent", "mira" => "present", "teo" => "present" },
    { "jonah" => "absent", "priya" => "present", "mira" => "present", "teo" => "excused" },
    { "jonah" => "present", "priya" => "absent", "mira" => "late", "teo" => "present" },
    { "jonah" => "absent", "priya" => "present", "mira" => "present", "teo" => "present" }
  ].freeze

  def self.seed(school:, cohort:, instructor:, learners:, now: Time.current)
    setting = SchoolSetting.find_by!(school_id: school.id)
    setting.update!(features: setting.features.merge("attendance" => true))
    # Spring Cohort is a program cohort, so it inherits attendance; only the threshold is set on the cohort.
    cohort.update!(settings: cohort.settings.merge(AttendanceSettings::THRESHOLD => THRESHOLD))
    raise "Spring Cohort must inherit attendance" unless FeatureSwitches.enabled?(:attendance, cohort: cohort, school: setting.features)

    # The roster only includes learners enrolled before a class started.
    Enrollment.where(cohort: cohort).update_all(enrolled_at: cohort.start_date.beginning_of_day - 1.day)
    occurrences = cohort.office_hours.where(event_kind: :live_class).flat_map do |event|
      event.previous_occurrence_starts(before: now, limit: 10).map { |starts_at| [ event, starts_at ] }
    end.sort_by(&:last)
    raise "Expected at least five past classes, found #{occurrences.size}" if occurrences.size < MARKS.size + 1
    present = learners.keys.index_with("present")

    context = SchoolContext.resolve(user: instructor, selector: school.slug)
    enrollment_ids = Enrollment.where(cohort: cohort).joins(:user).pluck("users.first_name", "enrollments.id")
      .to_h.transform_keys(&:downcase)
    occurrences[0...-1].each_with_index do |(event, starts_at), index|
      marks = MARKS[index] || present
      session = AttendanceSession.new(cohort: cohort, event: event, starts_at: starts_at, actor: instructor,
        school_setting: setting, context: context)
      revision = session.payload.fetch(:revision)
      rows = learners.keys.to_h { |key| [ enrollment_ids.fetch(key), { status: marks.fetch(key), note: nil } ] }
      session.save!(rows, revision: revision)
    end
    open = occurrences.last
    counts = AttendanceCounts.new(cohort, school_setting: setting).for_enrollments(enrollment_ids.values)
    { attendance_filmed: { office_hour_id: open.first.id, starts_at: open.last.utc.iso8601(6), title: open.first.title },
      attendance_counts: enrollment_ids.to_h { |key, id| [ key, counts.fetch(id).slice(:absences, :lates, :excused, :attendance_sessions_taken) ] } }
  end

  # Retakes: remove the filmed class's marks and the attendance follow-ups they opened, so Jonah is back at 2.
  def self.reset(cohort:)
    filmed = JSON.parse(File.read(File.join(ENV.fetch("JAY_STATE"), "fixture.json"))).fetch("attendance_filmed")
    ActiveRecord::Base.transaction do
      AttendanceRecord.for_cohort(cohort).where(office_hour_id: filmed.fetch("office_hour_id"),
        occurrence_starts_at: Time.iso8601(filmed.fetch("starts_at"))).delete_all
      Intervention.where(school_id: cohort.school_id, enrollment_id: cohort.enrollments.select(:id), trigger_type: :attendance).destroy_all
    end
  end
end
