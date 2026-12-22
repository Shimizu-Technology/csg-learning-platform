require "test_helper"
require "minitest/mock"
require "ostruct"
require_relative "../support/course_checkout_fixtures"

class CoursePaymentAttemptsTest < ActionDispatch::IntegrationTest
  NO_ACCESS_NOTE = "The learner doesn’t have access now. Restore it if they should."
  include CourseCheckoutFixtures

  setup do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @env["ACTIVE_SCHOOL_SLUGS"]
    @course = @csg_self_paced
  end

  test "a late payment on another purchase respects staff removal during a paid period" do
    late, canceled = two_attempts
    reverse(canceled)
    holder = checkout("cs_holder")
    deliver(payment(holder))
    enrollment = @buyer.enrollments.sole
    enrollment.update!(status: :dropped)
    assert_no_changes -> { enrollment.reload.attributes } do
      deliver(payment(late))
    end
    assert_equal holder.reload.access_period, late.reload.access_period
    assert_equal "duplicate-#{late.reference}", CoursePaymentEvent.unresolved.sole.event_key
  end

  test "a late payment after a refund and expiry starts a fresh period" do
    late, original = two_attempts
    deliver(payment(original))
    reverse(original)
    travel 13.months do
      deliver(payment(late))
      assert @buyer.enrollments.with_read_access.exists?
      refute_equal original.reload.access_period, late.reload.access_period
      refute CoursePaymentEvent.where("event_key LIKE 'transfer-%'").exists?
    end
  end

  test "a new payment after a late fixed-window purchase expired starts a new period" do
    first = checkout("cs_late_window")
    deliver(payment(first))
    purchase = first.course_purchase.reload
    purchase.update!(terms_snapshot: purchase.terms_snapshot.merge("fulfilled_after_access_end" => true))
    @buyer.enrollments.sole.update!(access_expires_at: 1.day.ago)
    renewal = checkout("cs_after_window")
    deliver(payment(renewal))
    assert @buyer.enrollments.with_read_access.exists?
    refute_equal first.reload.access_period, renewal.reload.access_period
    refute CoursePaymentEvent.where("event_key LIKE 'duplicate-%'").exists?
  end

  test "a dispute still ends access and blocks a new checkout when no admin can be told" do
    attempt = checkout("cs_dispute_unheard")
    deliver(payment(attempt))
    NotificationDeliveryService.stub(:admin_alert, []) { reverse(attempt, "disputed") }
    assert_equal "disputed", attempt.reload.outcome
    assert_equal "disputed", attempt.course_purchase.reload.status
    refute @buyer.enrollments.with_read_access.exists?
    assert attempt.course_purchase.payment_events.where("event_key LIKE 'dispute-opened-%'").exists?
    @buyer.enrollments.sole.update!(access_expires_at: 1.minute.ago)
    assert_raises(CourseCheckout::Unavailable) { start_again }
  end

  test "a dispute hands access to another payment for the period when no admin can be told" do
    first, second = two_attempts
    deliver(payment(second))
    deliver(payment(first))
    NotificationDeliveryService.stub(:admin_alert, []) { reverse(second, "disputed") }
    assert_equal "disputed", second.reload.outcome
    assert_equal first.reload.stripe_payment_intent_id, first.course_purchase.reload.stripe_payment_intent_id
    assert @buyer.enrollments.with_read_access.exists?
    assert CoursePaymentEvent.where("event_key LIKE 'transfer-%'").exists?
  end

  test "a dispute win counts the payment again when no admin can be told" do
    attempt = checkout("cs_dispute_won_unheard")
    deliver(payment(attempt))
    NotificationDeliveryService.stub(:admin_alert, []) do
      reverse(attempt, "disputed")
      reverse(attempt, "won")
    end
    assert_equal "paid", attempt.reload.outcome
    assert CoursePaymentEvent.where("event_key LIKE 'dispute-won-%'").exists?
  end

  test "a win on a payment disputed before it counted grants past the seat limit when no admin can be told" do
    attempt = checkout("cs_dispute_first_full")
    @course.update!(seat_limit: 1)
    other = create_user("full_seat", :student)
    @csg.school_memberships.find_or_create_by!(user: other, role: :student, state: :active)
    @course.enrollments.create!(user: other, school_id: @csg.id, curriculum_id: @course.curriculum_id, status: :active)
    NotificationDeliveryService.stub(:admin_alert, []) do
      reverse(attempt, "disputed")
      reverse(attempt, "won")
    end
    purchase = attempt.course_purchase.reload
    assert_equal [ "paid", "paid" ], [ attempt.reload.outcome, purchase.status ]
    assert purchase.over_capacity?
    assert @buyer.enrollments.with_read_access.exists?
    granted = CoursePaymentEvent.where("event_key LIKE 'granted-%'").sole
    assert_includes granted.message, "Over capacity"
    assert granted.resolved_at
  end

  test "a win on a payment disputed before it counted waits for staff when no admin can be told" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    attempt = checkout("cs_dispute_first_paused")
    NotificationDeliveryService.stub(:admin_alert, []) do
      reverse(attempt, "disputed")
      @csg_buyer_membership.update_column(:state, :paused)
      reverse(attempt, "won")
    end
    purchase = attempt.course_purchase.reload
    assert_equal "paid", attempt.reload.outcome
    assert purchase.fulfillment_needs_attention?
    assert_empty @buyer.enrollments
    assert purchase.payment_events.unresolved.where("event_key LIKE 'unmatched-held-%'").exists?
    # The checkout's own paid event arrives later, still held for staff and still with no admin to tell.
    NotificationDeliveryService.stub(:admin_alert, []) { deliver(payment(attempt)) }
    assert purchase.reload.fulfillment_needs_attention?
    assert_equal 1, purchase.payment_events.where("event_key LIKE 'unmatched-held-%'").count
    assert_equal 1, purchase.payment_events.unmatched.count
    assert_empty purchase.notifications
  end

  test "a second payment on a purchase held after an unheard dispute win asks staff about both" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    late, original = two_attempts
    NotificationDeliveryService.stub(:admin_alert, []) do
      reverse(original, "disputed")
      @csg_buyer_membership.update_column(:state, :paused)
      reverse(original, "won")
    end
    deliver(payment(late))
    purchase = original.course_purchase.reload
    assert_equal [ "paid", "paid" ], [ original.reload.outcome, late.reload.outcome ]
    assert purchase.fulfillment_needs_attention?
    assert_empty @buyer.enrollments
    ids = [ original, late ].sort_by(&:id).map(&:stripe_payment_intent_id)
    assert purchase.payment_events.unresolved.exists?(event_key: "unmatched-#{ids.join('-')}")
  end

  test "a replacement payment that restores access past the seat limit alerts staff" do
    @course.update!(seat_limit: 1)
    late, original = two_attempts
    deliver(payment(original))
    reverse(original)
    other = create_user("another_seat", :student)
    @csg.school_memberships.find_or_create_by!(user: other, role: :student, state: :active)
    @course.enrollments.create!(user: other, school_id: @csg.id, curriculum_id: @course.curriculum_id, status: :active)
    deliver(payment(late))
    assert @buyer.enrollments.sole.active?
    assert late.course_purchase.reload.over_capacity?
    assert_includes CoursePaymentEvent.where("event_key LIKE 'transfer-%'").sole.message, "Over capacity"
  end

  test "a replacement payment after the period ended never asks staff to restore access" do
    first, second = two_attempts
    deliver(payment(second))
    deliver(payment(first))
    travel 13.months do
      reverse(second)
      transfer = CoursePaymentEvent.where("event_key LIKE 'transfer-%'").sole
      refute_includes transfer.message, "restore access"
    end
  end

  test "a replacement payment during a membership pause waits for staff" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    late, original = two_attempts
    deliver(payment(original))
    reverse(original)
    @csg_buyer_membership.update_column(:state, :paused)
    deliver(payment(late))
    assert late.course_purchase.reload.fulfillment_needs_attention?
    assert @buyer.enrollments.sole.dropped?
    refute CoursePaymentEvent.where("event_key LIKE 'transfer-%'").exists?
  end

  test "a late payment after a refunded renewal never announces a reversal of the expired payment" do
    late, original = two_attempts
    deliver(payment(original))
    travel 13.months do
      renewal = checkout("cs_refunded_renewal")
      deliver(payment(renewal))
      reverse(renewal)
      travel 1.day
      deliver(payment(late))
      refute CoursePaymentEvent.where("event_key LIKE 'transfer-%'").exists?
      assert @buyer.enrollments.with_read_access.exists?
      refute_equal renewal.reload.access_period, late.reload.access_period
    end
  end

  test "school admins hear once per dispute opening and loss even on replay" do
    attempt = checkout("cs_disputes")
    deliver(payment(attempt))
    2.times { reverse(attempt, "disputed", disputes: %w[needs_response under_review]) }
    2.times { reverse(attempt, "lost", disputes: %w[lost under_review]) }
    events = attempt.course_purchase.payment_events.order(:id)
    assert_equal 3, events.size
    assert_match(/lost/i, events.last.message)
    events.each do |event|
      assert_equal attempt.reload.stripe_payment_intent_id, event.stripe_payment_intent_id
      assert_includes event.message, attempt.stripe_payment_intent_id
      assert_equal 1, Notification.where(notifiable: event, user: @admin).count
      assert event.resolved_at
    end
  end

  test "a dispute found on return and then delivered alerts staff once" do
    attempt = checkout("cs_return_dispute")
    with_result(attempt, "disputed") { assert_raises(CourseCheckout::Unavailable) { start } }
    assert_equal 1, attempt.course_purchase.payment_events.count
    reverse(attempt, "disputed")
    assert Notification.exists?(notifiable: attempt.course_purchase.payment_events.sole, user: @admin)
  end

  test "an unpaid expiry never inherits a purchase status through blank payment IDs" do
    attempt = checkout("cs_blank")
    attempt.course_purchase.update!(status: "paid", stripe_payment_intent_id: nil)
    deliver(payment(attempt).merge(payment_status: "unpaid", payment_intent: nil), "checkout.session.expired")
    assert_equal "expired", attempt.reload.outcome
  end

  test "a blank checkout never hides the standing payment after a dispute win" do
    blank, paid = two_attempts
    deliver(payment(paid))
    reverse(paid, "disputed")
    paid.course_purchase.reload.update!(stripe_payment_intent_id: nil)
    reverse(paid, "won")
    assert_nil blank.reload.stripe_payment_intent_id
    assert_equal paid, paid.course_purchase.reload.granting_attempt
  end

  test "a duplicate on a pending purchase releases its seat and stops offering checkout" do
    holder, canceled = two_attempts
    reverse(canceled)
    duplicate = checkout("cs_pending_extra")
    deliver(payment(duplicate).merge(payment_status: "unpaid"))
    deliver(payment(holder))
    assert CoursePurchase.holding_seat.exists?(duplicate.course_purchase_id)
    deliver(payment(duplicate), "checkout.session.async_payment_succeeded")
    purchase = duplicate.course_purchase.reload
    refute CoursePurchase.holding_seat.exists?(purchase.id)
    assert_status duplicate, "fulfilled"
    assert_nil purchase.granting_attempt
    assert_equal holder, holder.course_purchase.reload.granting_attempt
    assert_equal "duplicate-#{duplicate.reference}", CoursePaymentEvent.unresolved.sole.event_key
    with_paid_checkouts([ duplicate ]) do
      get "/api/v1/course_checkouts/#{purchase.id}/receipt", headers: auth_headers(@buyer, school_slug: "csg")
      assert_response :ok
      assert_equal "https://example.test/#{payment(duplicate)[:payment_intent]}", response.parsed_body["url"]
    end
    reverse(duplicate)
    assert_equal "refunded", purchase.reload.status
    assert holder.course_purchase.reload.live_access?
  end

  test "review accepts the payment for a used period after another payment carries the renewal" do
    renewal, late = renewal_with_late_payment_on_expired_purchase
    reverse(renewal)
    purchase = late.course_purchase.reload
    deliver(payment(late).merge(currency: "cad"))
    event = purchase.payment_events.unmatched.sole
    with_paid_checkouts(purchase.payment_attempts) do
      review = CoursePaymentReview.new(event)
      result = review.check
      assert result[:can_resolve], result[:findings].inspect
      review.resolve!(actor: @admin, revision: result[:revision], note: "Both periods paid")
      assert event.reload.resolved_at
    end
  end

  test "the receipt follows the standing payment after the renewal payment is refunded" do
    renewal, late = renewal_with_late_payment_on_expired_purchase
    reverse(renewal)
    purchase = late.course_purchase.reload
    original = purchase.payment_attempts.where.not(id: late.id).sole
    [ late, original ].each do |standing|
      reverse(late) if standing == original
      with_paid_checkouts(purchase.payment_attempts) do
        get "/api/v1/course_checkouts/#{purchase.id}/receipt", headers: auth_headers(@buyer, school_slug: "csg")
        assert_response :ok
        assert_equal "https://example.test/#{payment(standing)[:payment_intent]}", response.parsed_body["url"]
      end
    end
  end

  test "an extra payment on an ended term never asks staff to restore access" do
    first, second = two_attempts
    deliver(payment(second))
    travel 13.months do
      deliver(payment(first))
      refute_includes CoursePaymentEvent.unresolved.sole.message, NO_ACCESS_NOTE
    end
  end

  test "the dispute win notice identifies the payment" do
    attempt = checkout("cs_notice")
    deliver(payment(attempt))
    reverse(attempt, "disputed")
    reverse(attempt, "won")
    event = CoursePaymentEvent.where("event_key LIKE 'dispute-won-%'").sole
    assert_equal attempt.reload.stripe_payment_intent_id, event.stripe_payment_intent_id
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

  test "a checkout resumed on the previous release still grants access" do
    attempt = lost_response
    attempt.course_purchase.update!(status: "pending", stripe_session_id: "cs_previous_release")
    assert_nil attempt.reload.stripe_session_id
    deliver(payment(attempt).merge(id: "cs_previous_release"))
    assert_equal attempt, attempt.course_purchase.reload.granting_attempt
    assert_equal "cs_previous_release", attempt.reload.stripe_session_id
    assert @buyer.enrollments.sole.active?
    assert_empty CoursePaymentEvent.all
  end

  test "a checkout named by its attempt instead of its purchase still grants access" do
    attempt = checkout("cs_named")
    deliver(payment(attempt).merge(client_reference_id: attempt.reference))
    assert_equal "paid", attempt.reload.outcome
    assert @buyer.enrollments.sole.active?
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

  test "a partial refund with a dispute closed in the school’s favor counts as paid and leaves access to staff" do
    attempt = checkout("cs_partial_win")
    deliver(payment(attempt))
    reverse(attempt, "disputed")
    reverse(attempt, "won", refunded: 1)
    assert_equal [ "paid", "paid" ], [ attempt.reload.outcome, attempt.course_purchase.reload.status ]
    assert @buyer.enrollments.sole.dropped?
    assert_match(/#{NO_ACCESS_NOTE}/, attempt.course_purchase.payment_events.where("event_key LIKE 'dispute-won-%'").sole.message)
  end

  test "returning after a dispute closed in the school’s favor records the payment and never charges again" do
    attempt = checkout("cs_cleared")
    with_result(attempt, "disputed") do
      CourseCheckout.client.v1.disputes.define_singleton_method(:list) { |_| OpenStruct.new(data: [ OpenStruct.new(status: "won") ]) }
      assert_raises(CourseCheckout::Unavailable) { start }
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
    with_paid_checkouts([ first, second ]) do |client, intents|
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
          access = false
          sequence.each do |action|
            attempt = action.end_with?("second") ? attempts.last : attempts.first
            copies.times do
              case action
              when "paid", "second"
                deliver(payment(attempt))
                unless reversed.include?(attempt) || held.include?(attempt)
                  held << attempt
                  access = true
                end
              when "refund", "reverse_second", "dispute"
                reverse(attempt, action == "dispute" ? "disputed" : "refunded")
                reversed |= [ attempt ]
                held.delete(attempt)
                access &&= held.any?
              when "won", "warning_closed", "lost"
                reverse(attempt, action)
                # The payment counts again, but only staff bring back access it lost.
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
              assert_equal access, @buyer.enrollments.with_read_access.exists?, sequence.inspect
              assert_equal held.any?, purchase.status == "paid"
              assert_includes held, purchase.granting_attempt if held.any?
              (held - [ purchase.granting_attempt ]).each do |extra|
                assert purchase.payment_events.exists?(event_key: "duplicate-#{extra.reference}", resolved_at: nil), sequence.inspect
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
    # Payments from before attempts were recorded have no access periods either.
    purchase = attempt.course_purchase
    purchase.update_columns(terms_snapshot: purchase.terms_snapshot.except("access_periods"))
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

  test "a dispute win counts the payment again, keeps access off and tells staff once, even after a late notice" do
    attempt = checkout("cs_win")
    deliver(payment(attempt))
    enrollment = @buyer.enrollments.sole
    dates = enrollment.attributes.slice("first_opened_at", "access_expires_at", "support_expires_at")
    reverse(attempt, "disputed")
    travel 1.day do
      reverse(attempt, "won")
      reverse(attempt, "won", type: "charge.dispute.created")
    end
    assert_equal [ "paid", "paid" ], [ attempt.reload.outcome, attempt.course_purchase.reload.status ]
    assert enrollment.reload.dropped?
    assert_equal dates, enrollment.attributes.slice(*dates.keys)
    event = attempt.course_purchase.payment_events.where("event_key LIKE 'dispute-won-%'").sole
    assert_match(/closed in the school’s favor. #{NO_ACCESS_NOTE}/, event.message)
    assert event.resolved_at, "The note never holds up a later checkout"
  end

  test "winning an old dispute never restores access from a refunded renewal" do
    first = checkout("cs_old_term")
    deliver(payment(first))
    @buyer.enrollments.sole.update!(access_expires_at: 1.day.ago)
    renewal = checkout("cs_renewed")
    deliver(payment(renewal))
    reverse(first, "disputed")
    assert renewal.course_purchase.live_access?
    reverse(renewal)
    refute renewal.course_purchase.live_access?

    reverse(first, "won")
    refute first.course_purchase.reload.live_access?
    assert_equal "paid", first.course_purchase.status
    assert_match(/Course access did not change/, first.course_purchase.payment_events.where("event_key LIKE 'dispute-won-%'").sole.message)
  end

  test "a dispute win leaves access to staff after the payment that took over is refunded" do
    first, third = late_duplicate
    reverse(third, "disputed")
    assert_equal first, first.course_purchase.reload.granting_attempt
    reverse(first)
    enrollment = @buyer.enrollments.sole
    assert enrollment.reload.dropped?

    reverse(third, "won")
    assert enrollment.reload.dropped?
    assert_equal "paid", third.reload.outcome
    assert_match(/#{NO_ACCESS_NOTE}/, third.course_purchase.payment_events.where("event_key LIKE 'dispute-won-%'").sole.message)
  end

  test "refunding a payment after its dispute win keeps access on the one that took over" do
    first, third = late_duplicate
    reverse(third, "disputed")
    reverse(third, "won")
    assert_match(/refund only the extra payment #{payment(third)[:payment_intent]}/, third.course_purchase.payment_events.unresolved.sole.message)
    reverse(third)
    assert @buyer.enrollments.sole.reload.active?
    assert_equal first, first.course_purchase.reload.granting_attempt
  end

  test "refunding every payment for the renewed period removes access an expired purchase never covered" do
    first, second = two_attempts
    reverse(second)
    earlier = checkout("cs_expired_term")
    deliver(payment(earlier))
    @buyer.enrollments.sole.update!(access_expires_at: 1.day.ago)
    renewal = checkout("cs_renewal_term")
    deliver(payment(renewal))
    deliver(payment(first))
    reverse(renewal)
    assert_equal first, first.course_purchase.reload.granting_attempt
    assert @buyer.enrollments.sole.reload.active?

    reverse(first)
    assert @buyer.enrollments.sole.reload.dropped?
    assert_equal "paid", earlier.course_purchase.reload.status
  end

  # Every order of refunds, disputes and wins on two payments that cover the same period: the
  # buyer keeps the course while one of them still stands, and a dispute win never brings it back.
  SCRIPTS = [ [], %w[refunded], %w[disputed], %w[disputed won] ].freeze
  OUTCOMES = { "refunded" => "refunded", "disputed" => "disputed", "won" => "paid" }.freeze
  def self.interleavings(left, right)
    return [ right.map { |step| [ :b, step ] } ] if left.empty?
    return [ left.map { |step| [ :a, step ] } ] if right.empty?

    interleavings(left.drop(1), right).map { |rest| [ [ :a, left.first ], *rest ] } +
      interleavings(left, right.drop(1)).map { |rest| [ [ :b, right.first ], *rest ] }
  end
  { "a newer purchase and an older late payment" => :late_duplicate, "a renewal and an older late payment after an expired term" => :renewal_with_late_payment,
    "a renewal and a late payment on the purchase that paid the expired term" => :renewal_with_late_payment_on_expired_purchase,
    "a renewal and a late payment on an expired purchase whose own payment was then refunded" => :renewal_with_late_payment_after_expired_refund }.each do |setup, builder|
    SCRIPTS.product(SCRIPTS).flat_map { |left, right| interleavings(left, right) }.uniq.each do |order|
      label = order.map { |payment, step| "#{payment}:#{step}" }.join(" ")
      test "with #{setup}, access follows the standing payments (#{label.presence || "no change"})" do
        a, b = send(builder)
        dates = @buyer.enrollments.sole.reload.attributes.slice("access_expires_at", "support_expires_at")
        outcomes = { a: "paid", b: "paid" }
        access = true
        order.each do |payment, step|
          # Time passes between events, so a new period would show in the dates.
          travel 1.day
          reverse(payment == :a ? a : b, step)
          outcomes[payment] = OUTCOMES.fetch(step)
          access &&= outcomes.value?("paid")
          assert_equal outcomes.values, [ a.reload.outcome, b.reload.outcome ], "the payments after #{payment}:#{step}"
          enrollment = @buyer.enrollments.sole.reload
          assert_equal access, enrollment.active? && enrollment.access_expires_at.future?, "access after #{payment}:#{step}"
          assert_equal dates, enrollment.attributes.slice(*dates.keys), "the period's dates after #{payment}:#{step}" if access
          prompts = CoursePaymentEvent.unresolved.where("event_key LIKE 'duplicate-%'").pluck(:event_key)
          paid = [ a, b ].select { |item| item.outcome == "paid" }
          assert_empty prompts - paid.map { |item| "duplicate-#{item.reference}" }, "prompts name standing payments after #{payment}:#{step}"
          assert_equal [ outcomes.values.count("paid") - 1, 0 ].max, prompts.size, "refund prompts after #{payment}:#{step}"
          purchases = [ a, b ].map { |item| item.course_purchase.reload }.uniq
          purchases.each do |purchase|
            standing = purchase.payment_attempts.any? { |item| item.outcome == "paid" }
            assert_equal standing, purchase.status == "paid", "a purchase is paid while a payment stands after #{payment}:#{step}"
          end
          purchases.each do |purchase|
            granting = purchase.granting_attempt
            assert_equal "paid", granting.outcome, "a purchase records a standing payment after #{payment}:#{step}" if granting
          end
          if access
            assert purchases.any? { |purchase| paid.include?(purchase.granting_attempt) }, "the access is recorded after #{payment}:#{step}"
          end
        end
        refute CoursePaymentEvent.unresolved.where("event_key NOT LIKE 'duplicate-%'").exists?, "only extra payments wait on staff"
      end
    end
  end

  test "a refund after staff deleted the enrollment never recreates access" do
    first, third = late_duplicate
    @buyer.enrollments.sole.destroy!
    reverse(third)
    reverse(first)
    assert_empty @buyer.enrollments.reload
  end

  test "a refund never lifts a pause set by staff" do
    first, third = late_duplicate
    enrollment = @buyer.enrollments.sole
    enrollment.update!(status: :paused)
    reverse(third)
    assert enrollment.reload.paused?
    assert_equal first, first.course_purchase.reload.granting_attempt
  end

  test "payments for ended periods never hold up the next renewal" do
    _renewal, late = renewal_with_late_payment_on_expired_purchase
    assert_equal 1, CoursePaymentEvent.unresolved.where("event_key LIKE 'duplicate-%'").count, "The extra payment waits on staff"
    reverse(late)
    refute CoursePaymentEvent.unresolved.exists?
    @buyer.enrollments.sole.update!(access_expires_at: 1.day.ago)
    assert_equal "pending", checkout("cs_second_renewal").outcome
  end

  test "winning a dispute on a payment for an ended period asks for no refund" do
    first, second = two_attempts
    deliver(payment(second))
    @buyer.enrollments.sole.update!(access_expires_at: 1.day.ago)
    renewal = checkout("cs_won_renewal")
    deliver(payment(renewal))
    reverse(second, "disputed")
    reverse(second, "won")
    assert renewal.course_purchase.reload.live_access?
    refute CoursePaymentEvent.unresolved.where("event_key LIKE 'duplicate-%'").exists?
    assert_match(/Course access did not change/, second.course_purchase.payment_events.where("event_key LIKE 'dispute-won-%'").sole.message)
  end

  test "refunding the last standing payment removes access even after staff restored it" do
    first, second = two_attempts
    deliver(payment(second))
    deliver(payment(first))
    enrollment = @buyer.enrollments.sole
    reverse(second, "disputed")
    reverse(first)
    assert enrollment.reload.dropped?
    reverse(second, "won")
    assert_equal "paid", second.reload.outcome
    enrollment.update!(status: :active)
    reverse(second)
    assert enrollment.reload.dropped?
  end

  test "refunding the payment for an expired term keeps the renewal and its refund prompt" do
    renewal, late = renewal_with_late_payment_on_expired_purchase
    dates = @buyer.enrollments.sole.attributes.slice("access_expires_at", "support_expires_at")
    expired = late.course_purchase.payment_attempts.where(outcome: "paid").where.not(id: late.id).sole
    reverse(expired)
    assert @buyer.enrollments.sole.reload.active?
    assert_equal dates, @buyer.enrollments.sole.attributes.slice(*dates.keys)
    assert_equal renewal, renewal.course_purchase.reload.granting_attempt
    assert late.course_purchase.payment_events.unresolved.exists?(event_key: "duplicate-#{late.reference}")
    assert_empty CoursePaymentEvent.where("event_key LIKE 'transfer-%'")
  end

  test "a payment disputed before it was confirmed counts once the dispute closes in the school’s favor" do
    attempt = checkout("cs_dispute_first")
    reverse(attempt, "disputed")
    assert_empty @buyer.enrollments
    reverse(attempt, "won")
    assert_equal [ "paid", "paid" ], [ attempt.reload.outcome, attempt.course_purchase.reload.status ]
    assert attempt.course_purchase.live_access?
    deliver(payment(attempt))
    assert_equal 1, @buyer.enrollments.count
    assert attempt.course_purchase.reload.live_access?
  end

  test "an extra payment disputed before it was confirmed still gets a refund prompt" do
    first, second = two_attempts
    reverse(second)
    third = checkout("cs_dispute_extra")
    deliver(payment(third))
    reverse(first, "disputed")
    reverse(first, "won")
    assert first.course_purchase.payment_events.unresolved.exists?(event_key: "duplicate-#{first.reference}")
    deliver(payment(first))
    assert_equal 1, CoursePaymentEvent.unresolved.where("event_key LIKE 'duplicate-%'").count
    assert_equal third, third.course_purchase.reload.granting_attempt
  end

  test "a dispute win still asks for a refund of the extra payment after staff remove access" do
    _first, third = late_duplicate
    reverse(third, "disputed")
    @buyer.enrollments.sole.update!(status: :dropped)
    reverse(third, "won")
    prompt = third.course_purchase.payment_events.unresolved.find_by!(event_key: "duplicate-#{third.reference}")
    assert_match(/refund only the extra payment #{payment(third)[:payment_intent]}.*#{NO_ACCESS_NOTE}/, prompt.message)
    assert @buyer.enrollments.sole.reload.dropped?
  end

  test "before periods were recorded, a dispute win never brings back access a refund removed" do
    first, second = two_attempts
    deliver(payment(second))
    deliver(payment(first))
    CoursePurchase.find_each { |item| item.update_columns(terms_snapshot: item.terms_snapshot.except("access_periods")) }
    enrollment = @buyer.enrollments.sole
    reverse(second, "disputed")
    reverse(first)
    assert enrollment.reload.dropped?
    reverse(second, "won")
    assert enrollment.reload.dropped?
    assert_match(/#{NO_ACCESS_NOTE}/, second.course_purchase.payment_events.where("event_key LIKE 'dispute-won-%'").sole.message)
  end

  test "refunding every payment on an expired purchase marks it refunded" do
    _renewal, late = renewal_with_late_payment_after_expired_refund
    reverse(late)
    assert_equal "refunded", late.course_purchase.reload.status
  end

  test "a dispute win keeps the refund prompt for another extra payment while a newer purchase covers the period" do
    first, second = two_attempts
    deliver(payment(second).merge(payment_intent: nil, payment_status: "unpaid"), "checkout.session.expired")
    third = checkout("cs_third_try")
    reverse(third)
    newer = checkout("cs_covering")
    deliver(payment(newer))
    deliver(payment(first))
    deliver(payment(second))
    assert_equal 2, CoursePaymentEvent.unresolved.where("event_key LIKE 'duplicate-%'").count
    reverse(first, "disputed")
    reverse(first, "won")
    reverse(first)
    assert_equal [ "duplicate-#{second.reference}" ], CoursePaymentEvent.unresolved.where("event_key LIKE 'duplicate-%'").pluck(:event_key)
    assert_equal newer, newer.course_purchase.reload.granting_attempt
  end

  test "a dispute win records the payment with the terms it was sold with" do
    first, second = two_attempts
    deliver(payment(second))
    deliver(payment(first))
    reverse(second, "disputed")
    reverse(first)
    reverse(second, "won")
    purchase = second.course_purchase.reload
    assert_equal [ "paid", payment(second)[:payment_intent], second.stripe_session_id ],
      [ purchase.status, purchase.stripe_payment_intent_id, purchase.stripe_session_id ]
    assert_equal second.purchase_terms_acceptance, purchase.purchase_terms_acceptance
    refute_equal first.purchase_terms_acceptance, purchase.purchase_terms_acceptance
    assert @buyer.enrollments.sole.reload.dropped?
  end

  test "a new payment disputed before confirmation gives access once won, even for a learner staff enrolled before" do
    @course.enrollments.create!(user: @buyer, school_id: @csg.id, curriculum_id: @course.curriculum_id, status: :dropped)
    attempt = checkout("cs_staff_enrolled")
    reverse(attempt, "disputed")
    reverse(attempt, "won")
    assert attempt.course_purchase.reload.live_access?
    assert_equal attempt, attempt.course_purchase.granting_attempt
  end

  test "before periods were recorded, a dispute win never recreates a deleted enrollment" do
    first, second = two_attempts
    deliver(payment(second))
    deliver(payment(first))
    CoursePurchase.find_each { |item| item.update_columns(terms_snapshot: item.terms_snapshot.except("access_periods")) }
    reverse(second, "disputed")
    reverse(first)
    @buyer.enrollments.sole.destroy!
    reverse(second, "won")
    assert_empty @buyer.enrollments.reload
  end

  test "before periods were recorded, a dispute win while another payment stands asks for a refund" do
    first, second = two_attempts
    deliver(payment(second))
    deliver(payment(first))
    CoursePurchase.find_each { |item| item.update_columns(terms_snapshot: item.terms_snapshot.except("access_periods")) }
    reverse(second, "disputed")
    reverse(second, "won")
    assert @buyer.enrollments.sole.reload.active?
    assert_equal [ "duplicate-#{second.reference}" ], CoursePaymentEvent.unresolved.pluck(:event_key)
  end

  test "a refunded purchase whose dispute was won never blocks the next checkout" do
    _renewal, late = renewal_with_late_payment_after_expired_refund
    reverse(late, "disputed")
    reverse(late, "won")
    assert late.course_purchase.payment_events.unresolved.exists?(event_key: "duplicate-#{late.reference}")
    reverse(late)
    assert_equal "refunded", late.course_purchase.reload.status
    refute CoursePaymentEvent.unresolved.exists?
    @buyer.enrollments.sole.update!(access_expires_at: 1.day.ago)
    assert_equal "pending", checkout("cs_after_review").outcome
  end

  test "before periods were recorded, an ended payment never carries a refunded renewal" do
    first, second = two_attempts
    deliver(payment(second))
    CoursePurchase.find_each { |item| item.update_columns(terms_snapshot: item.terms_snapshot.except("access_periods")) }
    @buyer.enrollments.sole.update!(access_expires_at: 1.day.ago)
    renewal = checkout("cs_legacy_term_renewal")
    deliver(payment(renewal))
    deliver(payment(first))
    reverse(renewal)
    assert @buyer.enrollments.sole.reload.active?
    reverse(first)
    refute @buyer.enrollments.sole.reload.active?
  end

  test "a purchase never records a refunded payment as the one giving access" do
    renewal, late = renewal_with_late_payment_on_expired_purchase
    reverse(renewal)
    assert_equal late, late.course_purchase.reload.granting_attempt
    reverse(late)
    refute @buyer.enrollments.sole.reload.active?
    purchase = late.course_purchase.reload
    assert_equal "paid", purchase.status, "The payment for the expired term still stands"
    assert_nil purchase.granting_attempt
  end

  test "a refund on a purchase from before payment rows were kept leaves a later renewal alone" do
    first = checkout("cs_pre_release")
    deliver(payment(first))
    @buyer.enrollments.sole.update!(access_expires_at: 1.day.ago)
    renewal = checkout("cs_pre_release_renewal")
    deliver(payment(renewal))
    CoursePaymentEvent.delete_all
    CoursePaymentAttempt.delete_all
    CoursePurchase.find_each { |item| item.update_columns(terms_snapshot: item.terms_snapshot.except("access_periods")) }
    reverse(first)
    assert @buyer.enrollments.sole.reload.active?
    assert_equal "refunded", first.course_purchase.reload.status
  end

  test "refunding a payment whose dispute was won ends access once nothing else stands" do
    first, second = two_attempts
    deliver(payment(second))
    reverse(second, "disputed")
    reverse(first)
    reverse(second, "won")
    enrollment = @buyer.enrollments.sole
    enrollment.update!(status: :active)
    reverse(second)
    assert enrollment.reload.dropped?
    assert_equal %w[refunded refunded], [ first.reload.outcome, second.reload.outcome ]
  end

  test "refunding a payment that never gave access leaves access staff granted" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    attempt = checkout("cs_paused_refund")
    @csg_buyer_membership.update_column(:state, :paused)
    deliver(payment(attempt))
    assert attempt.course_purchase.reload.fulfillment_needs_attention?
    @csg_buyer_membership.update_column(:state, :active)
    enrollment = @course.enrollments.create!(user: @buyer, school_id: @csg.id, curriculum_id: @course.curriculum_id, status: :active)
    reverse(attempt)
    assert enrollment.reload.active?
  end

  test "a late payment on a newer purchase gets a refund prompt while an older purchase covers the period" do
    first, second = two_attempts
    reverse(second)
    late = checkout("cs_newer_late")
    deliver(payment(late).merge(payment_intent: nil, payment_status: "unpaid"), "checkout.session.expired")
    paid = checkout("cs_newer_paid")
    deliver(payment(paid))
    deliver(payment(first))
    reverse(paid)
    assert_equal first, first.course_purchase.reload.granting_attempt
    deliver(payment(late))
    assert_equal [ "duplicate-#{late.reference}" ], CoursePaymentEvent.unresolved.pluck(:event_key)
    assert @buyer.enrollments.sole.reload.active?
    refute CoursePaymentEvent.where("event_key LIKE ?", "transfer-#{late.reference}%").exists?, "The extra payment never takes over"
  end

  test "a payment update never copies a stale purchase status over a payment already counted" do
    attempt = checkout("cs_stale_status")
    deliver(payment(attempt))
    attempt.course_purchase.update_columns(status: "refunded")
    reverse(attempt)
    assert_equal "refunded", attempt.reload.outcome
    assert @buyer.enrollments.sole.reload.dropped?
  end

  test "before periods were recorded, an extra payment's dispute win still gets a refund prompt" do
    first, second = two_attempts
    deliver(payment(second))
    deliver(payment(first))
    CoursePurchase.find_each { |item| item.update_columns(terms_snapshot: item.terms_snapshot.except("access_periods")) }
    reverse(first, "disputed")
    reverse(first, "won")
    assert @buyer.enrollments.sole.reload.active?
    assert_equal [ "duplicate-#{first.reference}" ], CoursePaymentEvent.unresolved.pluck(:event_key)
    assert_match(/Course access did not change/, first.course_purchase.payment_events.where("event_key LIKE 'dispute-won-%'").sole.message)
  end

  test "a disputed then refunded payment that never gave access leaves access staff granted" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    attempt = checkout("cs_paused_dispute")
    @csg_buyer_membership.update_column(:state, :paused)
    deliver(payment(attempt))
    @csg_buyer_membership.update_column(:state, :active)
    enrollment = @course.enrollments.create!(user: @buyer, school_id: @csg.id, curriculum_id: @course.curriculum_id, status: :active)
    reverse(attempt, "disputed")
    reverse(attempt)
    assert enrollment.reload.active?
    assert_nil attempt.reload.access_period
  end

  test "a refund prompt closes when its payment is the only one left for an ended period" do
    first, second = two_attempts
    deliver(payment(second))
    @buyer.enrollments.sole.update!(access_expires_at: 1.day.ago)
    renewal = checkout("cs_renewal_waiting")
    deliver(payment(first))
    assert first.course_purchase.payment_events.unresolved.exists?(event_key: "duplicate-#{first.reference}")
    deliver(payment(renewal))
    reverse(second)
    refute CoursePaymentEvent.unresolved.exists?
    assert_equal "paid", first.course_purchase.reload.status
    assert renewal.course_purchase.reload.live_access?
  end

  test "recording earlier periods keeps a purchase a previous release settled as paid" do
    attempt = checkout("cs_previous_release")
    deliver(payment(attempt).merge(payment_status: "unpaid"))
    assert_equal "processing", attempt.reload.outcome
    purchase = attempt.course_purchase.reload
    purchase.update_columns(status: "paid", stripe_payment_intent_id: payment(attempt)[:payment_intent])
    CoursePurchaseFulfillment.send(:record_earlier_periods!, purchase)
    CoursePurchaseFulfillment.send(:sync_family!, purchase)
    assert_equal [ "paid", "paid" ], [ purchase.reload.status, attempt.reload.outcome ]
  end

  test "a dispute win keeps a payment waiting for staff paid, so it can still give access" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    attempt = checkout("cs_paused_win")
    @csg_buyer_membership.update_column(:state, :paused)
    deliver(payment(attempt))
    reverse(attempt, "disputed")
    assert_equal "disputed", attempt.course_purchase.reload.status
    reverse(attempt, "won")
    purchase = attempt.course_purchase.reload
    assert purchase.fulfillment_needs_attention?
    assert_empty @buyer.enrollments.reload
    @csg_buyer_membership.update_column(:state, :active)
    deliver(payment(attempt))
    assert @buyer.enrollments.reload.sole.active?
  end

  test "a dispute win keeps a payment waiting for staff paid after another payment was refunded" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    first, second = two_attempts
    @csg_buyer_membership.update_column(:state, :paused)
    deliver(payment(second))
    deliver(payment(first))
    purchase = second.course_purchase.reload
    assert purchase.fulfillment_needs_attention?
    recorded, other = [ first, second ].partition { |attempt| payment(attempt)[:payment_intent] == purchase.stripe_payment_intent_id }.map(&:sole)
    reverse(recorded, "disputed")
    reverse(other)
    assert_equal "refunded", purchase.reload.status
    reverse(recorded, "won")
    assert purchase.reload.fulfillment_needs_attention?
    assert_empty @buyer.enrollments.reload
    @csg_buyer_membership.update_column(:state, :active)
    deliver(payment(recorded))
    assert @buyer.enrollments.reload.sole.active?
  end

  test "a renewal a previous release settled loses access when it is refunded" do
    first = checkout("cs_recorded_term")
    deliver(payment(first))
    @buyer.enrollments.sole.update!(access_expires_at: 1.day.ago)
    renewal = checkout("cs_rollback_renewal")
    deliver(payment(renewal))
    purchase = renewal.course_purchase.reload
    refute_equal first.course_purchase_id, purchase.id
    purchase.update_columns(terms_snapshot: purchase.terms_snapshot.except("access_periods"))
    assert first.course_purchase.reload.access_periods.any?
    reverse(renewal)
    assert @buyer.enrollments.sole.reload.dropped?
    assert_equal "refunded", purchase.reload.status
  end

  test "recording earlier periods finds an open checkout a previous release settled before its payment was saved" do
    first, second = two_attempts
    purchase = second.course_purchase.reload
    purchase.update_columns(status: "paid", stripe_payment_intent_id: payment(second)[:payment_intent])
    enrollment = @course.enrollments.create!(user: @buyer, school_id: @course.school_id, curriculum_id: @course.curriculum_id, status: :active)
    assert_nil second.reload.stripe_payment_intent_id
    reverse(first)
    assert_equal [ "paid", "paid" ], [ purchase.reload.status, second.reload.outcome ]
    assert_equal payment(second)[:payment_intent], second.stripe_payment_intent_id
    deliver(payment(second))
    assert_equal [ "paid", "paid" ], [ purchase.reload.status, second.reload.outcome ]
    assert enrollment.reload.active?
  end

  test "before periods were recorded, a dispute win after a takeover and refund leaves access to staff" do
    first, second = two_attempts
    deliver(payment(second))
    deliver(payment(first))
    reverse(second, "disputed")
    reverse(first)
    assert @buyer.enrollments.sole.reload.dropped?
    CoursePurchase.find_each { |item| item.update_columns(terms_snapshot: item.terms_snapshot.except("access_periods")) }
    reverse(second, "won")
    assert @buyer.enrollments.sole.reload.dropped?
    assert_match(/Restore it if they should/, second.course_purchase.payment_events.where("event_key LIKE 'dispute-won-%'").sole.message)
  end

  test "an open refund prompt names the payment that now covers the period" do
    first, second = two_attempts
    deliver(payment(second).merge(payment_intent: nil, payment_status: "unpaid"), "checkout.session.expired")
    reverse(checkout("cs_third_open"))
    newer = checkout("cs_covering_first")
    deliver(payment(newer))
    deliver(payment(first))
    deliver(payment(second))
    assert_match(/Payment #{payment(newer)[:payment_intent]} covers/, second.course_purchase.payment_events.find_by!(event_key: "duplicate-#{second.reference}").message)
    reverse(newer)
    prompt = CoursePaymentEvent.unresolved.where("event_key LIKE 'duplicate-%'").sole
    assert_equal "duplicate-#{second.reference}", prompt.event_key
    assert_match(/Payment #{payment(first)[:payment_intent]} covers this course period/, prompt.message)
    assert @buyer.enrollments.sole.reload.active?
  end

  test "a dispute win never brings back a learner staff removed" do
    attempt = checkout("cs_staff_drop")
    deliver(payment(attempt))
    enrollment = @buyer.enrollments.sole
    enrollment.update!(status: :dropped)
    reverse(attempt, "disputed")
    reverse(attempt, "won")
    assert enrollment.reload.dropped?
    assert_equal "paid", attempt.course_purchase.reload.status
    assert_match(/#{NO_ACCESS_NOTE}/, attempt.course_purchase.payment_events.last.message)
  end

  test "a payment that took over the current period still stops another charge after staff remove access" do
    first, third = late_duplicate
    reverse(third)
    assert_equal first, first.course_purchase.reload.granting_attempt
    @buyer.enrollments.sole.update!(status: :dropped)
    refute first.course_purchase.term_ended?
    with_stripe_spy { assert_raises(CourseCheckout::Unavailable) { start } }
    assert CoursePaymentEvent.unmatched.exists?(course_purchase: first.course_purchase)
  end

  test "a late payment on the purchase that paid an expired term can carry the renewal" do
    renewal, first = renewal_with_late_payment_on_expired_purchase
    reverse(renewal)
    assert @buyer.enrollments.sole.reload.active?
    assert_equal first, first.course_purchase.reload.granting_attempt
  end

  test "a payment for an expired term never carries a refunded renewal after its dispute win" do
    first, second = two_attempts
    deliver(payment(second))
    @buyer.enrollments.sole.update!(access_expires_at: 1.day.ago)
    renewal = checkout("cs_mixed_renewal")
    deliver(payment(renewal))
    reverse(renewal)
    reverse(second, "disputed")
    deliver(payment(first))
    reverse(second, "won")
    reverse(first)
    refute @buyer.enrollments.sole.reload.active?
  end

  test "another payment on the same purchase never undoes a removal by staff" do
    first, second = two_attempts
    deliver(payment(second))
    deliver(payment(first))
    enrollment = @buyer.enrollments.sole
    enrollment.update!(status: :dropped)
    reverse(second)
    assert enrollment.reload.dropped?
    assert_match(/now covers this purchase, but the learner doesn’t have access now/,
      first.course_purchase.payment_events.where("event_key LIKE 'transfer-%'").sole.message)
  end

  test "before periods were recorded, a dispute win never restores a refunded renewal" do
    first = checkout("cs_legacy_first")
    deliver(payment(first))
    @buyer.enrollments.sole.update!(access_expires_at: 1.day.ago)
    renewal = checkout("cs_legacy_renewal")
    deliver(payment(renewal))
    CoursePurchase.find_each { |item| item.update_columns(terms_snapshot: item.terms_snapshot.except("access_periods")) }
    reverse(renewal)
    reverse(first, "disputed")
    reverse(first, "won")
    refute @buyer.enrollments.sole.reload.active?
  end

  test "a dispute win never undoes a later decision by staff" do
    attempt = checkout("cs_staff_later")
    deliver(payment(attempt))
    enrollment = @buyer.enrollments.sole
    reverse(attempt, "disputed")
    travel 1.minute
    enrollment.reload.update!(status: :active)
    travel 1.minute
    enrollment.reload.update!(status: :dropped)
    reverse(attempt, "won")
    assert enrollment.reload.dropped?
  end

  test "winning an old dispute opened after the renewal's refund restores no access" do
    first = checkout("cs_old_first")
    deliver(payment(first))
    @buyer.enrollments.sole.update!(access_expires_at: 1.day.ago)
    renewal = checkout("cs_refunded_first")
    deliver(payment(renewal))
    reverse(renewal)
    refute renewal.course_purchase.live_access?

    reverse(first, "disputed")
    reverse(first, "won")
    refute first.course_purchase.reload.live_access?
    assert_equal "paid", first.course_purchase.status
    assert_match(/Course access did not change/, first.course_purchase.payment_events.where("event_key LIKE 'dispute-won-%'").sole.message)
  end

  test "winning an old dispute during a renewal settles it without a refund alert" do
    first = checkout("cs_old_paid")
    deliver(payment(first))
    @buyer.enrollments.sole.update!(access_expires_at: 1.day.ago)
    renewal = checkout("cs_current")
    deliver(payment(renewal))
    dates = @buyer.enrollments.sole.attributes.slice("access_expires_at", "support_expires_at")
    reverse(first, "disputed")
    reverse(first, "won")
    assert_equal "paid", first.course_purchase.reload.status
    assert_equal dates, @buyer.enrollments.sole.attributes.slice(*dates.keys)
    refute CoursePaymentEvent.unresolved.exists?
  end

  test "a checkout lookup that read an open dispute never undoes its closing" do
    attempt = checkout("cs_stale_dispute")
    deliver(payment(attempt))
    reverse(attempt, "disputed")
    reverse(attempt, "won")
    assert_equal "paid", attempt.reload.outcome

    # The lookup saw the dispute open, then reached the lock after the closing event finished.
    intent = OpenStruct.new(id: payment(attempt)[:payment_intent], amount: attempt.price_cents, currency: "usd", livemode: false,
      metadata: attempt.request.dig("params", "payment_intent_data", "metadata"))
    listed = OpenStruct.new(data: [ OpenStruct.new(status: "won") ])
    disputes = Object.new
    disputes.define_singleton_method(:list) { |_| listed }
    CourseCheckout.stub(:client, OpenStruct.new(v1: OpenStruct.new(disputes: disputes))) do
      CoursePurchaseFulfillment.revoke!(payment_intent_id: intent.id, intent: intent, session_id: attempt.stripe_session_id,
        status: "disputed", event: { livemode: false })
    end
    assert_equal [ "paid", "paid" ], [ attempt.reload.outcome, attempt.course_purchase.reload.status ]
  end

  test "a paid learner over capacity gets access after a paused membership is restored" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    @course.update!(seat_limit: @course.seats_taken.succ)
    attempt = checkout("cs_paused_full")
    @csg_buyer_membership.update_column(:state, :paused)
    deliver(payment(attempt))
    purchase = attempt.course_purchase.reload
    assert purchase.fulfillment_needs_attention?
    assert Notification.exists?(notifiable: purchase)

    other = create_user("another", :student)
    @csg.school_memberships.find_or_create_by!(user: other, role: :student, state: :active)
    @course.enrollments.create!(user: other, school_id: @csg.id, curriculum_id: @course.curriculum_id, status: :active)
    @csg_buyer_membership.update_column(:state, :active)
    deliver(payment(attempt))
    assert @buyer.enrollments.sole.active?
    assert purchase.reload.over_capacity?
    event = purchase.payment_events.find_by!(event_key: "granted-#{payment(attempt)[:payment_intent]}")
    assert_match(/now gives access. Over capacity/, event.message)
    refute purchase.payment_events.unresolved.exists?, "The note never holds up a later checkout"
  end

  test "winning a dispute on a payment that took over access leaves access to staff" do
    first, second = two_attempts
    reverse(second)
    third = checkout("cs_took_over")
    deliver(payment(third))
    deliver(payment(first))
    reverse(third)
    assert_equal first, first.course_purchase.reload.granting_attempt
    enrollment = @buyer.enrollments.sole
    reverse(first, "disputed")
    assert enrollment.reload.dropped?

    reverse(first, "won")
    assert enrollment.reload.dropped?
    assert_equal "paid", first.course_purchase.reload.status
    assert_match(/#{NO_ACCESS_NOTE}/, first.course_purchase.payment_events.where("event_key LIKE 'dispute-won-%'").sole.message)
  end

  test "a payment counts again only once every dispute on it is cleared" do
    attempt = checkout("cs_two_disputes")
    deliver(payment(attempt))
    reverse(attempt, "disputed")
    reverse(attempt, "won", disputes: %w[won needs_response])
    assert_equal "disputed", attempt.reload.outcome
    refute CoursePaymentEvent.where("event_key LIKE 'dispute-won-%'").exists?
    reverse(attempt, "won", disputes: %w[won warning_closed])
    assert_equal "paid", attempt.reload.outcome
    refute attempt.course_purchase.live_access?
    assert CoursePaymentEvent.where("event_key LIKE 'dispute-won-%'").exists?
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

  test "a dispute won before a delayed notice stays paid during review and asks staff about access" do
    attempt = checkout("cs_winner")
    deliver(payment(attempt))
    reverse(attempt, "disputed")
    reverse(attempt, "won")
    event = CoursePaymentEvent.unmatched!(attempt.course_purchase, "evt_review", "Review payment.")
    with_result(attempt, "disputed") do
      disputes = Object.new
      disputes.define_singleton_method(:list) { |_| OpenStruct.new(data: [ OpenStruct.new(status: "won") ], has_more: false) }
      CourseCheckout.client.v1.disputes = disputes
      assert_match(/Restore access or refund the payment/, CoursePaymentReview.new(event).check[:findings].join)
    end
    assert_equal "paid", attempt.reload.outcome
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


  def with_paid_checkouts(attempts)
    sessions = attempts.to_h { |a| [ a.stripe_session_id, OpenStruct.new(payment(a).merge(status: "complete")) ] }
    intents = sessions.values.to_h do |session|
      charge = OpenStruct.new(receipt_url: "https://example.test/#{session.payment_intent}", refunded: false, amount: session.amount_total, amount_refunded: 0, disputed: false)
      [ session.payment_intent, OpenStruct.new(id: session.payment_intent, status: "succeeded", latest_charge: charge, livemode: false,
        amount: session.amount_total, currency: "usd") ]
    end
    stripe = Object.new
    stripe.define_singleton_method(:retrieve) { |id, *_| sessions[id] || intents.fetch(id) }
    client = OpenStruct.new(v1: OpenStruct.new(checkout: OpenStruct.new(sessions: stripe), payment_intents: stripe))
    CourseCheckout.stub(:client, client) do
      yield client, intents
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
      stripe.disputes.define_singleton_method(:list) { |_| OpenStruct.new(data: [ OpenStruct.new(id: "dp_0", status: "needs_response") ]) }
      stripe.payment_intents = Object.new
      stripe.payment_intents.define_singleton_method(:retrieve) { |_, *_| intent }
      yield session, intent
    end
  end


  # An older purchase's late payment arrives during a renewal that followed an expired paid term.
  def renewal_with_late_payment
    first, second = two_attempts
    reverse(second)
    earlier = checkout("cs_expired_term")
    deliver(payment(earlier))
    @buyer.enrollments.sole.update!(access_expires_at: 1.day.ago)
    renewal = checkout("cs_renewal_term")
    deliver(payment(renewal))
    deliver(payment(first))
    [ renewal, first ]
  end

  # The purchase that paid an expired term gets a late second payment during the renewal.
  def renewal_with_late_payment_on_expired_purchase
    first, second = two_attempts
    deliver(payment(second))
    @buyer.enrollments.sole.update!(access_expires_at: 1.day.ago)
    renewal = checkout("cs_renewal_mixed")
    deliver(payment(renewal))
    deliver(payment(first))
    [ renewal, first ]
  end

  # As above, then the payment for the expired term is refunded. It changes nothing about the renewal.
  def renewal_with_late_payment_after_expired_refund
    renewal, late = renewal_with_late_payment_on_expired_purchase
    reverse(late.course_purchase.payment_attempts.where(outcome: "paid").where.not(id: late.id).sole)
    [ renewal, late ]
  end

  # An older purchase's late payment arrives while a newer purchase gives access.
  def late_duplicate
    first, second = two_attempts
    reverse(second)
    third = checkout("cs_newer")
    deliver(payment(third))
    deliver(payment(first))
    [ first, third ]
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
    listed = OpenStruct.new(data: disputes.map.with_index { |status, index| OpenStruct.new(id: "dp_#{index}", status: status) })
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
