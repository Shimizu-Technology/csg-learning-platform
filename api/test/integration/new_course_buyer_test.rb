require "test_helper"
require "minitest/mock"
require "ostruct"
require_relative "../support/course_checkout_fixtures"

class NewCourseBuyerTest < ActionDispatch::IntegrationTest
  include CourseCheckoutFixtures

  PATH = "/api/v1/course_checkouts"

  setup do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    @course = @csg_self_paced
    @terms = { cohort_id: @course.id, purchase_terms_version: @course.purchase_terms_version, confirmed_adult: true }
    @headers = { "Authorization" => "Bearer fresh" }
  end

  test "verified production signup returns to checkout without granting school access until a paid event" do
    fresh_identity do
      post "/api/v1/sessions", headers: @headers
      assert_response :forbidden
      assert_equal "school_access_required", response.parsed_body["code"]
      buyer = User.find_by!(email: "fresh@example.test")
      get PATH, headers: @headers
      assert_response :ok
      assert_equal buyer.id, response.parsed_body.dig("buyer", "id")
      refute response.parsed_body.dig("buyer", "community_policy", "accepted")
      post PATH, params: @terms, headers: @headers, as: :json
      assert_equal "community_terms_required", response.parsed_body["code"]
      2.times { accept }
      receipt = CheckoutGuidelineReceipt.where(user: buyer).sole
      post PATH, params: @terms.except(:confirmed_adult), headers: @headers, as: :json
      assert_equal "purchase_terms_required", response.parsed_body["code"]
      with_stripe_spy(retrieve_status: "open", retrieve_url: "https://checkout.stripe.test/spy") do |calls|
        2.times do
          post PATH, params: @terms, headers: @headers, as: :json
          assert_response :ok
          assert_equal "https://checkout.stripe.test/spy", response.parsed_body["url"]
        end
        assert_equal 1, calls.count(:session_create)
      end
      purchase = buyer.course_purchases.sole
      assert_empty buyer.school_memberships
      assert_empty buyer.enrollments
      assert_nil buyer.reload.community_terms_accepted_at
      %w[cohorts lessons/1 messages/search users dashboard community_policy].each do |path|
        get "/api/v1/#{path}", headers: @headers
        assert_response :forbidden, path
        assert_equal "school_access_required", response.parsed_body["code"], path
      end
      %w[uploads/multipart/initiate cohorts community_policy/accept].each do |path|
        post "/api/v1/#{path}", headers: @headers
        assert_response :forbidden, path
        assert_equal "school_access_required", response.parsed_body["code"], path
      end
      get "#{PATH}/#{purchase.id}/status", headers: @headers
      assert_equal "pending", response.parsed_body["status"]
      %w[async_payment_succeeded completed completed expired async_payment_failed].each { |event| webhook(purchase, event) }
      assert_equal @csg.id, buyer.school_memberships.reload.sole.school_id
      assert_equal @course, buyer.enrollments.reload.sole.cohort
      copy = CommunityPolicyAcceptance.where(user: buyer).sole
      assert_equal [ @csg.id, receipt.version, receipt.accepted_at ], [ copy.school_id, copy.version, copy.accepted_at ]
      get "#{PATH}/#{purchase.id}/status", headers: @headers
      assert_equal "fulfilled", response.parsed_body["status"]
      post "/api/v1/sessions", headers: @headers
      assert_response :ok
      assert response.parsed_body.dig("user", "community_policy", "accepted")
      assert_equal @course.id, response.parsed_body.fetch("enrollments").sole.dig("cohort", "id")
    end
  end

  test "closed signup and unverified email never create a local account" do
    get PATH
    assert_response :unauthorized
    fresh_identity(verified: false) do
      get PATH, headers: @headers
      assert_response :forbidden
      assert_equal "identity_unverified", response.parsed_body["code"]
    end
    ENV["OPEN_COURSE_SIGNUPS"] = "false"
    fresh_identity do
      post "/api/v1/sessions", headers: @headers
      assert_response :forbidden
      assert_equal [ "account_not_authorized", true ], response.parsed_body.values_at("code", "signup_closed")
      get "/api/v1/session", headers: @headers
      assert_response :forbidden
      assert_equal [ "account_not_authorized", true ], response.parsed_body.values_at("code", "signup_closed")
      get PATH, headers: @headers
      assert_response :forbidden
      assert_equal [ "account_not_authorized", true ], response.parsed_body.values_at("code", "signup_closed")
    end
    refute User.exists?(email: "fresh@example.test")
    get "/api/v1/course_offerings/#{@course.public_slug}"
    assert_equal false, response.parsed_body.dig("offering", "signup_open")
    get "/api/v1/course_offerings"
    assert_equal false, response.parsed_body.fetch("offerings").first.fetch("signup_open")
    refute CourseCheckout.enabled?
    [ @buyer, @admin ].each do |account|
      post "/api/v1/sessions", headers: auth_headers(account)
      assert_response :ok
      assert_equal account.id, response.parsed_body.dig("user", "id")
    end
  end

  test "another school's account buys only CSG without changing its school or borrowing another buyer's records" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,other-terms"
    buyer = User.create!(clerk_id: "outside", email: "outside@example.test")
    membership = @other_school.school_memberships.create!(user: buyer, role: :instructor, state: :active)
    original = membership.attributes
    @headers = auth_headers(buyer, school_slug: @other_school.slug)
    accept
    post PATH, params: { cohort_id: @other_self_paced.id }, headers: @headers, as: :json
    assert_response :not_found
    with_stripe_spy do
      post PATH, params: @terms, headers: @headers, as: :json
      assert_response :ok
    end
    purchase = buyer.course_purchases.sole
    assert_equal membership, buyer.school_memberships.sole
    get PATH, headers: @headers
    assert_equal purchase.id, response.parsed_body["purchases"].sole["id"]
    stranger = User.create!(clerk_id: "separate", email: "separate@example.test")
    get PATH, headers: auth_headers(stranger)
    assert_empty response.parsed_body["purchases"]
    refute response.parsed_body.dig("buyer", "community_policy", "accepted")
    webhook(purchase, "completed")
    %W[#{purchase.id}/status #{purchase.stripe_session_id}/status #{purchase.id}/receipt].each do |path|
      get "#{PATH}/#{path}", headers: auth_headers(stranger)
      assert_response :not_found
    end
    assert_equal original, membership.reload.attributes
    assert_equal @csg.id, CommunityPolicyAcceptance.where(user: buyer).sole.school_id
    get "#{PATH}/#{purchase.id}/status", headers: @headers
    assert_equal "fulfilled", response.parsed_body["status"]
    get PATH, headers: @headers
    assert_equal [ [], [ @course.id ] ], response.parsed_body.values_at("purchases", "enrolled_cohort_ids")
    get PATH, headers: auth_headers(stranger)
    refute response.parsed_body.key?("enrolled_cohort_ids")
  end

  test "accepting the guidelines reports them accepted when the buyer joins CSG during the request" do
    buyer = User.create!(clerk_id: "joining", email: "joining@example.test")
    @headers = auth_headers(buyer)
    original = CsgCheckoutBuyer.method(:context!)
    calls = 0
    joining = lambda do |user, lock: false|
      calls += 1
      # A paid event creates the membership after this request resolved its school.
      @csg.school_memberships.find_or_create_by!(user: user, role: :student, state: :active) if calls == 2
      original.call(user, lock: lock)
    end
    CsgCheckoutBuyer.stub(:context!, joining) { accept }
    assert_equal 2, calls
    assert response.parsed_body.dig("community_policy", "accepted")
  end

  test "receipt is history and an old version never counts as the current one" do
    buyer = User.create!(clerk_id: "revision", email: "revision@example.test")
    @headers = auth_headers(buyer)
    accept
    assert_includes buyer.hard_delete_blockers, "checkout_guideline_receipts.user_id"
    policy = SchoolCommunityPolicy.find_or_initialize_by(school: @csg)
    policy.update!(version: "revision-two")
    post PATH, params: @terms, headers: @headers, as: :json
    assert_response :forbidden
    assert_equal "revision-two", response.parsed_body.dig("community_policy", "version")
    post "#{PATH}/accept_guidelines", params: { accepted: true, version: CommunityPolicy::VERSION }, headers: @headers, as: :json
    assert_response :unprocessable_entity
    accept("revision-two")
    assert_equal 2, CheckoutGuidelineReceipt.where(user: buyer).count
    buyer.archive!
    get PATH, headers: @headers
    assert_response :forbidden
    assert_equal "account_archived", response.parsed_body["code"]
    assert_equal 2, CheckoutGuidelineReceipt.where(user: buyer).count
  end

  test "inactive and observer CSG memberships cannot pay even with another school selected" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,other-terms"
    with_stripe_spy do |calls|
      [ :paused, :pending, :revoked, :observer, :instructor, :admin ].each do |state|
        @csg_buyer_membership.update!(state.in?(%i[observer instructor admin]) ? { role: state, state: :active } : { state: state })
        headers = auth_headers(@buyer, school_slug: @other_school.slug)
        post PATH, params: @terms, headers: headers, as: :json
        assert_response :forbidden
        assert_match(/contact/i, response.parsed_body["error"])
        post "#{PATH}/accept_guidelines", params: { accepted: true, version: CommunityPolicy::VERSION }, headers: headers, as: :json
        assert_response :forbidden
      end
      assert_empty calls
    end
  end

  test "a student paused during price verification cannot open Stripe" do
    with_stripe_spy do |calls|
      prices = CourseCheckout.client.v1.prices
      original = prices.method(:retrieve)
      prices.stub(:retrieve, ->(id) { @csg_buyer_membership.paused!; original.call(id) }) do
        post PATH, params: @terms, headers: auth_headers(@buyer), as: :json
        assert_response :forbidden
        assert_equal [ :price_retrieve ], calls
        assert_equal "failed", @buyer.course_purchases.sole.status
      end
    end
  end

  test "a buyer refused while resuming never gets the open session, which is closed" do
    buyer = User.create!(clerk_id: "resume", email: "resume@example.test")
    @headers = auth_headers(buyer)
    accept
    expired = []
    with_stripe_spy(retrieve_status: "open", retrieve_url: "https://checkout.stripe.test/spy") do
      post PATH, params: @terms, headers: @headers, as: :json
      assert_response :ok
      sessions = CourseCheckout.client.v1.checkout.sessions
      original = sessions.method(:retrieve)
      sessions.define_singleton_method(:expire) { |id| expired << id; OpenStruct.new(status: "expired") }
      pause = ->(id) { @csg.school_memberships.create!(user: buyer, role: :student, state: :paused); original.call(id) }
      sessions.stub(:retrieve, pause) do
        post PATH, params: @terms, headers: @headers, as: :json
      end
    end
    assert_response :forbidden
    assert_nil response.parsed_body["url"]
    purchase = buyer.course_purchases.sole
    assert_equal [ [ purchase.stripe_session_id ], nil, "expired" ], [ expired, purchase.checkout_url, purchase.payment_attempts.sole.outcome ]
  end

  test "a buyer who joined CSG before paying keeps the receipt version they accepted" do
    buyer = User.create!(clerk_id: "joined", email: "joined@example.test")
    @headers = auth_headers(buyer)
    accept
    receipt = CheckoutGuidelineReceipt.find_by!(user: buyer)
    with_stripe_spy { post PATH, params: @terms, headers: @headers, as: :json }
    @csg.school_memberships.create!(user: buyer, role: :student, state: :active)
    SchoolCommunityPolicy.find_or_initialize_by(school: @csg).update!(version: "revision-two")
    2.times { webhook(buyer.course_purchases.sole, "completed") }
    copy = CommunityPolicyAcceptance.where(user: buyer).sole
    assert_equal [ receipt.version, receipt.accepted_at ], [ copy.version, copy.accepted_at ]
    post "/api/v1/sessions", headers: @headers
    assert_equal [ "revision-two", false ], response.parsed_body.dig("user", "community_policy").values_at("version", "accepted")
  end

  test "a session returned after revocation is expired without showing its URL" do
    membership = @csg_buyer_membership
    expired = []
    with_stripe_spy do
      sessions = CourseCheckout.client.v1.checkout.sessions
      sessions.define_singleton_method(:create) do |*|
        membership.revoked!
        OpenStruct.new(id: "cs_revoked", url: "https://checkout.stripe.test/revoked", expires_at: 1.hour.from_now.to_i)
      end
      sessions.define_singleton_method(:expire) { |id| expired << id; OpenStruct.new(status: "expired") }
      post PATH, params: @terms, headers: auth_headers(@buyer), as: :json
      assert_response :forbidden
      assert_equal [ "cs_revoked" ], expired
      assert_nil @buyer.course_purchases.sole.checkout_url
    end
  end

  private

  def accept(version = CommunityPolicy::VERSION)
    post "#{PATH}/accept_guidelines", headers: @headers, params: { accepted: true, version: version }, as: :json
    assert_response :ok
  end

  def fresh_identity(verified: true)
    service = Object.new
    service.define_singleton_method(:fetch) { |**| { email: "fresh@example.test", email_verified: verified, first_name: "Demo" } }
    Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
      ClerkAuth.stub(:verify, { "iss" => "https://fresh.clerk.test", "sub" => "fresh" }) do
        ClerkUserProfileService.stub(:new, service) { yield }
      end
    end
  end

  def webhook(purchase, event)
    attempt = purchase.payment_attempts.sole
    session = { object: "checkout.session", id: attempt.stripe_session_id, payment_intent: "pi_demo",
      mode: "payment", livemode: false, client_reference_id: purchase.id.to_s, payment_status: "paid",
      amount_total: attempt.price_cents, amount_subtotal: attempt.price_cents, currency: "usd", metadata: attempt.request.dig("params", "metadata") }
    payload = { id: "evt_#{event}", object: "event", type: "checkout.session.#{event}", livemode: false, data: { object: session } }.to_json
    timestamp = Time.current
    signature = Stripe::Webhook::Signature.compute_signature(timestamp, payload, ENV.fetch("STRIPE_WEBHOOK_SECRET"))
    post "/api/v1/course_checkout_webhooks", params: payload,
      headers: { "Stripe-Signature" => Stripe::Webhook::Signature.generate_header(timestamp, signature), "CONTENT_TYPE" => "application/json" }
    assert_response :ok
  end
end
