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

  test "a limited checkout holds the last seat only until its saved expiry across all views" do
    @course.update!(seat_limit: 1)
    attempt = checkout("cs_last")
    deadline = Time.iso8601(attempt.request["requested_at"]) + 35.minutes
    assert_equal deadline.to_i, attempt.request.dig("params", "expires_at")
    assert_equal deadline, attempt.expires_at
    context = SchoolContext.from_membership(@csg_admin_membership)
    travel_to(deadline - 1.second) do
      assert PublicCourseSerializer.call(@course)[:sold_out]
      assert_equal 1, @course.seat_capacity(context: context, include_breakdown: true)[:pending_checkouts_count]
      assert @course.full_for_checkout?(user: @admin)
      refute @course.full_for_checkout?(user: @buyer)
      with_stripe_spy(retrieve_status: "open", retrieve_url: "https://example.test/original") do |calls|
        assert_equal "https://example.test/original", start
        assert_equal [ :session_retrieve ], calls
      end
    end
    @course.update!(seat_limit: nil)
    travel_to(deadline) do
      assert_equal 0, @course.seats_taken
      @course.update!(seat_limit: 1)
      refute PublicCourseSerializer.call(@course)[:sold_out]
      assert_equal 1, @course.seat_capacity(context: context)[:seats_remaining]
      refute @course.full_for_checkout?(user: @admin)
      with_stripe_spy do
        assert_raises(CourseCheckout::PurchaseTermsRequired) { CourseCheckout.start!(user: @buyer, cohort: @course) }
      end
      get "/api/v1/course_checkouts/#{attempt.course_purchase_id}/status", headers: auth_headers(@buyer, school_slug: "csg")
      assert response.parsed_body["checkout_expired"]
      assert_equal @course.purchase_terms_version, response.parsed_body.dig("purchase_terms", "version")
      refute_equal attempt.reference, checkout("cs_again").reference
    end
  end

  test "an older sessionless request keeps its saved expiry after a limit is added" do
    attempt = lost_response
    @course.update!(seat_limit: 1)
    assert_nil attempt.course_purchase.checkout_expires_at
    travel_to(attempt.expires_at - 1.second) do
      attempt.course_purchase.touch
      assert_equal 1, @course.seats_taken
    end
    travel_to(attempt.expires_at) do
      assert_equal 0, @course.seats_taken
      assert_status(attempt, "needs_help")
    end
  end

  test "only a definite first refusal releases a limited seat early" do
    @course.update!(seat_limit: 1)
    refusal
    assert_equal 0, @course.seats_taken
    with_stripe_spy do
      CourseCheckout.client.v1.checkout.sessions.define_singleton_method(:create) { |*| raise Stripe::APIConnectionError }
      assert_raises(Stripe::APIConnectionError) { start }
    end
    refusal
    assert_equal 1, @course.seats_taken
    assert_equal %w[failed pending], CoursePaymentAttempt.order(:id).pluck(:outcome)
  end

  test "a late payment after a timed release still enrolls the buyer and alerts staff" do
    @course.update!(seat_limit: 1)
    attempt = lost_response
    travel_to(attempt.expires_at + 1.second) do
      assert_equal 0, @course.seats_taken
      other = create_user("another", :student)
      @csg.school_memberships.find_or_create_by!(user: other, role: :student, state: :active)
      @course.enrollments.create!(user: other, school_id: @csg.id, curriculum_id: @course.curriculum_id, status: :active)
      deliver(payment(attempt))
      assert @buyer.enrollments.sole.active?
      assert attempt.course_purchase.reload.over_capacity?
      assert Notification.exists?(user: @admin, notifiable: attempt.course_purchase)
    end
  end

  %i[unlimited guided other].each do |kind|
    test "#{kind} checkout keeps the original expiry even if a limit is added later" do
      @course = { guided: @csg_guided, other: @other_self_paced }.fetch(kind, @course)
      @course.update!(seat_limit: 1) unless kind == :unlimited
      attempt = lost_response
      assert_equal Time.iso8601(attempt.request["requested_at"]) + 1435.minutes, attempt.expires_at
      @course.update!(seat_limit: 1)
      travel 1.hour do
        assert_equal 1, @course.seats_taken
        assert attempt.course_purchase.checkout_resumable?
      end
    end
  end

  test "no dead ends after a lost response from immediate replay through waiting and recovery" do
    @course.update!(seat_limit: 1)
    attempt = lost_response
    path = "/api/v1/course_checkouts/#{attempt.course_purchase_id}/status"
    headers = auth_headers(@buyer, school_slug: "csg")
    travel_to(attempt.expires_at - 31.minutes - 1.second) do
      get path, headers: headers
      assert response.parsed_body["can_resume"]
      sent = []
      with_stripe_spy do
        CourseCheckout.client.v1.checkout.sessions.define_singleton_method(:create) do |params, options|
          sent << [ params, options ]
          raise Stripe::APIConnectionError
        end
        assert_raises(Stripe::APIConnectionError) { start }
      end
      assert_equal [ attempt.request["params"].deep_symbolize_keys, { idempotency_key: attempt.reference } ], sent.sole
    end
    travel_to(attempt.expires_at - 31.minutes) do
      get path, headers: headers
      assert_equal [ "starting", false, false, attempt.expires_at.iso8601 ],
        response.parsed_body.values_at("status", "can_resume", "can_continue", "retry_at")
      with_stripe_spy do |calls|
        assert_match(/still being checked/, assert_raises(CourseCheckout::Unavailable) { start }.message)
        assert_empty calls
      end
      assert_equal 1, @course.seats_taken
    end
    travel_to(attempt.expires_at) do
      assert_equal 0, @course.seats_taken
      get path, headers: headers
      assert response.parsed_body["can_continue"]
      refute response.parsed_body.key?("retry_at")
      session = OpenStruct.new(payment(attempt).merge(status: "expired", payment_status: "unpaid", payment_intent: nil,
        metadata: {}, client_reference_id: attempt.reference))
      with_stripe_spy(session_id: "cs_fresh") do
        pages = []
        CourseCheckout.client.v1.checkout.sessions.define_singleton_method(:list) do |params|
          pages << params
          params[:starting_after] ? OpenStruct.new(has_more: false, data: [ session ]) :
            OpenStruct.new(has_more: true, data: [ OpenStruct.new(id: "cs_unrelated") ])
        end
        assert_match(%r{https://}, start)
        assert_equal "cs_unrelated", pages.last[:starting_after]
        assert_operator pages.first[:created][:lte] - pages.first[:created][:gte], :<, 10.minutes
      end
      assert_equal "expired", attempt.reload.outcome
      assert_equal "cs_fresh", attempt.course_purchase.reload.stripe_session_id
      assert_equal 2, CoursePaymentAttempt.count
    end
  end

  %w[paid processing failed].each do |state|
    test "a lost #{state} session binds before deciding whether to allow a new checkout" do
      @course.update!(seat_limit: 1)
      attempt = lost_response
      travel_to(attempt.expires_at) do
        with_result(attempt, "paid") do |session, intent|
          session.payment_status = "unpaid" unless state == "paid"
          intent.status = state == "failed" ? "requires_payment_method" : "processing" unless state == "paid"
          CourseCheckout.client.v1.checkout.sessions.define_singleton_method(:list) { |_| OpenStruct.new(data: [ session ], has_more: false) }
          error = assert_raises(CourseCheckout::Unavailable) { start }
          assert_equal session.id, attempt.reload.stripe_session_id
          assert_equal state, attempt.outcome
          assert_equal 1, CoursePaymentAttempt.count
          case state
          when "paid" then assert @buyer.enrollments.sole.active?
          when "processing" then assert_equal CourseCheckout::CONFIRMING, error.message
          when "failed" then assert_match(%r{https://}, start)
          end
        end
      end
    end
  end

  %w[empty denied truncated duplicate mismatch].each do |result|
    test "a #{result} session search blocks checkout and gives staff one review" do
      @course.update!(seat_limit: 1)
      attempt = lost_response
      travel_to(attempt.expires_at) do
        session = OpenStruct.new(payment(attempt).merge(status: "expired", payment_status: "unpaid", payment_intent: nil))
        session.amount_total = 1 if result == "mismatch"
        calls = 0
        with_stripe_spy do |sent|
          CourseCheckout.client.v1.checkout.sessions.define_singleton_method(:list) do |_|
            calls += 1
            raise Stripe::PermissionError if result == "denied"
            data = { "empty" => [], "duplicate" => [ session, session ] }.fetch(result, [ session ])
            OpenStruct.new(data: data, has_more: result == "truncated")
          end
          2.times { assert_equal CourseCheckout::REVIEW, assert_raises(CourseCheckout::Unavailable) { start }.message }
          assert_empty sent
        end
        assert_equal(result == "truncated" ? 3 : 1, calls)
        assert_nil attempt.reload.stripe_session_id
        assert_equal 0, @course.seats_taken
        assert_status(attempt, "needs_help")
        assert Notification.exists?(user: @admin, notifiable: attempt.course_purchase.payment_events.unmatched.sole)
      end
    end
  end

  test "a Stripe outage during the search lets the buyer try again without an alert" do
    @course.update!(seat_limit: 1)
    attempt = lost_response
    travel_to(attempt.expires_at) do
      searching(-> { raise Stripe::APIConnectionError }) { assert_raises(Stripe::APIConnectionError) { start } }
      assert_equal "pending", attempt.reload.outcome
      refute CoursePaymentEvent.exists?
      searching([]) { assert_raises(CourseCheckout::Unavailable) { start } }
      review = CoursePaymentReview.new(CoursePaymentEvent.unmatched.sole)
      searching(-> { raise Stripe::APIConnectionError }) { assert_raises(Stripe::APIConnectionError) { review.check } }
    end
  end

  test "a checkout Stripe has not closed yet alerts staff only after a few minutes" do
    @course.update!(seat_limit: 1)
    attempt = lost_response
    open = OpenStruct.new(payment(attempt).merge(status: "open", payment_status: "unpaid", payment_intent: nil))
    travel_to(attempt.expires_at + 1.minute) do
      searching([ open ]) { assert_equal CourseCheckout::CHECKING, assert_raises(CourseCheckout::Unavailable) { start }.message }
      refute CoursePaymentEvent.exists?
    end
    travel_to(attempt.expires_at + 11.minutes) do
      searching([ open ]) do
        assert_equal CourseCheckout::REVIEW, assert_raises(CourseCheckout::Unavailable) { start }.message
        CourseCheckout.client.v1.checkout.sessions.define_singleton_method(:retrieve) { |_| open }
        result = CoursePaymentReview.new(CoursePaymentEvent.unmatched.sole).check
        refute result[:can_resolve]
        assert_match(/#{open.id} · Checkout may still accept a payment/, result[:findings].sole)
      end
    end
  end

  test "a payment event that lands during the search settles the checkout without an alert" do
    @course.update!(seat_limit: 1)
    attempt = lost_response
    travel_to(attempt.expires_at) do
      landed = -> {
        # What the expiry event saves. Its request cannot run inside the Stripe stub.
        CoursePaymentAttempt.find(attempt.id).tap { |saved| saved.update!(stripe_session_id: "cs_recovered") }.finish!("expired")
        []
      }
      searching(landed) { assert_match(/Checkout expired/, assert_raises(CourseCheckout::Unavailable) { start }.message) }
      refute CoursePaymentEvent.unmatched.exists?
      assert_match(%r{https://}, start_again)
    end
  end

  test "a request that never left starts over without a search or an alert" do
    @course.update!(seat_limit: 1)
    attempt = lost_response
    attempt.update!(sends: 0)
    travel_to(attempt.expires_at) do
      assert_match(%r{https://}, start_again)
      assert_equal "failed", attempt.reload.outcome
      refute CoursePaymentEvent.exists?
    end
  end

  test "staff clear an empty search and the buyer can start again, with a late payment still matched" do
    @course.update!(seat_limit: 1)
    attempt = lost_response
    travel_to(attempt.expires_at) do
      searching([]) do
        assert_equal CourseCheckout::REVIEW, assert_raises(CourseCheckout::Unavailable) { start }.message
        review = CoursePaymentReview.new(CoursePaymentEvent.unmatched.sole)
        result = review.check
        assert result[:can_resolve], result.inspect
        assert_match(/#{attempt.reference} · Stripe has no checkout/, result[:findings].sole)
        assert_equal "pending", attempt.reload.outcome
        review.resolve!(actor: @admin, revision: result[:revision], note: "No checkout in Stripe")
      end
      assert_equal "failed", attempt.reload.outcome
      assert attempt.course_purchase.reload.resolved_for_test_release?
      assert_match(%r{https://}, start_again)
      assert_equal 2, CoursePaymentAttempt.count
      deliver(payment(attempt))
      assert_equal "cs_recovered", attempt.reload.stripe_session_id
      assert @buyer.enrollments.sole.active?
    end
  end

  %w[expired paid processing failed refunded unclear waiting].each do |state|
    test "the staff check looks up a lost checkout that is #{state}" do
      @course.update!(seat_limit: 1)
      attempt = lost_response
      event = CoursePaymentEvent.unmatched!(attempt.course_purchase, attempt.reference, "Check payment.")
      travel_to(attempt.expires_at - (state == "waiting" ? 1.minute : 0)) do
        with_result(attempt, state == "refunded" ? "refunded" : "paid") do |session, intent|
          session.payment_status = "unpaid" if state.in?(%w[expired processing failed])
          intent.status = "processing" if state == "processing"
          session.status = "expired" if state == "expired"
          session.payment_intent = nil if state == "expired"
          intent.status = "requires_payment_method" if state == "failed"
          CourseCheckout.client.v1.checkout.sessions.define_singleton_method(:list) do |_|
            raise "searched early" if state == "waiting"
            # The list can lag behind the checkout itself.
            listed = state == "expired" ? OpenStruct.new(session.to_h.merge(status: "open")) : session
            OpenStruct.new(data: state == "unclear" ? [ session, session ] : [ listed ], has_more: false)
          end
          review = CoursePaymentReview.new(event)
          result = review.check
          assert_equal state.in?(%w[expired failed refunded]), result[:can_resolve], result.inspect
          assert_nil attempt.reload.stripe_session_id
          release = -> { review.resolve!(actor: @admin, revision: result[:revision], note: "Checked Stripe") }
          if result[:can_resolve]
            release.call
            assert_equal [ state, session.id ], attempt.reload.values_at(:outcome, :stripe_session_id)
            assert_equal state, attempt.course_purchase.reload.status
            if state == "failed"
              get "/api/v1/course_checkouts/#{attempt.course_purchase_id}/status", headers: auth_headers(@buyer, school_slug: "csg")
              assert response.parsed_body["bank_failed"]
            end
          else
            assert_raises(CoursePaymentReview::Unconfirmed, &release)
            assert_equal "pending", attempt.reload.outcome
          end
        end
      end
    end
  end

  %w[expired paid].each do |state|
    test "a late #{state} event answers the alert about a lost checkout" do
      @course.update!(seat_limit: 1)
      attempt = lost_response
      travel_to(attempt.expires_at) do
        searching([]) { assert_raises(CourseCheckout::Unavailable) { start } }
        event = CoursePaymentEvent.unmatched.sole
        object = payment(attempt)
        object.merge!(payment_intent: nil, payment_status: "unpaid") if state == "expired"
        deliver(object, "checkout.session.#{state == "paid" ? "completed" : "expired"}")
        assert event.reload.resolved_at
        assert_equal state, attempt.reload.outcome
        state == "paid" ? assert(@buyer.enrollments.sole.active?) : assert_match(%r{https://}, start_again)
      end
    end
  end

  test "a bank payment confirmed after expiry blocks a second payment without holding the seat" do
    @course.update!(seat_limit: 1)
    attempt = checkout("cs_bank")
    travel_to(attempt.expires_at + 1.minute) do
      deliver(payment(attempt).merge(payment_intent: nil, payment_status: "unpaid"), "checkout.session.expired")
      deliver(payment(attempt).merge(payment_status: "unpaid"))
      assert_equal "processing", attempt.reload.outcome
      assert_equal 0, @course.seats_taken
      with_result(attempt, "paid") do |session, intent|
        session.payment_status = "unpaid"
        intent.status = "processing"
        assert_equal CourseCheckout::CONFIRMING, assert_raises(CourseCheckout::Unavailable) { start }.message
      end
      assert_status(attempt, "processing")
    end
  end

  test "a returning buyer hears the class is full before any terms" do
    @course.update!(seat_limit: 1)
    attempt = checkout("cs_old")
    travel_to(attempt.expires_at) do
      deliver(payment(attempt).merge(payment_intent: nil, payment_status: "unpaid"), "checkout.session.expired")
      other = create_user("another", :student)
      @csg.school_memberships.find_or_create_by!(user: other, role: :student, state: :active)
      seat = @course.enrollments.create!(user: other, school_id: @csg.id, curriculum_id: @course.curriculum_id, status: :active)
      with_stripe_spy do
        assert_raises(CourseCheckout::CohortFull) { CourseCheckout.start!(user: @buyer, cohort: @course) }
      end
      assert_status(attempt, "failed")
      assert response.parsed_body["sold_out"]
      refute response.parsed_body.key?("purchase_terms")
      seat.update!(status: :dropped)
      get "/api/v1/course_checkouts/#{attempt.course_purchase_id}/status", headers: auth_headers(@buyer, school_slug: "csg")
      refute response.parsed_body.key?("sold_out")
      assert response.parsed_body["purchase_terms"]
    end
  end

  test "an open answer arriving after expiry cannot send the buyer to stale checkout" do
    @course.update!(seat_limit: 1)
    attempt = checkout("cs_old")
    with_stripe_spy do
      clock = self
      CourseCheckout.client.v1.checkout.sessions.define_singleton_method(:retrieve) do |id|
        clock.travel_to(attempt.expires_at)
        OpenStruct.new(id: id, status: "open", payment_status: "unpaid", url: "https://example.test/old")
      end
      assert_match(/Try again/, assert_raises(CourseCheckout::Unavailable) { start }.message)
      assert_equal 0, @course.seats_taken
    end
  end

  test "a slow send that returns after expiry cannot extend the hold or return its URL" do
    @course.update!(seat_limit: 1)
    with_stripe_spy do
      clock = self
      CourseCheckout.client.v1.checkout.sessions.define_singleton_method(:create) do |params, _|
        clock.travel_to(Time.at(params[:expires_at]))
        OpenStruct.new(id: "cs_slow", expires_at: 1.hour.from_now.to_i, url: "https://example.test/old")
      end
      assert_match(/Try again/, assert_raises(CourseCheckout::Unavailable) { start }.message)
      assert_equal 0, @course.seats_taken
      assert_equal "cs_slow", CoursePaymentAttempt.sole.stripe_session_id
    end
  end

  test "a signed payment at the deadline wins over expiry in either event order" do
    @course.update!(seat_limit: 1)
    %w[expired paid].permutation.each do |events|
      ApplicationRecord.transaction(requires_new: true) do
        attempt = lost_response
        travel_to(attempt.expires_at) do
          events.each do |event|
            if event == "paid"
              deliver(payment(attempt))
            else
              deliver(payment(attempt).merge(payment_intent: nil, payment_status: "unpaid"), "checkout.session.expired")
            end
          end
          assert_equal "paid", attempt.reload.outcome
          assert_equal 1, @course.seats_taken
          assert @buyer.enrollments.reload.sole.active?
        end
        raise ActiveRecord::Rollback
      end
    end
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
    with_stripe_spy(retrieve_status: "complete") { assert_raises(CourseCheckout::Unavailable) { start } }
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
    previous = ENV["PLATFORM_OWNER_USER_ID"]
    ENV["PLATFORM_OWNER_USER_ID"] = @admin.id.to_s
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
  ensure
    ENV["PLATFORM_OWNER_USER_ID"] = previous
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
      with_stripe_spy(retrieve_status: "complete") { assert_raises(CourseCheckout::Unavailable) { start } }
    end
  end

  test "completed unpaid takes precedence over expiry but not bank failure" do
    attempt = checkout("cs_wait")
    unpaid = payment(attempt).merge(payment_status: "unpaid")
    deliver(unpaid, "checkout.session.expired")
    deliver(unpaid)
    assert_status(attempt, "processing")
    with_stripe_spy(retrieve_status: "complete") { assert_raises(CourseCheckout::Unavailable) { start } }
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
            CoursePurchaseFulfillment.revoke!(payment_intent_id: intent.id, status: "refunded", event: { livemode: false })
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
    with_result(attempt, "paid") do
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

  test "a payment nobody can identify reaches only the platform owner" do
    previous = ENV["PLATFORM_OWNER_USER_ID"]
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,other-terms"
    owner = create_user("owner", :admin)
    membership = @csg.school_memberships.create!(user: owner, role: :admin, state: :active)
    ENV["PLATFORM_OWNER_USER_ID"] = owner.id.to_s
    deliver({ object: "checkout.session", id: "cs_unknown", payment_intent: "pi_unknown", mode: "payment", livemode: false,
      payment_status: "paid", metadata: { course_attempt: "unknown" } })
    event = CoursePaymentEvent.sole
    notification = Notification.where(notifiable: event).sole
    assert_equal [ owner.id, nil, nil ], [ notification.user_id, notification.school_id, event.school_id ]
    assert_includes Notification.visible_to(owner, context: SchoolContext.from_membership(membership)), notification
    refute_includes Notification.visible_to(@admin, context: SchoolContext.from_membership(@csg_admin_membership)), notification
    deliveries = []
    provider = ->(_source, notifications) { deliveries << notifications.pluck(:user_id) }
    WebPushNotificationService.stub(:admin_alert, provider) do
      ExpoPushNotificationService.stub(:admin_alert, provider) do
        PushNotificationJob.perform_now("CoursePaymentEvent", event.id, [ notification.id ])
      end
    end
    assert_equal [ [ owner.id ], [ owner.id ] ], deliveries
  ensure
    ENV["PLATFORM_OWNER_USER_ID"] = previous
  end

  test "a closed inquiry on a refunded payment never restores access, whichever event arrives first" do
    attempt = checkout("cs_inquiry")
    deliver(payment(attempt))
    reverse(attempt, "disputed")
    reverse(attempt, "warning_closed", refunded: attempt.price_cents)
    assert_equal [ "refunded", "refunded" ], [ attempt.reload.outcome, attempt.course_purchase.reload.status ]
    assert @buyer.enrollments.sole.dropped?
    assert_empty CoursePaymentEvent.where("event_key LIKE 'transfer-%'")
    reverse(attempt)
    assert @buyer.enrollments.sole.dropped?
  end

  test "a partial refund keeps access when the dispute closes in the school’s favor" do
    attempt = checkout("cs_partial_win")
    deliver(payment(attempt))
    reverse(attempt, "disputed")
    reverse(attempt, "won", refunded: 1)
    assert_equal "paid", attempt.reload.outcome
    assert @buyer.enrollments.sole.active?
  end

  test "returning after a dispute closed in the school’s favor gives access" do
    attempt = checkout("cs_cleared")
    with_result(attempt, "disputed") do
      CourseCheckout.client.v1.disputes.define_singleton_method(:list) { |_| OpenStruct.new(data: [ OpenStruct.new(status: "won") ]) }
      assert_match(/already in your library/, assert_raises(CourseCheckout::Unavailable) { start }.message)
    end
    assert_equal "paid", attempt.reload.outcome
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
      answer = CourseCheckout.client.v1.checkout.sessions.method(:retrieve)
      CourseCheckout.client.v1.checkout.sessions.define_singleton_method(:retrieve) { |_| raise Stripe::APIConnectionError }
      %w[check resolve].each do |action|
        post "#{path}/#{action}", params: params, headers: headers
        assert_response :service_unavailable
      end
      assert_nil event.reload.resolved_at
      CourseCheckout.client.v1.checkout.sessions.define_singleton_method(:retrieve, answer)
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
      %w[check resolve].each do |action|
        post "#{path}/#{action}", params: params, headers: headers
        assert_response :conflict
      end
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
      [ session.payment_intent, OpenStruct.new(id: session.payment_intent, status: "succeeded", latest_charge: charge, livemode: false,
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
      refute review.check[:can_resolve]
      CoursePurchaseFulfillment.revoke!(payment_intent_id: first.stripe_payment_intent_id, status: "refunded", event: { livemode: false })
      assert review.check[:can_resolve]
      intents.fetch(second.reload.stripe_payment_intent_id).latest_charge.disputed = true
      client.v1.disputes = Object.new
      client.v1.disputes.define_singleton_method(:list) { |_| OpenStruct.new(data: [ OpenStruct.new(status: "lost") ]) }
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
      %w[paid second dispute partial].permutation.to_a +
      [ %w[paid second dispute won], %w[second paid dispute won] ] +
      %w[won lost warning_closed].flat_map { |result| [ [ "paid", "dispute", result, result ], [ "dispute", "refund", result, "paid" ] ] }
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
              when "won", "warning_closed", "lost"
                reverse(attempt, action)
                if action != "lost" && !sequence.include?("refund")
                  reversed.delete(attempt)
                  held |= [ attempt ]
                end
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

  test "returning to a reversed payment never enrolls the buyer" do
    %w[refunded disputed].each do |state|
      ApplicationRecord.transaction(requires_new: true) do
        attempt = checkout("cs_return")
        with_result(attempt, state) do |_, intent|
          intent.metadata = {}
          assert_raises(CourseCheckout::Unavailable) { start }
        end
        assert_equal state, attempt.reload.outcome
        assert_empty @buyer.enrollments
        raise ActiveRecord::Rollback
      end
    end
  end

  test "a returned payment with a different total needs review" do
    attempt = checkout("cs_total")
    with_result(attempt, "paid") do |_, intent|
      intent.amount = 1
      assert_equal CourseCheckout::REVIEW, assert_raises(CourseCheckout::Unavailable) { start }.message
    end
    assert_empty @buyer.enrollments
    assert attempt.course_purchase.reload.unmatched_payment?
  end

  test "a refund still matches a payment with the wrong total and edited purchase metadata" do
    attempt = checkout("cs_wrong")
    deliver(payment(attempt).merge(currency: "cad", amount_total: 1))
    assert_empty @buyer.enrollments
    reverse(attempt, amount: 1, currency: "cad")
    assert_equal "refunded", attempt.reload.outcome
    attempt.request["params"]["payment_intent_data"]["metadata"]["course_purchase_id"] = "123"
    reverse(attempt)
    assert_equal 1, CoursePaymentEvent.unmatched.count
  end

  test "a successful retry settles only its own alert" do
    attempt = checkout("cs_retry")
    %w[evt_retry evt_other evt_retry].each { |id| deliver(payment(attempt).merge(amount_total: 1), id: id) }
    assert_equal 2, CoursePaymentEvent.unmatched.count
    deliver(payment(attempt), id: "evt_retry")
    assert_equal "unmatched-evt_other", CoursePaymentEvent.unmatched.sole.event_key
  end

  test "a refunded renewal allows another purchase" do
    deliver(payment(checkout("cs_first")))
    @buyer.enrollments.sole.update!(access_expires_at: 1.day.ago)
    renewal = checkout("cs_renewal")
    deliver(payment(renewal))
    reverse(renewal)
    assert_equal "cs_again", checkout("cs_again").stripe_session_id
  end

  test "a legacy payment with removed access stops another charge and alerts staff" do
    attempt = checkout("cs_old")
    deliver(payment(attempt))
    attempt.delete
    @buyer.enrollments.sole.update!(status: :dropped)
    with_stripe_spy { assert_raises(CourseCheckout::Unavailable) { start } }
    assert CoursePaymentEvent.unmatched.exists?
  end

  test "another payment gives access once membership is restored" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    first, second = two_attempts
    @csg_buyer_membership.update_column(:state, :paused)
    deliver(payment(second))
    @csg_buyer_membership.update_column(:state, :active)
    deliver(payment(first))
    assert @buyer.enrollments.sole.active?
    assert first.course_purchase.reload.granting_attempt
    assert_match(/refund only/, CoursePaymentEvent.unresolved.sole.message)
  end

  test "neither payment gives access during a membership pause" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    first, second = two_attempts
    @csg_buyer_membership.update_column(:state, :paused)
    deliver(payment(second))
    deliver(payment(first))
    assert_match(/neither.*membership/i, CoursePaymentEvent.unresolved.last.message)
    assert_empty @buyer.enrollments
  end

  test "staff hear about an ineligible paid course" do
    attempt = checkout("cs_ineligible")
    purchase = attempt.course_purchase
    purchase.update_column(:terms_snapshot, purchase.terms_snapshot.merge("cohort_type" => "alumni"))
    deliver(payment(attempt))
    assert attempt.course_purchase.reload.fulfillment_needs_attention?
    assert_match(/cannot be sold/, CoursePaymentEvent.unmatched.sole.message)
    assert_equal [ "Paid checkout needs attention" ], Notification.where(notifiable: purchase).distinct.pluck(:title)
    assert_equal "needs_attention", purchase.reload.checkout_state
    get "/api/v1/course_checkouts/#{purchase.id}/status", headers: auth_headers(@buyer, school_slug: "csg")
    assert_equal "needs_help", response.parsed_body["status"]
  end

  test "staff can record a missed bank failure while clearing an alert" do
    attempt = checkout("cs_late_failure")
    with_result(attempt, "paid") do |session, intent|
      session.payment_status = "unpaid"
      intent.status = "canceled"
      intent.latest_charge = nil
      event = CoursePaymentEvent.unmatched!(attempt.course_purchase, "evt_late", "Check payment.")
      assert_equal CourseCheckout::REVIEW, assert_raises(CourseCheckout::Unavailable) { start }.message
      CoursePaymentReview.new(event).resolve!(actor: @admin, revision: event.id, note: "Bank payment failed")
      assert_equal "failed", attempt.reload.outcome
      assert_match(%r{\Ahttps://}, start)
    end
  end

  test "a bank failure saved on the purchase offers another checkout" do
    attempt = checkout("cs_bank")
    deliver(payment(attempt).merge(payment_status: "unpaid"))
    attempt.course_purchase.update!(status: "failed")
    assert_equal "failed", attempt.course_purchase.reload.checkout_state
    assert_equal "cs_again", checkout("cs_again").stripe_session_id
  end

  test "a paid return reports a temporary failure if the enrollment cannot be saved" do
    attempt = checkout("cs_save")
    with_result(attempt, "paid") do
      [ ActiveRecord::RecordNotSaved, CoursePaymentEvent::DeliveryFailed ].each do |error|
        Enrollment.stub(:find_or_initialize_by, ->(*) { raise error }) do
          post "/api/v1/course_checkouts", params: { cohort_id: @course.id }, headers: auth_headers(@buyer, school_slug: "csg")
          assert_response :service_unavailable
          assert_equal "Checkout is temporarily unavailable", response.parsed_body["error"]
          assert_equal "pending", attempt.reload.outcome
        end
      end
    end
  end

  test "a dispute win restores the original dates even after a late notice" do
    attempt = checkout("cs_win")
    deliver(payment(attempt))
    enrollment = @buyer.enrollments.sole
    dates = enrollment.attributes.slice("first_opened_at", "access_expires_at", "support_expires_at")
    reverse(attempt, "disputed")
    travel 1.day do
      reverse(attempt, "won")
      reverse(attempt, "won", type: "charge.dispute.created")
    end
    assert enrollment.reload.active?
    assert_equal dates, enrollment.attributes.slice(*dates.keys)
    message = attempt.course_purchase.payment_events.sole.message
    assert_match(/closed in the school’s favor/, message)
    refute_match(/reversed/, message)
  end

  test "access waits until every dispute on a payment is cleared" do
    attempt = checkout("cs_two_disputes")
    deliver(payment(attempt))
    reverse(attempt, "disputed")
    reverse(attempt, "won", disputes: %w[won needs_response])
    assert_equal "disputed", attempt.reload.outcome
    refute attempt.course_purchase.live_access?
    reverse(attempt, "won", disputes: %w[won warning_closed])
    assert_equal "paid", attempt.reload.outcome
    assert attempt.course_purchase.live_access?
  end

  test "a missed bank failure lets the buyer try again without staff" do
    attempt = checkout("cs_missed")
    deliver(payment(attempt).merge(payment_status: "unpaid"))
    with_result(attempt, "paid") do |session, intent|
      session.payment_status = "unpaid"
      intent.status = "requires_payment_method"
      intent.latest_charge = nil
      assert_match(/didn’t go through/, assert_raises(CourseCheckout::Unavailable) { start }.message)
      assert_equal "failed", attempt.reload.outcome
      assert_empty attempt.course_purchase.payment_events
      assert_match(%r{\Ahttps://}, start)
    end
  end

  test "payment review asks for a refund when the total is wrong" do
    attempt = checkout("cs_total")
    deliver(payment(attempt).merge(amount_total: 1, amount_subtotal: 1), id: "evt_total")
    with_result(attempt, "paid") do |_session, intent|
      intent.amount = 1
      result = CoursePaymentReview.new(attempt.course_purchase.payment_events.sole).check
      refute result[:can_resolve]
      assert_match(/total does not match.*refund/i, result[:findings].join(" "))
    end
  end

  test "a dispute won before a delayed notice stays paid during review" do
    attempt = checkout("cs_winner")
    deliver(payment(attempt))
    reverse(attempt, "disputed")
    reverse(attempt, "won")
    event = CoursePaymentEvent.unmatched!(attempt.course_purchase, "evt_review", "Review payment.")
    with_result(attempt, "disputed") do
      disputes = Object.new
      disputes.define_singleton_method(:list) { |_| OpenStruct.new(data: [ OpenStruct.new(status: "won") ], has_more: false) }
      CourseCheckout.client.v1.disputes = disputes
      assert CoursePaymentReview.new(event).check[:can_resolve]
    end
  end

  test "payment review distinguishes a missing refund from removed access" do
    attempt = checkout("cs_review")
    deliver(payment(attempt))
    event = CoursePaymentEvent.unmatched!(attempt.course_purchase, "evt_check", "Check payment.")
    @buyer.enrollments.sole.update!(status: :dropped)
    with_result(attempt, "paid") do
      event.course_purchase.stub(:with_lock, ->(*) { flunk "The preview should not lock the purchase" }) do
        assert_match(/restore/i, CoursePaymentReview.new(event).check[:findings].join)
      end
    end
    with_result(attempt, "refunded") { assert_match(/resend.*refund/i, CoursePaymentReview.new(event).check[:findings].join) }
  end

  # Each row pairs the local outcome with a possible Stripe snapshot. An open
  # checkout has no completed charge. Failed bank payments require a completed
  # unpaid session. Only a paid attempt can grant access. A reversal may arrive
  # before the grant or remove an existing enrollment. A second purchase here
  # follows a refund. Separate event-order tests cover simultaneous payments.
  test "no dead ends before or after payment review" do
    rows = [
      %w[pending open requires_payment_method never],
      %w[pending expired canceled never],
      %w[pending expired requires_payment_method never],
      %w[expired expired canceled never],
      %w[expired expired requires_payment_method never],
      %w[failed complete canceled never],
      %w[failed complete requires_payment_method never],
      %w[pending complete requires_payment_method never],
      %w[pending complete canceled never],
      %w[processing complete requires_payment_method never],
      %w[processing complete canceled never],
      %w[pending complete processing never],
      %w[processing complete processing never],
      %w[pending complete paid never],
      %w[processing complete paid never],
      %w[pending complete disputed never],
      %w[processing complete disputed never],
      %w[pending complete refunded never],
      %w[processing complete refunded never],
      %w[expired complete refunded never],
      %w[failed complete refunded never],
      %w[paid complete paid live],
      %w[paid complete paid ended],
      %w[paid complete paid removed],
      %w[paid complete refunded live],
      %w[paid complete disputed live],
      %w[refunded complete refunded removed],
      %w[refunded complete refunded never],
      %w[disputed complete disputed removed],
      %w[disputed complete disputed never]
    ]
    rows.product(%w[none open released prior_release], [ 1, 2 ]).each do |row, alert, count|
      outcome, session_state, payment_state, access = row
      label = [ *row, alert, count ].join(" ")
      ApplicationRecord.transaction(requires_new: true) do
        reverse(checkout("cs_previous")) if count == 2
        attempt = checkout("cs_review")
        purchase = attempt.course_purchase
        setup_payment(attempt, outcome, access)
        assert_equal count, purchase.related_purchases.count, label
        with_result(attempt, payment_state) do |session, intent|
          session.status = session_state
          session.url = "https://example.test/resume" if session_state == "open"
          if payment_state.in?(%w[processing requires_payment_method canceled])
            session.payment_status = "unpaid"
            intent.status = payment_state
            intent.latest_charge = nil
          end
          if alert == "prior_release"
            CoursePaymentEvent.report!(purchase, "unmatched-prior", "Previous payment check.",
              resolved_at: Time.current, resolved_by: @admin, resolution_note: "Checked earlier checkout.", stripe_states: [])
          elsif alert != "none"
            event = CoursePaymentEvent.unmatched!(purchase, "evt_review", "Check payment.")
            review = CoursePaymentReview.new(event)
            result = review.check
            safe = session_state == "expired" || outcome.in?(%w[failed refunded disputed]) ||
              (payment_state.in?(%w[refunded requires_payment_method canceled]) && outcome != "paid" && session_state != "open") ||
              (outcome == "paid" && payment_state == "paid" && access != "removed")
            assert_equal safe, result[:can_resolve], [ label, result ].inspect
            assert_equal outcome, attempt.reload.outcome, label
            if alert == "released"
              before = @buyer.enrollments.reload.map(&:attributes)
              release = -> { review.resolve!(actor: @admin, revision: result[:revision], note: "Checked Stripe") }
              if safe
                release.call
                assert event.reload.resolved_at, label
                assert_equal "refunded", attempt.reload.outcome if payment_state == "refunded"
                assert_equal "failed", attempt.reload.outcome if session_state == "complete" && payment_state.in?(%w[requires_payment_method canceled])
              else
                assert_raises(CoursePaymentReview::Unconfirmed, label, &release)
              end
              assert_equal before, @buyer.enrollments.reload.map(&:attributes), label
            end
          end
          assert_checkout_path(purchase, attempt, payment_state, label)
        end
        raise ActiveRecord::Rollback
      end
      @course.reload
    end
  end

  private

  def setup_payment(attempt, outcome, access)
    case outcome
    when "paid", "disputed", "refunded"
      deliver(payment(attempt)) unless access == "never"
      reverse(attempt, outcome) unless outcome == "paid"
      @buyer.enrollments.sole.update!(status: :dropped) if access == "removed"
      @buyer.enrollments.sole.update!(access_expires_at: 1.day.ago) if access == "ended"
    when "processing", "failed", "expired"
      type = { "failed" => "async_payment_failed", "expired" => "expired", "processing" => "completed" }.fetch(outcome)
      deliver(payment(attempt).merge(payment_status: "unpaid"), "checkout.session.#{type}")
    end
    assert_equal outcome, attempt.reload.outcome
  end

  def assert_checkout_path(purchase, attempt, payment_state, label)
    url = start
    assert_match(%r{\Ahttps://}, url, label)
    refute purchase.reload.live_access?, label
    refute purchase.payment_events.unresolved.exists?, label
    refute attempt.reload.outcome.in?(%w[processing paid disputed]) && !purchase.term_ended?, label
  rescue CourseCheckout::Unavailable => error
    purchase.reload
    attempt.reload
    if purchase.live_access?
      assert_match(/already in your library/, error.message, label)
    elsif purchase.payment_events.unresolved.exists? || attempt.outcome == "disputed"
      assert_equal CourseCheckout::REVIEW, error.message, label
    elsif payment_state == "processing"
      assert_equal CourseCheckout::CONFIRMING, error.message, label
    elsif attempt.outcome.in?(%w[refunded failed])
      assert_match(attempt.outcome == "refunded" ? /refunded/ : /didn’t go through/, error.message, label)
      assert_match(%r{\Ahttps://}, start, label)
    else
      flunk "#{label} left the buyer blocked: #{error.message}"
    end
  end


  def with_result(attempt, state)
    session = OpenStruct.new(payment(attempt).merge(status: "complete"))
    charge = OpenStruct.new(amount: attempt.price_cents, refunded: state == "refunded",
      amount_refunded: state == "refunded" ? attempt.price_cents : 0, disputed: state == "disputed")
    intent = OpenStruct.new(id: session.payment_intent, amount: attempt.price_cents, currency: "usd", livemode: false,
      status: "succeeded", latest_charge: charge, metadata: attempt.request.dig("params", "payment_intent_data", "metadata"))
    with_stripe_spy(session_id: "cs_next") do
      stripe = CourseCheckout.client.v1
      stripe.checkout.sessions.define_singleton_method(:retrieve) { |_| session }
      stripe.disputes = Object.new
      stripe.disputes.define_singleton_method(:list) { |_| OpenStruct.new(data: [ OpenStruct.new(status: "needs_response") ]) }
      stripe.payment_intents = Object.new
      stripe.payment_intents.define_singleton_method(:retrieve) { |_, *_| intent }
      yield session, intent
    end
  end


  def two_attempts
    first = checkout("cs_one")
    deliver(payment(first).merge(payment_intent: nil, payment_status: "unpaid"), "checkout.session.expired")
    @course.update!(purchase_terms_text: TERMS_V2)
    [ first, checkout("cs_two") ]
  end

  def start
    CourseCheckout.start!(user: @buyer, cohort: @course, purchase_terms_version: @course.purchase_terms_version, confirmed_adult: true)
  end

  def start_again
    with_stripe_spy(session_id: "cs_fresh") { start }
  end

  def searching(data)
    with_stripe_spy do
      CourseCheckout.client.v1.checkout.sessions.define_singleton_method(:list) do |_|
        OpenStruct.new(data: data.respond_to?(:call) ? data.call : data, has_more: false)
      end
      yield
    end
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
      mode: "payment", livemode: false, client_reference_id: attempt.request&.dig("params", "client_reference_id") || attempt.course_purchase_id.to_s, payment_status: "paid",
      amount_total: attempt.price_cents, amount_subtotal: attempt.price_cents, currency: "usd", metadata: attempt.request.dig("params", "metadata") }
  end

  def reverse(attempt, state = "refunded", partial: false, amount: attempt.price_cents, currency: "usd", type: nil, disputes: [ state ], refunded: 0)
    intent = OpenStruct.new(id: payment(attempt)[:payment_intent], amount: amount, currency: currency, livemode: false,
      metadata: attempt.request.dig("params", "payment_intent_data", "metadata"), latest_charge: "ch_example")
    charge = OpenStruct.new(amount: amount, amount_refunded: refunded, refunded: refunded == amount)
    intents = Object.new
    intents.define_singleton_method(:retrieve) do |_id, options = {}|
      options[:expand] == [ "latest_charge" ] ? OpenStruct.new(**intent.to_h, latest_charge: charge) : intent
    end
    listed = OpenStruct.new(data: disputes.map { |status| OpenStruct.new(status: status) })
    disputes = Object.new
    disputes.define_singleton_method(:list) { |_| listed }
    type ||= state == "disputed" ? "charge.dispute.created" : "charge.dispute.closed"
    CourseCheckout.stub(:client, OpenStruct.new(v1: OpenStruct.new(payment_intents: intents, disputes: disputes))) do
      deliver({ object: "charge", id: "dp_example", payment_intent: intent.id, amount_refunded: partial ? 1 : intent.amount, amount: intent.amount },
        state == "refunded" ? "charge.refunded" : type)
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
