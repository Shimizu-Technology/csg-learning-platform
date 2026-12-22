module Api
  module V1
    class CourseCheckoutWebhooksController < ApplicationController
      # Stripe retries any non-2xx response with exponential backoff for up to
      # 72 hours. Return 503 during maintenance (after signature verification)
      # so no fulfillment writes run mid-window and no events are dropped.
      self.maintenance_webhook = true

      def create
        return head :not_found unless CourseCheckout.webhook_ready?

        event = Stripe::Webhook.construct_event(request.raw_post, request.headers["Stripe-Signature"], ENV.fetch("STRIPE_WEBHOOK_SECRET"))
        if MaintenanceMode.enabled?
          Rails.logger.info("[MaintenanceMode] stripe_webhook_deferred event_type=#{event.type} status=503")
          return render_maintenance_mode
        end
        if event.type.start_with?("charge.") && (event[:account].present? || event[:context].present?)
          return head :ok
        end
        if %w[checkout.session.completed checkout.session.async_payment_succeeded].include?(event.type)
          CoursePurchaseFulfillment.fulfill!(event.data.object, event: event)
        elsif event.type == "checkout.session.async_payment_failed"
          CoursePurchaseFulfillment.payment_failed!(event.data.object, event: event)
        elsif event.type == "checkout.session.expired"
          CoursePurchaseFulfillment.expired!(event.data.object, event: event)
        elsif event.type == "charge.refunded"
          charge = event.data.object
          if charge.amount_refunded >= charge.amount
            CoursePurchaseFulfillment.revoke!(payment_intent_id: charge.payment_intent, status: "refunded", event: event)
          end
        elsif event.type.in?(%w[charge.dispute.created charge.dispute.closed])
          CoursePurchaseFulfillment.revoke!(payment_intent_id: event.data.object.payment_intent, status: "disputed", event: event)
        end
        head :ok
      rescue JSON::ParserError, Stripe::SignatureVerificationError
        head :bad_request
      rescue CoursePaymentEvent::DeliveryFailed, Stripe::StripeError, ActiveRecord::ActiveRecordError => error
        Rails.logger.error("[CourseCheckoutWebhook] #{error.class.name}")
        head :service_unavailable
      end
    end
  end
end
