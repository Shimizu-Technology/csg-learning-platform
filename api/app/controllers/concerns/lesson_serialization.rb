# The lesson payload the lesson page and staff editors read (LessonDetail in
# docs/openapi.json). Shared by the lessons controller and the block editor so
# both return the same wire shape.
module LessonSerialization
  extend ActiveSupport::Concern

  private

  def lesson_json(lesson, include_content: false, progress_map: {}, submission_map: {}, knowledge_check_attempt_map: {}, student_preview: false, preview_cohort: nil, preview_enrollment: nil, learner_progress: nil, preview_available: true)
    requires_github = false
    context = current_school_context
    staff_viewer = current_school_staff? && !student_preview
    student_viewer = current_school_role == "student"
    active_enrollment = if student_viewer
      @lesson_enrollment || fallback_lesson_enrollment(lesson, context)
    elsif student_preview && preview_enrollment
      preview_enrollment
    end
    curriculum_id = lesson.curriculum_module.curriculum_id
    lesson_blocks = scoped_blocks_for_serialization(lesson, context)
    visible_blocks = student_preview && preview_enrollment && !preview_available ? [] : lesson_blocks
    json = {
      id: lesson.id,
      curriculum_id: curriculum_id,
      module_id: lesson.module_id,
      title: lesson.title,
      lesson_type: lesson.lesson_type,
      position: lesson.position,
      release_day: lesson.release_day,
      required: lesson.required,
      published: lesson.published?,
      archived_at: lesson.archived_at,
      updated_at: lesson.updated_at.iso8601(6),
      content_blocks_count: visible_blocks.size
    }

    json[:objectives] = objective_json(lesson, include_inactive: staff_viewer)

    if active_enrollment
      cohort = active_enrollment.cohort
      json[:required] = active_enrollment.lesson_required?(lesson)
      json[:cohort_id] = cohort.id
      json[:capabilities] = EnrollmentCapabilities.for(active_enrollment, include_question_period: true, context: context)
      mod_gh = (cohort.settings || {}).dig("module_github_config", lesson.module_id.to_s) || {}
      requires_github = mod_gh["requires_github"] || false
      json[:requires_github] = requires_github
      json[:repository_name] = mod_gh["repository_name"].presence || cohort.repository_name
      submission_window = SubmissionWindowStatus.for_lesson(cohort: cohort, lesson: lesson, enrollment: active_enrollment)
      json[:submission_window] = submission_window
      json[:show_personal_deadline] = !submission_window[:submissions_closed] if submission_window[:submissions_close_at].present?
    elsif student_preview && preview_cohort
      json[:cohort_id] = preview_cohort.id
      mod_gh = (preview_cohort.settings || {}).dig("module_github_config", lesson.module_id.to_s) || {}
      requires_github = mod_gh["requires_github"] || false
      json[:requires_github] = requires_github
      json[:repository_name] = mod_gh["repository_name"].presence || preview_cohort.repository_name
    end

    feature_cohort = active_enrollment&.cohort || (student_preview ? preview_cohort : nil)
    feature_school = context ? FeatureSwitches.for_setting(current_school_setting) : nil
    if feature_cohort
      json.merge!(feature_cohort.course_review(setting: context ? current_school_setting : nil))
    end
    if feature_cohort && context
      school = School.find_by(id: context.school_id)
      json[:ai_grading_notice_active] = Ai::LearnerNotices.grading_notice_active?(
        school: school,
        cohort: feature_cohort,
        school_features: feature_school
      )
    end
    json[:requires_submission] = lesson.effective_requires_submission(requires_github: requires_github, feature_cohort: feature_cohort)
    json[:submission_type] = lesson.effective_submission_type(requires_github: requires_github, feature_cohort: feature_cohort)

    if include_content
      json[:video_layout] = lesson.video_layout unless lesson.video_layout == "stacked"
      if active_enrollment && preview_available && FeatureSwitches.for(cohort: active_enrollment.cohort, school: feature_school)["recordings"] == true
        recordings = attached_recordings_json(lesson, active_enrollment)
        json[:attached_recordings] = recordings if recordings.any?
      end
      # Staff see attempt counts from the cohorts they may see (StaffCohortScope); nil counts every attempt.
      @staff_attempt_enrollments = staff_viewer ? cohort_scope.enrollment_ids(curriculum_id)&.pluck(:id)&.to_set : nil
      completion_block_ids = lesson.completion_block_ids.to_set
      lesson_alignments = scoped_alignments_for_serialization(lesson, context)
      knowledge_checks_enabled = staff_viewer || FeatureSwitches.for(cohort: feature_cohort, school: feature_school)["knowledge_checks"]
      study_helper_panels = student_viewer && active_enrollment ? study_helper_panels_for(visible_blocks, active_enrollment.cohort, context) : {}
      study_helper_checks = staff_viewer ? StudyHelper::BlockCheckStatus.for_blocks(visible_blocks) : {}
      json[:content_blocks] = visible_blocks.map { |cb|
        submission_type = cb.effective_submission_type(requires_github: requires_github, feature_cohort: feature_cohort)
        check = cb.knowledge_check
        check = nil if context && check && !(context.owns?(check) && check.curriculum_id == curriculum_id)
        block = {
          id: cb.id,
          block_type: cb.block_type,
          position: cb.position,
          title: cb.title,
          body: cb.body,
          video_url: cb.video_url,
          s3_video_key: cb.s3_video_key,
          filename: cb.filename,
          effective_submission_type: submission_type,
          submission_type: submission_type,
          submission_type_explicit: cb.submission_type,
          submission_config: cb.submission_config || {},
          metadata: cb.metadata,
          has_s3_video: cb.s3_video_key.present?,
          completion_required: completion_block_ids.include?(cb.id),
          objective_ids: lesson_alignments.select { |alignment| alignment.content_block_id == cb.id }
            .map(&:learning_objective_id),
          rubric: rubric_json(cb.rubric, submission_map[cb.id]&.first, curriculum_id: curriculum_id, include_inactive: staff_viewer),
          knowledge_check: knowledge_checks_enabled ? knowledge_check_json(check, knowledge_check_attempt_map, staff_viewer: staff_viewer) : nil
        }

        # A Python exercise's checks revision (other blocks leave the key out).
        # The web page sends it back on submit, so the snapshot can record
        # whether the page had the stored checks.
        checks_revision = PythonSubmissionSnapshot.revision_for(cb)
        block[:runner_checks_revision] = checks_revision if checks_revision

        if context&.observer?
          block[:submission_config] = {}
          block.delete(:runner_checks_revision)
          block[:metadata] = cb.optional_extra? ? { optional_extra: true } : {}
          block[:s3_video_key] = nil
        end

        if staff_viewer
          block[:s3_video_content_type] = cb.s3_video_content_type
          block[:s3_video_size] = cb.s3_video_size
          block[:s3_video_duration_seconds] = cb.s3_video_duration_seconds
          block[:s3_video_uploaded_at] = cb.s3_video_uploaded_at
          block[:s3_video_uploaded_by] = cb.s3_video_uploaded_by&.full_name
        elsif cb.s3_video_duration_seconds && (lesson.video_layout != "stacked" || cb.optional_extra?)
          block[:s3_video_duration_seconds] = cb.s3_video_duration_seconds
        end

        # Include solution and study helper fields only for staff in the current school
        if staff_viewer
          block[:solution] = cb.solution
          block[:study_helper_setting] = cb.study_helper_setting if cb.exercise_like?
          block[:study_helper_final_project] = cb.study_helper_final_project if cb.exercise_like? || cb.study_helper_final_project
          block[:course_review_work] = cb.course_review_work if cb.exercise_like? || cb.course_review_work
          block[:study_helper_check] = study_helper_checks[cb.id] if study_helper_checks.key?(cb.id)
        elsif feature_cohort
          block[:course_review_included] = cb.course_review_included?(feature_cohort, submission_type)
        end

        block[:study_helper_panel] = study_helper_panels[cb.id] if study_helper_panels.key?(cb.id)

        sections = LessonVideoSections.new(cb)
        sources = sections.sources
        block[:video_progress_sources] = sources if sources.present?

        # Include progress for students
        if progress_map[cb.id]
          p = progress_map[cb.id]
          block[:progress] = {
            status: p.status,
            completed_at: p.completed_at,
            video_last_position: p.video_last_position,
            video_total_watched: p.video_total_watched,
            completed_video_sections: sources.present? ? sections.completed(p) : {}
          }
        end

        # Include submissions for students
        if submission_map[cb.id]
          block[:submissions] = submission_map[cb.id].map { |s|
            {
              id: s.id,
              submission_type: s.submission_type.presence || cb.effective_submission_type(requires_github: requires_github, feature_cohort: active_enrollment&.cohort),
              text: s.text,
              grade: s.grade,
              feedback: s.feedback,
              graded_at: s.graded_at,
              github_issue_url: s.github_issue_url,
              github_code_url: s.github_code_url,
              repo_url: s.repo_url,
              pr_url: s.pr_url,
              live_url: s.live_url,
              branch: s.branch,
              commit_sha: s.commit_sha,
              notes: s.notes,
              num_submissions: s.num_submissions,
              created_at: s.created_at,
              updated_at: s.updated_at
            }
          }
        end

        block
      }

      # Match the course outline: lessons run by release day, then position.
      # Positions repeat across days, so ordering by position alone shuffles them.
      sibling_scope = context ? context.scope(Lesson).where(curriculum_id: curriculum_id) : Lesson.all
      sibling_lessons = sibling_scope.active.where(module_id: lesson.module_id).ordered.to_a
      current_index = sibling_lessons.index { |l| l.id == lesson.id }

      if current_index && !staff_viewer
        # The outline's previous and next lessons the learner can open,
        # and where the lesson stands, from the one shared definition.
        progress = active_enrollment && (learner_progress || LearnerProgress.new(active_enrollment, school_features: feature_school))
        if progress
          available_siblings = progress.content.lessons_for(lesson.curriculum_module).select { |l| progress.available?(l) }
          avail_index = available_siblings.index { |l| l.id == lesson.id }
          prev_lesson = avail_index && avail_index > 0 ? available_siblings[avail_index - 1] : nil
          next_lesson = avail_index && avail_index < available_siblings.size - 1 ? available_siblings[avail_index + 1] : nil
          current = progress.lessons.find { |l| l.id == lesson.id }
          current_progress = current && progress.lesson_progress(current)
          json[:learner_status] = current_progress.status if current_progress&.status
          # Handed-in steps (done or waiting for review) out of the lesson's
          # steps: the count Today and Learn show for this lesson.
          json[:completed_blocks] = current_progress&.completed_blocks
          json[:total_blocks] = current_progress&.total_blocks
          next_step = progress.next_lesson
          json[:next_step] = next_step && { id: next_step.id, title: next_step.title, module_id: next_step.module_id }
          blocks_by_id = current ? current.teaching_content_blocks.index_by(&:id) : {}
          json[:content_blocks].each do |block|
            source = blocks_by_id[block[:id]]
            block[:learner_state] = progress.block_state(source) if source
          end
          if json.dig(:capabilities, :features, "student_experience_v2") == true
            json[:learning_navigation] = progress.lesson_navigation(current) if current
            json[:outline] = CourseOutline.new(active_enrollment, progress: progress).call
            json[:instructor] = serialized_lesson_instructor(active_enrollment.cohort, context, learner_user_id: active_enrollment.user_id)
          end
        else
          prev_lesson = nil
          next_lesson = nil
        end
      elsif current_index
        prev_lesson = current_index > 0 ? sibling_lessons[current_index - 1] : nil
        next_lesson = current_index < sibling_lessons.size - 1 ? sibling_lessons[current_index + 1] : nil
      end

      # Archived lessons aren't in the outline, so they get explicit empty navigation.
      json[:prev_lesson] = prev_lesson ? { id: prev_lesson.id, title: prev_lesson.title } : nil
      json[:next_lesson] = next_lesson ? { id: next_lesson.id, title: next_lesson.title } : nil
    end

    json
  end

  # The study helper panel state for a learner's exercise blocks, keyed by
  # block id: "available" or "unavailable" (StudyHelper::Availability). Only
  # when the helper is on for the cohort; otherwise the page shows no panel
  # area at all. The reason a block is closed stays on the server. The switch
  # check runs first so a learner's lesson costs the same queries whether or
  # not it has exercises.
  def study_helper_panels_for(blocks, cohort, context)
    return {} unless StudyHelper::Switches.open?(cohort, fresh: true)

    exercises = blocks.select(&:exercise_like?)
    return {} if exercises.empty?

    StudyHelper::Availability.check_lesson(user: current_user, context: context, cohort: cohort, blocks: exercises)
      .transform_values { |result| result.available? ? "available" : "unavailable" }
  end

  def scoped_blocks_for_serialization(lesson, context)
    blocks = lesson.content_blocks
    return blocks unless context

    blocks.select { |cb| context.owns?(cb) && cb.curriculum_id == lesson.curriculum_id }
  end

  def scoped_alignments_for_serialization(lesson, context)
    alignments = lesson.objective_alignments
    return alignments unless context

    alignments.select { |alignment| context.owns?(alignment) && alignment.curriculum_id == lesson.curriculum_id }
  end

  def fallback_lesson_enrollment(lesson, context)
    curriculum_id = lesson.curriculum_module.curriculum_id
    scope = if context
      context.enrollments_for(current_user)
        .active
        .joins(:cohort)
        .includes(cohort: :cohort_module_submission_windows)
        .where(cohorts: { school_id: context.school_id, curriculum_id: curriculum_id })
    else
      current_user.enrollments.active
        .joins(:cohort)
        .includes(cohort: :cohort_module_submission_windows)
        .where(cohorts: { curriculum_id: curriculum_id })
    end
    scope = scope.where(cohort_id: params[:cohort_id]) if params[:cohort_id].present?
    scope.order(enrolled_at: :desc, id: :desc).first
  end

  def serialized_lesson_instructor(cohort, context, learner_user_id: current_user.id)
    instructor = LessonInstructor.for(cohort, context, learner_user_id: learner_user_id)
    return nil unless instructor

    role = context ? "instructor" : instructor.role
    { id: instructor.id, full_name: instructor.full_name, role: role, avatar_url: instructor.avatar_url }
  end

  def attached_recordings_json(lesson, enrollment)
    recordings = lesson.recordings.student_visible.where(cohort_id: enrollment.cohort_id)
      .order(LessonRecording.arel_table[:position], LessonRecording.arel_table[:id])
      .select { |recording| enrollment.recording_available_for_read?(recording) }
    return [] if recordings.empty?

    progress = enrollment.user.watch_progresses.where(recording_id: recordings.map(&:id)).index_by(&:recording_id)
    recordings.map do |recording|
      watched = progress[recording.id]
      {
        id: recording.id,
        title: recording.title,
        description: recording.description,
        source_kind: recording.source_kind,
        duration_seconds: recording.duration_seconds,
        duration_display: recording.duration_display,
        recorded_date: recording.recorded_date&.iso8601,
        progress_percentage: watched&.progress_percentage || 0,
        completed: watched&.completed || false,
        path: LearningDestination.recording(recording_id: recording.id, cohort_id: enrollment.cohort_id)
      }
    end
  end

  def objective_json(lesson, include_inactive: false)
    context = current_school_context
    scope = lesson.objective_alignments.includes(:learning_objective, :content_block).ordered
    scope = context.scope(scope).where(curriculum_id: lesson.curriculum_id) if context
    alignments = scope.to_a
    if context
      alignments = alignments.select { |alignment| context.owns?(alignment.learning_objective) }
    end
    alignments = alignments.select { |alignment| alignment.learning_objective.active? } unless include_inactive
    alignments.map do |alignment|
      objective = alignment.learning_objective
      {
        alignment_id: alignment.id,
        id: objective.id,
        code: objective.code,
        title: objective.title,
        description: objective.description,
        success_criteria: objective.success_criteria,
        active: objective.active,
        content_block_id: alignment.content_block_id,
        content_block_title: alignment.content_block&.title
      }
    end
  end

  def rubric_json(rubric, submission = nil, curriculum_id: nil, include_inactive: current_school_staff?)
    context = current_school_context
    return nil unless rubric
    if context
      return nil unless context.owns?(rubric) && (curriculum_id.nil? || rubric.curriculum_id == curriculum_id)
    end
    return nil unless rubric.active? || include_inactive

    results = submission&.submission_criterion_results&.index_by(&:rubric_criterion_id) || {}
    criteria = rubric.rubric_criteria.ordered
    criteria = context.scope(criteria).where(curriculum_id: rubric.curriculum_id) if context
    {
      id: rubric.id,
      title: rubric.title,
      description: rubric.description,
      criteria: criteria.map do |criterion|
        result = results[criterion.id]
        {
          id: criterion.id,
          title: criterion.title,
          description: criterion.description,
          objective_code: criterion.learning_objective&.code,
          rating: result&.rating,
          feedback: result&.feedback
        }
      end
    }
  end

  # The cohorts this staff member may see on a curriculum (L-3.2): others are never counted.
  def cohort_scope
    @cohort_scope ||= StaffCohortScope.new(current_user, context: current_school_context)
  end

  def staff_attempt_count(check)
    return check.attempts.size if @staff_attempt_enrollments.nil?

    check.attempts.count { |attempt| @staff_attempt_enrollments.include?(attempt.enrollment_id) }
  end

  def knowledge_check_json(check, attempt_map, staff_viewer: current_school_staff?)
    return nil unless check

    attempt_info = attempt_map[check.id] || {}
    attempt = attempt_info[:attempt]
    json = {
      id: check.id,
      prompt: check.prompt,
      options: check.options,
      objective_code: check.learning_objective&.code,
      attempt_count: staff_viewer ? staff_attempt_count(check) : attempt_info[:count].to_i,
      latest_attempt: attempt ? {
        id: attempt.id,
        selected_option: attempt.selected_option,
        correct: attempt.correct,
        correct_option: check.correct_option,
        explanation: check.explanation,
        created_at: attempt.created_at
      } : nil
    }
    if staff_viewer
      json[:correct_option] = check.correct_option
      json[:explanation] = check.explanation
      json[:learning_objective_id] = check.learning_objective_id
    end
    json
  end
end
