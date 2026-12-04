module Api
  module V1
    class CurriculaController < ApplicationController
      include CurriculumSchoolBoundary
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      after_action :no_store_staff_response!
      before_action :require_staff!, only: [ :index, :show ]
      before_action :require_admin!, only: [ :create, :update, :destroy ]
      before_action :set_curriculum, only: [ :show, :update, :destroy ]

      # GET /api/v1/curricula
      def index
        curricula = curriculum_scope.includes(:cohorts).order(:name)
        curriculum_names.preload(curricula.map(&:id))
        render json: {
          curricula: curricula.map { |c| curriculum_json(c, include_usage: true) }
        }
      end

      # GET /api/v1/curricula/:id
      def show
        render json: {
          curriculum: curriculum_json(@curriculum, include_modules: true)
        }
      end

      # POST /api/v1/curricula
      def create
        curriculum = curriculum_scope.new(curriculum_params)
        if curriculum.save
          render json: { curriculum: curriculum_json(curriculum) }, status: :created
        else
          render json: { errors: curriculum.errors.full_messages }, status: :unprocessable_entity
        end
      end

      # PATCH /api/v1/curricula/:id
      def update
        @curriculum.with_lock do
          require_current_resource_version!(@curriculum)
          @curriculum.update!(curriculum_params)
        end
        render json: { curriculum: curriculum_json(@curriculum) }
      rescue ActiveRecord::StaleObjectError
        render_stale_resource("Curriculum")
      rescue ActiveRecord::RecordInvalid => error
        render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
      end

      # DELETE /api/v1/curricula/:id
      def destroy
        if @curriculum.destroy
          head :no_content
        else
          render json: { errors: @curriculum.errors.full_messages }, status: :unprocessable_entity
        end
      rescue ActiveRecord::RecordNotDestroyed => error
        render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
      end

      private

      def set_curriculum
        @curriculum = curriculum_scope.find(params[:id])
      end

      def curriculum_names
        @curriculum_names ||= CurriculumName.new(current_user, context: current_school_context)
      end

      def curriculum_params
        params.permit(:name, :description, :total_weeks, :status, :grading_scale)
      end

      def curriculum_json(curriculum, include_modules: false, include_usage: false)
        context = current_school_context
        cohorts_relation = context ? school_cohorts.where(curriculum_id: curriculum.id) : curriculum.cohorts
        modules_relation = context ? context.scope(curriculum.modules) : curriculum.modules
        json = {
          id: curriculum.id,
          # A cohort copy names its cohort only for people who can see it (CurriculumName).
          name: curriculum_names.for(curriculum),
          description: curriculum.description,
          total_weeks: curriculum.total_weeks,
          status: curriculum.status,
          grading_scale: curriculum.grading_scale,
          updated_at: curriculum.updated_at.iso8601(6),
          archive_blocked: cohorts_relation.where(status: [ :upcoming, :active ]).or(cohorts_relation.where(public_checkout_enabled: true)).exists?,
          # Names the cohorts on sale, for the admin-only status change; instructors get none (they may not teach them).
          live_checkout_offerings: current_school_admin? ? cohorts_relation.active(school_id: context&.school_id)
            .where(public_checkout_enabled: true).order(:name).map { |cohort| { id: cohort.id, name: cohort.name } } : [],
          active_self_paced_learners: school_enrollments.active.joins(:cohort).where(cohorts: { curriculum_id: curriculum.id, course_delivery: "self_paced" }).exists?,
          modules_count: modules_relation.size
        }

        if include_usage
          usage_cohorts = context ? curriculum.cohorts.select { |cohort| context.owns?(cohort) } : curriculum.cohorts
          json[:cohorts_count] = usage_cohorts.size
          json[:course_delivery_modes] = usage_cohorts.map(&:course_delivery).uniq.sort
        end

        if include_modules
          # Whether this staff member may edit its lessons (LessonEditAccess).
          json[:editing] = LessonEditAccess.for(current_user, curriculum, context: context).as_json
          modules = modules_relation.includes(all_lessons: :content_blocks).to_a
          # Submission counts cover only the cohorts this person may see (L-3.2).
          evidence = CurriculumModule.learner_evidence(modules.map(&:id), enrollment_ids: StaffCohortScope.new(current_user, context: context).enrollment_ids(curriculum.id))
          json[:modules] = modules.map { |m|
            lessons = context ? m.all_lessons.select { |lesson| context.owns?(lesson) && lesson.curriculum_id == curriculum.id } : m.all_lessons
            {
              id: m.id,
              curriculum_id: m.curriculum_id,
              name: m.name,
              module_type: m.module_type,
              description: m.description,
              position: m.position,
              total_days: m.total_days,
              day_offset: m.day_offset,
              schedule_days: m.schedule_days,
              updated_at: m.updated_at.iso8601(6),
              scheduled_day_names: m.scheduled_day_names,
              week_count: ((lessons.reject(&:archived?).map(&:release_day).max || 0) / 7) + 1,
              submissions_count: evidence[:submissions].fetch(m.id, 0),
              deletion_blocked: evidence[:blocked].include?(m.id),
              lessons_count: lessons.count { |lesson| !lesson.archived? },
              draft_lessons_count: lessons.count { |lesson| !lesson.archived? && !lesson.published? },
              archived_lessons_count: lessons.count(&:archived?),
              lessons: lessons.map { |l|
                blocks = context ? l.content_blocks.select { |cb| context.owns?(cb) && cb.curriculum_id == curriculum.id } : l.content_blocks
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
                  content_blocks_count: blocks.size
                }
              }
            }
          }
        end

        json
      end
    end
  end
end
