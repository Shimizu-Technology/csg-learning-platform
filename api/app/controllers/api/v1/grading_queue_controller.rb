module Api
  module V1
    # GET /api/v1/grading_queue: one page of the Grading workbench's queue, with
    # its counts and filter options (GradingQueue).
    class GradingQueueController < ApplicationController
      self.school_access = :required
      include GradingSupportSchoolBoundary

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_staff_or_observer_read!

      def index
        cohort = nil
        if params[:cohort_id].present?
          cohort = school_cohorts.find(params[:cohort_id])
          return unless require_cohort_access!(cohort, teacher: true)
        end

        # Older links follow content moved into a cohort copy.
        module_id = cohort ? scoped_moved_content_id("CurriculumModule", params[:module_id], cohort_id: cohort.id) : params[:module_id]
        lesson_id = cohort ? scoped_moved_content_id("Lesson", params[:lesson_id], cohort_id: cohort.id) : params[:lesson_id]

        if current_school_observer?
          school_modules.find(module_id) if module_id.present?
          school_lessons.active.find(lesson_id) if lesson_id.present?
          school_member_user(params[:student_id]) if params[:student_id].present?
        end

        no_store_scoped_staff_response!
        render json: GradingQueue.new(
          viewer: current_user,
          cohort: cohort,
          status: params[:filter],
          module_id: module_id,
          student_id: params[:student_id],
          lesson_id: lesson_id,
          suggestion_outcome: params[:suggestion_outcome],
          sort: params[:sort],
          page: params[:page],
          per_page: params[:per_page],
          focus_id: params[:focus_id],
          context: current_school_context
        ).as_json
      end
    end
  end
end
