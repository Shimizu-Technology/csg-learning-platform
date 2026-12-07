module Api
  module V1
    class CohortEmailSchedulesController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      include CohortSchoolBoundary
      before_action :require_schedule_access!
      before_action :require_storage!

      rescue_from ActiveRecord::RecordNotFound do
        render json: { error: "Cohort not found" }, status: :not_found
      end

      rescue_from CohortEmails::ScheduleApprover::Conflict do |error|
        status = error.is_a?(CohortEmails::ScheduleApprover::Unavailable) ? :unprocessable_entity : :conflict
        render json: { error: error.message, code: error.code }, status: status
      end

      rescue_from ActiveRecord::RecordInvalid do |error|
        render json: { error: error.message, code: "schedule_invalid" }, status: :unprocessable_entity
      end

      def show
        school = School.find(current_school_context.school_id)
        setting = current_school_setting
        unless setting && CohortEmails::Gate.new(school, setting).enabled?
          raise SchoolContext::Denied.new("Cohort email is off or unavailable", code: "cohort_email_unavailable")
        end

        cohort = StaffCohortScope.new(current_user, context: current_school_context).visible_cohorts.find(params[:cohort_id])
        admin = current_school_admin?
        timeline = CohortEmails::TimelineBuilder.new(cohort, school:, setting:, context: current_school_context, admin:).call
        timeline[:manual_sends] = CohortEmails::ManualOccasion.recent(cohort.id, context: current_school_context) if admin
        render json: timeline.merge(paused_at: paused_at(cohort))
      end

      def approve
        render json: with_manual_sends(approver.approve!(fingerprint: params[:draft_fingerprint], activation_version: params[:activation_version],
          acknowledge: params[:acknowledge_date_shift_warnings]))
      end

      def adopt_template
        render json: with_manual_sends(approver.adopt_template!(fingerprint: params[:draft_fingerprint], activation_version: params[:activation_version],
          entry_key: params[:entry_key], version_id: params[:template_version_id]))
      end

      def confirm_manual
        result = CohortEmails::ManualOccasion.new(params[:cohort_id], actor: current_user, context: current_school_context)
          .confirm!(entry_key: params[:entry_key], client_request_id: params[:client_request_id], revision: params[:revision],
            activation_version: params[:activation_version])
        render json: result, status: result[:replayed] ? :ok : :created
      end

      def pause = change_pause(true)

      def resume = change_pause(false)

      private

      def change_pause(pause)
        unless CohortEmailDispatchControl.table_exists? && CohortEmailRecipientDelivery.table_exists?
          return render json: { error: "Dispatch controls are unavailable", code: "school_settings_unavailable" }, status: :service_unavailable
        end

        result = with_school_admin_write do |school|
          cohort = current_school_context.cohorts.find(params[:cohort_id])
          setting = SchoolSetting.for_context(current_school_context)
          setting&.lock!("FOR SHARE")
          CohortEmails::DispatchControl.new(cohort, actor: current_user, school:).change!(pause:, setting:)
        end
        render json: result
      end

      # Approval and adoption return the same admin timeline as show. The
      # approver has already found the cohort in this school.
      def with_manual_sends(timeline)
        timeline.merge(manual_sends: CohortEmails::ManualOccasion.recent(params[:cohort_id], context: current_school_context))
      end

      def paused_at(cohort)
        return unless CohortEmailDispatchControl.table_exists?

        current_school_context.scope(CohortEmailDispatchControl).where(cohort_id: cohort.id).pick(:paused_at)
      end

      def require_schedule_access!
        response.headers["Cache-Control"] = "private, no-store"
        CohortEmails::Gate.require_active_school!(current_school_context)
        action_name == "show" ? require_staff! : require_admin!
      end

      def require_storage!
        return if [ CohortEmailScheduleRevision, CohortEmailConfiguration, CohortEmailTemplateVersion,
          CohortEmailRoleAssignment ].all?(&:table_exists?) &&
          SchoolSetting.column_names.include?("cohort_email_activation_version") &&
          SchoolMembership.column_names.include?("optional_cohort_email_enabled") &&
          (action_name != "confirm_manual" || CohortEmailOccurrence.table_exists?) &&
          # Approval reconciles send history, so it waits until that storage exists.
          (%w[approve adopt_template].exclude?(action_name) ||
            [ CohortEmailOccurrence, CohortEmailRecipientDelivery ].all?(&:table_exists?))

        render json: { error: "The email timeline is unavailable", code: "school_settings_unavailable" },
          status: :service_unavailable
      end

      def approver
        CohortEmails::ScheduleApprover.new(params[:cohort_id], actor: current_user, context: current_school_context)
      end
    end
  end
end
