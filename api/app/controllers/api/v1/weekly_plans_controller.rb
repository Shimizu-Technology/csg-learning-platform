module Api
  module V1
    class WeeklyPlansController < ApplicationController
      self.school_access = :required
      include GradingSupportSchoolBoundary

      before_action :authenticate_user!
      include AuthenticatedRateLimits

      def show
        unless current_school_student?
          render_forbidden("Weekly plans are available to students")
          return
        end

        if params[:cohort_id].present?
          cohort = school_cohorts.find_by(id: params[:cohort_id])
          unless current_user.can_access_cohort?(cohort, context: current_school_context)
            render_forbidden("Cannot access this cohort")
            return
          end

          school_enrollments.where(user_id: current_user.id).active.find_by(cohort_id: params[:cohort_id])&.mark_joined! unless maintenance_read_only_request?
        end

        render json: {
          weekly_plan: WeeklyPlanProjection.new(
            current_user,
            cohort_id: params[:cohort_id],
            record_open: !maintenance_read_only_request?,
            context: current_school_context
          ).call
        }
      end
    end
  end
end
