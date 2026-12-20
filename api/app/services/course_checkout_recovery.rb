# A missing create response is ambiguous even after the seat is free.
# Only a complete search and an exact match can settle the saved request.
class CourseCheckoutRecovery
  MAX_PAGES = 3

  def self.call!(purchase)
    attempt = purchase.payment_attempts.find_by!(reference: purchase.checkout_attempt_identifier)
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

    purchase.with_lock do
      if attempt.reload.current? && purchase.missing_session_deadline && !purchase.unmatched_payment?
        CoursePaymentEvent.unmatched!(purchase, attempt.reference,
          "We could not confirm how checkout ended. Look up the checkout reference in Stripe.")
      end
    end
    raise CourseCheckout::Unavailable, CourseCheckout::REVIEW
  end

  def self.find_session(attempt)
    requested = Time.iso8601(attempt.request.fetch("requested_at"))
    params = { created: { gte: (requested - 1.minute).to_i, lte: (requested + 6.minutes).to_i }, limit: 100 }
    matches = []
    MAX_PAGES.times do
      page = CourseCheckout.client.v1.checkout.sessions.list(params)
      matches.concat(page.data.select do |session|
        session[:metadata]&.[]("course_attempt") == attempt.reference || session[:client_reference_id] == attempt.reference
      end)
      return matches.sole if page.has_more == false && matches.one?
      return unless page.has_more && page.data.last&.id.present?

      params = params.merge(starting_after: page.data.last.id)
    end
    nil
  rescue Stripe::StripeError
    nil
  end
  private_class_method :find_session
end
