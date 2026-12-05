module Api
  module V1
    class CohortSetupChecklistsController < ApplicationController
      include CohortSchoolBoundary
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_staff!
      before_action :require_admin!, only: :update
      before_action :require_rollout!
      before_action :set_cohort
      before_action :authorize_setup!
      after_action -> { response.headers["Cache-Control"] = "no-store" }

      rescue_from AuthoringCloneService::Invalid, ActiveRecord::RecordInvalid do |error|
        render json: { errors: [ error.message ] }, status: :unprocessable_entity
      end

      def show
        render json: projection.call
      end

      def update
        with_school_admin_write do
          # Reload under the lock shared by the school feature settings writer.
          current_school_setting&.lock!("FOR NO KEY UPDATE")
          # Account deletion takes the user lock before any cohort locks.
          User.lock("FOR NO KEY UPDATE").find(current_user.id)
          @cohort.lock!("FOR NO KEY UPDATE")
          require_available!
          context = current_school_context
          unless ClassTemplateCohortSetup.eligible_staff(context).admin.exists?(id: context.membership_id, user_id: current_user.id)
            raise SchoolContext::Denied
          end

          dates = params[:dates]
          projection.update_dates!(dates.is_a?(ActionController::Parameters) ? dates.to_unsafe_h : nil)
        end
        render json: projection.call
      end

      private

      def require_rollout!
        raise ActiveRecord::RecordNotFound unless current_school_context && school_features["class_templates"]
      end

      def set_cohort
        @cohort = current_school_context.cohorts.find(params[:cohort_id])
      end

      def authorize_setup!
        require_available!
        return unless require_cohort_access!(@cohort, teacher: true)
        return if ClassTemplateCohortSetup.eligible_staff(current_school_context).exists?(user_id: current_user.id)

        render_forbidden("Cannot access this cohort setup")
      end

      def require_available!
        return if CohortSetupChecklist.available?(@cohort, context: current_school_context, school_features: school_features)

        raise ActiveRecord::RecordNotFound
      end

      def projection
        CohortSetupChecklist.new(@cohort, context: current_school_context, school_features: school_features,
          school_setting: current_school_setting)
      end

      def school_features
        FeatureSwitches.for_setting(current_school_setting)
      end
    end
  end
end
