module Api
  module V1
    module StudyHelper
      # A learner accepts the hint helper's disclosure, once per version.
      class DisclosureAcksController < ApplicationController
        self.school_access = :required

        before_action :authenticate_user!
        include AuthenticatedRateLimits
        include AiFoundationBoundary
        include LearnerPanel
        before_action :require_active_school_context!
        before_action :require_learner!

        # POST /api/v1/study_helper/disclosure_acks { version }
        def create
          unless params[:version] == ::StudyHelper::Disclosure::VERSION
            return render json: {
              error: "The hint helper's notice changed. Read it again before you accept.", code: "disclosure_changed",
              disclosure: ::StudyHelper::Disclosure.as_json(acknowledged: false)
            }, status: :conflict
          end

          StudyHelperDisclosureAck.acknowledge!(school_id: current_school_context.school_id, user_id: current_user.id)
          render json: { disclosure: ::StudyHelper::Disclosure.as_json(acknowledged: true) }
        end
      end
    end
  end
end
