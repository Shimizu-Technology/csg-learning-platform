module Api
  module V1
    class CourseCheckoutsController < ApplicationController
      include CohortSchoolBoundary
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_student!
      before_action -> { response.headers["Cache-Control"] = "no-store" }

      def index
        available = if CourseCheckout.enabled?
          cohort_scope.where(checkout_test_student_id: current_user.id, public_checkout_enabled: true).select(&:purchase_ready?).map(&:id)
        end
        purchases = owned_purchases.where(status: %w[pending expired]).or(owned_purchases.where(id: CoursePaymentEvent.unmatched.select(:course_purchase_id)))
          .includes(:cohort, :payment_attempts, :payment_events).map do |purchase|
          item = { id: purchase.id, cohort_id: purchase.cohort_id }
          state = purchase.unmatched_payment? ? "needs_help" : purchase.checkout_state
          item[:payment_state] = state if state.in?(%w[processing needs_help])
          item[:checkout_closed] = true unless purchase.cohort.checkout_open_to?(current_user)
          item
        end
        payload = { purchases: purchases }
        payload[:available_cohort_ids] = available if available.present?
        render json: payload
      end

      # Local records only: never query Stripe from the confirmation loop.
      def status
        purchases = owned_purchases.includes(:cohort, :payment_attempts, :payment_events)
        purchase = if params[:id].match?(/\A[1-9]\d*\z/)
          purchases.find_by(id: params[:id])
        else
          purchases.find_by(stripe_session_id: params[:id]) ||
            purchases.joins(:payment_attempts).find_by(course_payment_attempts: { stripe_session_id: params[:id] })
        end
        return render json: { error: "Purchase not found" }, status: :not_found unless purchase

        enrollments = current_user.enrollments.with_read_access
        enrollments = enrollments.merge(Enrollment.for_school(context: current_school_context)) if current_school_context
        enrollment = enrollments.find_by(cohort_id: purchase.cohort_id)
        state = case purchase.checkout_state
        when "paid" then enrollment ? "fulfilled" : (purchase.unmatched_payment? ? "needs_help" : "failed")
        when "refunded" then "refunded"
        when "failed", "expired", "disputed" then "failed"
        when "needs_attention" then "needs_help"
        when "setup_failed", "starting", "processing", "needs_help" then purchase.checkout_state
        else "pending"
        end
        default_name = purchase.cohort.guided? ? "Small-class course" : "Self-paced course"
        open = purchase.cohort.checkout_open_to?(current_user)
        retryable = open && !state.in?(%w[processing needs_help])
        can_resume = retryable && purchase.checkout_resumable?
        delayed_failure = purchase.status == "failed" && purchase.payment_attempts.any? && purchase.stripe_session_id.present?
        can_continue = retryable && (delayed_failure || purchase.status == "expired" || (purchase.status == "pending" && purchase.stripe_session_id.present?))
        # Past its expiry, a checkout for a course that no longer needs terms can
        # continue without them. Stripe is still checked first, and asks for them
        # if the old session turns out to be open. Accepted checkouts never ask
        # here: only Stripe knows whether they need a fresh acceptance.
        lapsed = purchase.status == "pending" && purchase.stripe_session_id.present? && purchase.checkout_expires_at&.past?
        needs_terms = if purchase.status.in?(%w[expired failed])
          purchase.cohort.purchase_terms_required? && can_continue
        else
          purchase.purchase_terms_required? && (can_continue || can_resume) && !purchase.purchase_terms_accepted? &&
            !(lapsed && !purchase.cohort.purchase_terms_required?)
        end
        terms = needs_terms ? purchase.cohort.current_purchase_terms : nil
        payload = {
          status: state,
          can_resume: can_resume,
          can_continue: can_continue,
          purchase_id: purchase.id,
          cohort: { id: purchase.cohort_id, name: purchase.cohort.public_title.presence || default_name, slug: purchase.cohort.public_slug, unlisted: purchase.cohort.unlisted?,
            **(purchase.cohort[:review_offer] ? purchase.cohort.course_review : {}) },
          enrollment_id: state == "fulfilled" ? enrollment.id : nil
        }
        payload[:bank_failed] = true if delayed_failure && state == "failed"
        payload[:checkout_closed] = true unless open
        payload[:purchase_terms] = terms if terms
        render json: payload
      end

      # Only an explicit click asks Stripe; profile loading remains local and batched.
      def receipt
        purchase = owned_purchases.find(params[:id])
        return render json: { error: receipt_unavailable_error }, status: :not_found unless purchase.status == "paid" && purchase.stripe_payment_intent_id.present?

        intent = CourseCheckout.client.v1.payment_intents.retrieve(purchase.stripe_payment_intent_id, { expand: [ "latest_charge" ] })
        url = intent.latest_charge&.receipt_url
        return render json: { error: receipt_unavailable_error }, status: :not_found unless url.present? && URI.parse(url).is_a?(URI::HTTPS)

        render json: { url: url }
      rescue URI::InvalidURIError
        render json: { error: receipt_unavailable_error }, status: :not_found
      rescue Stripe::StripeError
        render json: { error: "Receipt could not load. Try again or contact #{receipt_contact} for a copy." }, status: :service_unavailable
      end

      def create
        cohort = cohort_scope.find(params.require(:cohort_id))
        CourseCheckout.check_sales!(cohort, current_user)
        require_community_terms!
        return if performed?

        render json: {
          url: CourseCheckout.start!(
            user: current_user,
            cohort: cohort,
            purchase_terms_version: params[:purchase_terms_version],
            confirmed_adult: params[:confirmed_adult] == true
          )
        }
      rescue ActiveRecord::RecordNotFound
        render json: { error: "Course not found" }, status: :not_found
      rescue CourseCheckout::CohortFull => error
        render json: { error: error.message, code: "cohort_full" }, status: :conflict
      rescue CourseCheckout::PriceChanged => error
        render json: { error: error.message, code: "price_changed" }, status: :conflict
      rescue CourseCheckout::CheckoutAlreadyOpen => error
        render json: { error: error.message, code: "checkout_already_open" }, status: :conflict
      rescue CourseCheckout::PurchaseTermsRequired => error
        payload = { error: error.message, code: "purchase_terms_required" }
        terms = cohort&.current_purchase_terms
        payload[:purchase_terms] = terms if terms
        # The review shown beside the terms, so a refreshed page doesn't keep an old one.
        payload[:course_review] = cohort.course_review if terms
        render json: payload, status: :unprocessable_entity
      rescue CourseCheckout::Unavailable => error
        render json: { error: error.message }, status: :unprocessable_entity
      rescue Stripe::StripeError, CoursePaymentEvent::DeliveryFailed, ActiveRecord::ActiveRecordError => error
        Rails.logger.error("[CourseCheckout] stripe_error=#{error.class.name}")
        render json: { error: "Checkout is temporarily unavailable" }, status: :service_unavailable
      end

      private

      def owned_purchases
        purchases = current_user.course_purchases
        return purchases unless current_school_context

        school_id = current_school_context.school_id
        # Older purchases inherit their boundary from the cohort until backfill.
        purchases.where(cohort_id: current_school_context.cohorts.select(:id), school_id: [ nil, school_id ])
      end

      def receipt_contact
        brand = current_school_context ? current_school_brand : SchoolBrand.current
        "#{brand.name} at #{brand.support_email}"
      end

      def receipt_unavailable_error
        "Receipt unavailable. Contact #{receipt_contact} for a copy."
      end
    end
  end
end
