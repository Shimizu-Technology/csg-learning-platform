require "test_helper"
require "minitest/mock"
require "ostruct"
require_relative "../support/course_checkout_fixtures"

class CoursePaymentAttemptsTest < ActionDispatch::IntegrationTest
  include CourseCheckoutFixtures

  setup do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @env["ACTIVE_SCHOOL_SLUGS"]
    @course = @csg_self_paced
  end

  test "a signed late payment recovers a lost session and repeated events grant access once" do
    attempt = lost_response
    assert_nil attempt.stripe_session_id
    assert_equal attempt.reference, attempt.request.dig("params", "payment_intent_data", "metadata", "course_attempt")
    assert_equal attempt.expires_at.to_i, attempt.request.dig("params", "expires_at")
    session = payment(attempt)
    @course.update!(public_checkout_enabled: false)
    deliver(session)
    enrollment = @buyer.enrollments.sole
    travel 1.day do
      deliver(session)
      deliver(session, "checkout.session.async_payment_failed")
      deliver(session, "checkout.session.expired")
    end
    assert_equal enrollment.access_expires_at, @buyer.enrollments.reload.sole.access_expires_at
    assert_equal "paid", attempt.reload.outcome
    assert_equal session[:id], attempt.stripe_session_id
    assert_equal attempt, attempt.course_purchase.reload.granting_attempt
  end

  test "completed unpaid checkout waits for success without taking another payment" do
    attempt = lost_response
    session = payment(attempt)
    deliver(session.merge(payment_status: "unpaid"))
    deliver(session.merge(payment_status: "unpaid"), "checkout.session.expired")
    assert_status(attempt, "processing")
    assert_raises(CourseCheckout::Unavailable) { start }
    deliver(session, "checkout.session.async_payment_succeeded")
    assert_status(attempt, "fulfilled")
  end

  test "a failed delayed payment permits a new attempt with the updated terms" do
    original = checkout("cs_first")
    unpaid = payment(original).merge(payment_status: "unpaid")
    deliver(unpaid)
    deliver(unpaid, "checkout.session.async_payment_failed")
    deliver(unpaid)
    @course.update!(purchase_terms_text: TERMS_V2)
    replacement = checkout("cs_second")
    assert_equal "failed", original.reload.outcome
    assert_equal TERMS_V1, original.purchase_terms_acceptance.fetch("text")
    assert_equal TERMS_V2, replacement.purchase_terms_acceptance.fetch("text")
    deliver(payment(original))
    assert_equal TERMS_V1, original.course_purchase.reload.purchase_terms_acceptance.fetch("text")
    assert_equal original, original.course_purchase.granting_attempt
    assert_equal "expired", replacement.reload.outcome
  end

  %w[refunded disputed].each do |state|
    test "a payment #{state} before success stays reversed" do
      attempt = lost_response
      reverse(attempt, state)
      deliver(payment(attempt))
      assert_equal state, attempt.reload.outcome
      assert_equal state, attempt.course_purchase.reload.status
      assert_empty @buyer.enrollments
    end
  end

  %w[before after].each do |order|
    test "refunding the duplicate #{order} its confirmation keeps the paid seat" do
      first = checkout("cs_first")
      deliver(payment(first).merge(payment_intent: nil, payment_status: "unpaid"), "checkout.session.expired")
      second = checkout("cs_second")
      deliver(payment(second))
      reverse(first) if order == "before"
      2.times { deliver(payment(first)) }
      if order == "after"
        assert_match(/refund only/, first.course_purchase.payment_events.sole.message)
        assert_equal 1, Notification.where(notifiable: first.course_purchase.payment_events.sole, user: @admin).count
        reverse(first)
      end
      assert_equal "refunded", first.reload.outcome
      assert_equal "paid", second.reload.outcome
      assert_equal second, second.course_purchase.reload.granting_attempt
      assert @buyer.enrollments.sole.active?
      refute second.course_purchase.resolved_for_test_release?
      reverse(second, partial: true)
      assert @buyer.enrollments.reload.sole.active?
      reverse(second)
      assert @buyer.enrollments.reload.sole.dropped?
      assert second.course_purchase.reload.resolved_for_test_release?
    end
  end

  test "each mismatch leaves the session unbound and sends a school admin an actionable alert" do
    attempt = lost_response
    session = payment(attempt)
    [ { livemode: true }, { currency: "cad" }, { amount_total: 1 }, { amount_subtotal: 1 },
      { client_reference_id: "other" }, *%w[course_school course_offer course_price course_buyer purchase_id course_attempt].map do |field|
        { metadata: session[:metadata].merge(field => "other") }
      end ].each do |change|
      assert_difference -> { CoursePaymentEvent.count } do
        deliver(session.merge(change))
      end
    end
    deliver(session, account: "acct_other")
    @line_item_price = "price_another"
    assert_difference -> { CoursePaymentEvent.count } do
      deliver(session)
    end
    assert_nil attempt.reload.stripe_session_id
    assert_empty @buyer.enrollments
    assert_status(attempt, "needs_help")
    assert_raises(CourseCheckout::Unavailable) { start }
    assert Notification.exists?(user: @admin, notifiable: CoursePaymentEvent.last)
  end

  test "an unrelated checkout is ignored and an unmatched course event retries until the inbox saves" do
    attempt = lost_response
    session = payment(attempt)
    deliver(session.merge(metadata: {}, client_reference_id: "other"))
    assert_empty CoursePaymentEvent.all
    unknown = session.merge(metadata: { course_attempt: "missing" })
    NotificationDeliveryService.stub(:admin_alert, ->(*) { raise ActiveRecord::RecordNotSaved }) do
      deliver(unknown, expected: :service_unavailable)
    end
    assert_empty CoursePaymentEvent.all
    2.times { deliver(unknown, id: "evt_same") }
    assert Notification.exists?(user: @admin, notifiable: CoursePaymentEvent.sole)
  end

  test "a refusal after a lost response never authorizes a replacement" do
    attempt = lost_response
    refusal
    assert_equal "pending", attempt.reload.outcome
    travel 25.hours do
      assert_status(attempt, "needs_help")
      assert_raises(CourseCheckout::Unavailable) { start }
    end
    assert_equal attempt, CoursePaymentAttempt.sole
  end

  test "a definite first refusal can start over" do
    refusal
    assert_equal "failed", CoursePaymentAttempt.sole.outcome
    checkout("cs_allowed")
    assert_equal 2, CoursePaymentAttempt.count
  end

  test "reopening sales retries the failed expiry without returning the closed checkout" do
    course = @course
    with_stripe_spy do
      sessions = CourseCheckout.client.v1.checkout.sessions
      sessions.define_singleton_method(:create) do |*|
        Cohort.find(course.id).update!(public_checkout_enabled: false)
        OpenStruct.new(id: "cs_closing", url: "https://example.test", expires_at: 1.hour.from_now.to_i)
      end
      sessions.define_singleton_method(:expire) { |*| raise Stripe::APIConnectionError }
      assert_raises(CourseCheckout::Unavailable) { start }
    end
    assert CoursePaymentAttempt.sole.expire_required?
    course.reload.update!(public_checkout_enabled: true)
    with_stripe_spy(retrieve_status: "open", retrieve_url: "https://example.test") do
      CourseCheckout.client.v1.checkout.sessions.define_singleton_method(:expire) { |*| OpenStruct.new(status: "expired") }
      assert_raises(CourseCheckout::Unavailable) { start }
    end
    assert_equal "expired", CoursePaymentAttempt.sole.outcome
  end

  test "a lost checkout from before attempt references can still grant access" do
    purchase = @course.course_purchases.create!(user: @buyer, stripe_price_id: @course.stripe_price_id, price_cents: @course.public_price_cents)
    metadata = { purchase_id: purchase.id.to_s }
    purchase.update!(checkout_attempt: { key: "earlier-request", params: { metadata: metadata, customer_email: @buyer.email } })
    deliver({ id: "cs_earlier", object: "checkout.session", metadata: metadata, customer_email: @buyer.email, payment_intent: "pi_earlier",
      mode: "payment", client_reference_id: purchase.id.to_s, payment_status: "paid", amount_total: purchase.price_cents,
      amount_subtotal: purchase.price_cents, currency: "usd", livemode: false })
    assert_equal "paid", purchase.reload.status
    assert_equal "cs_earlier", purchase.granting_attempt.stripe_session_id
  end

  test "a refund of a second attempt before either confirmation still honors the first payment" do
    first = checkout("cs_first")
    deliver(payment(first).merge(payment_intent: nil, payment_status: "unpaid"), "checkout.session.expired")
    second = checkout("cs_second")
    reverse(second)
    deliver(payment(first))
    deliver(payment(second))
    assert_equal first, first.course_purchase.reload.granting_attempt
    assert_equal "refunded", second.reload.outcome
    assert @buyer.enrollments.sole.active?
  end

  test "a refunded test checkout cannot release an earlier payment still waiting for confirmation" do
    @course.update!(checkout_test_student: @buyer)
    first = checkout("cs_first")
    deliver(payment(first).merge(payment_intent: nil, payment_status: "unpaid"), "checkout.session.expired")
    second = checkout("cs_second")
    deliver(payment(first))
    deliver(payment(second))
    reverse(first)
    assert CourseSales.new(@course).details[:blocked_reason]
    reverse(second)
    assert_nil CourseSales.new(@course).details[:blocked_reason]
  end

  test "a late payment still grants access after another student takes the seat" do
    @course.update!(seat_limit: @course.seats_taken.succ)
    attempt = checkout("cs_late")
    deliver(payment(attempt).merge(payment_intent: nil, payment_status: "unpaid"), "checkout.session.expired")
    other = create_user("another", :student)
    @csg.school_memberships.find_or_create_by!(user: other, role: :student, state: :active)
    @course.enrollments.create!(user: other, school_id: @csg.id, curriculum_id: @course.curriculum_id, status: :active)
    deliver(payment(attempt))
    assert @buyer.enrollments.sole.active?
    assert attempt.course_purchase.reload.over_capacity?
    assert Notification.exists?(user: @admin, notifiable: attempt.course_purchase)
  end

  test "an old refund identifies its own session even after a replacement has opened" do
    purchase = @course.course_purchases.create!(user: @buyer, stripe_price_id: @course.stripe_price_id, price_cents: @course.public_price_cents,
      stripe_session_id: "cs_original", status: "expired")
    current = checkout("cs_current")
    intent = OpenStruct.new(id: "pi_original", amount: purchase.price_cents, currency: "usd", metadata: { course_purchase_id: purchase.id.to_s })
    intents = Object.new
    intents.define_singleton_method(:retrieve) { |_| intent }
    sessions = Object.new
    sessions.define_singleton_method(:list) do |_|
      OpenStruct.new(has_more: false, data: [ OpenStruct.new(id: "cs_original", client_reference_id: purchase.id.to_s) ])
    end
    client = OpenStruct.new(v1: OpenStruct.new(payment_intents: intents, checkout: OpenStruct.new(sessions: sessions)))
    CourseCheckout.stub(:client, client) do
      deliver({ object: "charge", payment_intent: intent.id, amount_refunded: intent.amount, amount: intent.amount }, "charge.refunded")
    end
    assert_equal "refunded", purchase.payment_attempts.find_by!(stripe_session_id: "cs_original").outcome
    assert_equal "pending", current.reload.outcome
    deliver(payment(current))
    assert @buyer.enrollments.sole.active?
  end

  test "staff see both payments, the granting intent and the refund instruction" do
    older = checkout("cs_first")
    deliver(payment(older).merge(payment_intent: nil, payment_status: "unpaid"), "checkout.session.expired")
    current = checkout("cs_current")
    deliver(payment(current))
    deliver(payment(older))
    get "/api/v1/records/offering/#{@course.id}/detail", headers: auth_headers(@admin, school_slug: "csg")
    assert_response :ok
    row = response.parsed_body.dig("detail", "purchases").sole
    assert_equal [ true, false ], row.fetch("attempts").pluck("grants_access")
    assert_includes row.fetch("alerts").sole, older.reload.stripe_payment_intent_id
    refute_includes response.body, "idempotency_key"
  end

  private

  def start
    CourseCheckout.start!(user: @buyer, cohort: @course, purchase_terms_version: @course.purchase_terms_version, confirmed_adult: true)
  end

  def checkout(id)
    with_stripe_spy(session_id: id) { start }
    CoursePaymentAttempt.last
  end

  def lost_response
    with_stripe_spy do
      CourseCheckout.client.v1.checkout.sessions.define_singleton_method(:create) { |*| raise Stripe::APIConnectionError }
      assert_raises(Stripe::APIConnectionError) { start }
    end
    CoursePaymentAttempt.sole
  end

  def refusal
    with_stripe_spy do
      CourseCheckout.client.v1.checkout.sessions.define_singleton_method(:create) do |*|
        raise Stripe::InvalidRequestError.new("Invalid input", "line_items", http_status: 400)
      end
      assert_raises(Stripe::InvalidRequestError) { start }
    end
  end

  def payment(attempt)
    { object: "checkout.session", id: attempt.stripe_session_id || "cs_recovered", payment_intent: "pi_#{attempt.id}",
      mode: "payment", livemode: false, client_reference_id: attempt.course_purchase_id.to_s, payment_status: "paid",
      amount_total: attempt.price_cents, amount_subtotal: attempt.price_cents, currency: "usd", metadata: attempt.request.dig("params", "metadata") }
  end

  def reverse(attempt, state = "refunded", partial: false)
    intent = OpenStruct.new(id: payment(attempt)[:payment_intent], amount: attempt.price_cents, currency: "usd", livemode: false,
      metadata: attempt.request.dig("params", "payment_intent_data", "metadata"))
    intents = Object.new
    intents.define_singleton_method(:retrieve) { |_id| intent }
    CourseCheckout.stub(:client, OpenStruct.new(v1: OpenStruct.new(payment_intents: intents))) do
      deliver({ object: "charge", payment_intent: intent.id, amount_refunded: partial ? 1 : intent.amount, amount: intent.amount },
        state == "refunded" ? "charge.refunded" : "charge.dispute.created")
    end
  end

  def deliver(object, type = "checkout.session.completed", expected: :ok, id: SecureRandom.uuid, **options)
    payload = { id: id, object: "event", type: type, livemode: false, data: { object: object }, **options }.to_json
    timestamp = Time.current
    signature = Stripe::Webhook::Signature.compute_signature(timestamp, payload, ENV.fetch("STRIPE_WEBHOOK_SECRET"))
    send_event = lambda do
      post "/api/v1/course_checkout_webhooks", params: payload,
        headers: { "Stripe-Signature" => Stripe::Webhook::Signature.generate_header(timestamp, signature), "CONTENT_TYPE" => "application/json" }
    end
    if type.start_with?("checkout.")
      items = Object.new
      price = OpenStruct.new(id: @line_item_price || @course.stripe_price_id)
      items.define_singleton_method(:list) { |_| OpenStruct.new(has_more: false, data: [ OpenStruct.new(price: price) ]) }
      sessions = OpenStruct.new(line_items: items)
      sessions.define_singleton_method(:expire) { |id| OpenStruct.new(id: id, status: "expired") }
      client = OpenStruct.new(v1: OpenStruct.new(checkout: OpenStruct.new(sessions: sessions)))
      CourseCheckout.stub(:client, client) { send_event.call }
    else
      send_event.call
    end
    assert_response expected
  end

  def assert_status(attempt, state)
    get "/api/v1/course_checkouts/#{attempt.course_purchase_id}/status", headers: auth_headers(@buyer, school_slug: "csg")
    assert_response :ok
    assert_equal state, response.parsed_body["status"]
    refute response.parsed_body["can_resume"]
    refute response.parsed_body["can_continue"]
  end
end
