require "csv"

class CohortGradeProgressExport
  HEADERS = %w[
    learner_id learner_name learner_email enrollment_id enrollment_status
    module_id module_name lesson_id lesson_title item_id item_title
    attempt_number status grade feedback graded_at_utc graded_at_cohort
    due_at_utc due_at_cohort cohort_time_zone lesson_progress_status
    lesson_steps_handed_in lesson_steps_total course_steps_handed_in course_steps_total
    course_progress_percent
  ].freeze

  FORMULA_PREFIX = /\A[=+\-@\t\r\n]/

  def initialize(cohort, school_features:, now: Time.current)
    @cohort = cohort
    @school_features = school_features
    @now = now
    override = cohort.settings&.fetch("time_zone", nil)
    @zone = (Time.find_zone(override) if override.is_a?(String)) || Time.find_zone!(LearningCalendar.time_zone)
  end

  def each
    return enum_for(__method__) unless block_given?

    # The UTF-8 marker lets spreadsheet apps open names with diacritics directly.
    yield "\uFEFF" + csv_row(HEADERS)
    enrollments = @cohort.enrollments.joins(:user).merge(User.not_archived).includes(:user)
    enrollments.find_in_batches(batch_size: 100) do |batch|
      projections = LearnerProgress.for_all(batch, now: @now, school_features: @school_features)
      batch.each do |enrollment|
        each_learner_row(enrollment, projections.fetch(enrollment.id)) { |row| yield csv_row(row) }
      end
    end
  end

  private

  def each_learner_row(enrollment, projection)
    learner = enrollment.user
    identity = [ learner.id, learner.full_name, learner.email, enrollment.id, enrollment.status ]
    course = projection.overall

    projection.content.modules.each do |mod|
      projection.content.lessons_for(mod).each do |lesson|
        progress = projection.lesson_progress(lesson)
        due_at = progress.submission_window.fetch(:submissions_close_at)
        lesson.content_blocks.each do |block|
          next unless block.gradable_work_block?

          attempt = projection.latest_submissions[block.id]
          next unless attempt || ContentBlock::REVIEW_REQUIRED_SUBMISSION_TYPES.include?(block.submission_type_for(enrollment, school: @school_features))

          grade = attempt&.grade
          yield [
            *identity, mod.id, mod.name, lesson.id, lesson.title, block.id, block.display_title(fallback: "Exercise"),
            attempt&.num_submissions, status_for(attempt, grade), grade, grade && attempt.feedback,
            *timestamps(grade && attempt.graded_at), *timestamps(due_at), @zone.tzinfo.identifier,
            progress.status, progress.completed_blocks, progress.total_blocks, course.fetch(:completed),
            course.fetch(:total), course.fetch(:percentage)
          ]
        end
      end
    end
  end

  # Submission#grade is the learner-visible value. Keep review metadata blank
  # until a grade has been saved and exposed on the learner submission.
  def status_for(attempt, grade)
    return "missing" unless attempt
    return "submitted" unless grade

    grade == "R" ? "redo_requested" : "graded"
  end

  def timestamps(time)
    return [ nil, nil ] unless time

    [ time.to_time.getlocal(0).iso8601(6), time.in_time_zone(@zone).strftime("%Y-%m-%dT%H:%M:%S.%6N%:z") ]
  end

  def csv_row(values)
    CSV.generate_line(values.map { |value| value.is_a?(String) && FORMULA_PREFIX.match?(value) ? "'#{value}" : value }, row_sep: "\r\n")
  end
end
