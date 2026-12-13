module Api
  module V1
    # One-off cohort email: a school admin previews, then confirms, an email to
    # a cohort outside the approved schedule. Instructors keep in-app Updates
    # and cannot send cohort email directly.
    class CohortEmailOneOffsController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      include CohortSchoolBoundary
      before_action :require_one_off_access!
      before_action :require_storage!

      rescue_from ActiveRecord::RecordNotFound do
        render json: { error: "Not found" }, status: :not_found
      end

      rescue_from CohortEmails::ScheduleApprover::Conflict do |error|
        status = error.is_a?(CohortEmails::ScheduleApprover::Unavailable) ? :unprocessable_entity : :conflict
        render json: { error: error.message, code: error.code }, status: status
      end

      def index
        render json: service.options
      end

      def preview
        render json: service.preview(draft_params)
      end

      def create
        result = service.confirm!(draft_params, client_request_id: params[:client_request_id],
          activation_version: params[:activation_version], preview_digest: params[:preview_digest])
        render json: result, status: result[:replayed] ? :ok : :created
      end

      def reconfirm
        render json: service.reconfirm!(params[:id], signer_role_key: params[:signer_role_key],
          activation_version: params[:activation_version], message_digest: params[:message_digest])
      end

      private

      def service
        CohortEmails::OneOffEmail.new(params[:cohort_id], actor: current_user, context: current_school_context)
      end

      def draft_params
        audience = params[:audience].respond_to?(:permit) ? params[:audience].permit(:students, :staff).to_h : nil
        { subject: params[:subject], body: params[:body], category: params[:category],
          signer_role_key: params[:signer_role_key], audience: }
      end

      def require_one_off_access!
        response.headers["Cache-Control"] = "private, no-store"
        CohortEmails::Gate.require_active_school!(current_school_context)
        require_admin!
      end

      def require_storage!
        return if [ CohortEmailOccurrence, CohortEmailRecipientDelivery, CohortEmailConfiguration, CohortEmailRoleAssignment ].all?(&:table_exists?) &&
          SchoolSetting.column_names.include?("cohort_email_activation_version")

        render json: { error: "One-off email is unavailable", code: "school_settings_unavailable" }, status: :service_unavailable
      end
    end
  end
end
