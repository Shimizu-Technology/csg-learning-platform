module Api
  module V1
    class CoursePaymentEventsController < ApplicationController
      include CohortSchoolBoundary
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_admin!

      rescue_from CoursePaymentReview::Stale do
        render json: { error: "Payment alerts changed. Reload Purchases and check again." }, status: :conflict
      end
      rescue_from CoursePaymentReview::Unconfirmed do |error|
        render json: { error: error.message }, status: :unprocessable_entity
      end
      rescue_from Stripe::StripeError do |error|
        Rails.logger.warn("[CoursePaymentReview] #{error.class.name}")
        render json: { error: "Stripe couldn’t confirm every payment. Try again or contact support." }, status: :service_unavailable
      end

      def check
        render json: review.check
      end

      def resolve
        result = review.resolve!(actor: current_user, revision: params[:revision], note: params[:note]) do
          with_school_admin_write { true }
        end
        render json: result
      end

      private

      def review
        school_ids = [ nil, current_school_context&.school_id || School::CSG_ID ]
        purchases = CoursePurchase.where(cohort: cohort_scope, school_id: school_ids)
        event = CoursePaymentEvent.where(course_purchase: purchases, school_id: school_ids).find(params[:id])
        CoursePaymentReview.new(event)
      end
    end
  end
end
