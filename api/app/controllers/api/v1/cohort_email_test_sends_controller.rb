module Api
  module V1
    class CohortEmailTestSendsController < ApplicationController
      self.school_access = :required

      before_action :private_response!
      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_test_access!
      before_action :require_eligible_user!
      before_action :load_cohort!
      before_action :require_storage!
      before_action :load_verified_address!

      rescue_from ActiveRecord::RecordNotFound do
        render json: { error: "Cohort not found" }, status: :not_found
      end

      rescue_from CohortEmails::Preview::Unavailable do |error|
        render json: { error: error.message, code: error.code, field: error.field }.compact, status: :unprocessable_entity
      end

      rescue_from CohortEmails::TestDelivery::Failed do
        render json: { error: "The email provider could not confirm your test. Check your inbox before trying again.",
          code: "test_delivery_failed" }, status: :service_unavailable
      end

      def show
        render json: test_status
      end

      def create
        if SchoolMailDelivery.suppressed?(@school.id, @address)
          return render json: { error: "Email delivery to your address is suppressed.", code: "test_email_suppressed" }, status: :unprocessable_entity
        end

        rendered = CohortEmails::Preview.new(@cohort, school: @school, context: current_school_context, setting: @setting,
          template_key: params[:template_key], entry_key: params[:entry_key]).synthetic
        unless CohortEmails::TestDelivery.configured?
          return render json: { error: "Test email delivery is unavailable.", code: "test_delivery_unavailable" }, status: :service_unavailable
        end

        # Data deletion writes take the same user lock. Check again under it
        # before counting an attempt, with no provider I/O inside the lock.
        current_user.with_lock("FOR NO KEY UPDATE") do
          require_eligible_user!
          next if performed?
          next not_eligible! unless @address.casecmp?(current_user.email)

          refusal = quota.reserve
          if refusal
            response.set_header("Retry-After", refusal.fetch(:retry_after).to_s)
            render json: { error: "Test email limit reached. Try again after your quota resets.",
              code: "test_quota_exhausted", retry_after: refusal.fetch(:retry_after) }, status: :too_many_requests
          end
        end
        return if performed?

        case SendBudget.consume_test_email(@school)
        when :held
          return render json: { error: "Email sending is paused for this school.", code: "school_send_held" }, status: :unprocessable_entity
        when :exhausted
          return render json: { error: "This school has used its daily email budget.", code: "school_email_budget_exhausted" }, status: :unprocessable_entity
        end

        CohortEmails::TestDelivery.call(to: @address, from: SchoolBranding.for_school(@school).email_sender,
          reply_to: @setting.cohort_email_reply_to, preview: rendered)
        render json: test_status
      end

      private

      def private_response!
        response.set_header("Cache-Control", "private, no-store")
      end

      def require_test_access!
        CohortEmails::Gate.require_active_school!(current_school_context)
        require_admin!
        return if performed?

        @school = School.find(current_school_context.school_id)
        @setting = current_school_setting
        return if CohortEmails::Gate.new(@school, @setting).enabled?

        raise SchoolContext::Denied.new("Cohort email is off or unavailable", code: "cohort_email_unavailable")
      end

      def require_eligible_user!
        return unless DataDeletionRequest.excluding_from_grade_exports.exists?(user_id: current_user.id)

        not_eligible!
      end

      def not_eligible!
        render json: { error: "Not eligible for email", code: "not_eligible_for_email" }, status: :unprocessable_entity
      end

      def load_cohort!
        @cohort = current_school_context.cohorts.find(params[:cohort_id])
      end

      def require_storage!
        return if [ CohortEmailConfiguration, CohortEmailTemplateVersion, CohortEmailRoleAssignment ].all?(&:table_exists?) &&
          SchoolSetting.column_names.include?("cohort_email_defaults")

        render json: { error: "Cohort email testing is unavailable", code: "school_settings_unavailable" }, status: :service_unavailable
      end

      def load_verified_address!
        identity = @current_clerk_identity || current_user.clerk_identities.find_by(issuer: @current_clerk_issuer)
        profile = ClerkUserProfileService.new.fetch(issuer: identity.issuer, clerk_user_id: identity.clerk_user_id) if identity
        address = profile&.fetch(:email, nil)
        if profile&.dig(:email_verified) && SchoolSetting.valid_cohort_email_address?(address) && address.casecmp?(current_user.email)
          @address = address
        else
          render json: { error: "Verify your account’s primary email address to send a test.", code: "test_email_unverified" }, status: :unprocessable_entity
        end
      end

      def quota
        @quota ||= CohortEmails::TestSendQuota.new(school_id: @school.id, user_id: current_user.id)
      end

      def test_status
        { recipient_email: @address, **quota.status }
      end
    end
  end
end
