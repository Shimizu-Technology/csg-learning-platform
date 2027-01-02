module Api
  module V1
    class SubmissionsController < ApplicationController
      self.school_access = :required
      include GradingSupportSchoolBoundary

      class StaleGradingWrite < StandardError; end
      class SupersededAttempt < StandardError; end
      class GradeOffScale < StandardError; end
      REDO_FEEDBACK_REQUIRED = "Write feedback before choosing Redo, so the student knows what to change.".freeze
      GRADE_INVALID = "Grade must be A, B, C or R.".freeze
      PASS_REDO_GRADE_INVALID = "Grade must be Pass or Redo.".freeze
      PYTHON_EVIDENCE_LOCKED = "Staff can't change a Python submission's code, files or notes. Grades and feedback still save.".freeze

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_student!, only: [ :create ]
      before_action :require_staff!, only: [ :evaluate_grade_suggestion ]
      before_action :set_submission, only: [ :show, :update, :grade, :github_issue, :retry_github_issue, :evaluate_grade_suggestion ]
      before_action :authorize_submission_read!, only: [ :show ]

      # GET /api/v1/submissions
      def index
        block_includes = { lesson: { curriculum_module: :curriculum }, rubric: { rubric_criteria: :learning_objective } }
        includes = [ { user: { enrollments: :cohort } }, { enrollment: :cohort }, :grader,
          :submission_criterion_results ]
        if current_school_staff?
          includes << :github_issue_deliveries
          if school_grade_suggestions_enabled?
            includes << :submission_grade_suggestion
            includes << { content_block: [ :active_exercise_check_policy, block_includes ] }
          else
            includes << { content_block: block_includes }
          end
        else
          includes << { content_block: block_includes }
        end
        submissions = school_submissions.includes(*includes)

        # School reviewers can filter by learner. Students see their own work.
        if current_school_staff? || current_school_observer?
          submissions = submissions.where(enrollment_id: school_enrollments.where(cohort_id: current_user.accessible_cohorts(context: current_school_context).select(:id)).select(:id))
          submissions = submissions.where(user_id: params[:user_id]) if params[:user_id].present?
        else
          submissions = submissions.where(user_id: current_user.id)
        end
        if params[:cohort_id].present?
          cohort = school_cohorts.find(params[:cohort_id])
          return unless require_cohort_access!(cohort, teacher: current_school_staff?)
          submissions = submissions.joins(:enrollment).where(enrollments: { cohort_id: cohort.id })
        end

        if current_school_observer?
          school_modules.find(params[:module_id]) if params[:module_id].present?
          school_member_user(params[:user_id]) if params[:user_id].present?
          visible_blocks = school_content_blocks.where(lesson_id: school_lessons.active.select(:id))
          submissions = submissions.where(content_block_id: visible_blocks.select(:id))
        end

        # Filter by module
        if params[:module_id].present?
          block_ids = school_content_blocks.joins(:lesson).where(lessons: { module_id: params[:module_id] }).pluck(:id)
          submissions = submissions.where(content_block_id: block_ids)
        end

        # Filter by ungraded
        if params[:ungraded] == "true"
          submissions = submissions.where(grade: nil)
        end

        submissions = submissions.order(created_at: :desc).to_a
        latest_attempt_ids = Submission.latest_attempt_ids_for(submissions, scope: school_submissions)

        no_store_scoped_staff_response!
        render json: {
          submissions: submissions.map { |s| submission_json(s, latest_attempt_ids: latest_attempt_ids, staff_view: current_school_staff?) }
        }
      end

      # GET /api/v1/submissions/:id
      def show
        staff_view = current_school_staff? && @submission.enrollment.present? && current_user.can_teach_cohort?(@submission.enrollment.cohort, context: current_school_context)
        no_store_scoped_staff_response! if staff_view
        render json: { submission: submission_json(@submission, include_solution: staff_view, include_github_checks: !current_school_observer?, staff_view: staff_view) }
      end

      # POST /api/v1/submissions
      def create
        content_block = school_content_blocks.find(scoped_moved_content_id("ContentBlock", params[:content_block_id]))
        scoped_authorize_content_block_write!(content_block)
        return if performed?
        scoped_authorize_submission_window_open!(content_block)
        return if performed?

        submission_type = content_block.submission_type_for(@learning_write_enrollment, school: scoped_school_features)

        if submission_type == "manual_complete"
          render json: { errors: [ "This block does not accept submissions" ] }, status: :unprocessable_entity
          return
        end

        if submission_type == "prework_github_sync"
          render json: { errors: [ "This block is reviewed through GitHub sync, not manual submission" ] }, status: :unprocessable_entity
          return
        end

        submission = current_user.submissions.new(submission_params)
        # The block the request resolved to (an old id may name a cohort's copy).
        submission.content_block = content_block
        submission.enrollment = @learning_write_enrollment
        submission.submission_type = submission_type

        return unless validate_submission_content!(submission)

        with_learning_write_guard(@learning_write_enrollment, prelock_completion_actors: []) do |prelocked|
          return unless scoped_recheck_content_block_write!(content_block, @learning_write_enrollment)
          scoped_authorize_submission_window_open!(content_block, enrollment: @learning_write_enrollment, fresh: true)
          return if performed?

          existing = submission.latest_attempt
          submission.num_submissions = existing.num_submissions + 1 if existing
          submission.capture_runner_snapshot(loaded_checks_revision: params[:loaded_checks_revision])
          if submission.save
            if GithubIssueDeliveryPlanner.enabled_for?(submission.enrollment&.cohort, school: scoped_school_features)
              GithubIssueDeliveryPlanner.obsolete_pending!(
                enrollment_id: submission.enrollment_id,
                content_block_id: submission.content_block_id
              )
            end
            progress = Progress.find_or_initialize_by(enrollment: submission.enrollment, content_block_id: submission.content_block_id)
            progress.user = current_user
            progress.update!(status: :completed)
            ActivityEvent.record!(event_type: "submission_created", actor: current_user,
              cohort: @learning_write_enrollment&.cohort, record: submission)
            CourseCompletion.evaluate!(@learning_write_enrollment, locked: true, prelocked:)
            if current_school_context
              SubmissionNotificationJob.perform_later("created", submission.id, submission.created_at.iso8601(6), school_id: submission.school_id)
            else
              SubmissionNotificationJob.perform_later("created", submission.id, submission.created_at.iso8601(6))
            end

            render json: { submission: submission_json(submission, include_github_checks: true) }, status: :created
          else
            render json: { errors: submission.errors.full_messages }, status: :unprocessable_entity
          end
        end
      end

      # PATCH /api/v1/submissions/:id
      def update
        if current_school_staff?
          return unless authorize_submission_cohort!
        end
        # Students can only update their own ungraded submissions
        unless current_school_staff? || (@submission.user_id == current_user.id && @submission.grade.nil?)
          render_forbidden("Cannot update this submission")
          return
        end

        unless current_school_staff?
          scoped_authorize_content_block_write!(@submission.content_block)
          return if performed?
          unless @submission.enrollment_id == @learning_write_enrollment&.id
            render_forbidden("Cannot update a submission from another cohort")
            return
          end
          scoped_authorize_submission_window_open!(@submission.content_block)
          return if performed?
        end

        with_learning_write_guard(@submission.enrollment) do
          return unless scoped_recheck_content_block_write!(@submission.content_block, @learning_write_enrollment)
          scoped_authorize_submission_window_open!(@submission.content_block, enrollment: @learning_write_enrollment, fresh: true)
          return if performed?

          @submission.lock!
          unless current_school_staff? || @submission.grade.nil?
            render_forbidden("Cannot update a graded submission")
            return
          end
          raise SupersededAttempt unless @submission.latest_attempt&.id == @submission.id
          if current_school_staff? && @submission.python_evidence? && staff_python_evidence_change?
            render json: { errors: [ PYTHON_EVIDENCE_LOCKED ] }, status: :unprocessable_entity
            return
          end
          @submission.assign_attributes(submission_update_params)
          # A learner edit rebuilds the snapshot from the stored exercise.
          @submission.capture_runner_snapshot(loaded_checks_revision: params[:loaded_checks_revision]) unless current_school_staff?
          return unless validate_submission_content!(@submission)
          if @submission.save
            if @submission.saved_changes.except("updated_at").any?
              ActivityEvent.record!(event_type: "submission_updated", actor: current_user,
                subject_user: @submission.user,
                cohort: learning_enrollment_for(@submission.user, @submission.content_block)&.cohort,
                record: @submission)
            end
            render json: { submission: submission_json(@submission, include_github_checks: true, staff_view: current_school_staff?) }
          else
            render json: { errors: @submission.errors.full_messages }, status: :unprocessable_entity
          end
        end
      rescue SupersededAttempt
        render_superseded_attempt
      end

      # PATCH /api/v1/submissions/:id/grade
      def grade
        require_staff!
        return if performed?
        return unless authorize_submission_cohort!
        base_updated_at = requested_grading_base_updated_at
        return if performed?

        curriculum_id = @submission.content_block.lesson.curriculum_module.curriculum_id
        rubric = scoped_rubric_for(@submission)
        requested_results = criterion_results_params
        expected_criterion_ids = if rubric
          current_school_context ? school_rubric_criteria.where(rubric_id: rubric.id, curriculum_id: curriculum_id).pluck(:id) : rubric.rubric_criteria.pluck(:id)
        else
          []
        end
        # A redo asks for written feedback, not a full rubric: it may carry any subset of the
        # criteria (or none, which leaves existing evidence alone). A/B/C need every criterion.
        # The grade is one of the letters, as a string. Enum integers ("3", 3) and anything
        # else are refused, so no form of Redo can skip the rule below. Nothing is written yet.
        # Only the curriculum's own scale (Curriculum#grading_scale): P or R on Pass / Redo,
        # A, B, C or R on A / B / C / Redo. Grades saved before a scale change stay as they are.
        # This early check refuses most mistakes before any lock; the scale is read again under
        # the curriculum lock below, so a scale change committing meanwhile is never bypassed.
        grade = params[:grade]
        grading_scale = @submission.grading_scale
        unless grade.is_a?(String) && Curriculum.grades_for_scale(grading_scale).include?(grade)
          render json: { errors: [ grade_off_scale_message(grading_scale) ] }, status: :unprocessable_entity
          return
        end
        redo_grade = grade == "R"
        # A redo tells the student what to change, so it needs written feedback (rubric
        # ratings stay optional). Unicode spaces and zero-width characters don't count.
        if redo_grade && Submission.blank_feedback?(params[:feedback])
          render json: { errors: [ REDO_FEEDBACK_REQUIRED ] }, status: :unprocessable_entity
          return
        end
        criterion_results_provided = params.key?(:criterion_results) && !(redo_grade && requested_results.empty?)
        if criterion_results_provided && !rubric_results_acceptable?(requested_results, expected_criterion_ids, partial: redo_grade)
          render json: { errors: [ rubric ? "Rate every rubric criterion before grading" : "This submission does not use a rubric" ] }, status: :unprocessable_entity
          return
        end

        requested_suggestion_decision = validated_suggestion_decision
        return if performed?
        override_reason_provided = params.key?(:suggestion_override_reason)
        suggestion_override_reason = validated_suggestion_override_reason
        return if performed?
        ai_grading_attribution = validated_ai_grading_attribution
        return if performed?
        ai_grading_attribution_result = nil

        enrollment = @submission.enrollment
        writer = SubmissionGradeWriter.new(submission: @submission, grader: current_user, school_features: school_features,
          context: current_school_context, agent_posting_token: @agent_posting_token).prepare(grade)
        # Lock order (Curriculum.lock_for_content!, CurriculumCopyForCohort): the curriculum FOR
        # SHARE, then the enrollment guard, then the submission. A scale change (curricula#update,
        # FOR UPDATE) waits for this grade, or this grade waits for it and then reads the new scale.
        Submission.transaction do
          Curriculum.lock_for_content!(curriculum_id, "FOR SHARE")
          locked_scale = school_curricula.where(id: curriculum_id).pick(:grading_scale)
          with_learning_write_guard(enrollment, prelock_completion_actors: [ current_user.id ]) do
            @submission.lock!
            raise SupersededAttempt unless @submission.latest_attempt&.id == @submission.id
            raise StaleGradingWrite unless @submission.updated_at == base_updated_at
            # A cohort copy may have moved this work to its own curriculum while we waited:
            # the lock above then covers the wrong scale, so ask for a reload.
            current_curriculum_id = school_content_blocks.joins(lesson: :curriculum_module)
              .where(id: @submission.content_block_id).pick("modules.curriculum_id")
            raise StaleGradingWrite unless current_curriculum_id == curriculum_id
            raise GradeOffScale, grade_off_scale_message(locked_scale) unless Curriculum.grades_for_scale(locked_scale).include?(grade)

            writer.record!(
              grade: grade,
              feedback: params[:feedback],
              grading_scale: locked_scale,
              criterion_results: criterion_results_provided ? requested_results : nil,
              suggestion_decision: requested_suggestion_decision,
              override_reason_provided: override_reason_provided,
              override_reason: suggestion_override_reason
            )

            if ai_grading_attribution
              ai_grading_attribution_result = Ai::Grading::DecisionAttributor.record!(
                school_context: current_school_context,
                actor: current_user,
                submission: @submission,
                grade: grade,
                attribution: ai_grading_attribution
              )
            end
          end
        end

        writer.deliver!

        no_store_scoped_staff_response!
        if ai_grading_attribution_result
          response.headers["X-AI-Grading-Attribution"] = ai_grading_attribution_result[:status].to_s
          if ai_grading_attribution_result[:reason].present?
            response.headers["X-AI-Grading-Attribution-Reason"] = ai_grading_attribution_result[:reason].to_s
          end
        end
        if agent_write_only_token?
          render json: {
            submission: {
              id: @submission.id,
              grade: @submission.grade,
              updated_at: @submission.updated_at.iso8601(6)
            }
          }
        else
          render json: { submission: submission_json(@submission, include_github_checks: true, staff_view: true) }
        end
      rescue SupersededAttempt
        render_superseded_attempt
      rescue StaleGradingWrite
        @submission.reload
        render json: {
          error: "This submission changed after you opened it. Your draft was kept; review the latest version before saving again.",
          code: "stale_submission"
        }, status: :conflict
      rescue SubmissionGradeWriter::BoundaryViolation => error
        render_forbidden(error.message)
      rescue SubmissionGradeWriter::InvalidSuggestionDecision, GradeOffScale => error
        render json: { errors: [ error.message ] }, status: :unprocessable_entity
      rescue ActiveRecord::RecordInvalid => error
        render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
      end

      # GET /api/v1/submissions/:id/github_issue
      def github_issue
        require_staff!
        return if performed?
        return unless authorize_submission_cohort!

        issue_url = GithubIssueService.submission_issue_url(@submission)
        unless issue_url.present?
          render json: { error: "No GitHub issue linked to this submission" }, status: :not_found
          return
        end

        token = ENV["GITHUB_ORGANIZATION_ADMIN_TOKEN"]
        unless token.present? && GithubSchoolScope.legacy_token_allowed?(@submission.enrollment&.cohort)
          render json: { error: "GitHub token not configured" }, status: :service_unavailable
          return
        end

        issue_data = GithubIssueService.fetch_issue_with_comments(
          issue_url: issue_url,
          token: token
        )

        if issue_data[:error]
          render json: { error: issue_data[:error] }, status: :unprocessable_entity
        else
          render json: issue_data
        end
      end

      # POST /api/v1/submissions/:id/retry_github_issue
      def retry_github_issue
        require_staff!
        return if performed?

        enrollment = @submission.enrollment
        unless enrollment && (!current_school_context || current_school_context.owns?(enrollment)) && school_staff_scope.visible?(enrollment.cohort_id)
          render_forbidden("Cannot access this submission")
          return
        end

        delivery = latest_github_issue_delivery(@submission)
        unless delivery
          render json: { error: "No GitHub issue delivery found for this submission" }, status: :not_found
          return
        end

        if delivery.delivered?
          render json: { error: "GitHub feedback was already delivered for this submission" }, status: :unprocessable_entity
          return
        end

        if delivery.obsolete?
          render json: { error: "This GitHub feedback delivery was superseded by a newer update" }, status: :unprocessable_entity
          return
        end

        outcome = GithubIssueDeliveryDrain.new.deliver_one!(delivery, force: true)
        if %i[in_flight scope_busy].include?(outcome)
          render json: { error: "GitHub feedback delivery is already in progress. Try again in a moment." }, status: :conflict
          return
        end

        @submission.reload
        @submission.association(:github_issue_deliveries).reset
        delivery.reload

        if outcome == :skipped && delivery.delivered?
          render json: { error: "GitHub feedback was already delivered for this submission" }, status: :unprocessable_entity
          return
        end

        render json: {
          submission: submission_json(@submission, include_solution: true, include_github_checks: true, staff_view: true),
          github_issue_delivery: delivery.to_staff_json
        }
      end

      # POST /api/v1/submissions/:id/evaluate_grade_suggestion
      def evaluate_grade_suggestion
        enrollment = @submission.enrollment
        unless enrollment && (!current_school_context || current_school_context.owns?(enrollment)) && school_staff_scope.visible?(enrollment.cohort_id)
          render_forbidden("Cannot access this submission")
          return
        end

        unless GithubGradeSuggestionEvaluator.enabled_for?(enrollment.cohort)
          render_grade_suggestions_disabled
          return
        end

        suggestion = GithubGradeSuggestionEvaluator.evaluate_submission!(@submission)
        unless suggestion
          render_grade_suggestions_disabled
          return
        end

        policies = current_school_context ? current_school_context.scope(ExerciseCheckPolicy) : ExerciseCheckPolicy
        active_policy = policies.active.find_by(content_block_id: suggestion.content_block_id)
        render json: {
          grade_suggestion: suggestion.to_staff_json(
            active_policy: active_policy,
            latest_submission_id: @submission.latest_attempt&.id,
            submission_commit_sha: @submission.commit_sha,
            grading_scale: @submission.reload.grading_scale
          )
        }
      end

      private

      def school_features
        scoped_school_features
      end

      def scoped_rubric_for(submission)
        return submission.content_block.rubric unless current_school_context

        rubric_id = submission.rubric_id || submission.content_block.rubric_id
        school_rubrics.includes(rubric_criteria: :learning_objective).find_by(id: rubric_id, curriculum_id: submission.curriculum_id) if rubric_id
      end

      def school_grade_suggestions_enabled?
        school_features["github_app"] == true && school_features["github_grade_suggestions"] == true
      end

      def validated_suggestion_decision
        return nil unless params.key?(:suggestion_decision)

        raw = params[:suggestion_decision]
        return nil if raw.nil? || (raw.is_a?(String) && raw.empty?)

        unless raw.is_a?(String) && SubmissionGradeSuggestion::DECISIONS.include?(raw)
          render json: { errors: [ "Suggestion decision must be accepted, overridden, or dismissed." ] }, status: :unprocessable_entity
          return nil
        end

        raw
      end

      def validated_suggestion_override_reason
        return nil unless params.key?(:suggestion_override_reason)

        raw = params[:suggestion_override_reason]
        return nil if raw.nil?

        unless raw.is_a?(String)
          render json: { errors: [ "Override reason must be a string." ] }, status: :unprocessable_entity
          return nil
        end

        if SubmissionGradeSuggestion::CONTROL_CHAR_PATTERN.match?(raw)
          render json: { errors: [ "Override reason must not contain control characters." ] }, status: :unprocessable_entity
          return nil
        end

        trimmed = raw.strip
        if trimmed.length > SubmissionGradeSuggestion::MAX_OVERRIDE_REASON_LENGTH
          render json: { errors: [ "Override reason must be #{SubmissionGradeSuggestion::MAX_OVERRIDE_REASON_LENGTH} characters or fewer." ] }, status: :unprocessable_entity
          return nil
        end

        trimmed.presence
      end

      def validated_ai_grading_attribution
        return nil unless params.key?(:ai_grading_attribution)

        raw = params[:ai_grading_attribution]
        return nil if raw.nil?

        Ai::Grading::DecisionAttributor.parse_params!(raw)
      rescue Ai::Grading::DecisionAttributor::InvalidAttributionError => error
        render json: { errors: [ error.message ] }, status: :unprocessable_entity
        nil
      end

      def grade_off_scale_message(grading_scale)
        grading_scale == "pass_redo" ? PASS_REDO_GRADE_INVALID : GRADE_INVALID
      end

      def render_grade_suggestions_disabled
        render json: {
          error: "GitHub grade suggestions are disabled for this cohort",
          code: "feature_disabled",
          feature: "github_grade_suggestions"
        }, status: :forbidden
      end

      def learning_enrollment_for(user, content_block)
        curriculum_id = content_block.lesson.curriculum_module.curriculum_id
        candidates = if current_school_context
          current_school_context.enrollments_for(user).includes(:cohort).joins(:cohort).where(cohorts: { school_id: current_school_context.school_id, curriculum_id: curriculum_id }).to_a
        elsif user.enrollments.loaded?
          user.enrollments.select { |enrollment| enrollment.cohort.curriculum_id == curriculum_id }
        else
          user.enrollments.includes(:cohort).joins(:cohort).where(cohorts: { curriculum_id: curriculum_id }).to_a
        end

        candidates.min_by do |enrollment|
          [ Enrollment.statuses.fetch(enrollment.status), -(enrollment.enrolled_at || Time.at(0)).to_f, -enrollment.id ]
        end
      end

      def authorize_submission_cohort!
        enrollment = @submission.enrollment
        owned = !current_school_context || (current_school_context.owns?(enrollment) && enrollment.user_id == @submission.user_id)
        unless enrollment && owned && current_user.can_teach_cohort?(enrollment.cohort, context: current_school_context)
          render_forbidden("Cannot access this submission")
          return false
        end
        true
      end

      def set_submission
        includes = [ { user: { enrollments: :cohort } }, { enrollment: :cohort } ]
        if current_school_staff?
          includes << :github_issue_deliveries
          if school_grade_suggestions_enabled?
            includes << :submission_grade_suggestion
            includes << { content_block: [ :active_exercise_check_policy, { lesson: { curriculum_module: :curriculum } } ] }
          else
            includes << { content_block: { lesson: { curriculum_module: :curriculum } } }
          end
        else
          includes << { content_block: { lesson: { curriculum_module: :curriculum } } }
        end
        @submission = school_submissions.includes(*includes).find(params[:id])
      end

      def authorize_submission_read!
        return authorize_scoped_submission_read! if current_school_context

        if current_school_observer?
          enrollment = @submission.enrollment
          raise ActiveRecord::RecordNotFound unless current_school_context.owns?(enrollment) &&
            can_observe_cohort?(enrollment.cohort) && current_school_context.owns?(@submission.content_block) &&
            current_school_context.owns?(@submission.content_block.lesson) && !@submission.content_block.lesson.archived? &&
            @submission.content_block.lesson.published? && @submission.content_block.lesson.curriculum_id == enrollment.cohort.curriculum_id

          return
        end
        return if @submission.user_id == current_user.id
        return if current_school_staff? && @submission.enrollment && (!current_school_context || current_school_context.owns?(@submission.enrollment)) && current_user.can_teach_cohort?(@submission.enrollment.cohort, context: current_school_context)

        render_forbidden("Cannot view this submission")
      end

      # The rule message source cards share (SourceRecordAccess): an observer
      # who may not read it gets a 404, anyone else a 403, as before.
      def authorize_scoped_submission_read!
        context = current_school_context
        cohorts = SourceRecordAccess.cohort_ids({ current_user.id => context }, [ @submission.enrollment&.cohort_id ]).fetch(current_user.id, Set.new)
        return if SourceRecordAccess.submission?(@submission, user: current_user, context: context, cohorts: cohorts)
        raise ActiveRecord::RecordNotFound if context.observer?

        render_forbidden("Cannot view this submission")
      end

      def submission_params
        params.permit(:content_block_id, :text, :github_issue_url, :github_code_url, :repo_url, :pr_url,
                      :live_url, :branch, :commit_sha, :notes)
      end

      def submission_update_params
        params.permit(:text, :github_issue_url, :github_code_url, :repo_url, :pr_url, :live_url, :branch,
                      :commit_sha, :notes)
      end

      # A staff update that would change a snapshotted attempt's evidence: its
      # code (text), its notes, or its file or entry name. Each sent value is
      # compared with the stored one as it is, so an identical echo passes and
      # null and "" notes are different values.
      def staff_python_evidence_change?
        sent = params.to_unsafe_h
        stored = {
          "text" => @submission.text,
          "notes" => @submission.notes,
          "files" => @submission.runner_snapshot["files"],
          "entry_path" => @submission.runner_snapshot["entry_path"]
        }
        stored.any? { |field, value| sent.key?(field) && plain_json(sent[field]) != value }
      end

      def plain_json(value) = JSON.parse(JSON.generate(value))

      def requested_grading_base_updated_at
        value = params[:base_submission_updated_at]
        if value.blank?
          render json: { errors: [ "base_submission_updated_at is required" ] }, status: :unprocessable_entity
          return nil
        end

        Time.iso8601(value.to_s)
      rescue ArgumentError
        render json: { errors: [ "base_submission_updated_at must be an ISO 8601 timestamp" ] }, status: :unprocessable_entity
        nil
      end

      def submission_json(submission, include_solution: false, include_github_checks: false, latest_attempt_ids: nil, staff_view: false)
        submission_type = submission.effective_submission_type
        enrollment = submission.enrollment || learning_enrollment_for(submission.user, submission.content_block)
        resolved_latest_id = latest_attempt_ids ? latest_attempt_ids[submission.attempt_key] : submission.latest_attempt&.id
        if staff_view
          class_zone = LearningCalendar.time_zone(school_id: current_school_context&.school_id)
          zone = SchoolTime.staff_learner_zone(submission.user, staff: current_user, school_zone: class_zone)
        end
        json = {
          **(zone ? { user_time_zone: zone } : {}),
          id: submission.id,
          enrollment_id: submission.enrollment_id,
          latest_submission_id: resolved_latest_id,
          content_block_id: submission.content_block_id,
          user_id: submission.user_id,
          user_name: submission.user.full_name,
          submission_type: submission_type,
          text: submission.text,
          grade: submission.grade,
          grading_scale: submission.grading_scale,
          feedback: submission.feedback,
          graded_by: submission.grader&.full_name,
          graded_at: submission.graded_at,
          github_issue_url: submission.github_issue_url,
          github_code_url: submission.github_code_url,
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
          module_id: submission.content_block.lesson.module_id,
          module_name: submission.content_block.lesson.curriculum_module.name,
          module_position: submission.content_block.lesson.curriculum_module.position,
          cohort_id: enrollment&.cohort_id,
          cohort_name: enrollment&.cohort&.name,
          # The grading queue's context line: "Cohort 3 · Week 10", or "self-paced" with no week.
          course_delivery: enrollment&.cohort&.course_delivery,
          week_number: enrollment&.cohort&.self_paced? ? nil : SubmissionWindowStatus.week_number_for_release_day(submission.content_block.lesson.release_day),

          filename: submission.content_block.filename,
          submission_config: submission.content_block.submission_config || {},
          language_hint: submission.content_block.metadata.is_a?(Hash) ? submission.content_block.metadata["language"] : nil
        }

        # The server-built Python snapshot. Submissions from before the release
        # and other languages leave the key out, so their responses don't
        # change. Observers get it without the check code.
        json[:runner_snapshot] = submission.runner_snapshot if submission.runner_snapshot.present?

        if current_school_observer?
          json[:github_issue_url] = nil
          json[:github_code_url] = nil
          json[:submission_config] = {}
          json[:runner_snapshot] = PythonSubmissionSnapshot.without_checks(submission.runner_snapshot) if json.key?(:runner_snapshot)
        end
        json[:rubric] = rubric_json(submission)
        json[:github_checks] = GithubCheckRunSerializer.collection_json(submission) if include_github_checks
        if staff_view && include_github_checks && enrollment && FeatureSwitches.enabled?(:attendance, cohort: enrollment.cohort, school: school_features)
          attendance = AttendanceCounts.new(enrollment.cohort, school_setting: current_school_setting).for_enrollments([ enrollment.id ]).fetch(enrollment.id)
          json[:attendance] = attendance if attendance[:at_or_over_attendance_threshold]
        end
        # Read the captured column, without feature/configuration or binding
        # lookups. Off responses and legacy records keep their existing shape.
        json[:github_revision] = submission.github_revision if staff_view && submission.github_revision.present?

        if staff_view
          delivery = latest_github_issue_delivery(submission)
          json[:github_issue_delivery] = delivery.to_staff_json if delivery
          # The review screen warns before a Redo publishes its feedback on GitHub.
          json[:redo_posts_to_github] = GithubIssueService.redo_issue_route(submission).present? if include_github_checks
          # An agent's approval names the repository, so a later repository change voids it.
          if include_github_checks && agent_token_request? && json[:redo_posts_to_github]
            json[:redo_github_destination] = GithubIssueService.redo_issue_destination(submission)
          end

          if enrollment&.cohort && GithubGradeSuggestionEvaluator.enabled_for?(enrollment.cohort, school: school_features)
            suggestion = submission.submission_grade_suggestion
            if suggestion && (!current_school_context || current_school_context.owns?(suggestion))
              json[:grade_suggestion] = suggestion.to_staff_json(
                active_policy: submission.content_block.active_exercise_check_policy,
                latest_submission_id: resolved_latest_id,
                submission_commit_sha: submission.commit_sha,
                grading_scale: submission.grading_scale
              )
            end
          end
        end

        if include_solution
          json[:solution] = submission.content_block.solution
          json[:exercise_body] = submission.content_block.body
          json[:exercise_video_url] = submission.content_block.video_url
        end

        json
      end

      def latest_github_issue_delivery(submission)
        if submission.association(:github_issue_deliveries).loaded?
          submission.github_issue_deliveries.max_by(&:id)
        else
          submission.github_issue_deliveries.order(id: :desc).first
        end
      end

      def rubric_results_acceptable?(requested_results, expected_criterion_ids, partial:)
        requested_ids = requested_results.map { |result| result[:rubric_criterion_id].to_i }
        return requested_ids.sort == expected_criterion_ids.sort unless partial

        requested_ids.uniq.size == requested_ids.size && (requested_ids - expected_criterion_ids).empty?
      end

      def criterion_results_params
        raw = params[:criterion_results]
        return [] if raw.blank?

        params.require(:criterion_results).map do |result|
          result.permit(:rubric_criterion_id, :rating, :feedback).to_h.symbolize_keys
        end
      end

      def rubric_json(submission)
        rubric = scoped_rubric_for(submission)
        return nil unless rubric

        results = submission.submission_criterion_results.index_by(&:rubric_criterion_id)
        criteria = if current_school_context
          rubric.rubric_criteria.select { |criterion| current_school_context.owns?(criterion) && criterion.curriculum_id == rubric.curriculum_id }
        else
          rubric.rubric_criteria
        end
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

      def validate_submission_content!(submission)
        return true if submission.validate_required_content

        render json: { errors: submission.errors.messages.values.flatten, field_errors: submission.errors.to_hash }, status: :unprocessable_entity
        false
      end

      def render_superseded_attempt
        render json: {
          error: "This is a previous attempt. Grade the latest attempt; your draft was kept.",
          code: "superseded_submission",
          enrollment_id: @submission.enrollment_id,
          latest_submission_id: @submission.latest_attempt&.id
        }, status: :conflict
      end
    end
  end
end
