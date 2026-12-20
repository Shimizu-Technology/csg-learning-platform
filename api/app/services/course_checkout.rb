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

  def self.start!(user:, cohort:, purchase_terms_version: nil, confirmed_adult: false)
    check_sales!(cohort, user)
    raise Unavailable, "Course checkout is not available" unless enabled? && cohort.purchase_ready?(require_verified_price: false, require_purchase_terms: false, require_review_time: false)
    raise Unavailable, "This course is already in your library" if user.enrollments.with_read_access.exists?(cohort: cohort)

    adult_confirmed = confirmed_adult == true

    purchase = user.with_lock do
      if SchoolContext.enabled? && CoursePurchase.where(user: user, cohort: cohort, status: "paid").where("terms_snapshot ? 'fulfillment_attention'").exists?
        raise Unavailable, "This purchase needs staff review"
      end

      raise Unavailable, "This course is already in your library" if user.enrollments.with_read_access.exists?(cohort: cohort)
      raise Unavailable, "This purchase needs staff review" if CoursePurchase.where(user: user, cohort: cohort, status: "disputed").exists?

      open_purchase = CoursePurchase.where(user: user, cohort: cohort, status: CoursePurchase::OPEN_ATTEMPT_STATUSES).order(id: :desc).first
      # Previously opened sessions and immutable requests can still resume on their agreed terms.
      if open_purchase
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
    setup_error = nil
    attempt = purchase.with_lock do
      raise Unavailable, "This course is already purchased" if purchase.status == "paid"
      raise Unavailable, "This purchase needs staff review" if %w[refunded disputed].include?(purchase.status)
      if purchase.status == "pending" && purchase.stripe_session_id.present?
        # Ask Stripe first. Only a session that is still open keeps the
        # requirements it was sold under; an expired one starts over below.
        session = client.v1.checkout.sessions.retrieve(purchase.stripe_session_id)
        raise Unavailable, "Your payment is being confirmed" if session.payment_status == "paid"
        if session.status == "open" && session.url.present?
          cohort.with_lock { check_sales!(cohort, user) }
          if purchase.purchase_terms_required? && !purchase.purchase_terms_accepted?
            record_acceptance_for_open_purchase!(purchase: purchase, cohort: cohort, terms_version: purchase_terms_version, confirmed_adult: adult_confirmed)
          else
            verify_open_attempt_terms_match!(purchase: purchase, terms_version: purchase_terms_version)
          end
          return session.url
        end
        raise Unavailable, "Checkout needs a status check; contact support" unless session.status == "expired"
      end
      if purchase.status == "pending" && purchase.stripe_session_id.blank?
        cohort.with_lock { check_sales!(cohort, user) }
        unless purchase.checkout_resumable?
          raise Unavailable, "Checkout needs a status check; contact support before trying another payment"
        end
        if purchase.purchase_terms_required? && !purchase.purchase_terms_accepted?
          record_acceptance_for_open_purchase!(purchase: purchase, cohort: cohort, terms_version: purchase_terms_version, confirmed_adult: adult_confirmed)
        else
          verify_open_attempt_terms_match!(purchase: purchase, terms_version: purchase_terms_version)
        end
        purchase.checkout_attempt
      else
        begin
          prepare_attempt!(purchase, user, cohort, terms_version: purchase_terms_version, confirmed_adult: adult_confirmed)
        rescue CohortFull, PriceChanged, PurchaseTermsRequired, ReviewTimeRequired, SalesClosed => error
          if purchase.status == "pending" && purchase.stripe_session_id.present?
            purchase.update!(status: "expired", checkout_url: nil, checkout_expires_at: nil)
          end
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

    raise setup_error if setup_error

    session_id = nil
    url = purchase.with_lock do
      # Read again without locking the course: the Stripe request below can be
      # slow, and the course row must stay free for enrollments and staff edits.
      check_sales!(cohort.reload, user)
      # Another caller/webhook may have resolved this attempt while we waited.
      raise Unavailable, "This purchase needs a status check" unless purchase.status == "pending" && purchase.checkout_attempt == attempt
      next purchase.checkout_url if purchase.stripe_session_id.present? && purchase.checkout_url.present?
      raise Unavailable, "Checkout needs a status check; contact support" unless purchase.checkout_resumable?

      # Every creation error remains uncertain. Replay only the saved request
      # and key; never replace it merely because Stripe's response was lost.
      session = client.v1.checkout.sessions.create(attempt.fetch("params").deep_symbolize_keys,
        { idempotency_key: attempt.fetch("key") })
      purchase.update!(stripe_session_id: session.id, checkout_url: session.url, checkout_expires_at: Time.at(session.expires_at))
      session_id = session.id
      session.url
    end

    # Staff may have closed sales while Stripe was answering. The session is
    # saved by now, so its expiry or a payment still finds this purchase.
    unless cohort.reload.checkout_open_to?(user)
      expire_session!(purchase, session_id) if session_id
      raise Unavailable, "Not open yet"
    end
    url
  end

  # Frees the seat right away once Stripe confirms. If Stripe can't be reached,
  # the attempt stays open on its agreed terms until it expires or is paid.
  def self.expire_session!(purchase, session_id)
    return unless client.v1.checkout.sessions.expire(session_id).status == "expired"

    purchase.with_lock do
      if purchase.status == "pending" && purchase.stripe_session_id == session_id
        purchase.update!(status: "expired", checkout_url: nil, checkout_expires_at: nil)
      end
    end
  rescue Stripe::StripeError => error
    Rails.logger.warn("Could not expire checkout session after sales closed: #{error.class}")
  end
  private_class_method :expire_session!

  def self.prepare_attempt!(purchase, user, cohort, terms_version:, confirmed_adult:)
    verify_purchase_terms_acceptance!(cohort: cohort, terms_version: terms_version, confirmed_adult: confirmed_adult)

    if purchase.stripe_session_id.present? && purchase.status != "failed"
      old_session = client.v1.checkout.sessions.retrieve(purchase.stripe_session_id)
      raise Unavailable, "Your payment is being confirmed" if old_session.payment_status == "paid"
      raise Unavailable, "Your checkout is still open; try again shortly" unless old_session.status == "expired"
    end

    raise CohortFull, "This cohort is full" if cohort.full_for_checkout?(user: user)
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
      params = {
        mode: "payment",
        line_items: [ { price: captured_price_id, quantity: 1 } ],
        customer_email: user.email,
        client_reference_id: purchase.id.to_s,
        metadata: { purchase_id: purchase.id.to_s },
        payment_intent_data: { metadata: { course_purchase_id: purchase.id.to_s } },
        success_url: "#{ENV.fetch('FRONTEND_URL').chomp('/')}#{course_path}?checkout=return&purchase_id=#{purchase.id}&offering_id=#{cohort.id}",
        cancel_url: "#{ENV.fetch('FRONTEND_URL').chomp('/')}#{course_path}?checkout=canceled&offering_id=#{cohort.id}",
        integration_identifier: identifier
      }

      snapshot = CoursePurchase.terms_snapshot_for(cohort)
      attempt_key = "csg-course-#{purchase.id}-#{SecureRandom.uuid}"
      acceptance = cohort.purchase_terms_required? ? PurchaseTermsAcceptance.build(cohort: cohort, attempt_id: attempt_key) : nil
      purchase.update!(
        status: "pending", stripe_session_id: nil, checkout_url: nil, checkout_expires_at: nil,
        stripe_price_id: captured_price_id, price_cents: captured_price_cents,
        access_months: snapshot["access_months"], support_weeks: snapshot["support_weeks"],
        terms_snapshot: snapshot, purchase_terms_acceptance: acceptance, over_capacity: false,
        integration_identifier: identifier,
        checkout_attempt: { "key" => attempt_key, "requested_at" => Time.current.iso8601, "params" => params }
      )
    end
    purchase.checkout_attempt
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
