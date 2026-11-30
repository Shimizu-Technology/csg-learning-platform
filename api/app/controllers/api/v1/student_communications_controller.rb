module Api
  module V1
    class StudentCommunicationsController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_staff!

      def show
        visible_cohort_ids = StaffCohortScope.new(current_user, context: current_school_context).visible_cohorts.select(:id)
        enrollment_scope = SchoolContext.enabled? ? Enrollment.for_school(context: current_school_context) : Enrollment
        enrollment = enrollment_scope.where(cohort_id: visible_cohort_ids)
          .find_by!(user_id: params[:user_id], cohort_id: params.require(:cohort_id))
        render json: { communication: StudentCommunicationProjection.new(enrollment: enrollment, viewer: current_user, context: current_school_context).call }
      end
    end
  end
end
