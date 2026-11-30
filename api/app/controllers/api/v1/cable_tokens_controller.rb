module Api
  module V1
    class CableTokensController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits

      # POST /api/v1/cable_token
      def create
        token = if SchoolContext.enabled?
          issued = CableToken.issue_for(current_user, context: current_school_context)
          CableConnectionReset.switch_school(current_user, school_id: current_school_context.school_id)
          issued
        else
          CableToken.issue_for(current_user)
        end

        render json: {
          token: token,
          expires_in: CableToken::EXPIRES_IN.to_i
        }
      end
    end
  end
end
