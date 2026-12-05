module Api
  module V1
    class LearningSkipDatesController < ApplicationController
      include CohortSchoolBoundary

      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_admin!
      before_action :require_activated_school!

      # GET /api/v1/learning_skip_dates
      def index
        render json: batch_service.index(cohort_id: params[:cohort_id])
      rescue LearningSkipDateBatchService::Error => e
        render_service_error(e)
      end

      # POST /api/v1/learning_skip_dates/preview
      def preview
        render json: batch_service.preview(
          cohort_id: params[:cohort_id],
          add: addition_params,
          remove_ids: params[:remove_ids]
        )
      rescue LearningSkipDateBatchService::Error => e
        render_service_error(e)
      end

      # PATCH /api/v1/learning_skip_dates
      def update
        result = batch_service.apply!(
          cohort_id: params[:cohort_id],
          add: addition_params,
          remove_ids: params[:remove_ids],
          fingerprint: params[:fingerprint],
          cutoff_date: params[:cutoff_date],
          confirm_conflicts: ActiveModel::Type::Boolean.new.cast(params[:confirm_conflicts]) == true,
          confirm_shortening: ActiveModel::Type::Boolean.new.cast(params[:confirm_shortening]) == true,
          actor: current_user
        ) { |&attempt| with_school_admin_write(&attempt) }
        render json: result
      rescue LearningSkipDateBatchService::StalePreviewError => e
        render json: { error: e.message, code: e.code, preview: e.preview }.compact, status: :conflict
      rescue LearningSkipDateBatchService::Error => e
        render_service_error(e)
      rescue ActiveRecord::RecordNotUnique
        render json: {
          error: "Skip dates changed concurrently. Reload and try again.",
          code: "stale_preview"
        }, status: :conflict
      end

      private

      def addition_params
        if request.media_type == "application/json" && request.raw_post.present?
          body = ActiveSupport::JSON.decode(request.raw_post)
          # Rails strips null array entries. Validate the original JSON batch.
          return body["add"] if body.is_a?(Hash) && body.key?("add")
        end

        params[:add]
      end

      def require_activated_school!
        return if current_school_context.present?

        render json: {
          error: "Learning skip dates require an activated school.",
          code: "feature_disabled",
          feature: "learning_skip_dates"
        }, status: :forbidden
      end

      def batch_service
        LearningSkipDateBatchService.new(context: current_school_context)
      end

      def render_service_error(error)
        render json: { error: error.message, code: error.code, **error.details }, status: error.status
      end
    end
  end
end
