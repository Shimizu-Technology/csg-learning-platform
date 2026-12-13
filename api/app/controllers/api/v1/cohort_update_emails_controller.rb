module Api
  module V1
    # "Also email" on a cohort Update: the composer reads the admin's signer
    # choices and previews the email before the Update's own save confirms it
    # (CohortEmails::UpdateEmail). Both write nothing. Instructors keep
    # ordinary in-app Updates and cannot email a cohort.
    class CohortUpdateEmailsController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      include CohortSchoolBoundary
      before_action :require_update_email_access!
      before_action :require_storage!

      rescue_from ActiveRecord::RecordNotFound do
        render json: { error: "Not found" }, status: :not_found
      end

      rescue_from CohortEmails::ScheduleApprover::Conflict do |error|
        status = error.is_a?(CohortEmails::ScheduleApprover::Unavailable) ? :unprocessable_entity : :conflict
        render json: { error: error.message, code: error.code }, status: status
      end

      def show
        render json: service.options(params[:cohort_id])
      end

      def preview
        render json: service.preview(params[:cohort_id], { title: params[:title], body: params[:body],
          category: params[:category], signer_role_key: params[:signer_role_key], send_time: params[:send_time],
          scheduled_for: params[:scheduled_for] })
      end

      private

      def service
        CohortEmails::UpdateEmail.new(context: current_school_context, actor: current_user)
      end

      def require_update_email_access!
        response.headers["Cache-Control"] = "private, no-store"
        CohortEmails::Gate.require_active_school!(current_school_context)
        require_admin!
      end

      def require_storage!
        return if [ CohortEmailOccurrence, CohortEmailRecipientDelivery, CohortEmailConfiguration, CohortEmailRoleAssignment ].all?(&:table_exists?) &&
          SchoolSetting.column_names.include?("cohort_email_activation_version") && Announcement.column_names.include?("cohort_email_options")

        render json: { error: "Update email is unavailable", code: "school_settings_unavailable" }, status: :service_unavailable
      end
    end
  end
end
