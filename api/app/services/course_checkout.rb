class CourseCheckout
  class Unavailable < StandardError; end
  class SetupFailure < Unavailable; end
  class CohortFull < Unavailable; end
  class PriceChanged < Unavailable; end
  class PurchaseTermsRequired < Unavailable; end
  class CheckoutAlreadyOpen < Unavailable; end
  class ReviewTimeRequired < Unavailable; end
  class SalesClosed < Unavailable; end

  def self.enabled?
    !!(ActiveModel::Type::Boolean.new.cast(ENV["COURSE_CHECKOUT_ENABLED"]) &&
      ActiveModel::Type::Boolean.new.cast(ENV["OPEN_COURSE_SIGNUPS"]) &&
      ENV["STRIPE_RESTRICTED_KEY"].present? && webhook_ready? && ENV["FRONTEND_URL"].present?)
  end

  def self.webhook_ready?
    ENV["STRIPE_WEBHOOK_SECRET"].present?
  end

  def self.client
    Stripe::StripeClient.new(ENV.fetch("STRIPE_RESTRICTED_KEY"), stripe_version: "2026-08-26.dahlia")
  end

  def self.verify_offering_price!(cohort, actor: nil)
    captured_id = cohort.stripe_price_id
    captured_cents = cohort.public_price_cents
    raise SetupFailure, "Stripe is not configured for this school." if ENV["STRIPE_RESTRICTED_KEY"].blank?

    verified_price!(stripe_price_id: captured_id, price_cents: captured_cents)

    # A price edit during the Stripe request must never stamp the newer terms.
    cohort.with_lock do
      unless cohort.stripe_price_id == captured_id && cohort.public_price_cents == captured_cents
        raise PriceChanged, "The saved price changed while Stripe was checking it. Reload settings and try again."
      end

      stamp = { "stripe_price_id" => captured_id, "price_cents" => captured_cents, "verified_at" => Time.current.iso8601 }
      cohort.update!(settings: cohort.settings.to_h.merge("offering_price_verified" => stamp))
      CourseSales.new(cohort).record!(actor) if actor
      stamp
    end
  rescue ActiveRecord::RecordInvalid => error
    raise SetupFailure, "Could not save price verification. Fix the cohort settings and try again. #{error.record.errors.full_messages.to_sentence}"
  end

  def self.verified_price!(stripe_price_id:, price_cents:)
    unless stripe_price_id.to_s.match?(/\Aprice_[a-zA-Z0-9_]+\z/) && price_cents.to_i.positive?
      raise SetupFailure, "Save a display price and a valid Stripe Price ID before verifying."
    end
    price = client.v1.prices.retrieve(stripe_price_id)
    raise SetupFailure, "This Stripe price is inactive. Use an active Price ID." unless price.active
    raise SetupFailure, "This Stripe price is recurring. Use a one-time price." unless price.type == "one_time"
    unless price.currency == "usd"
      raise SetupFailure, "This Stripe price uses #{price.currency.to_s.upcase}. Use a price in USD."
    end
    unless price.unit_amount == price_cents
      raise SetupFailure, "This Stripe price does not have a fixed amount." if price.unit_amount.nil?

      raise SetupFailure, "Stripe price is #{usd_price(price.unit_amount)}, but display price is #{usd_price(price_cents)}."
    end
    price
  rescue Stripe::InvalidRequestError => error
    raise SetupFailure, "Stripe could not find this Price ID. Check the ID and try again." if error.code == "resource_missing" || error.http_status == 404

    raise SetupFailure, "Stripe rejected this Price ID. Check the ID and try again."
  rescue Stripe::AuthenticationError, Stripe::PermissionError
    raise SetupFailure, "Stripe could not authorize the price check. Check the school's Stripe configuration."
  rescue Stripe::StripeError
    raise SetupFailure, "Could not reach Stripe to check this price. Try again."
  end
  private_class_method :verified_price!

  def self.usd_price(cents)
    dollars, remainder = cents.divmod(100)
    format("$%d.%02d USD", dollars, remainder)
  end
  private_class_method :usd_price

  def self.check_sales!(cohort, user)
    raise SalesClosed, "Not open yet" unless cohort.checkout_open_to?(user)
  end

  REVIEW = "We need to check your last payment. Contact support before paying again."
  CHECKING = "Your last try is still being checked. Check your checkout status before trying again."
  CONFIRMING = "Your payment is being confirmed"

  class Processing < Unavailable
    attr_reader :attempt

    def initialize(attempt)
      @attempt = attempt
      super(CONFIRMING)
    end
  end

  def self.check_payments!(purchases)
    raise Unavailable, REVIEW if CoursePaymentEvent.unresolved.where(course_purchase: purchases).exists?

    purchases.includes(:payment_attempts).each do |purchase|
      raise Unavailable, REVIEW if purchase.fulfillment_needs_attention? || purchase.status == "disputed"

      if purchase.status == "paid" && !purchase.term_ended? && !purchase.live_access?
        raise MissingAccess.new(purchase)
      end
      purchase.payment_attempts.each do |attempt|
        raise Processing.new(attempt) if attempt.processing?
        case attempt.outcome
        when "paid"
          next if purchase.access_period_ended?(attempt)
          raise Unavailable, REVIEW unless attempt == purchase.granting_attempt && purchase.term_ended?
        when "disputed"
          raise Unavailable, REVIEW
        when "pending"
          raise Unavailable, REVIEW unless purchase.status.in?(CoursePurchase::OPEN_ATTEMPT_STATUSES)
        end
      end
    end
  end

  class MissingAccess < Unavailable
    attr_reader :purchase

    def initialize(purchase)
      @purchase = purchase
      super(REVIEW)
    end
  end

  def self.start!(user:, cohort:, purchase_terms_version: nil, confirmed_adult: false)
    check_sales!(cohort, user)
    raise Unavailable, "Course checkout is not available" unless enabled? && cohort.purchase_ready?(require_verified_price: false, require_purchase_terms: false, require_review_time: false)
    raise Unavailable, "This course is already in your library" if user.enrollments.with_read_access.exists?(cohort: cohort)

    adult_confirmed = confirmed_adult == true

    purchase = user.with_lock do
      raise Unavailable, "This course is already in your library" if user.enrollments.with_read_access.exists?(cohort: cohort)

      purchases = user.course_purchases.where(cohort: cohort)
      # A purchase filed under the wrong school still blocks a second payment.
      check_payments!(purchases)
      open_purchase = purchases.where(status: CoursePurchase::OPEN_ATTEMPT_STATUSES).order(id: :desc).first
      # Previously opened sessions and immutable requests can still resume on their agreed terms.
      if open_purchase
        raise Unavailable, REVIEW unless open_purchase.school_id.in?([ nil, cohort.school_id ])

        open_purchase
      else
        raise Unavailable, "Course checkout is not available" unless cohort.ready_for_new_checkout?
        verify_purchase_terms_acceptance!(cohort: cohort, terms_version: purchase_terms_version, confirmed_adult: adult_confirmed)

        CoursePurchase.create!(
          user: user,
          cohort: cohort,
          status: "failed", # No session has been requested; safe to retry setup.
          stripe_price_id: cohort.stripe_price_id,
          price_cents: cohort.public_price_cents
        )
      end
    end

    # Commit the full immutable request BEFORE the external side effect. A
    # timeout, crash, or failed local save must resume this same attempt.
    session_id = purchase.stripe_session_id if purchase.status == "pending"
    if purchase.missing_session_deadline && purchase.seat_deadline_reached?
      session = CourseCheckoutRecovery.call!(purchase)
      purchase.reload
      if session&.status == "complete"
        confirm_payment!(purchase, session)
        raise Unavailable, CONFIRMING
      end
    elsif session_id
      session = client.v1.checkout.sessions.retrieve(session_id)
      completed = session.payment_status == "paid" || session.status == "complete"
      if completed || purchase.seat_deadline
        raise Unavailable, REVIEW unless session.id == session_id
      end
      confirm_payment!(purchase, session) if completed
    end
    expire = nil
    setup_error = nil
    attempt = purchase.with_lock do
      raise Unavailable, "This course is already purchased" if purchase.status == "paid"
      raise Unavailable, "This purchase needs staff review" if %w[refunded disputed].include?(purchase.status)
      previous = CoursePaymentAttempt.capture!(purchase) if purchase.checkout_attempt.present? || purchase.stripe_session_id.present?
      check_payments!(purchase.related_purchases)
      if purchase.status != "pending" && (purchase.stripe_payment_intent_id.present? || (previous && !previous.resolved?))
        raise Unavailable, REVIEW
      end
      if purchase.status == "pending" && purchase.stripe_session_id.present?
        # Ask Stripe first. Only a session that is still open keeps the
        # requirements it was sold under; an expired one starts over below.
        raise Unavailable, REVIEW unless purchase.stripe_session_id == session_id
        if session.status == "complete"
          previous.update!(outcome: "processing")
          purchase.update!(checkout_url: nil)
          setup_error = Unavailable.new(CONFIRMING)
          next
        end
        if previous.expire_required? && session.status == "open"
          purchase.update!(checkout_url: nil)
          expire = previous
          next
        end
        if session.status == "open" && session.url.present?
          begin
            CsgCheckoutBuyer.context!(user, lock: true) if SchoolContext.enabled?
          rescue SchoolContext::Denied => error
            previous.update!(expire_required: true)
            purchase.update!(checkout_url: nil)
            expire = previous
            setup_error = error
            next
          end
          unless cohort.with_lock { cohort.checkout_open_to?(user) }
            previous.update!(expire_required: true)
            purchase.update!(checkout_url: nil)
            expire = previous
            next
          end
          if purchase.purchase_terms_required? && !purchase.purchase_terms_accepted?
            record_acceptance_for_open_purchase!(purchase: purchase, cohort: cohort, terms_version: purchase_terms_version, confirmed_adult: adult_confirmed)
          else
            verify_open_attempt_terms_match!(purchase: purchase, terms_version: purchase_terms_version)
          end
          CoursePaymentAttempt.capture!(purchase)
          raise Unavailable, "Checkout just ended. Try again." if purchase.seat_deadline_reached?
          return session.url
        end
        raise Unavailable, "Checkout needs a status check; contact support" unless session.status == "expired" && session.payment_status == "unpaid"
        previous.finish!("expired")
      end
      if purchase.status == "pending" && purchase.stripe_session_id.blank?
        cohort.with_lock { check_sales!(cohort, user) }
        unless purchase.checkout_resumable?
          raise Unavailable, purchase.seat_deadline ? CHECKING : "Checkout needs a status check; contact support before trying another payment"
        end
        if purchase.purchase_terms_required? && !purchase.purchase_terms_accepted?
          record_acceptance_for_open_purchase!(purchase: purchase, cohort: cohort, terms_version: purchase_terms_version, confirmed_adult: adult_confirmed)
        else
          verify_open_attempt_terms_match!(purchase: purchase, terms_version: purchase_terms_version)
        end
        CoursePaymentAttempt.capture!(purchase)
      else
        begin
          prepare_attempt!(purchase, user, cohort, terms_version: purchase_terms_version, confirmed_adult: adult_confirmed)
        rescue CohortFull, PriceChanged, PurchaseTermsRequired, ReviewTimeRequired, SalesClosed => error
          setup_error = error
          nil
        rescue SetupFailure => error
          # Reconciliation above proved any prior session expired; no new
          # session was requested. Commit the definitive failure before raising.
          purchase.update!(status: "failed", stripe_session_id: nil, checkout_url: nil, checkout_expires_at: nil, checkout_attempt: nil, purchase_terms_acceptance: nil)
          setup_error = error
          nil
        end
      end
    end

    if expire
      expire_session!(expire)
      raise setup_error if setup_error
      check_sales!(cohort, user)
      raise Unavailable, expire.reload.outcome == "expired" ? "Checkout closed. Try again." : REVIEW
    end
    raise setup_error if setup_error

    deliver!(attempt, user, cohort)
  rescue Processing => error
    attempt = error.attempt
    raise unless attempt.stripe_session_id

    session = client.v1.checkout.sessions.retrieve(attempt.stripe_session_id)
    raise unless session.id == attempt.stripe_session_id && session.status == "complete"

    confirm_payment!(attempt.course_purchase, session)
    raise
  rescue MissingAccess => error
    # Let the checkout transaction unwind before saving the staff alert.
    held = error.purchase
    held.with_lock do
      if held.status == "paid" && !held.term_ended? && !held.live_access? && !held.unmatched_payment?
        CoursePaymentEvent.unmatched!(held, "access-#{held.id}-#{held.payment_events.maximum(:id)}",
          "Restore course access or refund the payment in Stripe.", intent_id: held.stripe_payment_intent_id)
      end
    end
    raise
  end

  def self.confirm_payment!(purchase, session)
    event = { livemode: session[:livemode] }
    id = session.payment_intent
    raise Unavailable, REVIEW if id.blank?

    intent = client.v1.payment_intents.retrieve(id, { expand: [ "latest_charge" ] })
    raise Unavailable, REVIEW unless intent.id == id
    if session.payment_status == "unpaid"
      return unless intent.status.in?(%w[canceled requires_payment_method])

      CoursePurchaseFulfillment.payment_failed!(session, event: event)
      raise Unavailable, REVIEW if purchase.reload.unmatched_payment?

      explain!(purchase.payment_attempts.find_by!(stripe_session_id: session.id))
    end

    charge = intent.latest_charge
    raise Unavailable, REVIEW unless session.payment_status == "paid" && charge && !charge.is_a?(String)

    refunded = fully_refunded?(charge)
    if refunded || (charge.disputed && !CoursePurchaseFulfillment.disputes_cleared?(id))
      CoursePurchaseFulfillment.revoke!(payment_intent_id: id, intent: intent, session_id: session.id,
        status: refunded ? "refunded" : "disputed", event: event)
    elsif intent.status == "succeeded" && intent.amount == session.amount_total && intent.currency == session.currency
      CoursePurchaseFulfillment.fulfill!(session, event: event)
    else
      purchase.with_lock do
        CoursePaymentEvent.unmatched!(purchase, id, "The payment does not match this checkout.",
          session_id: session.id, intent_id: id)
      end
    end
    raise Unavailable, REVIEW if purchase.reload.unmatched_payment? || purchase.fulfillment_needs_attention?
    raise Unavailable, "This course is already in your library" if purchase.live_access?

    explain!(purchase.payment_attempts.find_by!(stripe_session_id: session.id))
  end
  private_class_method :confirm_payment!

  def self.fully_refunded?(charge)
    charge && charge.refunded && charge.amount_refunded == charge.amount && charge.amount.to_i.positive?
  end

  def self.explain!(attempt)
    raise Unavailable, REVIEW if attempt.course_purchase.reload.fulfillment_needs_attention?

    message = case attempt.outcome
    when "paid", "processing" then CONFIRMING
    when "refunded" then "Your purchase was refunded. Contact support with any questions."
    when "failed" then "Your payment didn’t go through. Nothing was charged. Try again."
    when "expired" then "Checkout expired. Try again."
    else REVIEW
    end
    raise Unavailable, message
  end

  def self.deliver!(attempt, user, cohort)
    purchase = attempt.course_purchase
    denial = nil
    allowed = purchase.with_lock do
      attempt.reload
      unless cohort.reload.checkout_open_to?(user)
        attempt.finish!("failed") if attempt.sends.zero?
        next false
      end
      unless purchase.status == "pending" && attempt.current? && attempt.outcome == "pending"
        explain!(attempt)
      end
      check_payments!(purchase.related_purchases)
      # Keep the dispatch decision and send count under lock. The network
      # call must stay outside so early webhooks can settle this attempt.
      begin
        CsgCheckoutBuyer.context!(user, lock: true) if SchoolContext.enabled?
      rescue SchoolContext::Denied => error
        denial = error
        attempt.finish!("failed") if attempt.sends.zero?
        next false
      end
      raise Unavailable, "Checkout just ended. Try again." if purchase.seat_deadline_reached?
      return purchase.checkout_url if purchase.checkout_url.present? && !attempt.expire_required?
      unless purchase.checkout_resumable?
        raise Unavailable, purchase.seat_deadline ? CHECKING : "Checkout needs a status check. Contact support."
      end

      # Count even a send interrupted before its answer reached us.
      attempt.update!(sends: attempt.sends + 1)
    end
    raise denial if denial
    raise Unavailable, "Not open yet" unless allowed

    session = create_session!(attempt)
    closed = purchase.with_lock do
      attempt.reload
      unless attempt.stripe_session_id.nil? || attempt.stripe_session_id == session.id
        raise Unavailable, "Contact support before paying again."
      end
      attempt.update!(stripe_session_id: session.id, expires_at: attempt.request["limited_seats"] ? attempt.expires_at : Time.at(session.expires_at))
      begin
        CsgCheckoutBuyer.context!(user, lock: true) if SchoolContext.enabled?
      rescue SchoolContext::Denied => error
        denial = error
      end
      closed = denial.present? || !cohort.reload.checkout_open_to?(user) || attempt.expire_required?
      if attempt.outcome == "pending"
        closed ||= !attempt.current? || purchase.status != "pending" || purchase.unmatched_payment?
        attempt.update!(expire_required: true) if closed
        if attempt.current? && purchase.status == "pending"
          purchase.update!(stripe_session_id: session.id, checkout_url: closed || purchase.seat_deadline_reached? ? nil : session.url, checkout_expires_at: attempt.expires_at)
        end
      end
      closed
    end
    if closed
      expire_session!(attempt) if attempt.expire_required?
      raise denial if denial
      check_sales!(cohort, user)
      raise Unavailable, REVIEW if purchase.reload.unmatched_payment?
      explain!(attempt.reload)
    end
    explain!(attempt) unless attempt.outcome == "pending" && session.url.present?

    raise Unavailable, "Checkout just ended. Try again." if purchase.seat_deadline_reached?

    session.url
  end
  private_class_method :deliver!

  def self.create_session!(attempt)
    client.v1.checkout.sessions.create(attempt.request.fetch("params").deep_symbolize_keys,
      { idempotency_key: attempt.request.fetch("key") })
  rescue Stripe::StripeError => error
    attempt.course_purchase.with_lock do
      attempt.reload
      refused = error.is_a?(Stripe::InvalidRequestError) && error.http_status == 400 && error.code != "idempotency_key_in_use"
      if refused && attempt.sends == 1 && attempt.stripe_session_id.nil? && attempt.outcome == "pending"
        attempt.finish!("failed")
      elsif attempt.outcome == "pending" && !attempt.course_purchase.cohort.checkout_open_to?(attempt.course_purchase.user)
        attempt.update!(expire_required: true)
      end
    end
    raise
  end
  private_class_method :create_session!

  def self.expire_session!(attempt)
    return unless client.v1.checkout.sessions.expire(attempt.stripe_session_id).status == "expired"

    attempt.course_purchase.with_lock { attempt.reload.finish!("expired") }
  rescue Stripe::StripeError => error
    Rails.logger.warn("Could not expire checkout session after sales closed: #{error.class}")
  end
  def self.close_other_sessions!(purchase)
    CoursePaymentAttempt.where(course_purchase: purchase.related_purchases, outcome: "pending").find_each do |other|
      if other.current? && other.course_purchase.checkout_url
        other.course_purchase.update!(checkout_url: nil)
      end
      other.update!(expire_required: true)
      if other.stripe_session_id
        ActiveRecord.after_all_transactions_commit { expire_session!(other) }
      end
    end
  end
  private_class_method :expire_session!

  def self.prepare_attempt!(purchase, user, cohort, terms_version:, confirmed_adult:)
    # Nobody should agree to terms for a class they cannot join.
    raise CohortFull, "This cohort is full" if cohort.full_for_checkout?(user: user)

    verify_purchase_terms_acceptance!(cohort: cohort, terms_version: terms_version, confirmed_adult: confirmed_adult)
    raise Unavailable, "Course checkout is not available" unless cohort.offering_price_verification.present?
    raise ReviewTimeRequired, "Course checkout is not available" unless cohort.ready_for_new_checkout?

    captured_price_id = cohort.stripe_price_id
    captured_price_cents = cohort.public_price_cents

    begin
      verified_price!(stripe_price_id: captured_price_id, price_cents: captured_price_cents)
    rescue SetupFailure
      raise SetupFailure, "We couldn't start checkout — try again"
    end

    identifier = purchase.integration_identifier.presence || "csglearn#{Array.new(8) { ("a".ord + SecureRandom.random_number(26)).chr }.join}"

    # Acquire cohort row lock to serialize concurrent seat reservations and
    # verify price/terms did not change while Stripe verified the price.
    cohort.with_lock do
      check_sales!(cohort, user)
      if cohort.stripe_price_id != captured_price_id || cohort.public_price_cents != captured_price_cents
        raise PriceChanged, "The course price changed while checkout was starting. Reload and try again."
      end
      raise Unavailable, "Course checkout is not available" unless cohort.purchase_ready?
      verify_purchase_terms_acceptance!(cohort: cohort, terms_version: terms_version, confirmed_adult: confirmed_adult)
      raise CohortFull, "This cohort is full" if cohort.full_for_checkout?(user: user)

      course_path = cohort.public_slug.present? ? "/courses/#{cohort.public_slug}" : "/courses"
      attempt_key = "csg-course-#{purchase.id}-#{SecureRandom.uuid}"
      metadata = { course_attempt: attempt_key }
      requested_at = Time.current
      limited = cohort.limited_csg_checkout?
      deadline = requested_at + (limited ? 35.minutes : 24.hours - 5.minutes)
      params = {
        expires_at: deadline.to_i,
        mode: "payment",
        line_items: [ { price: captured_price_id, quantity: 1 } ],
        customer_email: user.email,
        client_reference_id: limited ? attempt_key : purchase.id.to_s,
        metadata: metadata.merge(purchase_id: purchase.id.to_s),
        payment_intent_data: { metadata: metadata.merge(course_purchase_id: purchase.id.to_s) },
        success_url: "#{ENV.fetch('FRONTEND_URL').chomp('/')}#{course_path}?checkout=return&purchase_id=#{purchase.id}&offering_id=#{cohort.id}",
        cancel_url: "#{ENV.fetch('FRONTEND_URL').chomp('/')}#{course_path}?checkout=canceled&offering_id=#{cohort.id}",
        integration_identifier: identifier
      }

      request = { "key" => attempt_key, "requested_at" => requested_at.iso8601, "params" => params }
      request["limited_seats"] = true if limited
      snapshot = CoursePurchase.terms_snapshot_for(cohort)
      acceptance = cohort.purchase_terms_required? ? PurchaseTermsAcceptance.build(cohort: cohort, attempt_id: attempt_key) : nil
      purchase.update!(
        school_id: cohort.school_id,
        status: "pending", stripe_session_id: nil, checkout_url: nil, checkout_expires_at: limited ? Time.at(deadline.to_i) : nil,
        stripe_price_id: captured_price_id, price_cents: captured_price_cents,
        access_months: snapshot["access_months"], support_weeks: snapshot["support_weeks"],
        terms_snapshot: snapshot, purchase_terms_acceptance: acceptance, over_capacity: false,
        integration_identifier: identifier,
        checkout_attempt: request
      )
    end
    CoursePaymentAttempt.capture!(purchase, fresh: true)
  end
  private_class_method :prepare_attempt!

  def self.verify_purchase_terms_acceptance!(cohort:, terms_version:, confirmed_adult:, required: cohort.purchase_terms_required?, missing_terms_message: "Course checkout is not available")
    return unless required
    raise Unavailable, missing_terms_message unless cohort.purchase_terms_present?

    current_version = cohort.effective_purchase_terms_version
    unless terms_version.is_a?(String) && terms_version.present?
      raise PurchaseTermsRequired, "Review and accept the course purchase terms before continuing."
    end
    if terms_version != current_version
      raise PurchaseTermsRequired, "The course terms changed. Review the updated terms and confirm both boxes to continue."
    end
    unless confirmed_adult == true
      raise PurchaseTermsRequired, "Confirm you are 18 or older before continuing."
    end
  end
  private_class_method :verify_purchase_terms_acceptance!

  def self.verify_open_attempt_terms_match!(purchase:, terms_version:)
    return unless terms_version.is_a?(String) && terms_version.present?
    return unless purchase.purchase_terms_accepted?

    recorded_version = purchase.purchase_terms_acceptance&.[]("version")
    return if recorded_version == terms_version

    raise CheckoutAlreadyOpen, "You already have a checkout open. It uses the terms you agreed to when you started it."
  end
  private_class_method :verify_open_attempt_terms_match!

  def self.record_acceptance_for_open_purchase!(purchase:, cohort:, terms_version:, confirmed_adult:)
    return unless purchase.purchase_terms_required?

    attempt_id = purchase.checkout_attempt_identifier
    raise Unavailable, "Checkout needs a status check; contact support" unless attempt_id

    cohort.with_lock do
      verify_purchase_terms_acceptance!(
        cohort: cohort,
        terms_version: terms_version,
        confirmed_adult: confirmed_adult,
        required: true,
        missing_terms_message: "Checkout needs a status check; contact support"
      )
      purchase.update!(purchase_terms_acceptance: PurchaseTermsAcceptance.build(cohort: cohort, attempt_id: attempt_id))
    end
  end
  private_class_method :record_acceptance_for_open_purchase!
end
