module Api
  module V1
    class CohortEmailPreviewsController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_preview_access!
      before_action :load_cohort!
      before_action :require_storage!

      rescue_from ActiveRecord::RecordNotFound do
        render json: { error: "Cohort not found" }, status: :not_found
      end

      rescue_from CohortEmails::Preview::Unavailable do |error|
        render json: { error: error.message, code: error.code, field: error.field }.compact, status: :unprocessable_entity
      end

      def index
        eligible = preview.eligible_recipients(recipients.each)
        render json: { recipients: eligible.map { |recipient| recipient_option(recipient) } }
      end

      def create
        renderer = preview
        recipient = recipients.find(params[:recipient_user_id])
        result = renderer.call(recipient) if recipient
        return render json: result if result

        render json: { error: "Not eligible for email", code: "not_eligible_for_email" }, status: :not_found
      end

      private

      def require_preview_access!
        response.headers["Cache-Control"] = "private, no-store"
        CohortEmails::Gate.require_active_school!(current_school_context)
        require_staff!
        return if performed?

        @school = School.find(current_school_context.school_id)
        @setting = current_school_setting
        return if CohortEmails::Gate.new(@school, @setting).enabled?

        raise SchoolContext::Denied.new("Cohort email is off or unavailable", code: "cohort_email_unavailable")
      end

      def load_cohort!
        scope = StaffCohortScope.new(current_user, context: current_school_context)
        @cohort = scope.visible_cohorts.find(params[:cohort_id])
      end

      def require_storage!
        return if [ CohortEmailConfiguration, CohortEmailTemplateVersion, CohortEmailRoleAssignment ].all?(&:table_exists?) &&
          SchoolSetting.column_names.include?("cohort_email_defaults")

        render json: { error: "Cohort email preview is unavailable", code: "school_settings_unavailable" }, status: :service_unavailable
      end

      def recipients
        CohortEmails::PreviewRecipients.new(@cohort, context: current_school_context, now: preview_time)
      end

      def preview
        CohortEmails::Preview.new(@cohort, school: @school, context: current_school_context, setting: @setting,
          template_key: params[:template_key], entry_key: params[:entry_key], now: preview_time)
      end

      def preview_time = @preview_time ||= Time.current

      def recipient_option(recipient)
        user = recipient.enrollment.user
        { user_id: user.id, name: user.full_name, pending: recipient.pending }
      end
    end
  end
end
