module Api
  module V1
    class StaffPrivateMeetingConfigsController < ApplicationController
      self.school_access = :required
      include GradingSupportSchoolBoundary
      include CohortSchoolBoundary
      include PrivateMeetingErrorHandling

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_admin!

      def create
        cohort = school_cohorts.find(params.require(:cohort_id))
        defaults = PrivateMeetingConfig.setup_defaults_for(cohort, context: current_school_context)
        return activate_setup(cohort) if defaults || params[:activate_defaults] == true

        unless PrivateMeetingScheduler.cohort_open_for_scheduling?(cohort)
          render json: { error: "Private meetings can only be set up for upcoming or active cohorts" }, status: :unprocessable_entity
          return
        end
        instructor = school_member_user(params.require(:instructor_id), active_only: true)
        return render_forbidden("Instructor is not assigned to this cohort") unless SupportStaffAccess.can_teach_cohort?(instructor, cohort)

        attrs = { cohort: cohort, instructor: instructor }
        attrs[:timezone] = default_school_timezone if current_school_context
        render_config(PrivateMeetingConfig.create!(**attrs))
      end

      private

      def activate_setup(cohort)
        with_school_admin_write do
          cohort.reload
          defaults = PrivateMeetingConfig.setup_defaults_for(cohort, context: current_school_context)
          return render_forbidden("Class templates are unavailable for the selected school") unless defaults

          unless PrivateMeetingScheduler.cohort_open_for_scheduling?(cohort)
            return render json: { error: "Private meetings can only be set up for upcoming or active cohorts" }, status: :unprocessable_entity
          end

          eligible = PrivateMeetingConfig.setup_host_memberships(cohort, context: current_school_context)
          instructor = User.where(id: eligible.select(:user_id)).lock("FOR NO KEY UPDATE").find_by(id: params.require(:instructor_id))
          return render_forbidden("Instructor is not assigned to this cohort") unless instructor && eligible.exists?(user_id: instructor.id)

          if school_private_meeting_configs.exists?(cohort_id: cohort.id)
            return render json: { error: "Meetings are already configured for this cohort" }, status: :conflict
          end

          render_config(PrivateMeetingConfig.create!(cohort: cohort, instructor: instructor, **defaults.symbolize_keys))
        end
      end

      def render_config(config)
        render json: { config: { id: config.id, cohort_id: config.cohort_id, instructor_id: config.instructor_id } }, status: :created
      end
    end
  end
end
