module Api
  module V1
    class SearchController < ApplicationController
      # RecordSearch starts every group from the selected school's rows.
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits

      def index
        response.headers["Cache-Control"] = "private, no-store"
        render json: RecordSearch.new(viewer: current_user, query: params[:q]).call
      end
    end
  end
end
