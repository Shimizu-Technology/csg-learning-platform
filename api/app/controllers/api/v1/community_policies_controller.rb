module Api
  module V1
    class CommunityPoliciesController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits

      def show
        render json: { community_policy: CommunityPolicy.as_json(current_user, context: current_school_context) }
      end

      def accept
        expected_version = CommunityPolicy.version_for(current_school_context)
        unless params[:accepted] == true && params[:version] == expected_version
          render json: { error: "Accept the current community terms to continue" }, status: :unprocessable_entity
          return
        end

        CommunityPolicy.accept!(current_user, version: params[:version], context: current_school_context)
        render json: { community_policy: CommunityPolicy.as_json(current_user, context: current_school_context) }
      end
    end
  end
end
