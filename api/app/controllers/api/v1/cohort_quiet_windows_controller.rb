module Api
  module V1
    class CohortQuietWindowsController < ApplicationController
      include CohortSchoolBoundary
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_staff!
      before_action :set_quiet_window_cohort

      def show
        authorize_cohort!
        response.headers["Cache-Control"] = "private, no-store"
        window = @cohort.quiet_window
        render json: window_json(window).merge(warning: quiet_warning?(window))
      rescue ArgumentError
        render json: { error: "Choose a valid time." }, status: :unprocessable_entity
      end

      def update
        with_school_membership_lock(current_school_context.role) do
          @cohort.lock!("FOR NO KEY UPDATE")
          authorize_cohort!
          input = params.fetch(:quiet_window)
          value = CohortQuietWindow.normalize(input.is_a?(ActionController::Parameters) ? input.to_unsafe_h.to_h : input)
          settings = @cohort.settings.to_h.except("quiet_window")
          settings["quiet_window"] = value if value
          @cohort.update!(settings: settings)
          render json: window_json(@cohort.quiet_window)
        end
      rescue ArgumentError, ActionController::ParameterMissing, ActiveRecord::RecordInvalid => error
        render json: { error: error.message }, status: :unprocessable_entity
      end

      private

      def set_quiet_window_cohort
        raise ActiveRecord::RecordNotFound unless current_school_context

        @cohort = cohort_scope.find(params[:cohort_id])
      end

      def authorize_cohort!
        raise SchoolContext::Denied unless current_user.can_teach_cohort?(@cohort, context: current_school_context)
      end

      def window_json(window)
        { quiet_window: window&.settings, time_zone: LearningCalendar.time_zone(school_id: @cohort.school_id) }
      end

      def quiet_warning?(window)
        return false unless window && params[:at].present?

        at = parse_instant(params[:at])
        if params[:meeting_slot] == "true"
          config = @cohort.private_meeting_config
          return false unless config

          weeks = Integer(params.fetch(:repeat_weeks, "1"), 10)
          raise ArgumentError unless weeks.between?(1, config.weeks)

          finish = at + config.duration_minutes.minutes
          return weeks.times.any? { |week| window.overlaps?(at + week.weeks, finish + week.weeks) }
        end

        params[:ends_at].present? ? window.overlaps?(at, parse_instant(params[:ends_at])) : window.quiet?(at)
      end

      def parse_instant(raw)
        raise ArgumentError unless Iso8601TimeInput.explicit_offset?(raw.to_s)

        Time.iso8601(raw)
      end
    end
  end
end
