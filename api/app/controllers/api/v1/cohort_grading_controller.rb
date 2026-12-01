module Api
  module V1
    class CohortGradingController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      include GradingSupportSchoolBoundary
      before_action :require_staff_or_observer_read!, only: %i[index export_csv]
      before_action :require_staff!, except: %i[index export_csv]
      before_action :set_cohort
      before_action :authorize_cohort_teacher!
      before_action :set_module, except: :export_csv
      before_action :require_deployment_github!, only: %i[sync_all sync_student]

      # GET /api/v1/cohorts/:cohort_id/grade_progress.csv
      def export_csv
        school_features = scoped_school_features
        enabled = if current_school_observer?
          observer_grade_csv_enabled?(@cohort)
        else
          FeatureSwitches.enabled?(:grade_progress_csv, cohort: @cohort, school: school_features)
        end
        unless enabled
          return render json: { error: "Grade CSV downloads are disabled for this cohort", code: "feature_disabled" }, status: :forbidden
        end

        former_learners_param = params[:include_former_learners]
        unless [ nil, "", "0", "1" ].include?(former_learners_param)
          return render json: { error: "include_former_learners must be empty, 0, or 1" }, status: :unprocessable_entity
        end
        include_former_learners = former_learners_param == "1"
        if include_former_learners && !current_school_admin?
          return render_forbidden("Admin access required to include former learners")
        end

        export = CohortGradeProgressExport.new(@cohort, school_features: school_features, now: @learning_request_started_at,
          include_former_learners: include_former_learners, context: current_school_context)
        event_type = include_former_learners ? "grade_progress_exported_with_former_learners" : "grade_progress_exported"
        ActivityEvent.record!(event_type: event_type, actor: current_user, cohort: @cohort) unless current_school_observer?
        response.headers["Content-Type"] = "text/csv; charset=utf-8"
        response.headers["Content-Disposition"] = %(attachment; filename="#{export.filename}")
        response.headers["Cache-Control"] = "private, no-store"
        response.headers["X-Content-Type-Options"] = "nosniff"
        if current_school_observer?
          rows = export.each(strict: true).to_a
          record_observer_access!(@cohort, kind: "grade_progress_csv", row_count: rows.length - 2)
          self.response_body = rows
        else
          self.response_body = export.each
        end
      end

      # GET /api/v1/cohorts/:cohort_id/modules/:module_id/submissions
      def index
        active_enrollments = school_enrollments.where(cohort_id: @cohort.id).active(at: @learning_request_started_at)
        lessons = school_lessons.where(module_id: @curriculum_module.id)
        lessons = lessons.active if current_school_observer?
        exercise_blocks = school_content_blocks.joins(:lesson)
          .where(lesson_id: lessons.select(:id))
          .where(block_type: [ :exercise, :code_challenge, :checkpoint ])
          .includes(lesson: :curriculum_module)
          .order("lessons.release_day ASC, lessons.position ASC, content_blocks.position ASC")
          .to_a
          .select(&:gradable_work_block?)
        block_ids = exercise_blocks.map(&:id)

        enrollment_ids = active_enrollments.pluck(:id)
        submissions = school_submissions.includes(:user, { enrollment: :cohort }, { content_block: { lesson: :curriculum_module } }, :grader)
          .where(enrollment_id: enrollment_ids, content_block_id: block_ids)
          .order(created_at: :desc, id: :desc).to_a
        latest_attempt_ids = Submission.latest_attempt_ids_for(submissions)
        progress_records = school_progresses.where(enrollment_id: enrollment_ids, content_block_id: block_ids)

        school_features = scoped_school_features
        enrollments = active_enrollments.joins(:user).includes(:user).merge(User.not_archived).to_a
        projections = LearnerProgress.for_all(enrollments, now: @learning_request_started_at, school_features: school_features)
        submissions_by_user = submissions.group_by(&:user_id)
        students_data = enrollments.map do |enrollment|
          user = enrollment.user
          user_submissions = submissions_by_user.fetch(user.id, [])
          {
            user_id: user.id,
            full_name: user.full_name,
            email: user.email,
            github_username: user.github_username,
            total_exercises: block_ids.size,
            submitted: user_submissions.map(&:content_block_id).uniq.size,
            ungraded: user_submissions.count { |s| s.grade.nil? },
            graded: user_submissions.count { |s| s.grade.present? && s.grade != "R" },
            redo: user_submissions.count { |s| s.grade == "R" },
            statuses_without_attempt: statuses_without_attempt(projections.fetch(enrollment.id), exercise_blocks, school_features)
          }
        end

        mod_gh = current_school_observer? ? {} : module_github_config
        requires_github = mod_gh["requires_github"] || false

        exercises = exercise_blocks.map do |cb|
          submission_type = cb.effective_submission_type(requires_github: requires_github, feature_cohort: @cohort, school: school_features)
          submission_window = SubmissionWindowStatus.for_lesson(cohort: @cohort, lesson: cb.lesson)

          {
            id: cb.id,
            filename: cb.filename,
            title: cb.title,
            release_day: cb.lesson.release_day,
            lesson_id: cb.lesson_id,
            lesson_title: cb.lesson.title,
            requires_submission: ContentBlock::REVIEW_REQUIRED_SUBMISSION_TYPES.include?(submission_type),
            submission_type: submission_type,
            submission_config: current_school_observer? ? {} : cb.submission_config || {},
            github_sync: submission_type == "prework_github_sync",
            submission_window: submission_window
          }
        end

        render json: {
          cohort_id: @cohort.id,
          cohort_name: @cohort.name,
          module_id: @curriculum_module.id,
          module_name: @curriculum_module.name,
          grading_scale: @cohort.curriculum.grading_scale,
          requires_github: requires_github,
          github_sync_enabled: !current_school_observer? && FeatureSwitches.for(cohort: @cohort)["github_sync"],
          # Only when the hourly reconciliation really covers this cohort's module.
          github_auto_sync: !current_school_observer? && GithubReconciliationService.covers_module?(@cohort, @curriculum_module),
          supports_github_sync: exercises.any? { |exercise| exercise[:github_sync] },
          open_github_sync_count: exercises.count do |exercise|
            exercise[:github_sync] && !exercise[:submission_window][:submissions_closed]
          end,
          repository_name: (mod_gh["repository_name"].presence || @cohort.repository_name unless current_school_observer?),
          students: students_data,
          exercises: exercises,
          progresses: progress_records.map { |progress|
            {
              user_id: progress.user_id,
              content_block_id: progress.content_block_id,
              status: progress.status,
              completed_at: progress.completed_at
            }
          },
          submissions: submissions.map { |s| submission_json(s, latest_attempt_ids: latest_attempt_ids) }
        }
      end

      # POST /api/v1/cohorts/:cohort_id/modules/:module_id/sync_github
      def sync_all
        github_token = resolve_github_token
        unless github_token || GithubRepositoryAccess.enabled?(@cohort)
          render json: { error: "No GitHub token configured. Set GITHUB_ORGANIZATION_ADMIN_TOKEN in environment." }, status: :unprocessable_entity
          return
        end

        repo_name = effective_repository_name
        service = GithubSyncService.new(github_token: github_token)
        results = service.sync_cohort_module(cohort: @cohort, curriculum_module: @curriculum_module, repository_name_override: repo_name,
          request_started_at: @learning_request_started_at)

        total_synced = results.values.sum { |r| r[:synced] }
        all_errors = results.flat_map { |uid, r| r[:errors].map { |e| "User #{uid}: #{e}" } }
        failing = results.select { |_, r| r[:errors].any? }
        users = User.where(id: failing.keys).index_by(&:id)

        render json: {
          synced: total_synced,
          students_processed: results.size,
          errors: all_errors,
          # Who the sync could not finish for, by name, so staff can follow up.
          failed_students: failing.map { |uid, r| { user_id: uid, full_name: users[uid]&.full_name, errors: r[:errors] } }
        }
      end

      # POST /api/v1/cohorts/:cohort_id/modules/:module_id/sync_github/:user_id
      def sync_student
        # One 404 whether the person is missing, elsewhere, or not enrolled here.
        enrollment = @cohort.enrollments.active.includes(:user).find_by(user_id: params[:user_id])
        user = enrollment&.user
        unless enrollment
          render json: { error: "Student is not actively enrolled in this cohort" }, status: :not_found
          return
        end

        github_token = resolve_github_token
        unless github_token || GithubRepositoryAccess.enabled?(@cohort)
          render json: { error: "No GitHub token configured. Set GITHUB_ORGANIZATION_ADMIN_TOKEN in environment." }, status: :unprocessable_entity
          return
        end

        repo_name = effective_repository_name
        service = GithubSyncService.new(github_token: github_token)
        result = service.sync_student(user: user, cohort: @cohort, curriculum_module: @curriculum_module, repository_name_override: repo_name,
          request_started_at: @learning_request_started_at)

        render json: {
          user_id: user.id,
          synced: result[:synced],
          errors: result[:errors]
        }
      end

      private

      def statuses_without_attempt(projection, exercise_blocks, school_features)
        assigned_lessons = projection.lessons.index_by(&:id)
        exercise_blocks.each_with_object({}) do |block, statuses|
          next if projection.latest_submissions.key?(block.id)

          lesson = assigned_lessons[block.lesson_id]
          progress = lesson && projection.lesson_progress(lesson)
          statuses[block.id] = GradeProgressStatus.without_attempt(
            state: projection.block_state(block),
            available: progress&.available,
            submissions_closed: progress&.submission_window&.fetch(:submissions_closed),
            review_required: GradeProgressStatus.review_required?(block, projection.enrollment, school: school_features)
          )
        end
      end

      # GitHub sync reads the deployment's token and settings, which belong to
      # CSG. Under activation another school's cohort can't use them (Wave 2
      # slice 8 owns school GitHub integrations).
      def require_deployment_github!
        return unless current_school_context
        return if current_school_context.csg?

        raise SchoolContext::Denied.new("School integration is unavailable", code: "school_integration_unavailable")
      end

      def authorize_cohort_teacher!
        require_cohort_access!(@cohort, teacher: true)
      end

      def set_cohort
        @cohort = school_cohorts.includes(:cohort_module_submission_windows).find(params[:cohort_id])
      end

      def set_module
        # A module id from before "Make a copy for this cohort" opens the copy's grid (MovedContent).
        if current_school_observer?
          @curriculum_module = @cohort.teaching_modules(context: current_school_context).find(params[:module_id])
        else
          @curriculum_module = @cohort.curriculum.modules.find(moved_content_id("CurriculumModule", params[:module_id], cohort_id: @cohort.id))
        end
      end

      def resolve_github_token
        ENV["GITHUB_ORGANIZATION_ADMIN_TOKEN"].presence
      end

      def module_github_config
        (@cohort.settings || {}).dig("module_github_config", @curriculum_module.id.to_s) || {}
      end

      def effective_repository_name
        mod_gh = module_github_config
        mod_gh["repository_name"].presence || @cohort.repository_name
      end

      def submission_json(submission, latest_attempt_ids:)
        submission_type = submission.effective_submission_type
        {
          id: submission.id,
          latest_submission_id: latest_attempt_ids[submission.attempt_key],
          content_block_id: submission.content_block_id,
          user_id: submission.user_id,
          user_name: submission.user.full_name,
          user_email: submission.user.email,
          submission_type: submission_type,
          text: submission.text,
          grade: submission.grade,
          grading_scale: @cohort.curriculum.grading_scale,
          feedback: submission.feedback,
          graded_by: submission.grader&.full_name,
          graded_at: submission.graded_at,
          github_issue_url: (submission.github_issue_url unless current_school_observer?),
          github_code_url: (submission.github_code_url unless current_school_observer?),
          repo_url: submission.repo_url,
          pr_url: submission.pr_url,
          live_url: submission.live_url,
          branch: submission.branch,
          commit_sha: submission.commit_sha,
          notes: submission.notes,
          num_submissions: submission.num_submissions,
          created_at: submission.created_at,
          updated_at: submission.updated_at.iso8601(6),
          content_block_title: submission.content_block.display_title(fallback: "Exercise"),
          content_block_type: submission.content_block.block_type,
          lesson_id: submission.content_block.lesson_id,
          lesson_title: submission.content_block.lesson.title,
          filename: submission.content_block.filename,
          submission_config: current_school_observer? ? {} : submission.content_block.submission_config || {},
          language_hint: submission.content_block.metadata.is_a?(Hash) ? submission.content_block.metadata["language"] : nil
        }
      end
    end
  end
end
