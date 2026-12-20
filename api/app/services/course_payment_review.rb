class CoursePaymentReview
  class Stale < StandardError; end
  class Unconfirmed < StandardError; end

  def initialize(event)
    @event = event
    @purchase = event.course_purchase
  end

  def check
    @purchase.with_lock { inspect_payments }
  end

  def resolve!(actor:, revision:, note:)
    raise Unconfirmed, "Add a note about what you checked." unless note.is_a?(String) && note.present?

    @purchase.with_lock do
      raise Stale unless revision.to_s == @purchase.payment_events.maximum(:id).to_s

      result = inspect_payments
      raise Unconfirmed, "A payment still needs attention. Check Stripe again." unless result[:can_resolve]

      yield if block_given?
      @event.update!(resolved_at: Time.current, resolved_by: actor, resolution_note: note.strip, stripe_states: @states)
      SchoolAuditLedger.record!(school_id: @purchase.school_id || @purchase.cohort.school_id || School.csg&.id,
        action: "course_payment.checked", subject_type: "CoursePaymentEvent", subject_id: @event.id,
        details: @event.attributes.slice("course_purchase_id", "resolved_at", "resolved_by_id", "resolution_note", "stripe_states"))
      { resolved: true, checkout_state: @purchase.reload.checkout_state }
    end
  end

  private

  def inspect_payments
    raise Stale unless @event.reload.reviewable?

    attempts = @purchase.payment_attempts.to_a
    records = [ @purchase, *attempts, *@purchase.payment_events ]
    sessions = records.filter_map(&:stripe_session_id).uniq
    payments = records.filter_map(&:stripe_payment_intent_id).uniq
    @states = []
    if attempts.any? { |a| !a.stripe_session_id && !a.stripe_payment_intent_id && !a.resolved? } ||
        (@purchase.status == "pending" && @purchase.checkout_attempt.present? && !@purchase.stripe_session_id)
      record(nil, false, "A checkout has no Stripe reference. Contact support.")
    end
    stripe = CourseCheckout.client.v1
    sessions.each do |id|
      session = stripe.checkout.sessions.retrieve(id)
      intent = session.payment_intent
      payments |= [ intent ] if intent
      expired = session.status == "expired" && session.payment_status == "unpaid" && !intent
      paid = session.status == "complete" && session.payment_status == "paid" && intent.present?
      safe = session.id == id && session.mode == "payment" && (expired || paid)
      description = if expired
        "Checkout expired without payment."
      elsif paid
        "Checkout completed with payment #{intent}."
      else
        "Checkout may still accept a payment. Wait and check again."
      end
      record(id, safe, description, status: session.status, payment_status: session.payment_status, payment_intent: intent)
    end
    payments.each do |id|
      intent = stripe.payment_intents.retrieve(id, { expand: [ "latest_charge" ] })
      charge = intent.latest_charge
      charge = nil if charge.is_a?(String)
      refunded = charge && charge.refunded && charge.amount_refunded == charge.amount && charge.amount.to_i.positive?
      grants = intent.status == "succeeded" && charge && charge.disputed == false && !charge.refunded &&
        @purchase.status == "paid" && !@purchase.fulfillment_needs_attention? &&
        @purchase.stripe_payment_intent_id == id && @purchase.live_access? &&
        intent.currency == "usd" && intent.amount == @purchase.price_cents
      description = if refunded
        "Fully refunded."
      elsif grants
        "Paid. The buyer has course access."
      else
        "Payment needs attention. Check its status and the buyer’s access."
      end
      record(id, intent.id == id && (refunded || grants), description, status: intent.status,
        amount: intent.amount, currency: intent.currency, refunded: charge&.amount_refunded, disputed: charge&.disputed)
    end
    record(nil, false, "No Stripe reference found. Contact support.") if @states.empty?
    { revision: @purchase.payment_events.maximum(:id), can_resolve: @states.all? { |state| state[:safe] },
      findings: @states.pluck(:finding) }
  end

  def record(id, safe, description, **fields)
    @states << fields.merge(id: id, safe: !!safe, finding: [ id, description ].compact.join(" · "))
  end
end
