class CoursePaymentMatch
  def initialize(object, event:, intent_id: nil, session_id: nil)
    @object = object
    @event = event
    @intent = intent_id.present?
    @session_id = @intent ? session_id : object[:id]
    @intent_id = intent_id || object[:payment_intent]
    metadata = object[:metadata].to_h.stringify_keys
    @reference = metadata["course_attempt"]
    @reference ||= object[:client_reference_id] if !@intent && object[:client_reference_id].to_s.start_with?("csg-course-")
    @purchase_id = metadata[@intent ? "course_purchase_id" : "purchase_id"].to_s
  end

  def with_attempt(expected: nil)
    identity = @intent ? { stripe_payment_intent_id: @intent_id } : { stripe_session_id: @session_id }
    return unmatched unless identity.values.first.present?

    target = CoursePaymentAttempt.find_by(identity)
    target ||= CoursePaymentAttempt.find_by(stripe_payment_intent_id: @intent_id) if !@intent && @intent_id.present?
    target ||= CoursePaymentAttempt.find_by(stripe_session_id: @session_id) if @intent && @session_id
    @purchase = target&.course_purchase || CoursePurchase.find_by(identity)
    @purchase ||= CoursePurchase.find_by(stripe_session_id: @session_id) if @intent && @session_id
    if !target && @reference.present? && (!@purchase || !@intent)
      # A previous release may have saved the session on the purchase only.
      named = CoursePaymentAttempt.find_by(reference: @reference)
      target = named if named && (!@purchase || named.course_purchase_id == @purchase.id)
      @purchase ||= target&.course_purchase
    end
    return if expected && target != expected

    @purchase ||= purchase_from_metadata
    return unmatched unless @purchase

    if !target && @intent && !@session_id && @reference.blank? && @purchase.stripe_payment_intent_id != @intent_id
      @sessions = CourseCheckout.client.v1.checkout.sessions.list({ payment_intent: @intent_id })
    end

    CoursePurchase.transaction do
      @purchase.related_purchases.order(:id).lock.pluck(:id)
      @purchase.reload
      attempt = target ? @purchase.payment_attempts.find(target.id) : legacy_attempt
      return unmatched unless attempt && valid?(attempt)

      # A previous release may have settled only the purchase. Never overwrite a payment already counted.
      if attempt.current? && @purchase.status.in?(%w[paid refunded disputed]) &&
          @intent_id.present? && @purchase.stripe_payment_intent_id == @intent_id && attempt.outcome.in?(%w[pending processing expired])
        attempt.update!(outcome: @purchase.status)
      end
      bind!(attempt)
      yield @purchase, attempt
      if @event[:id]
        @purchase.payment_events.unmatched.find_by(event_key: "unmatched-#{@event[:id]}")&.update!(
          resolved_at: Time.current, resolution_note: "Stripe retried the update successfully.", stripe_states: { attempt.reference => attempt.outcome })
        # This event answers an alert about not finding the checkout.
        if attempt.outcome != "pending"
          @purchase.payment_events.unmatched.find_by(event_key: "unmatched-#{attempt.reference}")&.update!(
            resolved_at: Time.current, resolution_note: "Stripe confirmed how checkout ended.", stripe_states: { attempt.reference => attempt.outcome })
        end
      end
    end
  rescue Stripe::InvalidRequestError, Stripe::PermissionError, Stripe::AuthenticationError, ActiveRecord::ActiveRecordError => error
    raise unless @event[:id] && @purchase

    # The transaction has unwound. Keep the owner identified from Stripe,
    # including for a legacy refund without a locally stored intent.
    self.class.report_failure!(@event, error, @purchase, @session_id, @intent_id)
  end

  def self.report_failure!(event, error, purchase, session_id, intent_id)
    Rails.logger.error("[CourseCheckoutWebhook] #{error.class.name}")
    report = -> {
      CoursePaymentEvent.unmatched!(purchase, event[:id], "We could not save the payment update. Stripe will retry.",
        session_id: session_id, intent_id: intent_id)
    }
    purchase ? purchase.with_lock(&report) : report.call
    raise CoursePaymentEvent::DeliveryFailed
  end

  private

  def course_event?
    @reference.present? || (@intent && @purchase_id.present?)
  end

  def purchase_from_metadata
    return unless @purchase_id.match?(/\A[1-9]\d*\z/)
    return CoursePurchase.find_by(id: @purchase_id) if course_event?

    # Older sessions share a numeric reference with their purchase.
    return unless @object[:client_reference_id] == @purchase_id

    purchase = CoursePurchase.find_by(id: @purchase_id, stripe_session_id: nil)
    purchase if purchase&.checkout_attempt&.dig("params", "metadata", "purchase_id") == @purchase_id
  end

  def legacy_attempt
    return if @reference.present? && !(@intent && (@purchase.stripe_payment_intent_id == @intent_id || (@session_id && @purchase.stripe_session_id == @session_id)))
    if @intent && !@session_id && @purchase.stripe_payment_intent_id != @intent_id
      # A legacy intent names the purchase only. Match its exact session before reversing.
      sessions = @sessions
      return unless sessions && sessions.data.one? && !sessions.has_more

      session = sessions.data.first
      known = @purchase.payment_attempts.find_by(stripe_session_id: session.id)
      reference = known ? known.reference : @purchase.checkout_attempt_identifier
      return unless session.client_reference_id.in?([ @purchase.id.to_s, reference ])
      return known if known
      return unless @purchase.stripe_session_id == session.id || @purchase.stripe_session_id.nil?
      if @purchase.stripe_session_id.nil?
        return unless session.payment_intent == @intent_id
        return unless session.metadata&.[]("purchase_id") == @purchase.id.to_s

        @session_id = session.id
        return unless session.mode == "payment"
      end
    end
    return if !@intent && @purchase.stripe_session_id && @purchase.stripe_session_id != @session_id
    return if @intent && @purchase.stripe_payment_intent_id && @purchase.stripe_payment_intent_id != @intent_id

    CoursePaymentAttempt.capture!(@purchase)
  end

  def valid?(attempt)
    return false if attempt.school_id && attempt.school_id != @purchase.school_id
    return false unless same_account_and_mode? && compatible_ids?(attempt)

    tracked = attempt.request&.dig("params", "metadata", "course_attempt").present?
    return false if tracked && @object[:livemode].nil?
    if @intent
      # A reversal identifies money already taken, even when the total was wrong.
      return @object[:id] == @intent_id || (!tracked && !@object[:id])
    end

    return false if attempt.request&.[]("limited_seats") && @reference.present? && @reference != attempt.reference
    return false if @purchase_id.present? && @purchase_id != @purchase.id.to_s
    return false if @object[:client_reference_id] && ![ @purchase.id.to_s, attempt.reference ].include?(@object[:client_reference_id])
    paid = @object[:payment_status] == "paid"
    return false if (tracked || @object[:mode]) && @object[:mode] != "payment"
    return false if (tracked || @object[:amount_total]) && @object[:amount_total] != attempt.price_cents
    return false if (tracked || paid || @object[:currency]) && @object[:currency] != "usd"
    return false if (tracked || paid) && @object[:amount_subtotal] != attempt.price_cents
    if attempt.stripe_session_id.nil? && !@reference && !attempt.stripe_payment_intent_id
      return false unless !tracked && @object[:customer_email].present? &&
        @object[:customer_email] == attempt.request&.dig("params", "customer_email")
    end
    if paid && @event[:type].in?(%w[checkout.session.expired checkout.session.async_payment_failed])
      return attempt.reversed? || attempt.outcome == "paid"
    end
    return false if @event[:type] == "checkout.session.async_payment_succeeded" && !paid

    !paid || @intent_id.present?
  end

  def compatible_ids?(attempt)
    { stripe_session_id: @session_id, stripe_payment_intent_id: @intent_id }.all? do |column, value|
      next true unless value
      next attempt[column] == value if attempt[column]

      !CoursePaymentAttempt.where(column => value).exists? && !CoursePurchase.where(column => value).where.not(id: @purchase.id).exists?
    end
  end

  def same_account_and_mode?
    return false if @event[:account].present? || @event[:context].present?
    return false if !@event[:livemode].nil? && @event[:livemode] != live?

    @object[:livemode].nil? || @object[:livemode] == live?
  end

  def live?
    ENV["STRIPE_RESTRICTED_KEY"].to_s.start_with?("rk_live_", "sk_live_")
  end

  def bind!(attempt)
    attempt.stripe_session_id ||= @session_id
    attempt.stripe_payment_intent_id ||= @intent_id
    attempt.expires_at = Time.at(@object[:expires_at]) if !@intent && @object[:expires_at] && !attempt.request&.[]("limited_seats")
    attempt.save! if attempt.changed?
    if attempt.current? && @purchase.status == "pending" && @purchase.stripe_session_id.nil? && @session_id
      @purchase.update!(stripe_session_id: @session_id, checkout_expires_at: attempt.expires_at)
    end
  end

  def unmatched
    return unless @purchase || course_event?

    key = @event[:id] || @session_id || @intent_id
    CoursePaymentEvent.unmatched!(@purchase, key, "We could not match this Stripe update to the checkout.",
      session_id: @session_id, intent_id: @intent_id)
  end
end
