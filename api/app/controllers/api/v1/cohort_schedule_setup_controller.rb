module Api
  module V1
    class CohortScheduleSetupController < ApplicationController
      include CohortSchoolBoundary
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_staff!
      before_action :require_schedule_setup!
      before_action :set_cohort
      before_action :authorize_teacher!
      after_action -> { response.headers["Cache-Control"] = "no-store" }

      rescue_from ActiveRecord::RecordInvalid do |error|
        render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
      end
      rescue_from CohortSetupSessionDraft::InvalidActivation do |error|
        render json: { errors: [ error.message ] }, status: :unprocessable_entity
      end
      rescue_from CohortSetupSessionDraft::HostUnavailable do |error|
        render_forbidden(error.message)
      end
      rescue_from CohortSetupSessionDraft::AlreadyActivated do |error|
        render json: { error: error.message }, status: :conflict
      end

      def show
        render json: {
          time_zone: @cohort.class_setup_snapshot&.fetch("time_zone"),
          sessions: draft_sessions,
          meetings: meetings_setup
        }
      end

      def activate_session
        event = with_current_teacher do
          unless office_hours_enabled?
            next render json: { error: "This feature is disabled for this course", code: "feature_disabled", feature: "office_hours" },
              status: :forbidden
          end

          activation = params.permit(:meeting_url, :verified, :starts_at, :ends_at)
          drafts.find(params[:id]).activate!(
            host: current_user, context: current_school_context, **activation.to_h.symbolize_keys
          )
        end
        return if performed?

        render json: { office_hour_id: event.id }
      end

      def destroy_session
        with_current_teacher do
          User.lock("FOR NO KEY UPDATE").find(current_user.id)
          require_eligible_staff!
          drafts.find(params[:id]).discard!
        end
        head :no_content
      end

      private

      def require_schedule_setup!
        return if current_school_context && FeatureSwitches.for_school_id(current_school_context.school_id)["class_templates"]

        raise SchoolContext::Denied.new("Class templates are unavailable for the selected school", code: "class_templates_unavailable")
      end

      def set_cohort
        @cohort = current_school_context.cohorts.find(params[:cohort_id])
      end

      def authorize_teacher!
        require_eligible_staff! if require_cohort_access!(@cohort, teacher: true)
      end

      def require_eligible_staff!
        return if ClassTemplateCohortSetup.eligible_staff(current_school_context).exists?(user_id: current_user.id)

        raise CohortSetupSessionDraft::HostUnavailable, "Session host is unavailable"
      end

      def with_current_teacher
        with_school_membership_lock(current_school_context.role) do
          require_schedule_setup!
          raise SchoolContext::Denied.new("Cannot access this cohort") unless current_user.can_teach_cohort?(@cohort)

          yield
        end
      end

      def drafts
        current_school_context.scope(@cohort.cohort_setup_session_drafts)
      end

      def draft_sessions
        return [] unless office_hours_enabled?

        drafts.where(activated_event_id: nil).order(:id).as_json(only: CohortSetupSessionDraft::SUMMARY_FIELDS)
      end

      def office_hours_enabled?
        FeatureSwitches.enabled?(:office_hours, cohort: @cohort, school: FeatureSwitches.for_setting(current_school_setting))
      end

      def meetings_setup
        return unless current_school_context.admin? && PrivateMeetingScheduler.cohort_open_for_scheduling?(@cohort)
        return if current_school_context.scope(PrivateMeetingConfig).exists?(cohort_id: @cohort.id)

        defaults = PrivateMeetingConfig.setup_defaults_for(@cohort, context: current_school_context)
        return unless defaults

        hosts = PrivateMeetingConfig.setup_host_memberships(@cohort, context: current_school_context)
          .includes(:user).map { |member| { id: member.user_id, name: member.user.full_name } }
        { defaults: defaults, eligible_hosts: hosts.sort_by { |host| [ host.fetch(:name).downcase, host.fetch(:id) ] } }
      end
    end
  end
end
