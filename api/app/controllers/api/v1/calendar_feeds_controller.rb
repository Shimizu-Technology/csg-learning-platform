module Api
  module V1
    class CalendarFeedsController < ApplicationController
      def show
        digest = request.env[CalendarFeedIngress::DIGEST_KEY]
        if digest && (body = PrivateCalendarRefresh.call(digest))
          render plain: body, content_type: "text/calendar; charset=utf-8"
        else
          render json: { error: "Not found" }, status: :not_found
        end
      end
    end
  end
end
