class CoursePaymentMatch
  def initialize(object, event: nil, intent_id: nil)
    @object = object
    @event = event
    @intent = intent_id.present?
    @session_id = object[:id] unless @intent
    @intent_id = intent_id || object[:payment_intent]
    @metadata = object[:metadata].to_h.stringify_keys
    @reference = @metadata["course_attempt"]
    @purchase_id = @metadata[@intent ? "course_purchase_id" : "purchase_id"].to_s
  end

  def with_attempt
    identity = @intent ? { stripe_payment_intent_id: @intent_id } : { stripe_session_id: @session_id }
    return unmatched unless identity.values.first.present?

    target = CoursePaymentAttempt.find_by(identity)
    target ||= CoursePaymentAttempt.find_by(reference: @reference) if @reference.present?
    @purchase = target&.course_purchase || CoursePurchase.find_by(identity)
    @purchase ||= purchase_from_metadata
    return unmatched unless @purchase

    @purchase.with_lock do
      return if !@intent && !target && !course_event? && @purchase_id.empty? && @purchase.stripe_session_id != @session_id

      attempt = target ? @purchase.payment_attempts.find(target.id) : legacy_attempt
      return unmatched unless attempt && valid?(attempt)

      if attempt.current? && @purchase.status.in?(%w[paid refunded disputed]) &&
          @purchase.stripe_payment_intent_id == @intent_id && !attempt.reversed?
        attempt.update!(outcome: @purchase.status)
      end
      bind!(attempt)
      yield @purchase, attempt
    end
  rescue Stripe::InvalidRequestError => error
    raise unless error.code == "resource_missing" || error.http_status == 404

    unmatched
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
    return if @reference.present?
    if @intent && @event && @purchase.stripe_payment_intent_id != @intent_id
      # A legacy intent names the purchase only. Match its exact session before reversing.
      sessions = CourseCheckout.client.v1.checkout.sessions.list({ payment_intent: @intent_id })
      return unless sessions.data.one? && !sessions.has_more

      session = sessions.data.first
      return unless session.client_reference_id == @purchase.id.to_s
      known = @purchase.payment_attempts.find_by(stripe_session_id: session.id)
      return known if known
      return unless @purchase.stripe_session_id == session.id || @purchase.stripe_session_id.nil?
      if @purchase.stripe_session_id.nil?
        return unless session.payment_intent == @intent_id
        return unless session.metadata&.[]("purchase_id") == @purchase.id.to_s

        @session_id = session.id
        @legacy_session = session
      end
    end
    return if !@intent && @purchase.stripe_session_id && @purchase.stripe_session_id != @session_id
    return if @intent && @purchase.stripe_payment_intent_id && @purchase.stripe_payment_intent_id != @intent_id

    CoursePaymentAttempt.capture!(@purchase)
  end

  def valid?(attempt)
    return false if attempt.school_id && attempt.school_id != @purchase.school_id
    return false if @purchase_id.present? && @purchase_id != @purchase.id.to_s
    return false unless same_account_and_mode? && compatible_ids?(attempt)
    return false if @intent && @object[:amount] != attempt.price_cents
    return false if @intent && @object[:currency] && @object[:currency] != "usd"
    return false if @intent && @object[:id] && @object[:id] != @intent_id
    return false if !@intent && @object[:client_reference_id] && @object[:client_reference_id] != @purchase.id.to_s

    if @reference || (@event && attempt.request&.dig("params", "metadata", "course_attempt"))
      return false unless matches_request?(attempt)
    end
    return false if @legacy_session && !verified_session?(attempt, @legacy_session)
    return true if @intent
    return false if attempt.stripe_session_id.nil? && (!@event || !verified_session?(attempt, @object))
    if @object[:payment_status] == "paid" && @event&.[](:type).in?(%w[checkout.session.expired checkout.session.async_payment_failed])
      return attempt.reversed? || attempt.outcome == "paid"
    end
    return false if @event&.[](:type) == "checkout.session.async_payment_succeeded" && @object[:payment_status] != "paid"
    return true unless @object[:payment_status] == "paid"
    return false unless @intent_id.present? && @object[:client_reference_id] == @purchase.id.to_s
    return true if @object[:currency] == "usd" && @object[:amount_subtotal] == attempt.price_cents

    raise "Checkout total changed" unless @event

    false
  end

  def compatible_ids?(attempt)
    { stripe_session_id: @session_id, stripe_payment_intent_id: @intent_id }.all? do |column, value|
      next true unless value
      next attempt[column] == value if attempt[column]

      !CoursePaymentAttempt.where(column => value).exists? && !CoursePurchase.where(column => value).where.not(id: @purchase.id).exists?
    end
  end

  def same_account_and_mode?
    return false if @event && (@event[:account].present? || @event[:context].present?)
    return false if @event && !@event[:livemode].nil? && @event[:livemode] != live?

    @object[:livemode].nil? || @object[:livemode] == live?
  end

  def live?
    ENV["STRIPE_RESTRICTED_KEY"].to_s.start_with?("rk_live_", "sk_live_")
  end

  def matches_request?(attempt)
    return false unless @reference == attempt.reference && @purchase_id == @purchase.id.to_s
    return false unless @metadata["course_buyer"] == @purchase.user_id.to_s && @metadata["course_offer"] == @purchase.cohort_id.to_s
    return false if @purchase.school_id && @purchase.school_id != @purchase.cohort.school_id
    return false unless @metadata["course_school"].to_s == attempt.school_id.to_s && @metadata["course_price"] == attempt.stripe_price_id
    return false unless @object[:livemode] == live? && @object[:currency] == "usd"
    return @object[:id] == @intent_id if @intent

    @object[:mode] == "payment" && @object[:client_reference_id] == @purchase.id.to_s &&
      @object[:amount_total] == attempt.price_cents && @object[:amount_subtotal] == attempt.price_cents
  end

  # Look up the exact session supplied by the signed event in the school's Stripe account.
  def verified_session?(attempt, session)
    return false unless @event[:livemode] == live? && session[:livemode] == live?
    return false unless session[:currency] == "usd" && session[:amount_total] == attempt.price_cents
    return false unless session[:client_reference_id] == @purchase.id.to_s && session[:mode] == "payment"
    unless @reference
      email = attempt.request&.dig("params", "customer_email")
      return false unless email.present? && session[:customer_email] == email
    end

    items = CourseCheckout.client.v1.checkout.sessions.line_items.list(@session_id)
    !items.has_more && items.data.one? && items.data.first.price.id == attempt.stripe_price_id
  end

  def bind!(attempt)
    attempt.stripe_session_id ||= @session_id
    attempt.stripe_payment_intent_id ||= @intent_id
    attempt.expires_at = Time.at(@object[:expires_at]) if !@intent && @object[:expires_at]
    attempt.save! if attempt.changed?
    if attempt.current? && @purchase.status == "pending" && @purchase.stripe_session_id.nil? && @session_id
      @purchase.update!(stripe_session_id: @session_id, checkout_expires_at: attempt.expires_at)
    end
  end

  def unmatched
    return unless @purchase || course_event?

    key = @event&.[](:id) || @session_id || @intent_id
    @purchase&.with_lock do
      @purchase.update!(terms_snapshot: @purchase.terms_snapshot.to_h.merge("payment_review" => true))
    end
    CoursePaymentEvent.report!(@purchase, "unmatched-#{key}", "Check Stripe event #{key} against the buyer and course before taking another payment.")
  end
end
