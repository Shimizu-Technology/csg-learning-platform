require "test_helper"
require "minitest/mock"
require "ostruct"
require "timeout"
require_relative "../support/non_transactional_test_cleanup"
require_relative "../support/offering_price_test_support"

class CoursePaymentRaceTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup
  include OfferingPriceTestSupport

  test "two requests for the same checkout and an early webhook share one payment" do
    with_course do |course, buyer, _sessions, sent, resume, workers|
      course.update!(seat_limit: 1)
      race_checkout(course, buyer, sent, resume, workers)
    end
  end

  test "only one buyer reaches Stripe for the last seat" do
    with_course(second_buyer: true) do |course, buyer, _sessions, sent, resume, workers, other|
      course.update!(seat_limit: 1)
      2.times { resume << true }
      [ buyer, other ].each do |student|
        workers << Thread.new do
          ActiveRecord::Base.with_connection do
            offer = Cohort.find(course.id)
            offer.define_singleton_method(:purchase_ready?) { |**| true }
            CourseCheckout.start!(user: student, cohort: offer, confirmed_adult: true, purchase_terms_version: offer.purchase_terms_version)
          rescue CourseCheckout::CohortFull
            :full
          end
        end
      end
      assert_equal [ :full, "https://example.test" ].sort_by(&:to_s), Timeout.timeout(10) { workers.map(&:value) }.sort_by(&:to_s)
      assert_equal 1, sent.size
      assert_equal 35.minutes, sent.pop.first[:expires_at] - Time.iso8601(course.course_purchases.find_by!(status: "pending").checkout_attempt["requested_at"]).to_i
    end
  end

  test "a webhook arriving during a paid session lookup grants access once" do
    with_course do |course, buyer, sessions, sent, resume, workers|
      session = open_session(course, buyer, sessions, sent, resume)
      sessions.define_singleton_method(:retrieve) do |_|
        sent << true
        resume.pop
        session
      end
      workers << Thread.new do
        ActiveRecord::Base.with_connection do
          CourseCheckout.start!(user: User.find(buyer.id), cohort: course)
        rescue CourseCheckout::Unavailable
          nil
        end
      end
      Timeout.timeout(10) do
        sent.pop
        CoursePurchaseFulfillment.fulfill!(session, event: { livemode: false })
        dates = buyer.enrollments.sole.attributes
        resume << true
        workers.first.value
        assert_equal dates, buyer.enrollments.reload.sole.attributes
      end
    end
  end

  test "a newer webhook alert prevents release of a stale check" do
    with_course do |course, buyer, sessions, sent, resume, workers|
      session = open_session(course, buyer, sessions, sent, resume)
      purchase = course.course_purchases.sole
      admin = User.create!(clerk_id: "reviewer", email: "reviewer@example.test", role: :admin)
      membership = School.find(course.school_id).school_memberships.find_or_create_by!(user: admin, role: :admin, state: :active)
      session.amount_total = 1
      CoursePurchaseFulfillment.fulfill!(session, event: { id: "evt_first", livemode: false })
      alert = purchase.payment_events.sole
      sessions.define_singleton_method(:retrieve) { |_| session }
      workers << Thread.new do
        ActiveRecord::Base.with_connection do
          purchase.with_lock do
            sent << true
            resume.pop
            CoursePurchaseFulfillment.fulfill!(session, event: { id: "evt_next", livemode: false })
          end
        end
      end
      Timeout.timeout(10) do
        sent.pop
        resume << true
        assert_raises(CoursePaymentReview::Stale) do
          CoursePaymentReview.new(alert).resolve!(actor: admin, revision: alert.id, note: "Checked")
        end
        workers.first.value
        assert_nil alert.reload.resolved_at
      end
    ensure
      finish_test_threads(workers)
      Notification.where(user: admin).delete_all
      membership&.delete
      delete_test_users(admin) if admin
    end
  end

  %w[paid unpaid transfer].each do |state|
    test "late #{state} checkout closes the replacement after commit" do
      with_course do |course, buyer, sessions, sent, resume, workers|
        session = open_session(course, buyer, sessions, sent, resume)
        original = course.course_purchases.sole
        original.payment_attempts.sole.finish!("expired")
        original.update!(status: "refunded", stripe_payment_intent_id: "pi_previous")
        if state == "transfer"
          admin = User.create!(role: :admin, clerk_id: "transfer_admin", email: "transfer@example.test")
          membership = School.find(course.school_id).school_memberships.find_or_create_by!(user: admin, role: :admin, state: :active)
          course.enrollments.create!(user: buyer, status: :dropped, access_expires_at: 1.month.from_now)
        end
        replacement = course.course_purchases.create!(user: buyer, status: "pending", stripe_price_id: course.stripe_price_id,
          price_cents: original.price_cents, stripe_session_id: "cs_replacement")
        attempt = CoursePaymentAttempt.capture!(replacement)
        sessions.define_singleton_method(:expire) do |id|
          sent << [ id, ApplicationRecord.with_connection(&:transaction_open?) ]
          OpenStruct.new(status: "expired")
        end
        session.payment_status = "unpaid" if state == "unpaid"
        workers << Thread.new do
          ActiveRecord::Base.with_connection { CoursePurchaseFulfillment.fulfill!(session, event: { livemode: false }) }
        end
        Timeout.timeout(10) { workers.last.value }
        assert_equal "expired", attempt.reload.outcome
        assert_equal [ "cs_replacement", false ], sent.pop(true)
        assert course.enrollments.sole.active? if state == "transfer"
      ensure
        if admin
          Notification.where(user: admin).delete_all
          membership&.delete
          delete_test_users(admin)
        end
      end
    end
  end

  private

  def open_session(course, buyer, sessions, sent, resume)
    course.define_singleton_method(:purchase_ready?) { |**| true }
    resume << true
    CourseCheckout.start!(user: buyer, cohort: course, confirmed_adult: true, purchase_terms_version: course.purchase_terms_version)
    params, = sent.pop
    OpenStruct.new(id: "cs_early", payment_intent: "pi_early", payment_status: "paid", status: "complete",
      mode: "payment", currency: "usd", amount_total: 100, amount_subtotal: 100,
      client_reference_id: params[:client_reference_id], metadata: params[:metadata], livemode: false)
  end

  def with_course(second_buyer: false)
    frontend = ENV["FRONTEND_URL"]
    ENV["FRONTEND_URL"] = "https://example.test"
    school = School.csg || (created_school = School.create!(id: School::CSG_ID, name: School::CSG_NAME, slug: School::CSG_SLUG, time_zone: School::CSG_TIME_ZONE))
    buyer = User.create!(clerk_id: "checkout_worker", email: "checkout-worker@example.test")
    membership = school.school_memberships.find_or_create_by!(user: buyer, role: :student, state: :active)
    if second_buyer
      other = User.create!(clerk_id: "second_worker", email: "second-worker@example.test")
      other_membership = school.school_memberships.find_or_create_by!(user: other, role: :student, state: :active)
    end
    curriculum = Curriculum.create!(name: "Concurrent checkout", school_id: school.id)
    course = Cohort.create!(name: "Checkout", curriculum: curriculum, school_id: school.id, start_date: Date.current,
      course_delivery: "self_paced", public_checkout_enabled: true, purchase_terms_text: "Example terms",
      public_price_cents: 100, stripe_price_id: "price_example")
    stamp_verified_offering_price(course)

    sent = Queue.new
    resume = Queue.new
    sessions = Object.new
    sessions.define_singleton_method(:create) do |params, options|
      sent << [ params, options ]
      resume.pop
      OpenStruct.new(id: "cs_early", url: "https://example.test", expires_at: params[:expires_at])
    end
    prices = Object.new
    prices.define_singleton_method(:retrieve) { |_| OpenStruct.new(active: true, currency: "usd", type: "one_time", unit_amount: 100) }
    intents = Object.new
    intents.define_singleton_method(:retrieve) do |id, _|
      OpenStruct.new(id: id, status: "succeeded", currency: "usd", amount: 100, latest_charge: OpenStruct.new(disputed: false, refunded: false))
    end
    client = OpenStruct.new(v1: OpenStruct.new(payment_intents: intents, checkout: OpenStruct.new(sessions: sessions), prices: prices))
    workers = []
    CourseCheckout.stub(:enabled?, true) do
      CourseCheckout.stub(:client, client) do
        yield course, buyer, sessions, sent, resume, workers, other
      end
    end
  ensure
    ENV["FRONTEND_URL"] = frontend
    resume&.close
    finish_test_threads(workers)
    if course
      CoursePaymentEvent.where(course_purchase: course.course_purchases).delete_all
      CoursePaymentAttempt.where(course_purchase: course.course_purchases).delete_all
      CoursePurchase.where(cohort: course).delete_all
      course.enrollments.destroy_all
      course.reload.destroy!
    end
    curriculum&.destroy!
    other_membership&.delete
    delete_test_users(other) if other
    membership&.delete
    delete_test_users(buyer) if buyer
    SchoolAuditEvent.where(school_id: created_school.id).delete_all if created_school
    created_school&.delete
  end

  def race_checkout(course, buyer, sent, resume, workers)
    2.times do
      workers << Thread.new do
        ActiveRecord::Base.with_connection do
          offer = Cohort.find(course.id)
          offer.define_singleton_method(:purchase_ready?) { |**| true }
          CourseCheckout.start!(user: User.find(buyer.id), cohort: offer, confirmed_adult: true, purchase_terms_version: offer.purchase_terms_version)
        rescue CourseCheckout::Unavailable => error
          error.message
        end
      end
    end
    Timeout.timeout(10) do
      params, options = sent.pop
      assert_equal [ params, options ], sent.pop
      attempt = course.course_purchases.sole.payment_attempts.sole
      assert_nil attempt.stripe_session_id
      CoursePurchaseFulfillment.fulfill!(OpenStruct.new(id: "cs_early", payment_intent: "pi_early", payment_status: "paid",
        mode: "payment", currency: "usd", amount_total: attempt.price_cents, amount_subtotal: attempt.price_cents,
        client_reference_id: params[:client_reference_id], metadata: params[:metadata], livemode: false), event: { livemode: false })
      2.times { resume << true }
      workers.each { |thread| assert_equal "Your payment is being confirmed", thread.value }
      assert_equal attempt, attempt.course_purchase.reload.granting_attempt
      assert course.enrollments.sole.active?
    end
  end
end
