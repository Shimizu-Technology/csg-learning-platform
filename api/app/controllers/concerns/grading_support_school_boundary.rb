# Shared by grading, learner work, support, and meeting endpoints (Wave 2, PR 4).
# Authentication resolves current_school_context via ApplicationController
# before any of these lookups run. When ACTIVE_SCHOOL_SLUGS is empty,
# current_school_context is nil and every helper returns the legacy relation
# with zero extra queries.
module GradingSupportSchoolBoundary
  private

  def current_school_student?
    current_school_role == "student"
  end

  def school_staff_scope
    @school_staff_scope ||= StaffCohortScope.new(current_user, context: current_school_context)
  end

  def school_curricula
    current_school_context ? current_school_context.scope(Curriculum) : Curriculum.all
  end

  def school_cohorts
    current_school_context ? current_school_context.cohorts : Cohort.legacy_csg
  end

  def school_enrollments
    current_school_context ? Enrollment.for_school(context: current_school_context) : Enrollment.all
  end

  def school_modules
    if current_school_context
      current_school_context.scope(CurriculumModule).where(curriculum_id: school_curricula.select(:id))
    else
      CurriculumModule.all
    end
  end

  def school_lessons
    if current_school_context
      current_school_context.scope(Lesson).where(curriculum_id: school_curricula.select(:id))
    else
      Lesson.all
    end
  end

  def school_content_blocks
    if current_school_context
      current_school_context.scope(ContentBlock).where(curriculum_id: school_curricula.select(:id))
    else
      ContentBlock.all
    end
  end

  def school_knowledge_checks
    if current_school_context
      current_school_context.scope(KnowledgeCheck).where(curriculum_id: school_curricula.select(:id))
    else
      KnowledgeCheck.all
    end
  end

  def school_rubrics
    if current_school_context
      current_school_context.scope(Rubric).where(curriculum_id: school_curricula.select(:id))
    else
      Rubric.all
    end
  end

  def school_rubric_criteria
    if current_school_context
      current_school_context.scope(RubricCriterion).where(curriculum_id: school_curricula.select(:id))
    else
      RubricCriterion.all
    end
  end

  def school_submissions
    current_school_context ? current_school_context.scope(Submission) : Submission.all
  end

  def school_progresses
    current_school_context ? current_school_context.scope(Progress) : Progress.all
  end

  def school_feedback_snippets
    current_school_context ? current_school_context.scope(FeedbackSnippet) : FeedbackSnippet.all
  end

  def school_learner_nudges
    current_school_context ? current_school_context.scope(LearnerNudge) : LearnerNudge.all
  end

  def school_help_requests
    current_school_context ? current_school_context.scope(HelpRequest) : HelpRequest.all
  end

  def school_interventions
    current_school_context ? current_school_context.scope(Intervention) : Intervention.all
  end

  def school_recovery_plans
    current_school_context ? current_school_context.scope(RecoveryPlan) : RecoveryPlan.all
  end

  def school_office_hours
    current_school_context ? current_school_context.scope(OfficeHour) : OfficeHour.all
  end

  def school_private_meeting_configs
    current_school_context ? current_school_context.scope(PrivateMeetingConfig) : PrivateMeetingConfig.all
  end

  def school_private_meeting_slots
    current_school_context ? current_school_context.scope(PrivateMeetingSlot) : PrivateMeetingSlot.all
  end

  def school_private_meeting_bookings
    current_school_context ? current_school_context.scope(PrivateMeetingBooking) : PrivateMeetingBooking.all
  end

  def scoped_school_features
    @scoped_school_features ||= if current_school_context
      FeatureSwitches.for_setting(current_school_setting)
    else
      FeatureSwitches.school(read_only: true)
    end
  end

  def default_school_timezone
    return OfficeHour::DEFAULT_TIMEZONE unless current_school_context

    @default_school_timezone ||= School.where(id: current_school_context.school_id).pick(:time_zone) || OfficeHour::DEFAULT_TIMEZONE
  end

  def school_member_user(user_id, active_only: false)
    return User.find(user_id) unless current_school_context

    memberships = current_school_context.memberships
    memberships = memberships.active if active_only
    User.where(id: memberships.select(:user_id)).find(user_id)
  end

  def require_school_github_integration!
    return unless current_school_context

    raise SchoolContext::Denied.new("School integration is unavailable", code: "school_integration_unavailable")
  end

  def scoped_moved_content_id(record_type, id, cohort_id: params[:cohort_id])
    return moved_content_id(record_type, id, cohort_id: cohort_id) unless current_school_context

    MovedContent.id_for(current_user, record_type, id, cohort_id: cohort_id, context: current_school_context)
  end

  def scoped_active_enrollment_for_lesson(lesson)
    return active_enrollment_for_lesson(lesson) unless current_school_context

    curriculum_id = lesson.curriculum_module.curriculum_id
    cache_key = [ current_school_context.school_id, current_user.id, curriculum_id, params[:cohort_id] ]
    @scoped_active_enrollment_for_lesson_cache ||= {}
    return @scoped_active_enrollment_for_lesson_cache[cache_key] if @scoped_active_enrollment_for_lesson_cache.key?(cache_key)

    scope = current_school_context.enrollments_for(current_user)
      .active
      .joins(:cohort)
      .includes(:module_assignments, :lesson_assignments, cohort: [ :cohort_module_schedules, :cohort_module_submission_windows ])
      .where(cohorts: { school_id: current_school_context.school_id, curriculum_id: curriculum_id })
    scope = scope.where(cohort_id: params[:cohort_id]) if params[:cohort_id].present?
    @scoped_active_enrollment_for_lesson_cache[cache_key] = scope.order(enrolled_at: :desc, id: :desc).first
  end

  def scoped_raise_if_content_moved!(record_type, id)
    return raise_if_content_moved!(record_type, id) unless current_school_context

    cohorts = current_school_context.enrollments_for(current_user).active.select(:cohort_id)
    cohorts = cohorts.where(cohort_id: params[:cohort_id]) if params[:cohort_id].present?
    typed_column = ContentRedirect.typed_column_for(record_type)
    moved = current_school_context.scope(ContentRedirect)
      .where(cohort_id: cohorts, record_type: record_type, old_id: id)
      .where.not(typed_column => nil)
      .exists?
    return unless moved

    raise Enrollment::StaleLearningWrite.new(Enrollment::CONTENT_MOVED_MESSAGE, code: "content_moved")
  end

  def scoped_authorize_content_block_write!(content_block)
    return authorize_content_block_write!(content_block) unless current_school_context
    return if current_school_staff?

    lesson = content_block.lesson
    enrollment = scoped_active_enrollment_for_lesson(lesson)

    unless enrollment
      scoped_raise_if_content_moved!("ContentBlock", content_block.id)
      render_forbidden("Not enrolled in this curriculum")
      return
    end

    @learning_write_enrollment = enrollment
    assignment = enrollment.checked_teaching_assignments(enrollment.module_assignments, context: current_school_context)
      .find { |ma| ma.module_id == lesson.module_id }
    lesson_assignment = enrollment.checked_teaching_assignments(enrollment.lesson_assignments, context: current_school_context)
      .find { |la| la.lesson_id == lesson.id }
    denial = content_block_write_denial(enrollment, lesson, assignment, lesson_assignment)
    render_forbidden(denial) if denial
  end

  def scoped_recheck_content_block_write!(content_block, enrollment, block_locked: false)
    return recheck_content_block_write!(content_block, enrollment, block_locked: block_locked) unless current_school_context
    return true if current_school_staff? || enrollment.nil?

    unless enrollment.active?
      render_forbidden("Not enrolled in this curriculum")
      return false
    end

    denial = ActiveRecord::Base.uncached do
      ContentBlock.lock_for_learner_write!(content_block.id) unless block_locked
      lesson_id = block_locked ? content_block.lesson_id : school_content_blocks.where(id: content_block.id).pick(:lesson_id)
      lesson = school_lessons.includes(:curriculum_module).find(lesson_id)
      assignment = enrollment.teaching_assignment_scope(ModuleAssignment, context: current_school_context).find_by(module_id: lesson.module_id)
      lesson_assignment = enrollment.teaching_assignment_scope(LessonAssignment, context: current_school_context).find_by(lesson_id: lesson.id)
      content_block_write_denial(enrollment, lesson, assignment, lesson_assignment)
    end
    return true unless denial

    if current_school_context.scope(ContentRedirect).where(
      cohort_id: enrollment.cohort_id,
      record_type: "ContentBlock",
      old_id: content_block.id
    ).where.not(new_content_block_id: nil).exists?
      raise Enrollment::StaleLearningWrite.new(Enrollment::CONTENT_MOVED_MESSAGE, code: "content_moved")
    end

    render_forbidden(denial)
    false
  end

  def scoped_authorize_submission_window_open!(content_block, enrollment: nil, fresh: false)
    return authorize_submission_window_open!(content_block, enrollment: enrollment, fresh: fresh) unless current_school_context
    return if current_school_staff?

    lesson = content_block.lesson
    enrollment ||= scoped_active_enrollment_for_lesson(lesson)
    return unless enrollment

    if fresh
      enrollment.association(:learner_extensions).reset
      enrollment.association(:learning_plan).reset
      enrollment.association(:cohort).reset
      lesson = school_lessons.includes(:curriculum_module).find(school_content_blocks.where(id: content_block.id).pick(:lesson_id))
      enrollment.cohort.cohort_module_submission_windows.reload
    end
    status = SubmissionWindowStatus.for_lesson(cohort: enrollment.cohort, lesson: lesson, enrollment: enrollment)
    return unless status[:submissions_closed]

    render_forbidden("Submissions for Week #{status[:week_number]} are closed")
  end

  def no_store_scoped_staff_response!
    response.headers["Cache-Control"] = "no-store" if current_school_context && current_school_staff?
  end
end
