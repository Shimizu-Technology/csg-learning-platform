# Shared by the curriculum authoring, cloning, and lesson-reading endpoints.
# Authentication resolves the context through ApplicationController before any
# of these lookups.
module CurriculumSchoolBoundary
  private

  def curriculum_scope
    current_school_context ? current_school_context.scope(Curriculum) : Curriculum.all
  end

  def module_scope
    if current_school_context
      current_school_context.scope(CurriculumModule).where(curriculum_id: curriculum_scope.select(:id))
    else
      CurriculumModule.all
    end
  end

  def lesson_scope
    if current_school_context
      current_school_context.scope(Lesson).where(curriculum_id: curriculum_scope.select(:id))
    else
      Lesson.all
    end
  end

  def content_block_scope
    if current_school_context
      current_school_context.scope(ContentBlock).where(curriculum_id: curriculum_scope.select(:id))
    else
      ContentBlock.all
    end
  end

  def rubric_scope
    if current_school_context
      current_school_context.scope(Rubric).where(curriculum_id: curriculum_scope.select(:id))
    else
      Rubric.all
    end
  end

  def learning_objective_scope
    if current_school_context
      current_school_context.scope(LearningObjective).where(curriculum_id: curriculum_scope.select(:id))
    else
      LearningObjective.all
    end
  end

  def school_cohorts
    current_school_context ? current_school_context.cohorts : Cohort.legacy_csg
  end

  def school_enrollments
    current_school_context ? Enrollment.for_school(context: current_school_context) : Enrollment.all
  end

  def current_school_student?
    current_school_role == "student"
  end

  def no_store_response!
    return unless SchoolContext.enabled? && response.successful? && response.status != 204

    response.headers["Cache-Control"] = "no-store"
  end

  def no_store_staff_response!
    no_store_response! if current_school_staff?
  end

  def scoped_lesson_blocks(lesson)
    if current_school_context
      current_school_context.scope(lesson.content_blocks).where(curriculum_id: lesson.curriculum_id)
    else
      lesson.content_blocks
    end
  end

  def scoped_moved_content_id(record_type, id, cohort_id: params[:cohort_id])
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

  def scoped_recheck_content_block_write!(content_block, enrollment, block_locked: false)
    return recheck_content_block_write!(content_block, enrollment, block_locked: block_locked) unless current_school_context
    return true if current_school_staff? || enrollment.nil?

    denial = ActiveRecord::Base.uncached do
      ContentBlock.lock_for_learner_write!(content_block.id) unless block_locked
      lesson_id = block_locked ? content_block.lesson_id : content_block_scope.where(id: content_block.id).pick(:lesson_id)
      lesson = lesson_scope.includes(:curriculum_module).find(lesson_id)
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
end
