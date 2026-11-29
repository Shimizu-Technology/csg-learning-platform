module Api
  module V1
    class StaffPrivateMeetingConfigsController < ApplicationController
      include PrivateMeetingErrorHandling

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_admin!

      def create
        cohort = Cohort.find(params.require(:cohort_id))
        unless PrivateMeetingScheduler.cohort_open_for_scheduling?(cohort)
          render json: { error: "Private meetings can only be set up for upcoming or active cohorts" }, status: :unprocessable_entity
          return
        end
        instructor = User.find(params.require(:instructor_id))
        return render_forbidden("Instructor is not assigned to this cohort") unless instructor.can_teach_cohort?(cohort)
        config = PrivateMeetingConfig.create!(cohort: cohort, instructor: instructor)
        render json: { config: { id: config.id, cohort_id: cohort.id, instructor_id: instructor.id } }, status: :created
      end
    end
  end
end
