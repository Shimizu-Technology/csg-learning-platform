require "test_helper"
require "minitest/mock"
require "ostruct"
require_relative "../support/offering_price_test_support"

class Slice9SchoolBoundaryTest < ActionDispatch::IntegrationTest
  include OfferingPriceTestSupport
  include ActiveJob::TestHelper

  setup do
    @env = %w[ACTIVE_SCHOOL_SLUGS COURSE_CHECKOUT_ENABLED OPEN_COURSE_SIGNUPS STRIPE_RESTRICTED_KEY STRIPE_WEBHOOK_SECRET FRONTEND_URL PLATFORM_OWNER_USER_ID].index_with { |key| ENV[key] }
    ENV.update("ACTIVE_SCHOOL_SLUGS" => "csg,actualize", "COURSE_CHECKOUT_ENABLED" => "true",
      "OPEN_COURSE_SIGNUPS" => "true", "STRIPE_RESTRICTED_KEY" => "rk_test_slice9",
      "STRIPE_WEBHOOK_SECRET" => "whsec_test_slice9", "FRONTEND_URL" => "https://learn.example.test")
    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: School::CSG_TIME_ZONE)
    @actualize = School.create!(slug: "actualize", name: "Actualize", time_zone: "America/Chicago")
    @buyer = account("buyer")
    @csg_membership = @csg.school_memberships.create!(user: @buyer, role: :student, state: :active)
    @actualize.school_memberships.create!(user: @buyer, role: :student, state: :active)
    CommunityPolicy.accept!(@buyer, version: CommunityPolicy::VERSION, context: SchoolContext.from_membership(@csg_membership))
    @csg_cohort = offering(@csg)
    @actualize_cohort = offering(@actualize)
  end

  teardown do
    @env.each { |key, value| ENV[key] = value }
  end

  test "CSG checkout calls Stripe and rejects a foreign cohort before any Stripe call" do
    calls = []
    price = OpenStruct.new(active: true, currency: "usd", type: "one_time", unit_amount: 14_900)
    session = OpenStruct.new(id: "cs_test_slice9", url: "https://checkout.stripe.test/session", expires_at: 1.hour.from_now.to_i)
    prices = Object.new
    prices.define_singleton_method(:retrieve) { |id| calls << id; price }
    sessions = Object.new
    sessions.define_singleton_method(:create) { |_params, _options| calls << :create; session }
    client = OpenStruct.new(v1: OpenStruct.new(prices: prices, checkout: OpenStruct.new(sessions: sessions)))

    CourseCheckout.stub(:client, client) do
      post "/api/v1/course_checkouts", params: { cohort_id: @actualize_cohort.id }, headers: auth(@buyer, @csg), as: :json
      assert_response :not_found
      assert_equal '{"error":"Course not found"}', response.body
      assert_empty calls

      post "/api/v1/course_checkouts",
        params: { cohort_id: @csg_cohort.id, purchase_terms_version: @csg_cohort.purchase_terms_version, confirmed_adult: true },
        headers: auth(@buyer, @csg), as: :json
      assert_response :ok
      assert_equal '{"url":"https://checkout.stripe.test/session"}', response.body
      assert_equal [ "price_fixture", :create ], calls
    end
    purchase = @buyer.course_purchases.sole
    assert_equal @csg.id, purchase.school_id

    get "/api/v1/course_checkouts", headers: auth(@buyer, @actualize)
    assert_response :ok
    assert_equal purchase.id, response.parsed_body.fetch("purchases").sole.fetch("id")
    [ "#{purchase.id}/status", "#{purchase.stripe_session_id}/status" ].each do |path|
      get "/api/v1/course_checkouts/#{path}", headers: auth(@buyer, @actualize)
      assert_response :ok
    end
    get "/api/v1/course_checkouts/#{purchase.id}/status", headers: auth(@buyer, @csg)
    assert_response :ok
    assert_equal "pending", response.parsed_body.fetch("status")
  end

  test "a signed payment fulfills a legacy purchase in its own school and only pushes to that school's admins" do
    csg_admin = add_admin(@csg)
    admin = add_admin(@actualize)
    purchase = purchase_for(@actualize_cohort)
    purchase.update_columns(school_id: nil)
    post_paid_webhook(purchase, signature: "invalid")
    assert_response :bad_request
    assert_equal "pending", purchase.reload.status

    assert_enqueued_with(job: AdminAlertJob, args: [ "CoursePurchase", purchase.id ]) do
      post_paid_webhook(purchase)
      assert_response :ok
      assert_empty response.body
    end
    assert_equal [ "paid", @actualize.id ], [ purchase.reload.status, purchase.school_id ]
    enrollment = @buyer.enrollments.sole
    assert_equal @actualize.id, enrollment.school_id
    assert_equal @actualize.id, enrollment.module_assignments.sole.school_id

    AdminAlertJob.perform_now("CoursePurchase", purchase.id)
    notification = purchase.notifications.sole
    assert_equal [ admin.id, @actualize.id ], [ notification.user_id, notification.school_id ]
    wrong = Notification.create!(user: csg_admin, notifiable: purchase, school: @csg,
      notification_type: :system, title: "Wrong school", body: "Fixture", path: "/admin")
    deliveries = []
    stub_delivery = ->(_record, notifications) { deliveries << notifications.ids }
    WebPushNotificationService.stub(:admin_alert, stub_delivery) do
      ExpoPushNotificationService.stub(:admin_alert, stub_delivery) do
        PushNotificationJob.perform_now("CoursePurchase", purchase.id, [ notification.id, wrong.id ])
      end
    end
    assert_equal [ [ notification.id ], [ notification.id ] ], deliveries
  end

  test "certificates use the enrollment school for learner and staff actions and still verify publicly" do
    enrollment = @buyer.enrollments.create!(cohort: @actualize_cohort, status: :active, completed_at: Time.current)
    certificate = enrollment.certificates.create!(code: "0123456789AB", holder_name: "A Learner",
      course_title: "Fixture Course", issuer_name: "Actualize", issued_at: Time.utc(2026, 11, 30))
    url = "/api/v1/enrollments/#{enrollment.id}/certificate"
    get url, headers: auth(@buyer, @csg)
    assert_response :not_found
    patch url, params: { holder_name: "Wrong name" }, headers: auth(@buyer, @csg), as: :json
    assert_response :not_found
    assert_equal "A Learner", certificate.reload.holder_name
    staff = add_admin(@csg)
    @actualize.school_memberships.create!(user: staff, role: :admin, state: :active)
    post "#{url}/reissue", params: { reason: "Wrong school" }, headers: auth(staff, @csg), as: :json
    assert_response :not_found
    post "#{url}/revoke", params: { reason: "Wrong school" }, headers: auth(staff, @csg), as: :json
    assert_response :not_found

    get url, headers: auth(@buyer, @actualize)
    assert_response :ok
    assert_equal certificate.code, response.parsed_body.dig("certificate", "code")
    patch url, params: { holder_name: "Updated Learner" }, headers: auth(@buyer, @actualize), as: :json
    assert_response :ok
    post "#{url}/reissue", params: { reason: "Fixture reissue" }, headers: auth(staff, @actualize), as: :json
    assert_response :ok
    assert_equal "Actualize", response.parsed_body.dig("certificate", "issuer_name")
    assert certificate.reload.revoked_at

    public_url = "/api/v1/certificates/#{certificate.code}"
    get public_url, headers: { "X-School-Slug" => @csg.slug }
    assert_response :ok
    activated_body = response.body
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    get public_url
    assert_response :ok
    assert_equal activated_body, response.body
    assert_equal "no-store", response.headers["Cache-Control"]
  end

  test "observer access is denied before purchase and certificate writes" do
    observer = account("observer")
    @csg.school_memberships.create!(user: observer, role: :observer, state: :active)
    ObserverAcknowledgement.create!(school: @csg, user: observer, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)
    headers = auth(observer, @csg)
    post "/api/v1/course_checkouts", params: { cohort_id: @csg_cohort.id }, headers: headers, as: :json
    assert_response :forbidden
    assert_equal "observer_read_only", response.parsed_body["code"]
    patch "/api/v1/enrollments/0/certificate", params: { holder_name: "Observer" }, headers: headers, as: :json
    assert_response :forbidden
    assert_equal "observer_read_only", response.parsed_body["code"]
  end

  test "a signed sale restores a missing student membership without a review alert" do
    @actualize.school_memberships.find_by!(user: @buyer).destroy!
    purchase = purchase_for(@actualize_cohort)
    assert_enqueued_with(job: AdminAlertJob, args: [ "CoursePurchase", purchase.id ]) do
      post_paid_webhook(purchase)
      assert_response :ok
    end
    membership = @actualize.school_memberships.find_by!(user: @buyer)
    assert membership.active?
    assert membership.student?
    assert_equal @actualize.id, @buyer.enrollments.sole.school_id
    refute purchase.reload.fulfillment_needs_attention?
    post_paid_webhook(purchase)
    assert_response :ok
    assert_equal membership.id, @actualize.school_memberships.where(user: @buyer).sole.id
  end

  test "inconsistent purchase and cohort ownership is recorded once and alerts only purchase school admins" do
    csg_admin = add_admin(@csg)
    add_admin(@actualize)
    purchase = purchase_for(@actualize_cohort)
    purchase.update_columns(school_id: @csg.id)
    assert_purchase_needs_attention(purchase, csg_admin, school_id: @csg.id)
    error = CourseCheckout.stub(:client, -> { flunk "Stripe was called" }) do
      assert_raises(CourseCheckout::Unavailable) { CourseCheckout.start!(user: @buyer, cohort: @actualize_cohort) }
    end
    assert_equal CourseCheckout::REVIEW, error.message
    assert_equal purchase, @buyer.course_purchases.sole

    # An unfinished one is never resumed or moved to this school either.
    purchase.payment_events.delete_all
    purchase.update_columns(status: "expired", terms_snapshot: purchase.terms_snapshot.except("fulfillment_attention"))
    purchase.payment_attempts.update_all(outcome: "expired")
    error = CourseCheckout.stub(:client, -> { flunk "Stripe was called" }) do
      assert_raises(CourseCheckout::Unavailable) { CourseCheckout.start!(user: @buyer, cohort: @actualize_cohort) }
    end
    assert_equal CourseCheckout::REVIEW, error.message
    assert_equal @csg.id, purchase.reload.school_id
  end

  test "a revoked membership stays revoked and the paid checkout is queued for school review" do
    admin = add_admin(@actualize)
    membership = @actualize.school_memberships.find_by!(user: @buyer)
    membership.update!(state: :revoked)
    purchase = purchase_for(@actualize_cohort)

    assert_purchase_needs_attention(purchase, admin, school_id: @actualize.id)
    assert membership.reload.revoked?
    assert_equal "buyer_membership_unavailable", purchase.terms_snapshot.fetch("fulfillment_attention")
  end

  test "an unresolvable school sends the attention alert and push only to the configured platform owner" do
    add_admin(@actualize)
    owner = account("platform-owner")
    ENV["PLATFORM_OWNER_USER_ID"] = owner.id.to_s
    activation = ENV.delete("ACTIVE_SCHOOL_SLUGS")
    cohort = Cohort.create!(curriculum: @actualize_cohort.curriculum, name: "Unowned legacy cohort",
      start_date: Date.current, course_delivery: "self_paced", cohort_type: :workshop,
      stripe_price_id: "price_fixture", public_price_cents: 14_900)
    purchase = purchase_for(cohort)
    ENV["ACTIVE_SCHOOL_SLUGS"] = activation
    assert_purchase_needs_attention(purchase, owner, school_id: nil)
    purchase.payment_attempts.create!(reference: "second", outcome: "expired", stripe_session_id: "cs_second",
      price_cents: purchase.price_cents, stripe_price_id: purchase.stripe_price_id, terms_snapshot: purchase.terms_snapshot)
    post_paid_webhook(purchase, session_id: "cs_second", intent_id: "pi_second")
    assert_response :ok
    alert = purchase.payment_events.unmatched.last
    assert_match(/neither.*school assigned/i, alert.message)
    notification = Notification.where(notifiable: alert).sole
    assert_equal [ owner.id, nil ], [ notification.user_id, notification.school_id ]
  end

  private

  def assert_purchase_needs_attention(purchase, recipient, school_id:)
    assert_no_difference "Enrollment.count" do
      assert_difference "Notification.count", 1 do
        post_paid_webhook(purchase)
        assert_response :ok
        post_paid_webhook(purchase)
        assert_response :ok
      end
    end
    assert_equal "paid", purchase.reload.status
    assert_equal "needs_attention", purchase.checkout_state
    assert_equal "pi_test_slice9", purchase.stripe_payment_intent_id
    notification = purchase.notifications.sole
    assert_equal [ recipient.id, school_id ], [ notification.user_id, notification.school_id ]
    assert_match "Paid checkout needs attention", notification.title
    deliveries = []
    stub_delivery = ->(_record, notifications) { deliveries << notifications.ids }
    WebPushNotificationService.stub(:admin_alert, stub_delivery) do
      ExpoPushNotificationService.stub(:admin_alert, stub_delivery) do
        PushNotificationJob.perform_now("CoursePurchase", purchase.id, [ notification.id ])
      end
    end
    assert_equal [ [ notification.id ], [ notification.id ] ], deliveries
  end

  test "closing sales keeps paid access, stops resuming and honors late payment confirmation" do
    admin = add_admin(@csg)
    enrolled = account("enrolled")
    @csg.school_memberships.create!(user: enrolled, role: :student, state: :active)
    enrollment = enrolled.enrollments.create!(cohort: @csg_cohort, school_id: @csg.id, curriculum_id: @csg_cohort.curriculum_id)
    enrolled.course_purchases.create!(cohort: @csg_cohort, status: "paid", stripe_price_id: @csg_cohort.stripe_price_id)
    purchase = purchase_for(@csg_cohort)
    purchase.update!(checkout_url: "https://checkout.example.test", checkout_expires_at: 1.hour.from_now)
    patch "/api/v1/cohorts/#{@csg_cohort.id}", params: { public_checkout_enabled: false }, headers: auth(admin, @csg), as: :json
    assert_response :ok
    assert enrollment.reload.active?
    get "/api/v1/course_checkouts/#{purchase.id}/status", headers: auth(@buyer, @csg)
    assert_equal false, response.parsed_body["can_continue"]
    CourseCheckout.stub(:client, -> { flunk "Closed sales requested a session" }) do
      post "/api/v1/course_checkouts", params: { cohort_id: @csg_cohort.id }, headers: auth(@buyer, @csg), as: :json
      assert_response :unprocessable_entity
    end
    post_paid_webhook(purchase)
    assert_response :ok
    assert_equal "paid", purchase.reload.status
    assert @buyer.enrollments.find_by!(cohort: @csg_cohort).active?
    assert enrollment.reload.active?
  end

  def post_paid_webhook(purchase, signature: nil, session_id: purchase.stripe_session_id, intent_id: "pi_test_slice9")
    payload = { id: "evt_test_slice9", object: "event", type: "checkout.session.completed", data: {
      object: { object: "checkout.session", id: session_id, client_reference_id: purchase.id.to_s,
        payment_status: "paid", currency: "usd", amount_subtotal: 14_900, payment_intent: intent_id }
    } }.to_json
    timestamp = Time.current
    digest = Stripe::Webhook::Signature.compute_signature(timestamp, payload, ENV.fetch("STRIPE_WEBHOOK_SECRET"))
    signature ||= Stripe::Webhook::Signature.generate_header(timestamp, digest)
    post "/api/v1/course_checkout_webhooks", params: payload, headers: { "Stripe-Signature" => signature,
      "CONTENT_TYPE" => "application/json", "X-School-Slug" => @csg.slug }
  end

  def account(name)
    User.create!(clerk_id: "slice9_#{name}", email: "slice9-#{name}@example.test", first_name: name, role: :student)
  end

  def auth(user, school)
    { "Authorization" => "Bearer test_token_#{user.id}", "X-School-Slug" => school.slug }
  end

  def add_admin(school)
    account("admin-#{school.slug}").tap { |user| school.school_memberships.create!(user: user, role: :admin, state: :active) }
  end

  def purchase_for(cohort)
    @buyer.course_purchases.create!(cohort: cohort, stripe_price_id: cohort.stripe_price_id,
      price_cents: cohort.public_price_cents, stripe_session_id: "cs_test_existing")
  end

  def offering(school)
    instructor = account("instructor-#{school.slug}")
    school.school_memberships.create!(user: instructor, role: :instructor, state: :active)
    curriculum = Curriculum.create!(name: "Fixture Course", status: :active, school_id: school.id)
    mod = curriculum.modules.create!(name: "Module", position: 0)
    lesson = mod.lessons.create!(title: "Lesson", position: 0)
    lesson.content_blocks.create!(block_type: :text, position: 0, body: "Fixture")
    cohort = Cohort.create!(curriculum: curriculum, school_id: school.id, name: "Fixture Course", public_title: "Fixture Course",
      public_slug: "#{school.slug}-fixture", start_date: Date.current, status: :active, cohort_type: :workshop, course_delivery: "self_paced",
      public_checkout_enabled: true, stripe_price_id: "price_fixture", public_price_cents: 14_900,
      purchase_terms_text: (school.csg? ? "Placeholder course terms." : nil))
    cohort.cohort_instructor_assignments.create!(user: instructor)
    cohort.update!(support_instructor: instructor)
    stamp_verified_offering_price(cohort)
    cohort
  end
end
