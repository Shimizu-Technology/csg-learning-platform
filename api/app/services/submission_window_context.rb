# Request-local deadline inputs. It never loads submissions/progress or mutates
# Enrollment with hidden cache state. Lists preload once for every enrollment.
class SubmissionWindowContext
  PRELOAD = [ :learning_plan, :module_assignments, :lesson_assignments,
    { learner_extensions: :granted_by },
    { cohort: [ :cohort_module_schedules, :cohort_module_submission_windows, { curriculum: { modules: { lessons: :content_blocks } } } ] } ].freeze

  def self.for_all(enrollments)
    enrollments = enrollments.uniq(&:id)
    return {} if enrollments.empty?
    ActiveRecord::Associations::Preloader.new(records: enrollments, associations: PRELOAD).call
    school = FeatureSwitches.school
    closes = CohortLearningDateLookup.closes_for_cohorts(enrollments.map(&:cohort))
    enrollments.to_h { |item| [ item.id, new(item, school: school, closes: closes.fetch(item.cohort_id, {})) ] }
  end

  attr_reader :enrollment

  def initialize(enrollment, content: nil, final_lesson: nil, school: nil, zone: nil, closes: nil)
    @enrollment = enrollment
    enrollment.cohort.cohort_module_submission_windows.load
    @content = content
    @final_lesson = final_lesson
    @final_loaded = !final_lesson.nil?
    @school = school
    @time_zone = zone
    @closes = closes
  end

  def lessons
    @lessons ||= begin
      content = @content || AssignedLearningContent.new(enrollment)
      content.modules.flat_map { |mod| content.lessons_for(mod) }
    end
  end

  def final_lesson
    return @final_lesson if @final_loaded

    plan = enrollment.learning_plan
    required_plan = plan if plan&.active? && FeatureSwitches.for(cohort: enrollment.cohort, school: @school)["learning_plans"]
    @final_lesson = lessons.reverse.find { |item| item.project? && (required_plan ? required_plan.required?(item) : item.required?) && item.completion_blocks.any? }
    @final_loaded = true
    @final_lesson
  end

  def base_close_at(lesson)
    if (plan = active_learner_pace_plan)
      # Weekly pace milestones never close submissions, even if a cohort
      # weekly close exists. Only the final project has a firm plan date.
      return nil unless lesson.project? && final_lesson&.id == lesson.id
      return plan.target_date&.in_time_zone(time_zone)&.end_of_day
    end
    cohort_close_at(lesson)
  end

  def cohort_close_at(lesson)
    @closes ||= CohortLearningDateLookup.closes_for_cohort(enrollment.cohort)
    SubmissionWindowStatus.cohort_close_at(enrollment.cohort, module_id: lesson.module_id,
      week_number: SubmissionWindowStatus.week_number_for_release_day(lesson.release_day), closes: @closes)
  end

  def matching_extensions(lesson, except_id: nil)
    enrollment.learner_extensions.reject { |item| !item.effective? || (except_id && item.id == except_id) }.select do |item|
      (item.scope == "lesson" && item.lesson_id == lesson.id) ||
        (item.scope == "module" && item.module_id == lesson.module_id && item.week_number == SubmissionWindowStatus.week_number_for_release_day(lesson.release_day)) ||
        (item.scope == "final" && lesson.project? && final_lesson&.id == lesson.id)
    end
  end

  def resolution(lesson, except_id: nil)
    base = base_close_at(lesson)
    return { close_at: nil, extended: false } unless base # An unrestricted window is already unlimited time.

    extensions = matching_extensions(lesson, except_id: except_id)
    effective = [ base, *extensions.map(&:submissions_close_at) ].max
    extended = if effective > base
      true
    else
      # A `final` grant shifts `plan.target_date` into `base`, so only mark it
      # extended when it actually pushes the close instant past the unextended pace end.
      plan = active_learner_pace_plan
      if plan && lesson.project? && final_lesson&.id == lesson.id &&
          extensions.any? { |item| item.scope == "final" && item.submissions_close_at >= base.change(usec: 0) }
        unextended = unextended_plan_close_at(plan)
        unextended.present? && extensions.any? { |item| item.scope == "final" && item.submissions_close_at >= base.change(usec: 0) && item.submissions_close_at > unextended }
      else
        false
      end
    end
    { close_at: effective, extended: extended }
  end

  def close_at(lesson, except_id: nil)
    resolution(lesson, except_id: except_id)[:close_at]
  end

  private

  def time_zone
    @time_zone ||= LearningCalendar.time_zone(school_id: enrollment.cohort.school_id)
  end

  def active_learner_pace_plan
    cohort = enrollment.cohort
    return nil unless cohort.personal_pace? && FeatureSwitches.for(cohort: cohort, school: @school)["learning_plans"]

    plan = enrollment.learning_plan
    plan if plan&.active? && plan.learner_pace?
  end

  def unextended_plan_close_at(plan)
    start = enrollment.personal_start_on(enrollment.cohort)
    return nil unless start && plan.pace_weeks

    due_date = start + (plan.pace_weeks * 7) - 1
    planned_ids = Array(plan.milestones).flat_map { |item| item["lesson_ids"] }.to_set
    mod_assignments = enrollment.module_assignments.index_by(&:module_id)
    lesson_assignments = enrollment.lesson_assignments.index_by(&:lesson_id)
    latest_unlock = lessons.select { |item| planned_ids.include?(item.id) }
      .filter_map { |item| item.assigned_unlock_date(enrollment.cohort, mod_assignments[item.module_id], lesson_assignments[item.id], zone: time_zone) }
      .max
    if latest_unlock && latest_unlock > due_date
      unlock_week = ((latest_unlock - start).to_i / 7) + 1
      due_date = start + (unlock_week * 7) - 1
    end
    due_date.in_time_zone(time_zone).end_of_day
  end
end
