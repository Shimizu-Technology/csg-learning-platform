require "test_helper"
require "minitest/mock"
require "webmock"
require_relative "../support/offering_price_test_support"

class Slice9SchoolBoundaryTest < ActionDispatch::IntegrationTest
  include OfferingPriceTestSupport
  include ActiveJob::TestHelper
  include WebMock::API

  setup do
    WebMock.enable!
    @env = %w[ACTIVE_SCHOOL_SLUGS COURSE_CHECKOUT_ENABLED OPEN_COURSE_SIGNUPS STRIPE_RESTRICTED_KEY STRIPE_WEBHOOK_SECRET FRONTEND_URL].index_with { |key| ENV[key] }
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
    WebMock.reset!
    WebMock.disable!
  end

  test "CSG checkout calls Stripe and rejects a foreign cohort before any Stripe call" do
    stripe_price = stub_request(:get, "https://api.stripe.com/v1/prices/price_fixture").to_return(
      headers: { "Content-Type" => "application/json" },
      body: { id: "price_fixture", active: true, currency: "usd", type: "one_time", unit_amount: 14_900 }.to_json)
    stripe_checkout = stub_request(:post, "https://api.stripe.com/v1/checkout/sessions").to_return(
      headers: { "Content-Type" => "application/json" },
      body: { id: "cs_test_slice9", url: "https://checkout.stripe.test/session", expires_at: 1.hour.from_now.to_i }.to_json)

    post "/api/v1/course_checkouts", params: { cohort_id: @actualize_cohort.id }, headers: auth(@buyer, @csg), as: :json
    assert_response :not_found
    assert_equal '{"error":"Course not found"}', response.body
    assert_not_requested stripe_price
    assert_not_requested stripe_checkout

    post "/api/v1/course_checkouts", params: { cohort_id: @csg_cohort.id }, headers: auth(@buyer, @csg), as: :json
    assert_response :ok
    assert_equal '{"url":"https://checkout.stripe.test/session"}', response.body
    assert_requested stripe_price
    assert_requested stripe_checkout
    purchase = @buyer.course_purchases.sole
    assert_equal @csg.id, purchase.school_id

    get "/api/v1/course_checkouts", headers: auth(@buyer, @actualize)
    assert_response :ok
    assert_equal '{"purchases":[]}', response.body
    [ "#{purchase.id}/status", "#{purchase.stripe_session_id}/status", "#{purchase.id}/receipt" ].each do |path|
      get "/api/v1/course_checkouts/#{path}", headers: auth(@buyer, @actualize)
      assert_response :not_found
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
    payload = { id: "evt_test_slice9", object: "event", type: "checkout.session.completed", data: {
      object: { object: "checkout.session", id: purchase.stripe_session_id, client_reference_id: purchase.id.to_s,
        payment_status: "paid", currency: "usd", amount_subtotal: 14_900, payment_intent: "pi_test_slice9" }
    } }.to_json
    timestamp = Time.current
    signature = Stripe::Webhook::Signature.compute_signature(timestamp, payload, ENV.fetch("STRIPE_WEBHOOK_SECRET"))
    header = Stripe::Webhook::Signature.generate_header(timestamp, signature)
    url = "/api/v1/course_checkout_webhooks"
    post url, params: payload, headers: { "Stripe-Signature" => "invalid", "CONTENT_TYPE" => "application/json" }
    assert_response :bad_request
    assert_equal "pending", purchase.reload.status

    assert_enqueued_with(job: AdminAlertJob, args: [ "CoursePurchase", purchase.id ]) do
      post url, params: payload, headers: { "Stripe-Signature" => header, "CONTENT_TYPE" => "application/json",
        "X-School-Slug" => @csg.slug }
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
    headers = auth(observer, @csg)
    post "/api/v1/course_checkouts", params: { cohort_id: @csg_cohort.id }, headers: headers, as: :json
    assert_response :forbidden
    assert_equal "observer_read_only", response.parsed_body["code"]
    patch "/api/v1/enrollments/0/certificate", params: { holder_name: "Observer" }, headers: headers, as: :json
    assert_response :forbidden
    assert_equal "observer_read_only", response.parsed_body["code"]
  end

  test "flag-off checkout and certificate responses match the legacy wire format" do
    enrollment = @buyer.enrollments.create!(cohort: @actualize_cohort, status: :active)
    purchase = purchase_for(@csg_cohort)
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    headers = auth(@buyer, @actualize)
    get "/api/v1/course_checkouts", headers: headers
    assert_response :ok
    assert_equal %({"purchases":[{"id":#{purchase.id},"cohort_id":#{@csg_cohort.id}}]}), response.body
    assert_equal "no-store", response.headers["Cache-Control"]
    get "/api/v1/course_checkouts/#{purchase.id}/status", headers: headers
    assert_response :ok
    assert_equal %({"status":"pending","can_resume":false,"can_continue":true,"purchase_id":#{purchase.id},"cohort":{"id":#{@csg_cohort.id},"name":"Fixture Course","slug":"csg-fixture","unlisted":false},"enrollment_id":null}), response.body
    get "/api/v1/enrollments/#{enrollment.id}/certificate", headers: headers
    assert_response :ok
    assert_equal %({"enrollment_id":#{enrollment.id},"course_completed":false,"all_work_handed_in":false,"certificate":null,"next_step":null}), response.body
  end

  private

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
      public_checkout_enabled: true, stripe_price_id: "price_fixture", public_price_cents: 14_900)
    cohort.cohort_instructor_assignments.create!(user: instructor)
    cohort.update!(support_instructor: instructor)
    stamp_verified_offering_price(cohort)
    cohort
  end
end
