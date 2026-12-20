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
        assert first.course_purchase.payment_events.sole.resolved_at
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
      { client_reference_id: "other" }, *%w[purchase_id course_attempt].map do |field|
        { metadata: session[:metadata].merge(field => "other") }
      end ].each do |change|
      assert_difference -> { CoursePaymentEvent.count } do
        deliver(session.merge(change))
      end
    end
    assert_difference -> { CoursePaymentEvent.count } do
      deliver(session, account: "acct_other")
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
    assert_nil CoursePurchase.sole.checkout_url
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
    assert_includes row.fetch("alerts").sole.fetch("message"), older.reload.stripe_payment_intent_id
    refute_includes response.body, "idempotency_key"
  end

  %w[refunded disputed].product(%w[before after]).each do |state, order|
    test "the other payment confirmed #{order} the grant is #{state} keeps the original dates" do
      first, second = two_attempts
      deliver(payment(second))
      dates = @buyer.enrollments.sole.attributes.slice("access_expires_at", "first_opened_at", "support_expires_at")
      travel 1.day do
        deliver(payment(first)) if order == "before"
        reverse(second, state)
        deliver(payment(first)) if order == "after"
      end
      purchase = first.course_purchase.reload
      assert_equal first, purchase.granting_attempt
      assert_equal TERMS_V1, purchase.purchase_terms_acceptance["text"]
      assert_equal dates, @buyer.enrollments.reload.sole.attributes.slice(*dates.keys)
      assert @buyer.enrollments.sole.active?
      message = purchase.payment_events.last.message
      [ first, second ].each { |attempt| assert_includes message, payment(attempt)[:payment_intent] }
      assert_raises(CourseCheckout::Unavailable) { start }
    end
  end

  test "a late payment leaves a newer paid purchase alone" do
    first, second = two_attempts
    reverse(second)
    third = checkout("cs_new")
    deliver(payment(third))
    enrollment = @buyer.enrollments.sole
    assert_no_changes -> { enrollment.reload.attributes } do
      travel 1.day do
        deliver(payment(first))
        assert_includes first.course_purchase.payment_events.sole.message, payment(first)[:payment_intent]
        reverse(first)
      end
    end
    assert_equal third, third.course_purchase.reload.granting_attempt
  end

  test "switching terms keeps a payment alert until checked even after a refund" do
    first, second = two_attempts
    deliver(payment(second).merge(currency: "cad"))
    deliver(payment(first))
    reverse(first)
    assert_status(first, "refunded")
    assert first.course_purchase.reload.payment_events.sole.resolved_at.nil?
    assert_raises(CourseCheckout::Unavailable) { start }
    assert_raises(ArgumentError) { CourseSales.new(@course).require_confirmation!(sales_revision: 0) }
  end

  test "a payment without access or a bank confirmation on an older purchase prevents another charge" do
    attempt = checkout("cs_wait")
    attempt.course_purchase.update!(status: "refunded")
    %w[paid processing disputed].each do |state|
      attempt.update!(outcome: state)
      assert_raises(CourseCheckout::Unavailable) { start }
    end
  end

  test "completed unpaid takes precedence over expiry but not bank failure" do
    attempt = checkout("cs_wait")
    unpaid = payment(attempt).merge(payment_status: "unpaid")
    deliver(unpaid, "checkout.session.expired")
    deliver(unpaid)
    assert_status(attempt, "processing")
    assert_raises(CourseCheckout::Unavailable) { start }
    deliver(unpaid, "checkout.session.async_payment_failed")
    deliver(unpaid)
    assert_equal "failed", attempt.reload.outcome
  end

  %w[expired refunded failed].each do |state|
    test "checkout response explains an early #{state} result" do
      with_stripe_spy do
        early = lambda do |*|
          attempt = CoursePaymentAttempt.sole
          session = OpenStruct.new(payment(attempt).merge(payment_status: "unpaid"))
          if state == "refunded"
            intent = OpenStruct.new(id: session.payment_intent, amount: attempt.price_cents, currency: "usd", livemode: false,
              metadata: attempt.request.dig("params", "payment_intent_data", "metadata"))
            intents = Object.new
            intents.define_singleton_method(:retrieve) { |_| intent }
            CourseCheckout.client.v1.payment_intents = intents
            CoursePurchaseFulfillment.revoke!(payment_intent_id: intent.id, status: "refunded")
          else
            action = state == "failed" ? :payment_failed! : :expired!
            CoursePurchaseFulfillment.public_send(action, session, event: { livemode: false })
          end
          OpenStruct.new(id: session.id, url: "https://example.test", expires_at: 1.hour.from_now.to_i)
        end
        CourseCheckout.client.v1.checkout.sessions.define_singleton_method(:create) { |*| early.call }
        assert_match(/#{state}|didn.t go through/i, assert_raises(CourseCheckout::Unavailable) { start }.message)
      end
    end
  end

  %w[expired failed].each do |outcome|
    test "a session already marked #{outcome} allows a fresh checkout" do
      attempt = checkout("cs_old")
      attempt.course_purchase.update!(status: outcome, checkout_url: nil)
      checkout("cs_new")
      assert_equal outcome, attempt.reload.outcome
    end
  end

  test "returning to a paid session gives access immediately" do
    attempt = checkout("cs_return")
    with_stripe_spy do
      session = OpenStruct.new(payment(attempt).merge(status: "complete"))
      CourseCheckout.client.v1.checkout.sessions.define_singleton_method(:retrieve) { |_| session }
      assert_raises(CourseCheckout::Unavailable) { start }
    end
    assert_status(attempt, "fulfilled")
    deliver(payment(attempt))
    assert @buyer.enrollments.sole.active?
  end

  test "checkout uses a short reference and a margin before the expiry limit" do
    params = checkout("cs_ref").request["params"]
    assert_operator params["expires_at"], :<, 24.hours.from_now.to_i
    assert_equal %w[course_attempt purchase_id], params["metadata"].keys.sort
    assert_equal %w[course_attempt course_purchase_id], params.dig("payment_intent_data", "metadata").keys.sort
  end

  test "saved identifiers survive edited metadata and a later school assignment" do
    attempt = checkout("cs_edit")
    deliver(payment(attempt).merge(metadata: { course_school: "", course_attempt: "edited" }))
    assert_status(attempt, "fulfilled")
    attempt.request["params"]["payment_intent_data"]["metadata"] = {}
    reverse(attempt)
    assert_status(attempt, "refunded")
  end

  test "payment alerts reach the admin inbox and push queue even for a legacy purchase" do
    attempt = checkout("cs_notice")
    unless SchoolContext.enabled?
      CoursePaymentAttempt.where(id: attempt.id).update_all(school_id: nil)
      CoursePurchase.where(id: attempt.course_purchase_id).update_all(school_id: nil)
      attempt.course_purchase.reload
      @course.cohort_instructor_assignments.delete_all
      Cohort.where(id: @course.id).update_all(school_id: nil)
    end
    assert_enqueued_with(job: PushNotificationJob) { deliver(payment(attempt).merge(currency: "cad")) }
    event = CoursePaymentEvent.sole
    assert event.school_id == attempt.course_purchase.school_id
    get "/api/v1/notifications", headers: auth_headers(@admin, school_slug: "csg")
    assert_response :ok
    assert_includes response.body, event.message
    assert_match(/does not have access/, event.message)
    deliveries = []
    provider = ->(_source, notifications) { deliveries << notifications.pluck(:user_id) }
    WebPushNotificationService.stub(:admin_alert, provider) do
      ExpoPushNotificationService.stub(:admin_alert, provider) do
        PushNotificationJob.perform_now("CoursePaymentEvent", event.id, Notification.where(notifiable: event).ids)
      end
    end
    assert_equal [ [ @admin.id ], [ @admin.id ] ], deliveries
  end

  test "a different account never makes a Stripe request" do
    CourseCheckout.stub(:client, -> { flunk }) do
      deliver({ payment_intent: "pi_unknown", object: "dispute" }, "charge.dispute.created", account: "acct_other")
    end
  end

  test "temporary errors retry and permanent failures leave one alert per event" do
    attempt = checkout("cs_errors")
    deliver(payment(attempt))
    dispute = { object: "dispute", payment_intent: payment(attempt)[:payment_intent] }
    missing = Stripe::InvalidRequestError.new("Missing", "id", http_status: 404)
    intents = Object.new
    CourseCheckout.stub(:client, OpenStruct.new(v1: OpenStruct.new(payment_intents: intents))) do
      [ Stripe::APIConnectionError, Stripe::APIError, Stripe::RateLimitError, Stripe::PermissionError,
        Stripe::AuthenticationError, missing, ActiveRecord::RecordNotSaved ].each_with_index do |error, index|
        intents.define_singleton_method(:retrieve) { |_| raise error }
        assert_difference -> { CoursePaymentEvent.count }, index < 3 ? 0 : 1 do
          2.times { deliver(dispute, "charge.dispute.created", id: "evt_#{index}", expected: :service_unavailable) }
        end
      end
      intents.define_singleton_method(:retrieve) { |_| raise missing }
      deliver(dispute.merge(payment_intent: "pi_unrelated"), "charge.dispute.created")
    end
  end

  test "a legacy refund lookup failure reaches the buyer’s school" do
    purchase = @course.course_purchases.create!(user: @buyer, stripe_price_id: @course.stripe_price_id,
      price_cents: @course.public_price_cents, stripe_session_id: "cs_legacy")
    intent = OpenStruct.new(id: "pi_legacy", metadata: { course_purchase_id: purchase.id.to_s })
    provider = Object.new
    provider.define_singleton_method(:retrieve) { |_| intent }
    provider.define_singleton_method(:list) { |_| raise Stripe::InvalidRequestError.new("Missing", "id", http_status: 404) }
    client = OpenStruct.new(v1: OpenStruct.new(payment_intents: provider, checkout: OpenStruct.new(sessions: provider)))
    CourseCheckout.stub(:client, client) do
      deliver({ object: "dispute", payment_intent: intent.id }, "charge.dispute.created", expected: :service_unavailable)
    end
    assert_equal @csg.id, purchase.payment_events.sole.school_id
  end

  test "a paid checkout that needs attention retries without an admin" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    attempt = checkout("cs_missing")
    @csg_buyer_membership.update_column(:state, :paused)
    NotificationDeliveryService.stub(:admin_alert, []) { deliver(payment(attempt), expected: :service_unavailable) }
    assert_equal "pending", attempt.reload.outcome
  end

  test "only this school's admin can check and clear a payment with a note" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,other-terms"
    attempt = checkout("cs_check")
    deliver(payment(attempt).merge(amount_total: 1, payment_intent: nil))
    event = CoursePaymentEvent.sole
    path = "/api/v1/course_payment_events/#{event.id}"
    other = create_user("elsewhere", :admin)
    @other_school.school_memberships.create!(user: other, role: :admin, state: :active)
    observer = create_user("observer", :student)
    @csg.school_memberships.create!(user: observer, role: :observer, state: :active)
    %w[check resolve].each do |action|
      [ @buyer, @instructor, observer, other ].each do |actor|
        post "#{path}/#{action}", headers: auth_headers(actor, school_slug: actor == other ? @other_school.slug : "csg")
        assert_includes [ 403, 404 ], response.status
      end
    end
    headers = auth_headers(@admin, school_slug: "csg")
    with_stripe_spy do
      session = OpenStruct.new(payment(attempt).merge(status: "open", payment_status: "unpaid", payment_intent: nil))
      CourseCheckout.client.v1.checkout.sessions.define_singleton_method(:retrieve) { |_| session }
      post "#{path}/check", headers: headers
      assert_response :ok
      refute response.parsed_body["can_resolve"]
      params = { revision: event.id, note: "Expired without a payment" }
      post "#{path}/resolve", params: params, headers: headers
      assert_response :unprocessable_entity
      session.status = "expired"
      post "#{path}/check", headers: headers
      assert response.parsed_body["can_resolve"]
      post "#{path}/resolve", params: params.merge(note: " "), headers: headers
      assert_response :unprocessable_entity
      post "#{path}/resolve", params: params, headers: headers
      assert_response :ok
      assert_equal @admin, event.reload.resolved_by
      assert_equal params[:note], event.resolution_note
      assert event.resolved_at
      assert_includes event.stripe_states.to_json, "expired"
      assert SchoolAuditEvent.exists?(action: "course_payment.checked", actor_id: @admin.id)
      assert_empty @buyer.enrollments
    end
  end

  test "a late duplicate on another purchase keeps access if the newer payment is refunded" do
    first, second = two_attempts
    reverse(second)
    third = checkout("cs_new")
    deliver(payment(third))
    deliver(payment(first))
    enrollment = @buyer.enrollments.sole
    assert_no_changes -> { enrollment.reload.attributes } do
      reverse(third)
    end
    assert_equal first, first.course_purchase.reload.granting_attempt
    reverse(first)
    assert enrollment.reload.dropped?
  end

  test "a check reads every payment and refuses an unrefunded extra payment" do
    first, second = two_attempts
    deliver(payment(second))
    deliver(payment(first))
    deliver(payment(first).merge(currency: "cad"))
    event = CoursePaymentEvent.unmatched.sole
    sessions = [ first, second ].to_h { |a| [ a.stripe_session_id, OpenStruct.new(payment(a).merge(status: "complete")) ] }
    intents = sessions.values.to_h do |session|
      charge = OpenStruct.new(refunded: false, amount: session.amount_total, amount_refunded: 0, disputed: false)
      [ session.payment_intent, OpenStruct.new(id: session.payment_intent, status: "succeeded", latest_charge: charge,
        amount: session.amount_total, currency: "usd") ]
    end
    stripe = Object.new
    stripe.define_singleton_method(:retrieve) { |id, *_| sessions[id] || intents.fetch(id) }
    client = OpenStruct.new(v1: OpenStruct.new(checkout: OpenStruct.new(sessions: stripe), payment_intents: stripe))
    CourseCheckout.stub(:client, client) do
      review = CoursePaymentReview.new(event)
      result = review.check
      refute result[:can_resolve]
      assert_equal 4, result[:findings].length
      charge = intents.fetch(first.reload.stripe_payment_intent_id).latest_charge
      charge.amount_refunded = charge.amount - 1
      refute review.check[:can_resolve]
      charge.amount_refunded = charge.amount
      charge.refunded = true
      assert review.check[:can_resolve]
      intents.fetch(second.reload.stripe_payment_intent_id).latest_charge.disputed = true
      assert_raises(CoursePaymentReview::Unconfirmed) do
        review.resolve!(actor: @admin, revision: event.id, note: "Checked both payments")
      end
      assert_nil event.reload.resolved_at
      assert @buyer.enrollments.sole.active?
    end
  end

  test "a payment that cannot be saved retries and leaves an alert after rollback" do
    attempt = checkout("cs_rollback")
    Enrollment.stub(:find_or_initialize_by, ->(*) { raise ActiveRecord::RecordNotSaved }) do
      2.times { deliver(payment(attempt), id: "evt_rollback", expected: :service_unavailable) }
    end
    assert_equal "pending", attempt.reload.outcome
    assert attempt.course_purchase.payment_events.sole.reviewable?
    assert_empty @buyer.enrollments
  end

  test "a completed unpaid session is processing when the buyer comes back" do
    attempt = checkout("cs_bank")
    with_stripe_spy(retrieve_status: "complete") { assert_raises(CourseCheckout::Unavailable) { start } }
    assert_status(attempt, "processing")
    assert_nil attempt.course_purchase.reload.checkout_url
  end

  test "an old school stamp in checkout metadata does not change who paid" do
    attempt = lost_response
    session = payment(attempt)
    session[:metadata] = session[:metadata].merge("course_school" => "", "course_buyer" => "old")
    deliver(session)
    assert_status(attempt, "fulfilled")
    reverse(attempt)
    assert_status(attempt, "refunded")
  end

  test "a late second payment still needs a valid membership if neither payment granted access" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    first, second = two_attempts
    @csg_buyer_membership.update_column(:state, :paused)
    deliver(payment(second))
    reverse(second)
    deliver(payment(first))
    assert first.course_purchase.reload.fulfillment_needs_attention?
    assert_empty @buyer.enrollments
  end

  test "access follows held payments after each delivery and replay" do
    sequences = %w[paid refund dispute partial].permutation.to_a +
      %w[expired unpaid failed paid].permutation.to_a +
      %w[paid second refund reverse_second].permutation.to_a +
      %w[paid second dispute partial].permutation.to_a
    sequences.each do |sequence|
      [ 1, 2 ].each do |copies|
        ApplicationRecord.transaction(requires_new: true) do
          attempts = sequence.include?("second") ? two_attempts : [ checkout("cs_one") ]
          held = []
          reversed = []
          sequence.each do |action|
            attempt = action.end_with?("second") ? attempts.last : attempts.first
            copies.times do
              case action
              when "paid", "second"
                deliver(payment(attempt))
                held |= [ attempt ] unless reversed.include?(attempt)
              when "refund", "reverse_second", "dispute"
                reverse(attempt, action == "dispute" ? "disputed" : "refunded")
                reversed |= [ attempt ]
                held.delete(attempt)
              when "partial" then reverse(attempt, partial: true)
              when "unpaid" then deliver(payment(attempt).merge(payment_status: "unpaid"))
              else
                type = action == "expired" ? "expired" : "async_payment_failed"
                deliver(payment(attempt).merge(payment_status: "unpaid"), "checkout.session.#{type}")
              end
              purchase = attempt.course_purchase.reload
              assert_operator @buyer.enrollments.count, :<=, 1
              assert_equal held.any?, @buyer.enrollments.with_read_access.exists?, sequence.inspect
              assert_equal held.any?, purchase.status == "paid"
              assert_includes held, purchase.granting_attempt if held.any?
              (held - [ purchase.granting_attempt ]).each do |extra|
                assert purchase.payment_events.exists?(event_key: "duplicate-#{extra.reference}", resolved_at: nil)
              end
            end
          end
          raise ActiveRecord::Rollback
        end
        @course.reload
      end
    end
  end

  private

  def two_attempts
    first = checkout("cs_one")
    deliver(payment(first).merge(payment_intent: nil, payment_status: "unpaid"), "checkout.session.expired")
    @course.update!(purchase_terms_text: TERMS_V2)
    [ first, checkout("cs_two") ]
  end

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
      sessions = Object.new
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
