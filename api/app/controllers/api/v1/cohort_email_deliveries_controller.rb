module Api
  module V1
    class CohortEmailDeliveriesController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      include CohortSchoolBoundary
      before_action :require_admin!

      rescue_from ActiveRecord::RecordNotFound do
        render json: { error: "Cohort not found" }, status: :not_found
      end

      rescue_from CohortEmails::AttentionResolution::Conflict do |error|
        render json: { error: error.message }, status: :conflict
      end

      rescue_from ArgumentError, ActiveRecord::RecordInvalid do |error|
        render json: { error: error.message }, status: :unprocessable_entity
      end

      rescue_from CohortEmails::SendLogQuery::InvalidPage do |error|
        render json: { error: error.message }, status: :bad_request
      end

      def index
        cohort = history_cohort!
        unless CohortEmailRecipientDelivery.table_exists? && CohortEmailOccurrence.table_exists?
          return render json: { error: "Cohort email history is unavailable" }, status: :service_unavailable
        end

        render json: CohortEmails::SendLogQuery.new(cohort, limit: params[:limit], cursor: params[:cursor]).call
      end

      def attention_items
        cohort = history_cohort!
        return attention_unavailable unless [ CohortEmailAttentionItem, CohortEmailDispatchControl, CohortEmailOccurrence, CohortEmailRecipientDelivery ].all?(&:table_exists?)

        school = School.find(cohort.school_id)
        actionable = enabled?(cohort, school:)
        scope = CohortEmails::AttentionManager.visible_scope(cohort).includes(:occurrence, recipient_delivery: :recipient_user)
        items = (scope.open.order(id: :asc) + scope.where(resolved_at: 7.days.ago..).order(resolved_at: :desc, id: :desc).limit(25))
        paused_at = CohortEmailDispatchControl.find_by(school_id: cohort.school_id, cohort_id: cohort.id)&.paused_at
        school_time_zone = SchoolContext.enabled? ? school.time_zone : LearningCalendar.time_zone(school_id: nil)
        render json: { actionable:, paused_at:, school_time_zone:, items: items.map { |item| CohortEmails::AttentionResolution.payload(item, actionable:) } }
      end

      def resolve_attention
        cohort = history_cohort!
        return attention_unavailable unless [ CohortEmailAttentionItem, CohortEmailDispatchControl, CohortEmailOccurrence, CohortEmailRecipientDelivery ].all?(&:table_exists?)

        item = with_school_admin_write do |school|
          setting = SchoolSetting.for_context(current_school_context)
          setting&.lock!("FOR SHARE")
          CohortEmails::AttentionResolution.call(cohort:, school:, setting:, item_id: params[:id], actor: current_user,
            outcome: params[:resolution_code], reviewed_outcome: params[:outcome_version],
            reconciled: params[:reconciled_prior_outcome], acknowledge: params[:acknowledge_duplicate_risk])
        end
        render json: CohortEmails::AttentionResolution.payload(item, actionable: true)
      end

      private

      def attention_unavailable
        render json: { error: "Cohort email review is unavailable" }, status: :service_unavailable
      end

      def enabled?(cohort, school: School.find(cohort.school_id))
        !cohort.archived? && CohortEmails::Gate.new(school, current_school_setting).enabled?
      end

      def history_cohort!
        response.headers["Cache-Control"] = "private, no-store"
        context = current_school_context
        CohortEmails::Gate.require_active_school!(context)
        setting = current_school_setting
        unless setting && (setting.features["cohort_emails"] == true ||
            (setting.has_attribute?(:cohort_email_activation_version) && setting.cohort_email_activation_version.positive?))
          raise SchoolContext::Denied.new("Cohort email history is unavailable", code: "cohort_email_unavailable")
        end

        Cohort.where(school_id: context.school_id).find(params[:cohort_id])
      end
    end
  end
end
