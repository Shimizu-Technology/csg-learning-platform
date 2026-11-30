module Api
  module V1
    class StaffPrivateMeetingConfigsController < ApplicationController
      self.school_access = :required
      include GradingSupportSchoolBoundary
      include PrivateMeetingErrorHandling

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_admin!

      def create
        cohort = school_cohorts.find(params.require(:cohort_id))
        unless PrivateMeetingScheduler.cohort_open_for_scheduling?(cohort)
          render json: { error: "Private meetings can only be set up for upcoming or active cohorts" }, status: :unprocessable_entity
          return
        end
        instructor = school_member_user(params.require(:instructor_id), active_only: true)
        return render_forbidden("Instructor is not assigned to this cohort") unless SupportStaffAccess.can_teach_cohort?(instructor, cohort)

        attrs = { cohort: cohort, instructor: instructor }
        attrs[:timezone] = default_school_timezone if current_school_context
        config = PrivateMeetingConfig.create!(**attrs)
        render json: { config: { id: config.id, cohort_id: cohort.id, instructor_id: instructor.id } }, status: :created
      end
    end
  end
end
