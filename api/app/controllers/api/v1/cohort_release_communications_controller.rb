module Api
  module V1
    class CohortReleaseCommunicationsController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_staff!

      def show
        cohort_scope = SchoolContext.enabled? ? current_school_context.cohorts : Cohort.legacy_csg
        cohort = cohort_scope.includes(:curriculum, :cohort_module_schedules).find_by(id: params[:cohort_id])
        unless cohort
          render json: { error: "Cohort not found" }, status: :not_found
          return
        end

        unless StaffCohortScope.new(current_user, context: current_school_context).visible?(cohort.id)
          render_forbidden("Cannot access this cohort")
          return
        end

        response.headers["Cache-Control"] = "private, no-store"
        render json: {
          release_communications: CohortReleaseCommunications.new(cohort: cohort, context: current_school_context).call
        }
      end
    end
  end
end
