module Api
  module V1
    class ModulesController < ApplicationController
      include CurriculumSchoolBoundary
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      after_action :no_store_staff_response!, only: [ :index, :show, :create, :update ]
      before_action :require_staff!, only: [ :index ]
      before_action :require_admin!, only: [ :create, :update, :destroy, :reorder ]
      before_action :set_curriculum, only: [ :index, :create, :reorder ]
      before_action :set_module, only: [ :update, :destroy ]
      before_action :set_read_module, only: [ :show ]
      before_action :authorize_module_read!, only: [ :show ]

      # GET /api/v1/curricula/:curriculum_id/modules
      def index
        modules = (current_school_context ? current_school_context.scope(@curriculum.modules) : @curriculum.modules).includes(lessons: :content_blocks)
        render json: {
          modules: modules.map { |m| module_json(m) }
        }
      end

      # GET /api/v1/modules/:id
      def show
        render json: {
          module: module_json(@module, include_lessons: true, include_solutions: current_school_staff?)
        }
      end

      # POST /api/v1/curricula/:curriculum_id/modules
      def create
        mod = @curriculum.modules.new(module_params)
        if @curriculum.with_lock { mod.save }
          render json: { module: module_json(mod) }, status: :created
        else
          render json: { errors: mod.errors.full_messages }, status: :unprocessable_entity
        end
      end

      # PATCH /api/v1/modules/:id
      def update
        @module.curriculum.with_lock do
          @module.with_lock do
            require_current_resource_version!(@module)
            @module.update!(module_params)
          end
        end
        render json: { module: module_json(@module) }
      rescue ActiveRecord::StaleObjectError
        render_stale_resource("Module")
      rescue ActiveRecord::RecordInvalid => error
        render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
      end

      # DELETE /api/v1/modules/:id
      def destroy
        @module.curriculum.with_lock { @module.destroy! }
        head :no_content
      rescue ActiveRecord::InvalidForeignKey, ActiveRecord::DeleteRestrictionError
        render json: { errors: [ "Linked learner records prevent deletion. Archive lessons instead." ] }, status: :unprocessable_entity
      rescue ActiveRecord::RecordNotDestroyed => error
        render json: { errors: error.record.errors.full_messages.presence || [ "Student evidence prevents deletion" ] }, status: :unprocessable_entity
      end

      # A parent row lock serializes concurrent reorders. Temporary positions stay
      # above the current range, so swaps also work with a unique position index.
      def reorder
        @curriculum.reorder_modules!(params[:module_ids], context: current_school_context)
        head :no_content
      rescue ActiveRecord::RecordInvalid => error
        render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
      end

      private

      def set_curriculum
        @curriculum = curriculum_scope.find(params[:curricula_id] || params[:curriculum_id])
      end

      def set_module
        @module = module_scope.find(params[:id])
      end

      # Reading follows a cohort copy's redirect (MovedContent).
      def set_read_module
        @module = module_scope.find(scoped_moved_content_id("CurriculumModule", params[:id]))
      end

      def module_params
        params.permit(:name, :module_type, :description, :position, :total_days, :day_offset, :schedule_days)
      end

      def authorize_module_read!
        if current_school_observer?
          cohorts = school_cohorts.where(curriculum_id: @module.curriculum_id)
          cohorts = cohorts.where(id: params[:cohort_id]) if params[:cohort_id].present?
          raise ActiveRecord::RecordNotFound unless cohorts.exists?

          return
        end
        return if current_school_staff?

        enrollment = active_enrollment_for_curriculum(@module.curriculum_id)
        unless enrollment
          render_forbidden("Cannot access this module")
          return
        end

        @student_enrollment = enrollment
        @student_release_dates = CohortLearningDateLookup.releases_for_cohort(enrollment.cohort)
        @student_content = AssignedLearningContent.new(enrollment, modules: [ @module ], release_dates: @student_release_dates)
        assignment = @student_content.module_assignments[@module.id]
        scoped_lessons = current_school_context ? current_school_context.scope(@module.lessons).where(curriculum_id: @module.curriculum_id) : @module.lessons
        lesson_assignments = enrollment.teaching_assignment_scope(LessonAssignment, context: current_school_context)
          .where(lesson_id: scoped_lessons.select(:id)).index_by(&:lesson_id)

        unless assignment || lesson_assignments.any?
          render_forbidden("Cannot access this module")
          return
        end

        @student_zone = LearningCalendar.time_zone(school_id: enrollment[:school_id])
        @student_today = Time.current.in_time_zone(@student_zone).to_date
        return if scoped_lessons.empty? && enrollment.module_reachable_for_read?(assignment, on: @student_today)
        return if @student_content.lessons_for(@module).any? do |lesson|
          LessonReadAccess.readable?(enrollment, lesson, assignment, lesson_assignments[lesson.id],
            on: @student_today, zone: @student_zone, release_dates: @student_release_dates)
        end

        render_forbidden("Module is not unlocked yet")
      end

      def active_enrollment_for_curriculum(curriculum_id)
        scope = if current_school_context
          current_school_context.enrollments_for(current_user)
            .joins(:cohort)
            .includes(:module_assignments, cohort: :cohort_module_schedules)
            .where(cohorts: { school_id: current_school_context.school_id, curriculum_id: curriculum_id })
        else
          current_user.enrollments
            .joins(:cohort)
            .includes(:module_assignments, cohort: :cohort_module_schedules)
            .where(cohorts: { curriculum_id: curriculum_id })
        end
        scope = if params[:cohort_id].present?
          scope.with_read_access.where(cohort_id: params[:cohort_id])
        else
          scope.active
        end
        scope.order(enrolled_at: :desc, id: :desc).first
      end

      def module_json(mod, include_lessons: false, include_solutions: false)
        context = current_school_context
        staff_viewer = current_school_staff?
        lessons = if staff_viewer
          relation = mod.all_lessons.includes(:content_blocks)
          context ? context.scope(relation).where(curriculum_id: mod.curriculum_id) : relation
        elsif current_school_observer?
          context.scope(mod.lessons).where(curriculum_id: mod.curriculum_id)
        else
          @student_content.lessons_for(mod)
        end
        json = {
          id: mod.id,
          curriculum_id: mod.curriculum_id,
          name: mod.name,
          module_type: mod.module_type,
          description: mod.description,
          position: mod.position,
          total_days: mod.total_days,
          day_offset: mod.day_offset,
          schedule_days: mod.schedule_days,
          updated_at: mod.updated_at.iso8601(6),
          scheduled_day_names: mod.scheduled_day_names,
          week_count: mod.week_count,
          lessons_count: lessons.count { |lesson| !lesson.archived? }
        }

        # Submission counts cover only the cohorts this person may see (L-3.2).
        json.merge!(submissions_count: mod.submissions_count(enrollment_ids: (@cohort_scope ||= StaffCohortScope.new(current_user, context: context)).enrollment_ids(mod.curriculum_id)), deletion_blocked: mod.learner_data?) if staff_viewer
        json[:archived_lessons_count] = lessons.count(&:archived?) if staff_viewer

        if include_lessons
          json[:lessons] = lessons.map { |l|
            if current_school_observer?
              next { id: l.id, title: l.title, lesson_type: l.lesson_type, position: l.position, release_day: l.release_day }
            end
            unless staff_viewer
              assignment = @student_content.module_assignments[mod.id]
              lesson_assignment = @student_content.lesson_assignments[l.id]
              next {
                id: l.id, title: l.title, lesson_type: l.lesson_type,
                position: l.position, release_day: l.release_day, required: @student_enrollment.lesson_required?(l),
                available: LessonReadAccess.readable?(@student_enrollment, l, assignment, lesson_assignment, on: @student_today, zone: @student_zone, release_dates: @student_release_dates),
                unlock_date: l.assigned_unlock_date(@student_enrollment.cohort, assignment, lesson_assignment, zone: @student_zone, release_dates: @student_release_dates),
                content_blocks_count: l.completion_block_ids.size
              }
            end

            blocks = context ? l.content_blocks.select { |cb| context.owns?(cb) && cb.curriculum_id == mod.curriculum_id } : l.content_blocks
            exercise_block = blocks.find(&:exercise_like?)
            {
              id: l.id,
              title: l.title,
              lesson_type: l.lesson_type,
              position: l.position,
              release_day: l.release_day,
              required: l.required,
              published: l.published?,
              archived_at: l.archived_at,
              updated_at: l.updated_at.iso8601(6),
              requires_submission: exercise_block ? exercise_block.review_required? : l.requires_submission,
              submission_type: exercise_block&.effective_submission_type || "manual_complete",
              content_blocks: blocks.map { |cb|
                {
                  id: cb.id,
                  block_type: cb.block_type,
                  position: cb.position,
                  title: cb.title,
                  body: cb.body,
                  video_url: cb.video_url,
                  filename: cb.filename,
                  submission_type: cb.effective_submission_type,
                  submission_type_explicit: cb.submission_type,
                  submission_config: cb.submission_config || {},
                  metadata: cb.metadata
                }.tap { |block| block[:solution] = cb.solution if include_solutions && staff_viewer }
              }
            }
          }
        end

        json
      end
    end
  end
end
