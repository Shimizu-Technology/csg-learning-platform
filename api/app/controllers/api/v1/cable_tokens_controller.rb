module Api
  module V1
    class CableTokensController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits

      # POST /api/v1/cable_token
      def create
        token = CableToken.issue_for(current_user, context: current_school_context)

        render json: {
          token: token,
          expires_in: CableToken::EXPIRES_IN.to_i
        }
      end
    end
  end
end
