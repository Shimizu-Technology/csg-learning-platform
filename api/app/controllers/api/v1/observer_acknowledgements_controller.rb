module Api
  module V1
    class ObserverAcknowledgementsController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_observer!

      def show
        render json: { observer_acknowledgement: ObserverAcknowledgement.status_for(current_school_context) }
      end

      def accept
        unless params[:accepted] == true && params[:version] == ObserverAcknowledgement::VERSION
          return render json: { error: "Review and accept the current student records acknowledgement to continue",
            code: "observer_acknowledgement_version_mismatch" }, status: :unprocessable_entity
        end

        ObserverAcknowledgement.accept_current!(current_school_context)
        show
      end

      private

      def require_observer!
        return if current_school_observer?

        render json: { error: "Not found" }, status: :not_found
      end
    end
  end
end
