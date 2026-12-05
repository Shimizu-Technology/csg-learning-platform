module Api
  module V1
    class CohortEmailDeliveriesController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_admin!

      rescue_from ActiveRecord::RecordNotFound do
        render json: { error: "Cohort not found" }, status: :not_found
      end

      rescue_from CohortEmails::SendLogQuery::InvalidPage do |error|
        render json: { error: error.message }, status: :bad_request
      end

      def index
        response.headers["Cache-Control"] = "private, no-store"
        context = current_school_context
        CohortEmails::Gate.require_active_school!(context)
        setting = current_school_setting
        unless setting && (setting.features["cohort_emails"] == true ||
            (setting.has_attribute?(:cohort_email_activation_version) && setting.cohort_email_activation_version.positive?))
          raise SchoolContext::Denied.new("Cohort email history is unavailable", code: "cohort_email_unavailable")
        end

        cohort = Cohort.where(school_id: context.school_id).find(params[:cohort_id])
        unless CohortEmailRecipientDelivery.table_exists? && CohortEmailOccurrence.table_exists?
          return render json: { error: "Cohort email history is unavailable" }, status: :service_unavailable
        end

        render json: CohortEmails::SendLogQuery.new(cohort, limit: params[:limit], cursor: params[:cursor]).call
      end
    end
  end
end
