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
    frontend = ENV["FRONTEND_URL"]
    ENV["FRONTEND_URL"] = "https://example.test"
    school = School.csg || (created_school = School.create!(id: School::CSG_ID, name: School::CSG_NAME, slug: School::CSG_SLUG, time_zone: School::CSG_TIME_ZONE))
    buyer = User.create!(clerk_id: "checkout_worker", email: "checkout-worker@example.test")
    membership = school.school_memberships.create!(user: buyer, role: :student, state: :active)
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
    items = Object.new
    items.define_singleton_method(:list) { |_| OpenStruct.new(has_more: false, data: [ OpenStruct.new(price: OpenStruct.new(id: "price_example")) ]) }
    sessions.define_singleton_method(:line_items) { items }
    client = OpenStruct.new(v1: OpenStruct.new(checkout: OpenStruct.new(sessions: sessions), prices: prices))
    workers = []
    CourseCheckout.stub(:enabled?, true) do
      CourseCheckout.stub(:client, client) do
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
  ensure
    ENV["FRONTEND_URL"] = frontend
    resume&.close
    finish_test_threads(workers)
    if course
      CoursePaymentAttempt.where(course_purchase: course.course_purchases).delete_all
      CoursePurchase.where(cohort: course).delete_all
      course.enrollments.destroy_all
      course.destroy!
    end
    curriculum&.destroy!
    membership&.destroy!
    delete_test_users(buyer) if buyer
    SchoolAuditEvent.where(school_id: created_school.id).delete_all if created_school
    created_school&.delete
  end
end
