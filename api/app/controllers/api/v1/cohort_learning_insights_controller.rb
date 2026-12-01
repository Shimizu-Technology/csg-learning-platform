module Api
  module V1
    class CohortLearningInsightsController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_staff!

      def show
        cohort = (current_school_context ? current_school_context.cohorts : Cohort).includes(:curriculum).find(params[:cohort_id])
        return unless require_cohort_access!(cohort, teacher: true)
        if params[:user_id].present? && !cohort.enrollments.exists?(user_id: params[:user_id])
          render json: { error: "Student is not enrolled in this cohort" }, status: :not_found
          return
        end

        render json: {
          learning_insights: LearningInsightsProjection.new(cohort: cohort, user_id: params[:user_id]).call
        }
      end
    end
  end
end
