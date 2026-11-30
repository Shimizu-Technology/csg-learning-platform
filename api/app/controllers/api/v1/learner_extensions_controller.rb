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
          unless removing
            permitted = params.permit(:scope, :lesson_id, :module_id, :week_number, :submissions_close_at, :reason)
            resolve_scoped_extension_targets!(permitted) if current_school_context
            extension.assign_attributes(permitted)
          end
          extension.reason = params[:reason] if removing
          extension.record_change!(actor: current_user, removing: removing)
        end
        render json: payload
      rescue ActiveRecord::RecordInvalid => error
        render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
      end

      def resolve_scoped_extension_targets!(permitted)
        if permitted[:lesson_id].present?
          assigned = AssignedLearningContent.new(@enrollment)
          assigned_lesson_ids = assigned.modules.flat_map { |mod| assigned.lessons_for(mod).map(&:id) }
          lesson = school_lessons.where(curriculum_id: @enrollment.curriculum_id, id: assigned_lesson_ids).find_by(id: permitted[:lesson_id])
          raise ActiveRecord::RecordNotFound unless lesson
        end
        if permitted[:module_id].present?
          assigned_module_ids = @enrollment.module_assignments
            .where(school_id: @enrollment.school_id, curriculum_id: @enrollment.curriculum_id)
            .select(:module_id)
          mod = school_modules.where(curriculum_id: @enrollment.curriculum_id, id: assigned_module_ids).find_by(id: permitted[:module_id])
          raise ActiveRecord::RecordNotFound unless mod
        end
      end

      def payload
        { personal_pace: @enrollment.cohort.personal_pace?, extensions: extension_scope.includes(:granted_by).order(:id).map(&:staff_json) }
      end
    end
  end
end
