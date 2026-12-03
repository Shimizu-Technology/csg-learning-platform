require "csv"

class CohortGradeProgressExport
  ATTENDANCE_COLUMNS = %i[absences lates excused attendance_sessions_taken at_or_over_attendance_threshold].freeze
  ATTENDANCE_HEADERS = ATTENDANCE_COLUMNS.map(&:to_s).freeze

  HEADERS = [
    "Learner", "Email", "Enrollment status", "Module", "Lesson", "Item",
    "Status", "Grade", "Grading scale", "Feedback", "Attempt",
    "Lesson progress", "Lesson steps handed in", "Lesson steps total",
    "Course steps handed in", "Course steps total", "Course progress (%)",
    "Lessons done", "Lessons total", "Behind", "Weeks behind", "Counts toward course progress",
    "Due", "Submitted at", "Graded", "School time zone", "Due (UTC)", "Submitted at (UTC)",
    "Graded (UTC)", "Cohort", "Exported at (UTC)", "Learner ID", "Enrollment ID",
    "Module ID", "Lesson ID", "Item ID",
    *ATTENDANCE_HEADERS
  ].freeze

  FORMULA_PREFIX = /\A[[:space:]]*[=+\-@＝＋－＠]|\A[\t\r\n]/
  LEARNER_NAME_ORDER = Arel.sql(<<~SQL.squish).freeze
    LOWER(COALESCE(NULLIF(BTRIM(CONCAT_WS(' ', users.first_name, users.last_name)), ''),
      SPLIT_PART(users.email, '@', 1)))
  SQL
  GRADING_SCALES = { "letter_abc_redo" => "A / B / C / Redo", "pass_redo" => "Pass / Redo" }.freeze

  def initialize(cohort, school_features:, now: Time.current, include_former_learners: false, context: nil)
    @cohort = cohort
    @context = context
    @school_features = school_features
    @now = now
    @include_former_learners = include_former_learners
    school_id = cohort.school_id if context&.observer? || cohort.school_id != School::CSG_ID
    @zone = Time.find_zone!(LearningCalendar.time_zone(school_id: school_id))
  end

  def filename
    name = @cohort.name.parameterize.presence&.first(120) || "cohort-#{@cohort.id}"
    "#{name}-grades-#{@now.in_time_zone(@zone).to_date.iso8601}.csv"
  end

  def each(strict: false)
    return enum_for(__method__, strict: strict) unless block_given?

    rows_written = 0
    # The UTF-8 marker lets spreadsheet apps open names with diacritics directly.
    yield "\uFEFF" + csv_row(HEADERS)
    each_enrollment_batch do |batch|
      projections = LearnerProgress.for_all(batch, now: @now, school_features: @school_features)
      attendance = attendance_counts(batch)
      batch.each do |enrollment|
        each_learner_row(enrollment, projections.fetch(enrollment.id)) do |row|
          values = attendance.fetch(enrollment.id, {})
          yield csv_row(row + values.values_at(*ATTENDANCE_COLUMNS))
          rows_written += 1
        end
      end
    end
    yield csv_row([ "Total rows: #{rows_written}" ])
  rescue StandardError => error
    raise if strict

    # Headers may already be committed. Omit the completion line and avoid
    # logging exception messages, which can contain values from private records.
    Rails.logger.error("[CohortGradeProgressExport] incomplete cohort_id=#{@cohort.id} rows_written=#{rows_written} error=#{error.class}")
  end

  private

  def attendance_counts(batch)
    return {} unless FeatureSwitches.enabled?(:attendance, cohort: @cohort, school: @school_features)

    @attendance_counts ||= AttendanceCounts.new(@cohort, school_setting: SchoolSetting.for_school_id(@cohort.school_id))
    @attendance_counts.for_enrollments(batch.map(&:id))
  end

  def each_enrollment_batch
    enrollments = @context ? Enrollment.for_school(context: @context).where(cohort_id: @cohort.id) : @cohort.enrollments
    scope = enrollments.joins(:user)
      .where.not(user_id: DataDeletionRequest.excluding_from_grade_exports.select(:user_id))
    scope = scope.merge(User.not_archived) unless @include_former_learners
    # Keep the sorted IDs only. Learner records and projections are loaded a batch at a time.
    scope.reorder(LEARNER_NAME_ORDER, "enrollments.id").pluck("enrollments.id").each_slice(100) do |ids|
      by_id = scope.where(id: ids).includes(:user).index_by(&:id)
      yield ids.filter_map { |id| by_id[id] }
    end
  end

  def each_learner_row(enrollment, projection)
    learner = enrollment.user
    identity = [ learner.full_name, learner.email, enrollment_status(enrollment) ]
    course = projection.overall
    pace = projection.pace unless learner.archived? || access_expired?(enrollment)
    course_values = [ course.fetch(:completed), course.fetch(:total), course.fetch(:percentage),
      course.fetch(:completed_lessons), course.fetch(:total_lessons), pace && (pace[:behind] ? "Yes" : "No"), pace&.fetch(:weeks_behind) ]
    context = [ @cohort.name, utc_time(@now), learner.id, enrollment.id ]
    grading_scale = GRADING_SCALES.fetch(enrollment.cohort.curriculum.grading_scale)
    emitted = false

    projection.content.modules.sort_by { |mod| [ mod.position, mod.id ] }.each do |mod|
      projection.content.lessons_for(mod).sort_by { |lesson| [ lesson.position, lesson.release_day, lesson.id ] }.each do |lesson|
        progress = projection.lesson_progress(lesson)
        due = progress.submission_window.fetch(:submissions_close_at)
        submissions_closed = progress.submission_window.fetch(:submissions_closed)
        lesson.completion_blocks.sort_by { |block| [ block.position, block.id ] }.each do |block|
          attempt = block.gradable_work_block? ? projection.latest_submissions[block.id] : nil
          grade = attempt&.grade
          graded = grade && attempt.graded_at
          submitted = attempt&.created_at
          status = if attempt
            attempt_status(attempt)
          else
            GradeProgressStatus.without_attempt(state: projection.block_state(block), available: progress.available,
              submissions_closed: submissions_closed, review_required: GradeProgressStatus.review_required?(block, enrollment, school: @school_features))
          end
          yield [ *identity, mod.name, lesson.title, block.display_title(fallback: block.block_type.humanize),
            status, grade && Submission.grade_label(grade), grading_scale, grade && attempt.feedback, attempt&.num_submissions,
            progress.status.humanize, progress.completed_blocks, progress.total_blocks, *course_values,
            projection.counted?(lesson) ? "Yes" : "No", local_time(due), local_time(submitted), local_time(graded),
            @zone.tzinfo.identifier, utc_time(due), utc_time(submitted), utc_time(graded), *context, mod.id, lesson.id, block.id ]
          emitted = true
        end
      end
    end
    return if emitted

    yield [ *identity, nil, nil, nil, nil, nil, grading_scale, nil, nil, nil, nil, nil, *course_values,
      nil, nil, nil, nil, @zone.tzinfo.identifier, nil, nil, nil, *context, nil, nil, nil ]
  end

  def enrollment_status(enrollment)
    return "Archived" if enrollment.user.archived?
    return "Expired" if enrollment.status == "active" && access_expired?(enrollment)

    enrollment.status.humanize
  end

  def attempt_status(attempt)
    return "Waiting for review" unless attempt.grade

    attempt.grade == "R" ? "Redo requested" : "Graded"
  end

  def access_expired?(enrollment)
    enrollment.access_expires_at && enrollment.access_expires_at <= @now
  end

  def local_time(time)
    time&.in_time_zone(@zone)&.strftime("%Y-%m-%d %H:%M")
  end

  def utc_time(time)
    time&.to_time&.getutc&.iso8601
  end

  def csv_row(values)
    CSV.generate_line(values.map { |value| value.is_a?(String) && FORMULA_PREFIX.match?(value) ? "'#{value}" : value }, row_sep: "\r\n")
  end
end
