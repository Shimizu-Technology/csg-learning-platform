module Api
  module V1
    class CalendarSubscriptionsController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits

      rescue_from CalendarSubscriptionManagement::Unavailable do
        render json: { error: "Calendar subscription unavailable" }, status: :not_found
      end

      rescue_from CalendarSubscriptionManagement::StaleGeneration do
        render json: { error: "Calendar subscription changed" }, status: :conflict
      end

      def show
        render json: subscription.status
      end

      def create
        render json: subscription.issue(generation: params[:generation]), status: :created
      end

      def rotate
        render json: subscription.rotate(generation: params[:generation]), status: :created
      end

      def destroy
        render json: subscription.revoke(generation: params[:generation])
      end

      private

      def subscription
        CalendarSubscriptionManagement.new(user: current_user, school_id: current_school_context&.school_id,
          cohort_id: request.path_parameters[:cohort_id]&.to_i)
      end
    end
  end
end
