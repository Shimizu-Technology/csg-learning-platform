# A missing create response is ambiguous even after the seat is free.
# Only a complete search and an exact match can settle the saved request.
class CourseCheckoutRecovery
  MAX_PAGES = 3
  # Stripe can take a few minutes to mark a checkout expired.
  CLOSING = 10.minutes

  # Returns the matching session, or nil if the request never reached Stripe.
  def self.call!(purchase)
    attempt = purchase.payment_attempts.find_by!(reference: purchase.checkout_attempt_identifier)
    return if settle_unsent!(attempt)

    session = find_session(attempt)
    expired = session && session[:status] == "expired" && session[:payment_status] == "unpaid"
    completed = session && session[:status] == "complete" && session[:payment_intent].present? &&
      session[:payment_status].in?(%w[paid unpaid])

    if expired || completed
      matched = false
      CoursePaymentMatch.new(session, event: { livemode: session[:livemode] }).with_attempt(expected: attempt) do |owner, saved|
        next unless saved.current? && saved.outcome == "pending" && owner.status == "pending"

        if expired
          saved.finish!("expired")
        else
          saved.update!(outcome: "processing", expire_required: false)
        end
        matched = true
      end
      return session if matched
    end

    closing = session && session[:status] == "open" && attempt.seat_deadline > CLOSING.ago
    settled = purchase.with_lock do
      # A payment event may have settled this checkout during the search.
      next true unless attempt.reload.outcome == "pending"

      if !closing && attempt.current? && purchase.missing_session_deadline && !purchase.unmatched_payment?
        CoursePaymentEvent.unmatched!(purchase, attempt.reference,
          "We could not confirm how checkout ended. Look up the checkout reference in Stripe.")
      end
      false
    end
    CourseCheckout.explain!(attempt) if settled && !purchase.unmatched_payment?
    raise CourseCheckout::Unavailable, closing && !settled ? CourseCheckout::CHECKING : CourseCheckout::REVIEW
  end

  # :found with the session, :none after a complete empty search, otherwise
  # :unclear. Stripe errors are raised, so a failed search never reads as empty.
  def self.search(attempt)
    requested = Time.iso8601(attempt.request.fetch("requested_at"))
    params = { created: { gte: (requested - 1.minute).to_i, lte: (requested + 6.minutes).to_i }, limit: 100 }
    matches = []
    MAX_PAGES.times do
      page = CourseCheckout.client.v1.checkout.sessions.list(params)
      matches.concat(page.data.select do |session|
        session[:metadata]&.[]("course_attempt") == attempt.reference || session[:client_reference_id] == attempt.reference
      end)
      if page.has_more == false
        return [ :none, nil ] if matches.empty?

        return matches.one? ? [ :found, matches.sole ] : [ :unclear, nil ]
      end
      return [ :unclear, nil ] unless page.has_more && page.data.last&.id.present?

      params = params.merge(starting_after: page.data.last.id)
    end
    [ :unclear, nil ]
  end

  # A setup problem needs staff. An outage raises, so the buyer can try again.
  def self.find_session(attempt)
    search(attempt).last
  rescue Stripe::InvalidRequestError, Stripe::PermissionError, Stripe::AuthenticationError
    nil
  end
  private_class_method :find_session

  def self.settle_unsent!(attempt)
    attempt.course_purchase.with_lock do
      next false unless attempt.reload.sends.zero? && attempt.outcome == "pending"

      attempt.finish!("failed")
      true
    end
  end
  private_class_method :settle_unsent!
end
