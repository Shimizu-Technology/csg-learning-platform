module Api
  module V1
    # Reminders sent to one learner (W9.3), for the staff student workspace.
    class LearnerNudgesController < ApplicationController
      self.school_access = :required
      include GradingSupportSchoolBoundary

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      LIMIT = 100

      rescue_from ActiveRecord::RecordNotFound do
        render json: { error: "Not found" }, status: :not_found
      end

      def index
        raise ActiveRecord::RecordNotFound unless current_school_staff?

        enrollment = school_enrollments.where(cohort_id: school_staff_scope.visible_cohorts.select(:id)).includes(:cohort, :user).find(params[:enrollment_id])
        nudges = school_learner_nudges.where(enrollment_id: enrollment.id).order(created_at: :desc, id: :desc).limit(LIMIT).to_a
        notifications = Notification.where(notifiable_type: "LearnerNudge", notifiable_id: nudges.map(&:id), user_id: enrollment.user_id).index_by(&:notifiable_id)
        no_store_scoped_staff_response!
        render json: {
          enabled: LearnerNudges.enabled_for?(enrollment.cohort, school: scoped_school_features),
          learner_opted_out: !enrollment.user.learner_nudges_enabled?,
          nudges: nudges.map { |nudge| nudge.staff_json(notifications[nudge.id]) }
        }
      end
    end
  end
end
