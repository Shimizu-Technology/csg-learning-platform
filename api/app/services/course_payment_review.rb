class CoursePaymentReview
  class Stale < StandardError; end
  class Unconfirmed < StandardError; end

  def initialize(event)
    @event = event
    @purchase = event.course_purchase
  end

  def check
    @purchase.reload
    inspect_payments
  end

  def resolve!(actor:, revision:, note:)
    raise Unconfirmed, "Add a note about what you checked." unless note.is_a?(String) && note.present?

    @purchase.with_lock do
      raise Stale unless revision.to_s == @purchase.payment_events.maximum(:id).to_s

      result = inspect_payments
      raise Unconfirmed, "A payment still needs attention. Check Stripe again." unless result[:can_resolve]

      yield if block_given?
      record_refunds!
      @failed.each { |attempt| attempt.finish!("failed") }
      @expired.each { |attempt| attempt.finish!("expired") }
      @event.update!(resolved_at: Time.current, resolved_by: actor, resolution_note: note.strip, stripe_states: @states)
      SchoolAuditLedger.record!(school_id: @purchase.school_id || @purchase.cohort.school_id || School.csg&.id,
        action: "course_payment.checked", subject_type: "CoursePaymentEvent", subject_id: @event.id,
        details: @event.attributes.slice("course_purchase_id", "resolved_at", "resolved_by_id", "resolution_note", "stripe_states"))
      { resolved: true, checkout_state: @purchase.reload.checkout_state, resolved_at: @event.resolved_at.iso8601,
        refunded_attempts: @refunds.transform_values(&:reference), failed_attempts: @failed.map(&:reference) }
    end
  end

  private

  def inspect_payments
    raise Stale unless @event.reload.reviewable?

    attempts = @purchase.payment_attempts.to_a
    @states = []
    @failed = []
    @expired = []
    missing = find_missing_sessions(attempts)
    records = [ @purchase, *attempts, *@purchase.payment_events ]
    sessions = records.filter_map(&:stripe_session_id).uniq
    payments = records.filter_map(&:stripe_payment_intent_id).uniq
    if missing.any? || (@purchase.status == "pending" && @purchase.checkout_attempt.present? && !@purchase.stripe_session_id &&
        attempts.none? { |a| a.current? && a.seat_deadline })
      record(nil, false, "A checkout has no Stripe reference. Contact support.")
    end
    @refunds = {}
    @sessions = {}
    @attempts = attempts
    stripe = CourseCheckout.client.v1
    sessions.each do |id|
      session = stripe.checkout.sessions.retrieve(id)
      intent = session.payment_intent
      if session.id != id || session.mode != "payment"
        record(id, false, "Checkout details do not match. Contact support with this ID.")
        next
      end
      @sessions[intent] = session if intent
      safe, message = session_result(session)
      if session.status == "expired" && session.payment_status == "unpaid"
        @expired.concat(attempts.select { |a| a.stripe_session_id == id && a.stripe_session_id_changed? })
      end
      record(id, safe, message, status: session.status, payment_status: session.payment_status, payment_intent: intent)
    end
    (payments | @sessions.keys).each do |id|
      intent = stripe.payment_intents.retrieve(id, { expand: [ "latest_charge" ] })
      charge = intent.latest_charge unless intent.latest_charge.is_a?(String)
      safe, message = payment_result(id, intent, charge)
      record(id, safe, message, status: intent.status, amount: intent.amount, currency: intent.currency,
        refunded: charge&.amount_refunded, disputed: charge&.disputed)
    end
    record(nil, false, "No Stripe reference found. Contact support.") if @states.empty?
    { revision: @purchase.payment_events.maximum(:id), can_resolve: @states.all? { |state| state[:safe] },
      findings: @states.pluck(:finding) }
  end

  # Checkouts with a seat deadline can be looked up by their reference.
  # Return the others that still have no session.
  def find_missing_sessions(attempts)
    attempts.select { |a| !a.stripe_session_id && !a.stripe_payment_intent_id && !a.resolved? }.reject do |attempt|
      next false unless attempt.seat_deadline

      find_session(attempt)
      true
    end
  end

  def find_session(attempt)
    if attempt.seat_deadline.future?
      return record(attempt.reference, false, "Checkout may still accept a payment. Wait for it to close and check again.")
    end
    result, session = attempt.sends.zero? ? :none : CourseCheckoutRecovery.search(attempt)
    case result
    when :found
      # Saved only if staff clear the alert.
      attempt.stripe_session_id = session.id
    when :none
      @failed << attempt
      record(attempt.reference, true, "Stripe has no checkout with this reference. Saving this check lets the buyer try again.")
    else
      record(attempt.reference, false, "We could not tell how this checkout ended. Look up the reference in Stripe or contact support.")
    end
  end

  def session_result(session)
    case session.status
    when "open"
      [ false, "Checkout may still accept a payment. Wait for it to close and check again." ]
    when "expired"
      return [ true, "Checkout expired without payment." ] if session.payment_status == "unpaid"

      [ false, "Expired checkout shows a payment. Contact support with this ID." ]
    when "complete"
      return [ false, "Completed checkout has no payment ID. Contact support." ] unless session.payment_intent
      return [ true, "Checkout completed with payment #{session.payment_intent}." ] if session.payment_status == "paid"
      return [ true, "Checkout completed without payment. See the payment result below." ] if session.payment_status == "unpaid"

      [ false, "Unexpected payment status. Check this checkout in Stripe." ]
    else
      [ false, "Unknown checkout status. Contact support with this ID." ]
    end
  end

  def payment_result(id, intent, charge)
    session = @sessions[id]
    attempt = @attempts.find { |a| a.stripe_payment_intent_id == id }
    attempt ||= @attempts.find { |a| a.stripe_session_id == session.id } if session
    own = @purchase.stripe_payment_intent_id == id
    outcome = attempt&.outcome || (@purchase.status if own || (session && session.id == @purchase.stripe_session_id))
    if intent.id != id || (attempt&.stripe_payment_intent_id && attempt.stripe_payment_intent_id != id)
      return [ false, "Payment IDs disagree. Contact support before clearing this alert." ]
    end
    if CourseCheckout.fully_refunded?(charge)
      return [ true, "Fully refunded." ] if outcome == "refunded"
      if outcome.in?(%w[pending processing expired failed]) && !(own && @purchase.status == "paid")
        @refunds[id] = attempt
        return [ true, "Fully refunded. Saving this check will record the refund." ]
      end
      return [ false, "The refund hasn’t reached us. Resend the refund event from Stripe." ]
    end
    if charge&.disputed
      cleared = CoursePurchaseFulfillment.disputes_cleared?(id)
      if cleared && outcome == "disputed"
        return [ false, "The dispute ended. Resend the closed dispute event from Stripe." ]
      elsif !cleared
        return [ true, "Dispute recorded. The buyer must contact support." ] if outcome == "disputed"

        return [ false, "The dispute hasn’t reached us. Resend the dispute event from Stripe." ]
      end
    end
    if session&.payment_status == "unpaid"
      return [ true, "No payment taken." ] if session.status == "expired" && !intent.status.in?(%w[processing succeeded])
      if intent.status.in?(%w[requires_payment_method canceled])
        return [ true, "Bank payment failed." ] if outcome == "failed"
        if attempt && outcome.in?(%w[pending processing])
          @failed << attempt
          return [ true, "Bank payment failed. Saving this check will record it." ]
        end

        return [ false, "Payment failed. Resend the failed payment event from Stripe." ]
      end
    end
    return [ false, "Stripe is processing this payment. Wait and check again." ] if intent.status == "processing"
    if own && @purchase.status == "paid" && intent.status == "succeeded" && charge && !charge.refunded &&
        intent.currency == "usd" && intent.amount == @purchase.price_cents
      return [ false, @purchase.fulfillment_instruction ] if @purchase.fulfillment_needs_attention?
      return [ true, "Paid. The course term ended." ] if @purchase.term_ended?
      return [ true, "Paid. The buyer has course access." ] if @purchase.live_access?

      return [ false, "Access was removed while payment is still held. Restore access or refund the payment in Stripe." ]
    end
    if attempt && (intent.amount != attempt.price_cents || intent.currency != "usd")
      return [ false, "The total does not match this checkout. Refund this payment in Stripe." ]
    end
    if outcome == "paid" && attempt && intent.status == "succeeded" && charge && !charge.refunded &&
        @purchase.access_period_ended?(attempt) && !@purchase.payment_events.unresolved.exists?(event_key: "duplicate-#{attempt.reference}")
      return [ true, "Paid. The course term ended." ]
    end
    [ false, "This payment does not cover access. Resend the payment event or refund the extra payment in Stripe." ]
  end

  def record_refunds!
    @refunds.each_key do |id|
      attempt = @refunds[id] ||= CoursePaymentAttempt.capture!(@purchase)
      attempt.update!(outcome: "refunded", stripe_payment_intent_id: id, expire_required: false)
      if attempt.current? && @purchase.status.in?(CoursePurchase::OPEN_ATTEMPT_STATUSES)
        @purchase.update!(status: "refunded", checkout_url: nil)
      end
    end
  end

  def record(id, safe, description, **fields)
    @states << fields.merge(id: id, safe: !!safe, finding: [ id, description ].compact.join(" · "))
  end
end
