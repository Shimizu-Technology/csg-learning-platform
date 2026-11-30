module Api
  module V1
    class LearnerExtensionsController < ApplicationController
      self.school_access = :required
      include GradingSupportSchoolBoundary

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :set_enrollment
      rescue_from ActiveRecord::RecordNotFound do
        render json: { error: "Not found" }, status: :not_found
      end

      def index
        no_store_scoped_staff_response!
        render json: payload
      end

      def create
        change(@enrollment.learner_extensions.new)
      end

      def update
        change(extension_scope.find(params[:id]))
      end

      def destroy
        change(extension_scope.find(params[:id]), removing: true)
      end

      private

      def set_enrollment
        raise ActiveRecord::RecordNotFound unless current_school_staff?

        @enrollment = school_enrollments.where(cohort_id: school_staff_scope.visible_cohorts.select(:id)).find(params[:enrollment_id])
      end

      def extension_scope
        scope = @enrollment.learner_extensions
        current_school_context ? current_school_context.scope(scope) : scope
      end

      def change(extension, removing: false)
        return render json: { errors: [ "A reason is required for every change" ] }, status: :unprocessable_entity unless params[:reason].is_a?(String) && params[:reason].present?

        if !removing && params.key?(:submissions_close_at)
          raw = params[:submissions_close_at]
          unless raw.is_a?(String) && raw.match?(/(?:Z|[+-]\d{2}:\d{2})\z/) && (DateTime.iso8601(raw) rescue nil)
            return render json: { errors: [ "Deadline must be an ISO timestamp with a UTC offset" ] }, status: :unprocessable_entity
          end
        end
        @enrollment.with_lock do
          extension.lock! if extension.persisted?
          raise ActiveRecord::RecordNotFound if extension.removed_at
          extension.assign_attributes(params.permit(:scope, :lesson_id, :module_id, :week_number, :submissions_close_at, :reason)) unless removing
          extension.reason = params[:reason] if removing
          extension.record_change!(actor: current_user, removing: removing)
        end
        render json: payload
      rescue ActiveRecord::RecordInvalid => error
        render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
      end

      def payload
        { personal_pace: @enrollment.cohort.personal_pace?, extensions: extension_scope.includes(:granted_by).order(:id).map(&:staff_json) }
      end
    end
  end
end
