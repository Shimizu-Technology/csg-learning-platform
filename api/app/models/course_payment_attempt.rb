class CoursePaymentAttempt < ApplicationRecord
  belongs_to :course_purchase
  belongs_to :school, optional: true

  attr_readonly :reference, :course_purchase_id, :school_id, :request, :terms_snapshot, :stripe_price_id, :price_cents

  # Called under the purchase lock, including before replacing an old checkout.
  def self.capture!(purchase, fresh: false)
    key = purchase.checkout_attempt_identifier || purchase.stripe_payment_intent_id || "legacy-#{purchase.id}"
    attempt = purchase.payment_attempts.find_or_initialize_by(reference: key)
    acceptance = purchase.purchase_terms_acceptance if purchase.purchase_terms_accepted?
    if attempt.new_record?
      attempt.assign_attributes(school_id: purchase.school_id, request: purchase.checkout_attempt,
        terms_snapshot: purchase.terms_snapshot || {}, purchase_terms_acceptance: acceptance,
        stripe_price_id: purchase.stripe_price_id, price_cents: purchase.price_cents,
        stripe_session_id: purchase.stripe_session_id, stripe_payment_intent_id: purchase.stripe_payment_intent_id,
        outcome: purchase.status, expires_at: purchase.checkout_expires_at || purchase.checkout_attempt&.dig("params", "expires_at")&.then { |time| Time.at(time) },
        sends: fresh ? 0 : 1)
    else
      # A previous release may have saved the response or settled this purchase.
      attempt.stripe_session_id ||= purchase.stripe_session_id
      attempt.stripe_payment_intent_id ||= purchase.stripe_payment_intent_id
      attempt.outcome = purchase.status if purchase.status.in?(%w[paid refunded disputed]) && !attempt.reversed?
      if purchase.stripe_session_id.present? && purchase.stripe_session_id == attempt.stripe_session_id &&
          purchase.status.in?(%w[expired failed]) && (attempt.outcome == "pending" || (attempt.outcome == "processing" && purchase.status == "failed"))
        attempt.outcome = purchase.status
      end
      attempt.purchase_terms_acceptance ||= acceptance
    end
    attempt.save! if attempt.changed?
    attempt
  end

  def reversed?
    outcome.in?(%w[refunded disputed])
  end

  def processing?
    outcome == "processing" && !(course_purchase.status == "failed" && stripe_session_id.present? &&
      course_purchase.stripe_session_id == stripe_session_id)
  end

  def resolved?
    return true if outcome == "refunded"
    return false unless outcome.in?(%w[expired failed])

    stripe_session_id.present? || (outcome == "failed" && (sends.zero? || request&.dig("params", "metadata", "course_attempt") == reference))
  end

  # When a checkout for a course with limited seats stops accepting payment.
  def seat_deadline
    Time.at(request.fetch("params").fetch("expires_at")) if request&.[]("limited_seats")
  end

  def current?
    reference == (course_purchase.checkout_attempt_identifier || course_purchase.stripe_payment_intent_id || "legacy-#{course_purchase_id}")
  end

  def access_period
    course_purchase.access_periods[reference]
  end

  def apply_terms!
    # Payment history on the purchase stays; only the sold terms come from this attempt.
    kept = course_purchase.terms_snapshot.to_h.slice(CoursePurchase::ACCESS_PERIODS)
    snapshot = terms_snapshot.to_h.except(CoursePurchase::ACCESS_PERIODS).merge(kept)
    course_purchase.assign_attributes(checkout_attempt: request, stripe_price_id: stripe_price_id,
      price_cents: price_cents, stripe_session_id: stripe_session_id, checkout_url: nil,
      checkout_expires_at: expires_at, terms_snapshot: snapshot, purchase_terms_acceptance: purchase_terms_acceptance,
      access_months: terms_snapshot["access_months"], support_weeks: terms_snapshot["support_weeks"])
  end

  def finish!(state)
    return unless outcome == state || outcome == "pending" || (state == "failed" && outcome.in?(%w[processing expired]))

    update!(outcome: state, expire_required: false)
    if current? && course_purchase.status.in?(%w[pending expired])
      course_purchase.update!(status: state, checkout_url: nil, checkout_expires_at: nil,
        stripe_session_id: course_purchase.stripe_session_id || stripe_session_id)
    end
  end
end
