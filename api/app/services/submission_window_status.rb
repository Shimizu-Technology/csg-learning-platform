class SubmissionWindowStatus
  def self.for_lesson(cohort:, lesson:, enrollment: nil, context: nil, closes: nil, at: Time.current)
    week_number = week_number_for_release_day(lesson.release_day)
    if enrollment
      resolved = (context || SubmissionWindowContext.new(enrollment)).resolution(lesson)
      close_at = resolved[:close_at]
      extended = resolved[:extended]
    else
      close_at = cohort_close_at(cohort, module_id: lesson.module_id, week_number: week_number, closes: closes)
      extended = false
    end
    build_status(week_number: week_number, close_at: close_at, extended: extended, at: at)
  end

  def self.for_week(cohort:, curriculum_module:, week_number:, module_start_date: nil, school_context: SchoolContext.current, closes: nil, authored: false, at: Time.current)
    week_number = week_number.to_i
    # The schedule editor round-trips the authored value. Learner and calendar reads use the published close.
    closes = {} if authored
    close_at = cohort_close_at(cohort, module_id: curriculum_module.id, week_number: week_number, closes: closes, school_context: school_context)
    status = build_status(week_number: week_number, close_at: close_at, at: at)
    starts_on = module_start_date.present? ? module_start_date + ((week_number - 1) * 7).days : nil

    status.merge(
      starts_on: starts_on,
      ends_on: starts_on.present? ? starts_on + 6.days : nil,
      lessons_count: lessons_count_for_week(cohort.published_teaching_lessons(curriculum_module, context: school_context), week_number)
    )
  end

  def self.cohort_close_at(cohort, module_id:, week_number:, closes: nil, school_context: SchoolContext.current)
    window = cohort.submission_window_for(module_id: module_id, week_number: week_number, context: school_context)
    return unless window&.submissions_close_at

    closes ||= CohortLearningDateLookup.closes_for_cohort(cohort)
    closes[CohortLearningDateAdjustment.week_close_key(module_id, week_number)]&.effective_at || window.submissions_close_at
  end

  def self.closed_for_lesson?(cohort:, lesson:, enrollment: nil, context: nil, at: Time.current)
    for_lesson(cohort: cohort, lesson: lesson, enrollment: enrollment, context: context, at: at)[:submissions_closed]
  end

  def self.week_number_for_release_day(release_day)
    (release_day.to_i / 7) + 1
  end

  def self.build_status(week_number:, close_at:, extended: false, at: Time.current)
    closed = close_at.present? && close_at <= at
    status = if close_at.blank?
      "open"
    elsif closed
      "closed"
    else
      "scheduled"
    end

    result = {
      week_number: week_number,
      submissions_close_at: close_at,
      submissions_closed: closed,
      status: status
    }
    result[:extended] = true if extended
    result
  end
  private_class_method :build_status

  def self.lessons_count_for_week(lessons, week_number)
    lower_bound = (week_number - 1) * 7
    upper_bound = lower_bound + 6

    if lessons.is_a?(Array) || lessons.loaded?
      lessons.count { |lesson| lesson.release_day.between?(lower_bound, upper_bound) }
    else
      lessons.where(release_day: lower_bound..upper_bound).count
    end
  end
  private_class_method :lessons_count_for_week
end
