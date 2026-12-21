require "test_helper"
require "minitest/mock"
require "ostruct"
require_relative "../support/offering_price_test_support"

class CoursePurchaseTermsTest < ActionDispatch::IntegrationTest
  include OfferingPriceTestSupport

  TERMS_V1 = "Placeholder terms v1: access period, refund rule, and sales scope."
  TERMS_V2 = "Placeholder terms v2: updated refund rule and sales scope."

  setup do
    @env = %w[ACTIVE_SCHOOL_SLUGS COURSE_CHECKOUT_ENABLED OPEN_COURSE_SIGNUPS STRIPE_RESTRICTED_KEY STRIPE_WEBHOOK_SECRET FRONTEND_URL].index_with { |k| ENV[k] }
    ENV.update(
      "ACTIVE_SCHOOL_SLUGS" => "csg,other-terms",
      "COURSE_CHECKOUT_ENABLED" => "true",
      "OPEN_COURSE_SIGNUPS" => "true",
      "STRIPE_RESTRICTED_KEY" => "rk_test_purchase_terms",
      "STRIPE_WEBHOOK_SECRET" => "whsec_test_purchase_terms",
      "FRONTEND_URL" => "https://learn.example.test"
    )

    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @csg = School.csg
    @other_school = School.create!(slug: "other-terms", name: "Other School", time_zone: "America/Chicago")
    SchoolCommunityPolicy.create!(
      school: @other_school,
      version: CommunityPolicy::VERSION,
      privacy_url: CommunityPolicy::PRIVACY_URL,
      terms_url: CommunityPolicy::TERMS_URL,
      deletion_url: CommunityPolicy::DELETION_URL
    )

    @admin = create_user("admin", :admin)
    @instructor = create_user("instructor", :instructor)
    @buyer = create_user("buyer", :student)

    @csg_admin_membership = @csg.school_memberships.create!(user: @admin, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @instructor, role: :instructor, state: :active)
    @csg_buyer_membership = @csg.school_memberships.create!(user: @buyer, role: :student, state: :active)
    @other_school.school_memberships.create!(user: @instructor, role: :instructor, state: :active)
    @other_buyer_membership = @other_school.school_memberships.create!(user: @buyer, role: :student, state: :active)

    CommunityPolicy.accept!(@buyer, version: CommunityPolicy::VERSION, context: SchoolContext.from_membership(@csg_buyer_membership))
    CommunityPolicy.accept!(@buyer, version: CommunityPolicy::VERSION, context: SchoolContext.from_membership(@other_buyer_membership))

    @csg_self_paced = build_offering(school: @csg, delivery: "self_paced", slug: "csg-self-paced-terms", terms: TERMS_V1)
    @csg_guided = build_offering(school: @csg, delivery: "guided", slug: "csg-guided-terms", terms: nil)
    @other_self_paced = build_offering(school: @other_school, delivery: "self_paced", slug: "other-self-paced-terms", terms: nil)

    ENV.delete("ACTIVE_SCHOOL_SLUGS")
  end

  teardown do
    @env.each { |key, value| ENV[key] = value }
  end

  test "the catalog describes only the review and timing included with this course" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @env["ACTIVE_SCHOOL_SLUGS"]
    course = @csg_self_paced
    school_time = course.effective_review_response_time
    assert_predicate school_time, :present?
    [ nil, "project", "check_card", "none" ].each do |offer|
      course.update!(review_offer: offer, review_response_time: nil)
      get "/api/v1/course_offerings/#{course.public_slug}"
      assert_response :ok
      detail = response.parsed_body.fetch("offering")
      assert_equal [ offer ], [ detail.fetch("review_offer") ]
      assert_equal [ nil, "none" ].include?(offer), detail.fetch("checkout_available")
      assert_equal [ nil, "project" ].include?(offer), detail.fetch("includes_individual_project_review")
      if offer
        assert_nil detail.fetch("instructor_response_target")
      else
        assert_equal school_time, detail.fetch("instructor_response_target")
      end
      course.update!(review_response_time: "within 5 Guam business days")
      get "/api/v1/course_offerings"
      listing = response.parsed_body.fetch("offerings").find { |row| row["id"] == course.id }
      assert listing.fetch("checkout_available")
      if offer == "none"
        assert_nil listing.fetch("instructor_response_target")
      else
        assert_equal "within 5 Guam business days", listing.fetch("instructor_response_target")
      end
    end
  end

  test "a promised review needs a course reply time to enable or start checkout" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @env["ACTIVE_SCHOOL_SLUGS"]
    slug = "csg" if SchoolContext.enabled?
    course = @csg_self_paced
    %w[project check_card].each do |offer|
      course.update!(public_checkout_enabled: false, review_response_time: nil, review_offer: offer)
      assert_equal false, course.setup_readiness.fetch(:review_response_time_set)
      patch "/api/v1/cohorts/#{course.id}", params: { public_checkout_enabled: true }, headers: auth_headers(@admin, school_slug: slug), as: :json
      assert_response :unprocessable_entity
      assert_includes response.parsed_body.fetch("errors"), "Needed: Review response time set"
      course.update!(review_response_time: "within 3 Guam business days", public_checkout_enabled: true)
      assert course.purchase_ready?
      patch "/api/v1/cohorts/#{course.id}/feature_settings", params: { review_response_time: nil }, headers: auth_headers(@admin, school_slug: slug), as: :json
      assert_response :ok
      refute course.reload.purchase_ready?
      assert_no_difference "CoursePurchase.count" do
        post "/api/v1/course_checkouts", params: { cohort_id: course.id, purchase_terms_version: course.purchase_terms_version, confirmed_adult: true },
          headers: auth_headers(@buyer, school_slug: slug), as: :json
        assert_response :unprocessable_entity
      end
    end
    course.update!(review_offer: "none")
    assert course.purchase_ready?
  end

  test "an open checkout continues after the reply time is cleared, and a fresh one waits for it" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @env["ACTIVE_SCHOOL_SLUGS"]
    headers = auth_headers(@buyer, school_slug: ("csg" if SchoolContext.enabled?))
    course = @csg_self_paced
    course.update!(review_offer: "project", review_response_time: "within 3 Guam business days")
    params = { cohort_id: course.id, purchase_terms_version: course.purchase_terms_version, confirmed_adult: true }
    with_stripe_spy do
      post "/api/v1/course_checkouts", params: params, headers: headers, as: :json
      assert_response :ok
    end
    snapshot = CoursePurchase.find_by!(user: @buyer, cohort: course).terms_snapshot
    assert_equal [ "project", "within 3 Guam business days" ], snapshot.values_at("review_offer", "instructor_response_target")
    course.update!(review_response_time: nil)
    assert_equal snapshot, CoursePurchase.find_by!(user: @buyer, cohort: course).terms_snapshot

    with_stripe_spy(retrieve_status: "open", retrieve_url: "https://checkout.stripe.test/still-open") do |calls|
      post "/api/v1/course_checkouts", params: params, headers: headers, as: :json
      assert_response :ok
      assert_equal "https://checkout.stripe.test/still-open", response.parsed_body.fetch("url")
      assert_equal [ :session_retrieve ], calls
    end
    verified = course.settings.to_h["offering_price_verified"]
    assert verified, "The course starts with a verified price"
    course.update!(review_response_time: "within 3 Guam business days", public_price_cents: course.public_price_cents + 100)
    with_stripe_spy(retrieve_status: "expired") do |calls|
      post "/api/v1/course_checkouts", params: params, headers: headers, as: :json
      assert_response :unprocessable_entity
      assert_not_includes calls, :session_create
    end
    assert_equal "pending", CoursePurchase.find_by!(user: @buyer, cohort: course).status, "An unverified price refuses as before"
    course.update!(review_response_time: nil, public_price_cents: course.public_price_cents - 100)
    course.update!(settings: course.settings.to_h.merge("offering_price_verified" => verified))
    assert course.reload.offering_price_verification

    with_stripe_spy(retrieve_status: "expired") do |calls|
      post "/api/v1/course_checkouts", params: params, headers: headers, as: :json
      assert_response :unprocessable_entity
      assert_not_includes calls, :session_create
    end
    assert_equal "expired", CoursePurchase.find_by!(user: @buyer, cohort: course).status
  end

  test "a purchase keeps the standard review it was sold with" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @env["ACTIVE_SCHOOL_SLUGS"]
    headers = auth_headers(@buyer, school_slug: ("csg" if SchoolContext.enabled?))
    course = @csg_self_paced
    sold_with = course.effective_review_response_time
    with_stripe_spy do
      post "/api/v1/course_checkouts", params: { cohort_id: course.id, purchase_terms_version: course.purchase_terms_version, confirmed_adult: true },
        headers: headers, as: :json
      assert_response :ok
    end
    purchase = CoursePurchase.find_by!(user: @buyer, cohort: course)
    assert_equal [ nil, sold_with ], purchase.terms_snapshot.values_at("review_offer", "instructor_response_target")
    course.update!(review_response_time: "within 9 Guam business days")
    assert_equal sold_with, purchase.reload.terms_snapshot.fetch("instructor_response_target")
  end

  test "a returning buyer sees the course review with the purchase terms" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @env["ACTIVE_SCHOOL_SLUGS"]
    slug = "csg" if SchoolContext.enabled?
    course = @csg_self_paced
    course.update!(review_offer: "check_card", review_response_time: "within 3 Guam business days")
    purchase = @buyer.course_purchases.create!(cohort: course, status: "expired",
      stripe_price_id: course.stripe_price_id, price_cents: course.public_price_cents)
    get "/api/v1/course_checkouts/#{purchase.id}/status", headers: auth_headers(@buyer, school_slug: slug)
    assert_response :ok
    assert_equal course.purchase_terms_text, response.parsed_body.dig("purchase_terms", "text")
    assert_equal "check_card", response.parsed_body.dig("cohort", "review_offer")
    assert_equal "within 3 Guam business days", response.parsed_body.dig("cohort", "instructor_response_target")
  end

  test "staff can change review offers only for their school" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,other-terms"
    headers = auth_headers(@admin, school_slug: "csg")
    patch "/api/v1/cohorts/#{@other_self_paced.id}/feature_settings", params: { review_offer: "none" }, headers: headers, as: :json
    assert_response :not_found
    assert_nil @other_self_paced.reload.review_offer
    path = "/api/v1/cohorts/#{@csg_guided.id}/feature_settings"
    patch path, params: { review_offer: "check_card" }, headers: headers, as: :json
    assert_response :ok
    assert_equal "check_card", @csg_guided.reload.review_offer
    assert_nil response.parsed_body.fetch("review_response_time")
    get "/api/v1/cohorts/#{@csg_guided.id}", headers: headers
    assert_response :ok
    assert_equal "check_card", response.parsed_body.dig("cohort", "review_offer")
    assert_equal false, response.parsed_body.dig("cohort", "offering_readiness", "review_response_time_set")
    get "#{path}/changes", headers: headers
    assert_includes response.parsed_body.fetch("changes").first.fetch("diff"), { "key" => "review_offer", "from" => nil, "to" => "check_card" }
    patch path, params: { review_offer: "other" }, headers: headers, as: :json
    assert_response :unprocessable_entity
    patch path, params: { review_offer: nil }, headers: headers, as: :json
    assert_response :ok
    assert_nil @csg_guided.reload.review_offer
  end

  test "staff writes purchase terms, version changes when text changes, and missing terms block readiness" do
    @csg_self_paced.update!(purchase_terms_text: nil, public_checkout_enabled: false)
    assert_nil @csg_self_paced.purchase_terms_version
    assert_equal false, @csg_self_paced.offering_readiness.fetch(:purchase_terms_set)
    assert_not @csg_self_paced.purchase_ready?

    # Guided CSG and other-school self-paced offerings do not require purchase terms.
    refute @csg_guided.offering_readiness.key?(:purchase_terms_set)
    assert @csg_guided.purchase_ready?
    refute @other_self_paced.offering_readiness.key?(:purchase_terms_set)
    assert @other_self_paced.purchase_ready?

    # Cannot enable public checkout without purchase terms.
    patch "/api/v1/cohorts/#{@csg_self_paced.id}",
      params: { public_checkout_enabled: true },
      headers: auth_headers(@admin), as: :json
    assert_response :unprocessable_entity
    assert_includes response.parsed_body.fetch("errors"), "Needed: Purchase terms set"

    # Setup readiness previews unsaved terms text without persisting.
    post "/api/v1/cohorts/#{@csg_self_paced.id}/setup_readiness",
      params: { purchase_terms_text: TERMS_V1 },
      headers: auth_headers(@admin), as: :json
    assert_response :ok
    assert_equal true, response.parsed_body.dig("readiness", "purchase_terms_set")
    assert_nil @csg_self_paced.reload.purchase_terms_text

    # Saving terms assigns a version and makes readiness pass.
    patch "/api/v1/cohorts/#{@csg_self_paced.id}",
      params: { purchase_terms_text: TERMS_V1 },
      headers: auth_headers(@admin), as: :json
    assert_response :ok
    v1 = response.parsed_body.dig("cohort", "purchase_terms_version")
    assert_match(/\Apt-[0-9a-f]{16}\z/, v1)
    assert_equal TERMS_V1, response.parsed_body.dig("cohort", "purchase_terms_text")
    assert_equal true, response.parsed_body.dig("cohort", "offering_readiness", "purchase_terms_set")

    # Editing an unrelated field keeps the version stable.
    patch "/api/v1/cohorts/#{@csg_self_paced.id}",
      params: { public_duration: "4 hours" },
      headers: auth_headers(@admin), as: :json
    assert_response :ok
    assert_equal v1, response.parsed_body.dig("cohort", "purchase_terms_version")

    # Editing the terms text changes the version.
    patch "/api/v1/cohorts/#{@csg_self_paced.id}",
      params: { purchase_terms_text: TERMS_V2 },
      headers: auth_headers(@admin), as: :json
    assert_response :ok
    v2 = response.parsed_body.dig("cohort", "purchase_terms_version")
    assert_not_equal v1, v2

    # Clearing terms (whitespace only) removes version and marks not ready.
    patch "/api/v1/cohorts/#{@csg_self_paced.id}",
      params: { purchase_terms_text: "   \n  " },
      headers: auth_headers(@admin), as: :json
    assert_response :ok
    assert_nil response.parsed_body.dig("cohort", "purchase_terms_text")
    assert_nil response.parsed_body.dig("cohort", "purchase_terms_version")
    assert_equal false, response.parsed_body.dig("cohort", "offering_readiness", "purchase_terms_set")
    assert_not @csg_self_paced.reload.purchase_ready?

    # Public offering exposes checkout_available: false when terms are missing.
    @csg_self_paced.update_columns(public_checkout_enabled: true)
    get "/api/v1/course_offerings/#{@csg_self_paced.public_slug}"
    assert_response :ok
    offering = response.parsed_body.fetch("offering")
    assert_equal false, offering.fetch("checkout_available")
    assert_equal true, offering.fetch("purchase_terms_required")
    assert_nil offering.fetch("purchase_terms_version")
    assert_nil offering.fetch("purchase_terms_text")
  end

  [ nil, "csg" ].each do |active_slugs|
    mode_label = active_slugs ? "school mode (#{active_slugs})" : "legacy mode"

    test "guards stop missing acceptance, missing 18+, old version, direct API skip, and unaccepted resume in #{mode_label}" do
      ENV["ACTIVE_SCHOOL_SLUGS"] = active_slugs
      headers = auth_headers(@buyer, school_slug: active_slugs ? "csg" : nil)
      current_version = @csg_self_paced.purchase_terms_version
      @csg_self_paced.update!(seat_limit: 5)

      with_stripe_spy do |calls|
        # 1) No acceptance (terms version missing, 18+ true)
        post "/api/v1/course_checkouts",
          params: { cohort_id: @csg_self_paced.id, confirmed_adult: true },
          headers: headers, as: :json
        assert_response :unprocessable_entity
        assert_equal "purchase_terms_required", response.parsed_body.fetch("code")
        assert_equal current_version, response.parsed_body.dig("purchase_terms", "version")
        assert_equal TERMS_V1, response.parsed_body.dig("purchase_terms", "text")
        assert_equal @csg_self_paced.course_review.stringify_keys, response.parsed_body.fetch("course_review")
        assert_empty calls
        assert_equal 0, @csg_self_paced.seats_taken
        assert_equal 0, CoursePurchase.count

        # 2) No 18+ confirmation (false, omitted, and non-boolean truthy strings/ints)
        [ false, nil, "true", 1, "yes" ].each do |bad_adult|
          params = { cohort_id: @csg_self_paced.id, purchase_terms_version: current_version }
          params[:confirmed_adult] = bad_adult unless bad_adult.nil?
          post "/api/v1/course_checkouts", params: params, headers: headers, as: :json
          assert_response :unprocessable_entity
          assert_equal "purchase_terms_required", response.parsed_body.fetch("code")
        end
        assert_empty calls
        assert_equal 0, @csg_self_paced.seats_taken
        assert_equal 0, CoursePurchase.count

        # 3) Old version
        post "/api/v1/course_checkouts",
          params: { cohort_id: @csg_self_paced.id, purchase_terms_version: "pt-0000000000000000", confirmed_adult: true },
          headers: headers, as: :json
        assert_response :unprocessable_entity
        assert_equal "purchase_terms_required", response.parsed_body.fetch("code")
        assert_equal current_version, response.parsed_body.dig("purchase_terms", "version")
        assert_empty calls
        assert_equal 0, @csg_self_paced.seats_taken
        assert_equal 0, CoursePurchase.count

        # 4) Direct API request skipping the page (only cohort_id) and direct service call
        post "/api/v1/course_checkouts",
          params: { cohort_id: @csg_self_paced.id },
          headers: headers, as: :json
        assert_response :unprocessable_entity
        assert_equal "purchase_terms_required", response.parsed_body.fetch("code")
        assert_raises(CourseCheckout::PurchaseTermsRequired) do
          CourseCheckout.start!(user: @buyer, cohort: @csg_self_paced)
        end
        assert_empty calls
        assert_equal 0, @csg_self_paced.seats_taken
        assert_equal 0, CoursePurchase.count

        # 5) Self-paced CSG offer with no terms text cannot start checkout
        @csg_self_paced.update!(purchase_terms_text: nil)
        post "/api/v1/course_checkouts",
          params: { cohort_id: @csg_self_paced.id, purchase_terms_version: current_version, confirmed_adult: true },
          headers: headers, as: :json
        assert_response :unprocessable_entity
        assert_nil response.parsed_body["code"]
        assert_empty calls
        assert_equal 0, @csg_self_paced.seats_taken
        @csg_self_paced.update!(purchase_terms_text: TERMS_V1)

        # 6) Resuming a checkout that was never accepted (both expired and pending without acceptance)
        unaccepted_expired = @buyer.course_purchases.create!(
          cohort: @csg_self_paced,
          status: "expired",
          stripe_price_id: @csg_self_paced.stripe_price_id,
          price_cents: @csg_self_paced.public_price_cents,
          stripe_session_id: "cs_unaccepted_expired"
        )
        get "/api/v1/course_checkouts/#{unaccepted_expired.id}/status", headers: headers
        assert_response :ok
        assert_equal current_version, response.parsed_body.dig("purchase_terms", "version")

        post "/api/v1/course_checkouts", params: { cohort_id: @csg_self_paced.id }, headers: headers, as: :json
        assert_response :unprocessable_entity
        assert_equal "purchase_terms_required", response.parsed_body.fetch("code")
        assert_empty calls
        assert_equal 0, @csg_self_paced.seats_taken

        unaccepted_expired.update!(status: "pending", stripe_session_id: "cs_unaccepted_pending", checkout_expires_at: 1.minute.ago)
        get "/api/v1/course_checkouts/#{unaccepted_expired.id}/status", headers: headers
        assert_response :ok
        assert_equal current_version, response.parsed_body.dig("purchase_terms", "version")

        post "/api/v1/course_checkouts", params: { cohort_id: @csg_self_paced.id }, headers: headers, as: :json
        assert_response :unprocessable_entity
        assert_equal "purchase_terms_required", response.parsed_body.fetch("code")
        assert_equal [ :session_retrieve ], calls # Stripe says expired, so this is a fresh start.
        calls.clear
        assert_equal 0, @csg_self_paced.seats_taken
        assert_nil unaccepted_expired.reload.purchase_terms_acceptance

        # Session-less starting attempt with no recorded acceptance also cannot resume without accepting.
        unaccepted_expired.update!(
          status: "pending",
          stripe_session_id: nil,
          checkout_expires_at: 1.minute.ago,
          checkout_attempt: { "key" => "csg-starting-unaccepted", "requested_at" => Time.current.iso8601, "params" => { mode: "payment" } }
        )
        post "/api/v1/course_checkouts", params: { cohort_id: @csg_self_paced.id }, headers: headers, as: :json
        assert_response :unprocessable_entity
        assert_equal "purchase_terms_required", response.parsed_body.fetch("code")
        assert_empty calls
        assert_equal 0, @csg_self_paced.seats_taken
      end
    end

    test "valid acceptance records terms details, open accepted session resumes after terms change, and expired attempt requires new terms in #{mode_label}" do
      ENV["ACTIVE_SCHOOL_SLUGS"] = active_slugs
      headers = auth_headers(@buyer, school_slug: active_slugs ? "csg" : nil)
      v1 = @csg_self_paced.purchase_terms_version

      purchase = nil
      v2 = nil
      travel_to Time.utc(2026, 12, 20, 3, 0, 0) do
        with_stripe_spy(session_id: "cs_accepted_v1", session_url: "https://checkout.stripe.test/v1") do |calls|
          post "/api/v1/course_checkouts",
            params: { cohort_id: @csg_self_paced.id, purchase_terms_version: v1, confirmed_adult: true },
            headers: headers, as: :json
          assert_response :ok
          assert_equal "https://checkout.stripe.test/v1", response.parsed_body.fetch("url")
          assert_equal [ :price_retrieve, :session_create ], calls
        end

        purchase = @buyer.course_purchases.sole
        recorded = purchase.purchase_terms_acceptance
        assert purchase.purchase_terms_accepted?
        assert_equal v1, recorded.fetch("version")
        assert_equal TERMS_V1, recorded.fetch("text")
        assert_equal Digest::SHA256.hexdigest(TERMS_V1), recorded.fetch("text_sha256")
        assert_equal true, recorded.fetch("confirmed_adult")
        assert_equal "2026-12-20T03:00:00Z", recorded.fetch("accepted_at")

        # Status does not ask for purchase terms again on an accepted open session.
        get "/api/v1/course_checkouts/#{purchase.id}/status", headers: headers
        assert_response :ok
        assert_equal true, response.parsed_body.fetch("can_continue")
        refute response.parsed_body.key?("purchase_terms")

        # Staff changes the terms text while the buyer's session is still open.
        @csg_self_paced.update!(purchase_terms_text: TERMS_V2)
        v2 = @csg_self_paced.purchase_terms_version
        assert_not_equal v1, v2

        # Resuming the open session succeeds WITHOUT re-accepting and preserves the original acceptance.
        with_stripe_spy(retrieve_status: "open", retrieve_url: "https://checkout.stripe.test/v1") do |calls|
          post "/api/v1/course_checkouts", params: { cohort_id: @csg_self_paced.id }, headers: headers, as: :json
          assert_response :ok
          assert_equal "https://checkout.stripe.test/v1", response.parsed_body.fetch("url")
          assert_equal [ :session_retrieve ], calls
        end
        assert_equal recorded, purchase.reload.purchase_terms_acceptance

        # Once Stripe expires that session, resuming without accepting the new terms is refused,
        # local status moves to expired (releasing the seat), and no new Stripe session is created.
        with_stripe_spy(retrieve_status: "expired") do |calls|
          post "/api/v1/course_checkouts", params: { cohort_id: @csg_self_paced.id }, headers: headers, as: :json
          assert_response :unprocessable_entity
          assert_equal "purchase_terms_required", response.parsed_body.fetch("code")
          assert_equal v2, response.parsed_body.dig("purchase_terms", "version")
          assert_equal TERMS_V2, response.parsed_body.dig("purchase_terms", "text")
          assert_equal [ :session_retrieve ], calls
        end
        assert_equal "expired", purchase.reload.status
        assert_equal 0, @csg_self_paced.seats_taken

        # Status now tells the frontend that continuing needs the current terms.
        get "/api/v1/course_checkouts/#{purchase.id}/status", headers: headers
        assert_response :ok
        assert_equal true, response.parsed_body.fetch("can_continue")
        assert_equal v2, response.parsed_body.dig("purchase_terms", "version")
        assert_equal TERMS_V2, response.parsed_body.dig("purchase_terms", "text")
      end

      # Accepting the new version creates a fresh attempt with v2 recorded.
      travel_to Time.utc(2026, 12, 20, 3, 5, 0) do
        with_stripe_spy(retrieve_status: "expired", session_id: "cs_accepted_v2", session_url: "https://checkout.stripe.test/v2") do |calls|
          post "/api/v1/course_checkouts",
            params: { cohort_id: @csg_self_paced.id, purchase_terms_version: v2, confirmed_adult: true },
            headers: headers, as: :json
          assert_response :ok
          assert_equal "https://checkout.stripe.test/v2", response.parsed_body.fetch("url")
          assert_equal [ :session_retrieve, :price_retrieve, :session_create ], calls
        end
        updated = purchase.reload.purchase_terms_acceptance
        assert_equal v2, updated.fetch("version")
        assert_equal TERMS_V2, updated.fetch("text")
        assert_equal Digest::SHA256.hexdigest(TERMS_V2), updated.fetch("text_sha256")
        assert_equal true, updated.fetch("confirmed_adult")
        assert_equal "2026-12-20T03:05:00Z", updated.fetch("accepted_at")
      end
    end
  end

  test "concurrent terms edit between Stripe price verification and cohort lock refuses before creating a session" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    headers = auth_headers(@buyer, school_slug: "csg")
    v1 = @csg_self_paced.purchase_terms_version
    cohort_id = @csg_self_paced.id
    calls = []

    prices = Object.new
    prices.define_singleton_method(:retrieve) do |_id|
      calls << :price_retrieve
      # Simulate staff editing terms text while Stripe price check is in flight.
      Cohort.find(cohort_id).update!(purchase_terms_text: TERMS_V2)
      OpenStruct.new(active: true, currency: "usd", type: "one_time", unit_amount: 14_900)
    end
    test_case = self
    sessions = Object.new
    sessions.define_singleton_method(:create) { |_params, _opts| calls << :session_create; test_case.flunk "Must not create Stripe session after terms changed" }
    client = OpenStruct.new(v1: OpenStruct.new(prices: prices, checkout: OpenStruct.new(sessions: sessions)))

    CourseCheckout.stub(:client, client) do
      post "/api/v1/course_checkouts",
        params: { cohort_id: @csg_self_paced.id, purchase_terms_version: v1, confirmed_adult: true },
        headers: headers, as: :json
    end

    assert_response :unprocessable_entity
    assert_equal "purchase_terms_required", response.parsed_body.fetch("code")
    assert_equal @csg_self_paced.reload.purchase_terms_version, response.parsed_body.dig("purchase_terms", "version")
    assert_equal TERMS_V2, response.parsed_body.dig("purchase_terms", "text")
    assert_equal [ :price_retrieve ], calls
    assert_equal 0, @csg_self_paced.seats_taken
    purchase = @buyer.course_purchases.sole
    assert_equal "failed", purchase.status
    assert_nil purchase.purchase_terms_acceptance
  end

  test "accepting current terms allows resuming an open unaccepted session without replacing it" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    headers = auth_headers(@buyer, school_slug: "csg")
    v1 = @csg_self_paced.purchase_terms_version
    open_unaccepted = @buyer.course_purchases.create!(
      cohort: @csg_self_paced,
      status: "pending",
      stripe_price_id: @csg_self_paced.stripe_price_id,
      price_cents: @csg_self_paced.public_price_cents,
      stripe_session_id: "cs_open_unaccepted",
      checkout_url: "https://checkout.stripe.test/open-unaccepted",
      checkout_expires_at: 1.hour.from_now
    )

    with_stripe_spy(retrieve_status: "open", retrieve_url: "https://checkout.stripe.test/open-unaccepted") do |calls|
      post "/api/v1/course_checkouts",
        params: { cohort_id: @csg_self_paced.id, purchase_terms_version: v1, confirmed_adult: true },
        headers: headers, as: :json
      assert_response :ok
      assert_equal "https://checkout.stripe.test/open-unaccepted", response.parsed_body.fetch("url")
      assert_equal [ :session_retrieve ], calls
    end

    assert open_unaccepted.reload.purchase_terms_accepted?
    assert_equal v1, open_unaccepted.purchase_terms_acceptance.fetch("version")
    assert_equal "cs_open_unaccepted", open_unaccepted.purchase_terms_acceptance.fetch("attempt_id")
    assert_equal "cs_open_unaccepted", open_unaccepted.stripe_session_id
  end

  test "acceptance bound to an earlier payment attempt does not carry over when a newer attempt replaces checkout_attempt" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    headers = auth_headers(@buyer, school_slug: "csg")
    v1 = @csg_self_paced.purchase_terms_version

    with_stripe_spy(session_id: "cs_attempt_a", session_url: "https://checkout.stripe.test/a") do
      post "/api/v1/course_checkouts",
        params: { cohort_id: @csg_self_paced.id, purchase_terms_version: v1, confirmed_adult: true },
        headers: headers, as: :json
      assert_response :ok
    end

    purchase = @buyer.course_purchases.sole
    attempt_a_key = purchase.checkout_attempt.fetch("key")
    assert_equal attempt_a_key, purchase.purchase_terms_acceptance.fetch("attempt_id")
    assert purchase.purchase_terms_accepted?

    # Staff publishes V2, and another process replaces checkout_attempt/session while leaving the V1 acceptance in place.
    @csg_self_paced.update!(purchase_terms_text: TERMS_V2)
    v2 = @csg_self_paced.purchase_terms_version
    attempt_b_key = "csg-course-#{purchase.id}-attempt-b"
    purchase.update_columns(
      checkout_attempt: { "key" => attempt_b_key, "requested_at" => Time.current.iso8601, "params" => { "mode" => "payment" } },
      stripe_session_id: "cs_attempt_b",
      checkout_url: "https://checkout.stripe.test/b"
    )

    purchase.reload
    refute purchase.purchase_terms_accepted?

    get "/api/v1/course_checkouts/#{purchase.id}/status", headers: headers
    assert_response :ok
    assert_equal v2, response.parsed_body.dig("purchase_terms", "version")
    refute response.body.include?(attempt_a_key)
    refute response.body.include?(attempt_b_key)

    with_stripe_spy(retrieve_status: "open", retrieve_url: "https://checkout.stripe.test/b") do |calls|
      post "/api/v1/course_checkouts", params: { cohort_id: @csg_self_paced.id }, headers: headers, as: :json
      assert_response :unprocessable_entity
      assert_equal "purchase_terms_required", response.parsed_body.fetch("code")
      assert_equal v2, response.parsed_body.dig("purchase_terms", "version")
      assert_equal [ :session_retrieve ], calls
      calls.clear
      refute response.body.include?(attempt_a_key)
      refute response.body.include?(attempt_b_key)

      post "/api/v1/course_checkouts",
        params: { cohort_id: @csg_self_paced.id, purchase_terms_version: v2, confirmed_adult: true },
        headers: headers, as: :json
      assert_response :ok
      assert_equal "https://checkout.stripe.test/b", response.parsed_body.fetch("url")
      assert_equal [ :session_retrieve ], calls
    end

    purchase.reload
    assert purchase.purchase_terms_accepted?
    assert_equal v2, purchase.purchase_terms_acceptance.fetch("version")
    assert_equal attempt_b_key, purchase.purchase_terms_acceptance.fetch("attempt_id")
  end

  test "open purchase sold self-paced still requires terms after cohort switches to guided, and stops safely if terms text is cleared" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    headers = auth_headers(@buyer, school_slug: "csg")
    v1 = @csg_self_paced.purchase_terms_version

    pending_purchase = @buyer.course_purchases.create!(
      cohort: @csg_self_paced,
      status: "pending",
      stripe_price_id: @csg_self_paced.stripe_price_id,
      price_cents: @csg_self_paced.public_price_cents,
      stripe_session_id: "cs_sold_self_paced",
      checkout_url: "https://checkout.stripe.test/sold-self-paced",
      checkout_expires_at: 1.hour.from_now
    )
    assert_equal "self_paced", pending_purchase.sold_terms[:course_delivery]

    # Staff switches the cohort from self_paced to guided while leaving the terms text.
    @csg_self_paced.update!(course_delivery: "guided")
    refute @csg_self_paced.purchase_terms_required?
    assert pending_purchase.reload.purchase_terms_required?

    # Status still prompts with the cohort's terms text.
    get "/api/v1/course_checkouts/#{pending_purchase.id}/status", headers: headers
    assert_response :ok
    assert_equal v1, response.parsed_body.dig("purchase_terms", "version")
    assert_equal TERMS_V1, response.parsed_body.dig("purchase_terms", "text")

    # Service and controller still refuse resuming without accepting the terms.
    with_stripe_spy(retrieve_status: "open", retrieve_url: "https://checkout.stripe.test/sold-self-paced") do |calls|
      assert_raises(CourseCheckout::PurchaseTermsRequired) do
        CourseCheckout.start!(user: @buyer, cohort: @csg_self_paced)
      end
      post "/api/v1/course_checkouts", params: { cohort_id: @csg_self_paced.id }, headers: headers, as: :json
      assert_response :unprocessable_entity
      assert_equal "purchase_terms_required", response.parsed_body.fetch("code")
      assert_equal v1, response.parsed_body.dig("purchase_terms", "version")
      assert_equal [ :session_retrieve ], calls.uniq
    end

    # If staff also clears the terms text, status does not crash and checkout stops with a contact-support message.
    @csg_self_paced.update!(purchase_terms_text: nil)
    get "/api/v1/course_checkouts/#{pending_purchase.id}/status", headers: headers
    assert_response :ok
    refute response.parsed_body.key?("purchase_terms")

    with_stripe_spy(retrieve_status: "open", retrieve_url: "https://checkout.stripe.test/sold-self-paced") do |calls|
      err = assert_raises(CourseCheckout::Unavailable) do
        CourseCheckout.start!(user: @buyer, cohort: @csg_self_paced, purchase_terms_version: v1, confirmed_adult: true)
      end
      assert_includes err.message, "contact support"

      post "/api/v1/course_checkouts",
        params: { cohort_id: @csg_self_paced.id, purchase_terms_version: v1, confirmed_adult: true },
        headers: headers, as: :json
      assert_response :unprocessable_entity
      assert_nil response.parsed_body["code"]
      assert_includes response.parsed_body.fetch("error"), "contact support"
      assert_equal [ :session_retrieve ], calls.uniq
    end

    # Restoring the terms text lets the buyer accept and resume the open self-paced session.
    @csg_self_paced.update!(purchase_terms_text: TERMS_V1)
    with_stripe_spy(retrieve_status: "open", retrieve_url: "https://checkout.stripe.test/sold-self-paced") do |calls|
      post "/api/v1/course_checkouts",
        params: { cohort_id: @csg_self_paced.id, purchase_terms_version: v1, confirmed_adult: true },
        headers: headers, as: :json
      assert_response :ok
      assert_equal "https://checkout.stripe.test/sold-self-paced", response.parsed_body.fetch("url")
      assert_equal [ :session_retrieve ], calls
    end
    assert pending_purchase.reload.purchase_terms_accepted?
  end

  test "expired self-paced checkout does not block a guided purchase after the offering changes" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    headers = auth_headers(@buyer, school_slug: "csg")
    purchase = @buyer.course_purchases.create!(
      cohort: @csg_self_paced,
      status: "pending",
      stripe_price_id: @csg_self_paced.stripe_price_id,
      price_cents: @csg_self_paced.public_price_cents,
      stripe_session_id: "cs_old_self_paced",
      checkout_url: "https://checkout.stripe.test/old-self-paced",
      checkout_expires_at: 1.minute.ago
    )
    @csg_self_paced.update!(course_delivery: "guided", purchase_terms_text: nil)
    assert purchase.reload.purchase_terms_required?

    with_stripe_spy(retrieve_status: "expired") do |calls|
      post "/api/v1/course_checkouts", params: { cohort_id: @csg_self_paced.id }, headers: headers, as: :json
      assert_response :ok
      assert_equal "https://checkout.stripe.test/spy", response.parsed_body.fetch("url")
      assert_includes calls, :session_create
    end
    purchase.reload
    assert_equal "cs_spy", purchase.stripe_session_id
    assert_equal "guided", purchase.sold_terms[:course_delivery]
    assert_nil purchase.purchase_terms_acceptance

    # A paid session is never replaced, whatever the offering has become.
    purchase.update!(stripe_session_id: "cs_paid", checkout_url: nil)
    with_stripe_spy(retrieve_status: "complete", retrieve_payment_status: "paid") do |calls|
      post "/api/v1/course_checkouts", params: { cohort_id: @csg_self_paced.id }, headers: headers, as: :json
      assert_response :unprocessable_entity
      assert_includes response.parsed_body.fetch("error"), "being confirmed"
      assert_equal [ :session_retrieve ], calls
    end
  end

  test "status follows the course's current setup once a pending checkout is past its expiry" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    headers = auth_headers(@buyer, school_slug: "csg")
    purchase = @buyer.course_purchases.create!(
      cohort: @csg_self_paced,
      status: "pending",
      stripe_price_id: @csg_self_paced.stripe_price_id,
      price_cents: @csg_self_paced.public_price_cents,
      stripe_session_id: "cs_lapsed",
      checkout_url: "https://checkout.stripe.test/lapsed",
      checkout_expires_at: 1.hour.from_now
    )
    # The terms text stays on the course when staff switch it to guided.
    @csg_self_paced.update!(course_delivery: "guided")
    assert @csg_self_paced.purchase_terms_text.present?

    get "/api/v1/course_checkouts/#{purchase.id}/status", headers: headers
    assert response.parsed_body.key?("purchase_terms"), "an open self-paced checkout keeps its terms"

    purchase.update!(checkout_expires_at: 1.minute.ago)
    get "/api/v1/course_checkouts/#{purchase.id}/status", headers: headers
    assert_response :ok
    assert response.parsed_body.fetch("can_continue")
    refute response.parsed_body.key?("purchase_terms"), "a guided purchase never asks for self-paced terms"

    # If Stripe says the old checkout is still open, its terms are still required.
    with_stripe_spy(retrieve_status: "open", retrieve_url: "https://checkout.stripe.test/lapsed") do |calls|
      post "/api/v1/course_checkouts", params: { cohort_id: @csg_self_paced.id }, headers: headers, as: :json
      assert_response :unprocessable_entity
      assert_equal "purchase_terms_required", response.parsed_body.fetch("code")
      assert_equal [ :session_retrieve ], calls
    end

    @csg_self_paced.update!(course_delivery: "self_paced")
    get "/api/v1/course_checkouts/#{purchase.id}/status", headers: headers
    assert_equal @csg_self_paced.purchase_terms_version, response.parsed_body.dig("purchase_terms", "version")
  end

  test "a lapsed checkout with accepted terms resumes without asking again, even after the terms change" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    headers = auth_headers(@buyer, school_slug: "csg")
    version = @csg_self_paced.purchase_terms_version
    with_stripe_spy do
      post "/api/v1/course_checkouts", params: { cohort_id: @csg_self_paced.id, purchase_terms_version: version, confirmed_adult: true }, headers: headers, as: :json
      assert_response :ok
    end
    purchase = @buyer.course_purchases.find_by!(cohort: @csg_self_paced)
    @csg_self_paced.update!(purchase_terms_text: TERMS_V2)
    refute_equal version, @csg_self_paced.purchase_terms_version
    purchase.update!(checkout_expires_at: 1.minute.ago)

    get "/api/v1/course_checkouts/#{purchase.id}/status", headers: headers
    assert response.parsed_body.fetch("can_continue")
    refute response.parsed_body.key?("purchase_terms"), "asking again would only end in a conflict"

    # Still open at Stripe: it resumes on the terms the buyer agreed to.
    with_stripe_spy(retrieve_status: "open", retrieve_url: "https://checkout.stripe.test/still-open") do
      post "/api/v1/course_checkouts", params: { cohort_id: @csg_self_paced.id }, headers: headers, as: :json
      assert_response :ok
      assert_equal "https://checkout.stripe.test/still-open", response.parsed_body.fetch("url")
    end

    # Expired at Stripe: the new terms are asked for then, and shown to the buyer.
    with_stripe_spy(retrieve_status: "expired") do |calls|
      post "/api/v1/course_checkouts", params: { cohort_id: @csg_self_paced.id }, headers: headers, as: :json
      assert_response :unprocessable_entity
      assert_equal "purchase_terms_required", response.parsed_body.fetch("code")
      assert_equal @csg_self_paced.purchase_terms_version, response.parsed_body.dig("purchase_terms", "version")
      refute_includes calls, :session_create
    end
  end

  test "open purchase sold guided resumes without purchase terms after cohort switches to self-paced" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    headers = auth_headers(@buyer, school_slug: "csg")

    pending_guided = @buyer.course_purchases.create!(
      cohort: @csg_guided,
      status: "pending",
      stripe_price_id: @csg_guided.stripe_price_id,
      price_cents: @csg_guided.public_price_cents,
      stripe_session_id: "cs_sold_guided",
      checkout_url: "https://checkout.stripe.test/sold-guided",
      checkout_expires_at: 1.hour.from_now
    )
    assert_equal "guided", pending_guided.sold_terms[:course_delivery]

    # Staff switches the cohort from guided to self_paced and sets purchase terms.
    @csg_guided.update!(course_delivery: "self_paced", purchase_terms_text: TERMS_V1)
    assert @csg_guided.purchase_terms_required?
    refute pending_guided.reload.purchase_terms_required?

    # Status does not ask for purchase terms on the open guided purchase.
    get "/api/v1/course_checkouts/#{pending_guided.id}/status", headers: headers
    assert_response :ok
    refute response.parsed_body.key?("purchase_terms")

    # Service and controller resume cleanly without new acceptance.
    with_stripe_spy(retrieve_status: "open", retrieve_url: "https://checkout.stripe.test/sold-guided") do |calls|
      url = CourseCheckout.start!(user: @buyer, cohort: @csg_guided)
      assert_equal "https://checkout.stripe.test/sold-guided", url

      post "/api/v1/course_checkouts", params: { cohort_id: @csg_guided.id }, headers: headers, as: :json
      assert_response :ok
      assert_equal "https://checkout.stripe.test/sold-guided", response.parsed_body.fetch("url")
      assert_equal [ :session_retrieve, :session_retrieve ], calls
    end
    assert_nil pending_guided.reload.purchase_terms_acceptance

    # Once expired, a fresh attempt uses the cohort's current self-paced requirement.
    pending_guided.update!(status: "expired", checkout_url: nil, checkout_expires_at: nil)
    get "/api/v1/course_checkouts/#{pending_guided.id}/status", headers: headers
    assert_response :ok
    assert_equal @csg_guided.purchase_terms_version, response.parsed_body.dig("purchase_terms", "version")
  end

  test "malformed stored acceptance does not block paid webhook fulfillment, while writing malformed acceptance is refused" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    purchase = @buyer.course_purchases.create!(
      cohort: @csg_self_paced,
      status: "pending",
      stripe_price_id: @csg_self_paced.stripe_price_id,
      price_cents: @csg_self_paced.public_price_cents,
      stripe_session_id: "cs_malformed_stored"
    )

    # Writing a malformed acceptance is still refused by model validation.
    refute purchase.update(purchase_terms_acceptance: { "version" => "pt-incomplete" })
    assert_includes purchase.errors[:purchase_terms_acceptance], "is incomplete"
    purchase.reload

    # Simulate an incomplete stored acceptance record already in the database.
    purchase.update_column(:purchase_terms_acceptance, { "version" => "pt-incomplete" })

    payload = {
      id: "evt_malformed_acceptance_paid",
      type: "checkout.session.completed",
      data: {
        object: {
          id: "cs_malformed_stored",
          client_reference_id: purchase.id.to_s,
          payment_status: "paid",
          payment_intent: "pi_malformed_stored",
          currency: "usd",
          amount_subtotal: @csg_self_paced.public_price_cents
        }
      }
    }.to_json
    timestamp = Time.current.to_i
    sig = OpenSSL::HMAC.hexdigest("SHA256", ENV.fetch("STRIPE_WEBHOOK_SECRET"), "#{timestamp}.#{payload}")

    post "/api/v1/course_checkout_webhooks",
      params: payload,
      headers: { "CONTENT_TYPE" => "application/json", "Stripe-Signature" => "t=#{timestamp},v1=#{sig}" }
    assert_response :ok

    assert_equal "paid", purchase.reload.status
    assert @buyer.enrollments.with_read_access.exists?(cohort: @csg_self_paced)
  end

  test "submitting newer terms version against an open accepted checkout returns 409 checkout_already_open while honoring Stripe state first" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    headers = auth_headers(@buyer, school_slug: "csg")
    v1 = @csg_self_paced.purchase_terms_version

    with_stripe_spy(session_id: "cs_open_v1", session_url: "https://checkout.stripe.test/open-v1") do
      post "/api/v1/course_checkouts",
        params: { cohort_id: @csg_self_paced.id, purchase_terms_version: v1, confirmed_adult: true },
        headers: headers, as: :json
      assert_response :ok
    end
    purchase = @buyer.course_purchases.sole
    original_acceptance = purchase.purchase_terms_acceptance

    @csg_self_paced.update!(purchase_terms_text: TERMS_V2)
    v2 = @csg_self_paced.purchase_terms_version

    # Different version while open: service raises CheckoutAlreadyOpen and controller returns 409 checkout_already_open.
    with_stripe_spy(retrieve_status: "open", retrieve_url: "https://checkout.stripe.test/open-v1") do |calls|
      err = assert_raises(CourseCheckout::CheckoutAlreadyOpen) do
        CourseCheckout.start!(user: @buyer, cohort: @csg_self_paced, purchase_terms_version: v2, confirmed_adult: true)
      end
      assert_equal "You already have a checkout open. It uses the terms you agreed to when you started it.", err.message

      post "/api/v1/course_checkouts",
        params: { cohort_id: @csg_self_paced.id, purchase_terms_version: v2, confirmed_adult: true },
        headers: headers, as: :json
      assert_response :conflict
      assert_equal "checkout_already_open", response.parsed_body.fetch("code")
      assert_equal "You already have a checkout open. It uses the terms you agreed to when you started it.", response.parsed_body.fetch("error")
      assert_equal [ :session_retrieve, :session_retrieve ], calls

      # Matching version returns the original URL.
      post "/api/v1/course_checkouts",
        params: { cohort_id: @csg_self_paced.id, purchase_terms_version: v1, confirmed_adult: true },
        headers: headers, as: :json
      assert_response :ok
      assert_equal "https://checkout.stripe.test/open-v1", response.parsed_body.fetch("url")

      # Normal resume (no version) returns the original URL.
      post "/api/v1/course_checkouts", params: { cohort_id: @csg_self_paced.id }, headers: headers, as: :json
      assert_response :ok
      assert_equal "https://checkout.stripe.test/open-v1", response.parsed_body.fetch("url")
    end
    assert_equal "cs_open_v1", purchase.reload.stripe_session_id
    assert_equal original_acceptance, purchase.purchase_terms_acceptance

    # Stripe state is checked first: a paid session still says payment is being confirmed.
    with_stripe_spy(retrieve_status: "complete", retrieve_payment_status: "paid", retrieve_url: nil) do
      post "/api/v1/course_checkouts",
        params: { cohort_id: @csg_self_paced.id, purchase_terms_version: v2, confirmed_adult: true },
        headers: headers, as: :json
      assert_response :unprocessable_entity
      assert_equal "Your payment is being confirmed", response.parsed_body.fetch("error")
    end

    # An expired session still goes to a fresh attempt under V2.
    with_stripe_spy(retrieve_status: "expired", session_id: "cs_fresh_v2", session_url: "https://checkout.stripe.test/fresh-v2") do |calls|
      post "/api/v1/course_checkouts",
        params: { cohort_id: @csg_self_paced.id, purchase_terms_version: v2, confirmed_adult: true },
        headers: headers, as: :json
      assert_response :ok
      assert_equal "https://checkout.stripe.test/fresh-v2", response.parsed_body.fetch("url")
      assert_equal [ :session_retrieve, :session_retrieve, :price_retrieve, :session_create ], calls
    end
    assert_equal v2, purchase.reload.purchase_terms_acceptance.fetch("version")
    assert_equal "cs_fresh_v2", purchase.stripe_session_id
  end

  test "concurrent terms edit while recording acceptance on an open unaccepted session refuses under cohort lock" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    headers = auth_headers(@buyer, school_slug: "csg")
    v1 = @csg_self_paced.purchase_terms_version
    cohort_id = @csg_self_paced.id
    open_unaccepted = @buyer.course_purchases.create!(
      cohort: @csg_self_paced,
      status: "pending",
      stripe_price_id: @csg_self_paced.stripe_price_id,
      price_cents: @csg_self_paced.public_price_cents,
      stripe_session_id: "cs_race_open_unaccepted",
      checkout_url: "https://checkout.stripe.test/race-open",
      checkout_expires_at: 1.hour.from_now
    )

    sessions = Object.new
    sessions.define_singleton_method(:retrieve) do |_id|
      # Simulate staff editing terms text while Stripe session retrieval is in flight,
      # right before record_acceptance_for_open_purchase! acquires cohort.with_lock.
      Cohort.find(cohort_id).update!(purchase_terms_text: TERMS_V2)
      OpenStruct.new(status: "open", payment_status: "unpaid", url: "https://checkout.stripe.test/race-open")
    end
    client = OpenStruct.new(v1: OpenStruct.new(checkout: OpenStruct.new(sessions: sessions)))

    CourseCheckout.stub(:client, client) do
      post "/api/v1/course_checkouts",
        params: { cohort_id: @csg_self_paced.id, purchase_terms_version: v1, confirmed_adult: true },
        headers: headers, as: :json
    end

    assert_response :unprocessable_entity
    assert_equal "purchase_terms_required", response.parsed_body.fetch("code")
    assert_equal PurchaseTermsAcceptance.version_for(TERMS_V2), response.parsed_body.dig("purchase_terms", "version")
    assert_equal TERMS_V2, response.parsed_body.dig("purchase_terms", "text")
    assert_nil open_unaccepted.reload.purchase_terms_acceptance
  end

  test "guided CSG offers and other schools do not require purchase terms" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,other-terms"

    with_stripe_spy(session_id: "cs_guided_ok", session_url: "https://checkout.stripe.test/guided") do
      post "/api/v1/course_checkouts",
        params: { cohort_id: @csg_guided.id },
        headers: auth_headers(@buyer, school_slug: "csg"), as: :json
      assert_response :ok
      assert_equal "https://checkout.stripe.test/guided", response.parsed_body.fetch("url")
    end
    assert_nil CoursePurchase.find_by!(user: @buyer, cohort: @csg_guided).purchase_terms_acceptance

    with_stripe_spy(session_id: "cs_other_ok", session_url: "https://checkout.stripe.test/other") do
      post "/api/v1/course_checkouts",
        params: { cohort_id: @other_self_paced.id },
        headers: auth_headers(@buyer, school_slug: "other-terms"), as: :json
      assert_response :ok
      assert_equal "https://checkout.stripe.test/other", response.parsed_body.fetch("url")
    end
    assert_nil CoursePurchase.find_by!(user: @buyer, cohort: @other_self_paced).purchase_terms_acceptance
  end

  test "a copied course starts closed without the original test student" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @env["ACTIVE_SCHOOL_SLUGS"]
    @csg_self_paced.update!(checkout_test_student: @buyer)
    post "/api/v1/cohorts/#{@csg_self_paced.id}/clone", params: { name: "Another course", client_request_id: "course-copy-example",
      start_date: (LearningCalendar.today + 30).iso8601, clone_curriculum: false }, headers: auth_headers(@admin, school_slug: "csg"), as: :json
    assert_response :created
    copy = Cohort.find(response.parsed_body.dig("clone", "id"))
    refute copy.public_checkout_enabled?
    assert_nil copy.checkout_test_student_id
  end

  test "admin verifies, tests, opens and closes sales with a history in either mode" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @env["ACTIVE_SCHOOL_SLUGS"]
    course = @csg_self_paced
    course.update!(settings: {}, public_checkout_enabled: false)
    path = "/api/v1/cohorts/#{course.id}"
    admin = auth_headers(@admin, school_slug: "csg")
    buyer = auth_headers(@buyer, school_slug: "csg")
    post "#{path}/setup_readiness", headers: admin
    assert_response :ok
    assert response.parsed_body.fetch("school_checkout").values.all?
    refute response.parsed_body.dig("readiness", "price_verified")
    with_stripe_spy do |calls|
      post "#{path}/verify_offering_price", headers: admin
      assert_response :ok
      assert_equal [ :price_retrieve ], calls
    end
    assert_equal true, course.feature_switch_changes.last.after["offering_price_verified"]
    assert_equal [ false, true ], SchoolAuditEvent.where(action: "cohort.settings_updated", subject_id: course.id).last.changeset["offering_price_verified"]
    patch path, params: { public_checkout_enabled: true, test_student_email: @buyer.email.upcase, sales_revision: 0 }, headers: admin, as: :json
    assert_response :ok
    sales = response.parsed_body.dig("cohort", "course_sales")
    assert_equal @buyer.email, sales.fetch("test_student_email")
    assert_equal [ nil, @buyer.id ], SchoolAuditEvent.where(action: "cohort.settings_updated", subject_id: course.id).last.changeset["checkout_test_student_id"]
    get "#{path}/feature_settings/changes", headers: admin
    assert_response :ok
    assert_includes response.parsed_body.fetch("changes").first.fetch("diff").pluck("key"), "checkout_test_student_id"

    get "/api/v1/course_offerings/#{course.public_slug}"
    assert_response :ok
    assert_equal false, response.parsed_body.dig("offering", "checkout_available")
    refute_includes response.body, @buyer.email
    refute_includes response.body, "test_student"
    get "/api/v1/course_checkouts", headers: buyer
    assert_equal [ course.id ], response.parsed_body.fetch("available_cohort_ids")
    with_stripe_spy do
      post "/api/v1/course_checkouts", params: { cohort_id: course.id, purchase_terms_version: course.purchase_terms_version, confirmed_adult: true }, headers: buyer, as: :json
      assert_response :ok
    end
    purchase = course.course_purchases.sole
    purchase.update!(status: "expired", checkout_url: nil)
    patch path, params: { test_student_email: nil, sales_revision: sales.fetch("revision"), public_checkout_enabled: true }, headers: admin, as: :json
    assert_response :ok
    refute course.reload.checkout_test_student_id
    get "/api/v1/course_offerings/#{course.public_slug}"
    assert response.parsed_body.dig("offering", "checkout_available")

    patch path, params: { public_checkout_enabled: false }, headers: admin, as: :json
    assert_response :ok
    refute course.reload.public_checkout_enabled?
  end

  test "only an admin acting in the owning school can verify or open a course" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,other-terms"
    outsider = create_user("outside", :admin)
    [ outsider, @admin ].each { |user| @other_school.school_memberships.create!(user: user, role: :admin, state: :active) }
    @other_self_paced.update!(public_checkout_enabled: false)
    @csg_self_paced.update!(public_checkout_enabled: false)
    with_stripe_spy do |calls|
      [ @buyer, @instructor ].each do |user|
        headers = auth_headers(user, school_slug: "csg")
        path = "/api/v1/cohorts/#{@csg_self_paced.id}"
        post "#{path}/verify_offering_price", headers: headers
        assert_response :forbidden
        post "#{path}/setup_readiness", headers: headers
        assert_response :forbidden
        patch path, params: { public_checkout_enabled: true }, headers: headers, as: :json
        assert_response :forbidden
      end
      [ outsider, @admin ].each do |user|
        headers = auth_headers(user, school_slug: @other_school.slug)
        path = "/api/v1/cohorts/#{@other_self_paced.id}"
        post "#{path}/verify_offering_price", headers: headers
        assert_response :forbidden
        post "#{path}/setup_readiness", headers: headers
        assert_equal false, response.parsed_body.dig("school_checkout", "enabled")
        patch path, params: { public_checkout_enabled: true }, headers: headers, as: :json
        assert_response :unprocessable_entity
        patch "/api/v1/cohorts/#{@csg_self_paced.id}", params: { public_checkout_enabled: true }, headers: headers, as: :json
        assert_response :not_found
      end
      post "/api/v1/cohorts/#{@csg_guided.id}/verify_offering_price", headers: auth_headers(@admin, school_slug: "csg")
      assert_response :forbidden
      assert_empty calls
    end
  end

  test "test students must be active students of the course school with accepted accounts" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,other-terms"
    outside = create_user("outside", :student)
    @other_school.school_memberships.create!(user: outside, role: :student, state: :active)
    paused = create_user("paused", :student)
    @csg.school_memberships.create!(user: paused, role: :student, state: :paused)
    pending = create_user("invited", :student)
    pending.update!(clerk_id: "pending_fixture")
    @csg.school_memberships.create!(user: pending, role: :student, state: :active)
    [ outside, paused, pending, @admin, @instructor ].each do |user|
      patch "/api/v1/cohorts/#{@csg_self_paced.id}", params: { test_student_email: user.email, sales_revision: 0 },
        headers: auth_headers(@admin, school_slug: "csg"), as: :json
      assert_response :unprocessable_entity
      assert_nil @csg_self_paced.reload.checkout_test_student_id
    end
  end

  test "a second admin cannot open sales with a stale confirmation" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    second = create_user("second", :admin)
    @csg.school_memberships.create!(user: second, role: :admin, state: :active)
    path = "/api/v1/cohorts/#{@csg_self_paced.id}"
    patch path, params: { test_student_email: @buyer.email, sales_revision: 0 }, headers: auth_headers(@admin, school_slug: "csg"), as: :json
    assert_response :ok
    patch path, params: { test_student_email: nil, sales_revision: 0, public_checkout_enabled: true }, headers: auth_headers(second, school_slug: "csg"), as: :json
    assert_response :unprocessable_entity
    assert_equal @buyer.id, @csg_self_paced.reload.checkout_test_student_id

    @csg_self_paced.update_columns(public_checkout_enabled: true)
    patch path, params: { public_checkout_enabled: false, sales_revision: 0 }, headers: auth_headers(second, school_slug: "csg"), as: :json
    assert_response :ok, "Closing from an old page still closes"
    assert_not @csg_self_paced.reload.public_checkout_enabled?
  end

  test "a student who already has the course can't be its test student" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    course = @csg_self_paced
    course.course_purchases.create!(user: @buyer, status: "paid", stripe_price_id: course.stripe_price_id,
      price_cents: course.public_price_cents, stripe_payment_intent_id: "pi_earlier")
    patch "/api/v1/cohorts/#{course.id}", params: { test_student_email: @buyer.email, sales_revision: 0 }, headers: auth_headers(@admin, school_slug: "csg"), as: :json
    assert_response :unprocessable_entity
    assert_includes response.parsed_body.fetch("errors").join, "already has this course"
    assert_nil course.reload.checkout_test_student_id
  end

  test "an older paid attempt keeps sales restricted until the test payment is fully refunded" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @env["ACTIVE_SCHOOL_SLUGS"]
    course = @csg_self_paced
    course.update!(checkout_test_student: @buyer)
    enrollment = course.enrollments.create!(user: @buyer, status: :active, school_id: course.school_id, curriculum_id: course.curriculum_id)
    paid = course.course_purchases.create!(user: @buyer, status: "paid", stripe_price_id: course.stripe_price_id,
      price_cents: course.public_price_cents, stripe_payment_intent_id: "pi_demo")
    course.course_purchases.create!(user: @buyer, status: "failed", stripe_price_id: course.stripe_price_id)
    assert_equal 1, course.seats_taken
    path = "/api/v1/cohorts/#{course.id}"
    headers = auth_headers(@admin, school_slug: "csg")
    patch path, params: { public_checkout_enabled: false, sales_revision: 0 }, headers: headers, as: :json
    assert_response :ok
    assert_equal @buyer.id, course.reload.checkout_test_student_id
    revision = response.parsed_body.dig("cohort", "course_sales", "revision")
    params = { test_student_email: nil, public_checkout_enabled: true, sales_revision: revision }
    patch path, params: params, headers: headers, as: :json
    assert_response :unprocessable_entity
    intents = Object.new
    intents.define_singleton_method(:retrieve) { |_id| OpenStruct.new(amount: paid.price_cents, metadata: { "course_purchase_id" => paid.id }) }
    CourseCheckout.stub(:client, OpenStruct.new(v1: OpenStruct.new(payment_intents: intents))) do
      CoursePurchaseFulfillment.revoke!(payment_intent_id: paid.stripe_payment_intent_id, status: "refunded")
    end
    assert enrollment.reload.dropped?
    assert_equal 0, course.seats_taken
    patch path, params: params, headers: headers, as: :json
    assert_response :ok
    assert_nil course.reload.checkout_test_student_id
  end

  test "an uncertain attempt blocks both replacement and release even after the local hold ends" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    course = @csg_self_paced
    course.update!(checkout_test_student: @buyer)
    second = create_user("replacement", :student)
    @csg.school_memberships.create!(user: second, role: :student, state: :active)
    purchase = course.course_purchases.create!(user: @buyer, stripe_price_id: course.stripe_price_id,
      checkout_attempt: { "requested_at" => 2.days.ago.iso8601 }, checkout_expires_at: 1.day.ago)
    [ "pending", "failed" ].each do |status|
      purchase.update!(status: status)
      [ nil, second.email ].each do |email|
        patch "/api/v1/cohorts/#{course.id}", params: { test_student_email: email, sales_revision: 0 },
          headers: auth_headers(@admin, school_slug: "csg"), as: :json
        assert_response :unprocessable_entity
        assert_equal @buyer.id, course.reload.checkout_test_student_id
      end
    end
  end

  test "only resolved test purchases allow a change of student or public sales" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @env["ACTIVE_SCHOOL_SLUGS"]
    course = @csg_self_paced
    course.update!(checkout_test_student: @buyer)
    second = create_user("second", :student)
    @csg.school_memberships.find_or_create_by!(user: second) { |member| member.assign_attributes(role: :student, state: :active) }
    purchase = course.course_purchases.create!(user: @buyer, stripe_price_id: course.stripe_price_id)
    path = "/api/v1/cohorts/#{course.id}"
    headers = auth_headers(@admin, school_slug: "csg")
    [
      [ "pending", "cs_open", false ], [ "pending", nil, false ], [ "paid", "cs_paid", false ],
      [ "disputed", "cs_disputed", false ], [ "expired", nil, false ],
      [ "expired", "cs_expired", true ], [ "failed", "cs_failed", true ], [ "failed", nil, true ], [ "refunded", "cs_refunded", true ]
    ].each do |status, session, resolved|
      purchase.update!(status: status, stripe_session_id: session)
      [ nil, second.email ].each do |email|
        revision = CourseSales.new(course.reload).details[:revision]
        patch path, params: { test_student_email: email, sales_revision: revision, public_checkout_enabled: true }, headers: headers, as: :json
        if resolved
          assert_response :ok
          assert_equal [ email ], [ course.reload.checkout_test_student&.email ]
          course.update!(checkout_test_student: @buyer)
        else
          assert_response :unprocessable_entity
          assert_includes response.body, "refund"
          assert_equal @buyer.id, course.reload.checkout_test_student_id
        end
      end
    end
    purchase.update!(status: "pending", stripe_session_id: nil, checkout_attempt: { "requested_at" => 2.days.ago.iso8601 })
    assert CourseSales.new(course).details[:blocked_reason]
    patch path, params: { course_delivery: "guided", public_checkout_enabled: false }, headers: headers, as: :json
    assert_response :unprocessable_entity
    purchase.update!(status: "refunded")
    course.enrollments.create!(user: @buyer, status: :dropped)
    assert_equal 0, course.seats_taken
  end

  test "other students cannot start, resume, continue or retry a restricted checkout" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    course = @csg_self_paced
    tester = create_user("tester", :student)
    @csg.school_memberships.create!(user: tester, role: :student, state: :active)
    course.update!(checkout_test_student: tester)
    headers = auth_headers(@buyer, school_slug: "csg")
    get "/api/v1/course_checkouts", headers: headers
    assert_equal({ "purchases" => [] }, response.parsed_body)
    with_stripe_spy do |calls|
      [ nil, "pending", "expired", "failed", "starting" ].each do |status|
        if status
          purchase = course.course_purchases.find_or_initialize_by(user: @buyer)
          starting = status == "starting"
          purchase.update!(status: starting ? "pending" : status, stripe_price_id: course.stripe_price_id,
            stripe_session_id: starting ? nil : "cs_old", checkout_attempt: { "requested_at" => Time.current.iso8601 })
          get "/api/v1/course_checkouts", headers: headers
          assert response.parsed_body.fetch("purchases").all? { |item| item.fetch("checkout_closed") }
          get "/api/v1/course_checkouts/#{purchase.id}/status", headers: headers
          assert_equal [ false, false ], response.parsed_body.values_at("can_resume", "can_continue")
        end
        post "/api/v1/course_checkouts", params: { cohort_id: course.id, confirmed_adult: true, purchase_terms_version: course.purchase_terms_version }, headers: headers, as: :json
        assert_response :unprocessable_entity
        assert_equal({ "error" => "Not open yet" }, response.parsed_body)
      end
      assert_empty calls
    end
  end

  test "checkout rechecks the student after price verification and open session lookup" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    course = @csg_self_paced
    tester = create_user("tester", :student)
    @csg.school_memberships.create!(user: tester, role: :student, state: :active)
    provider = Object.new
    provider.define_singleton_method(:retrieve) do |_id|
      Cohort.find(course.id).update!(checkout_test_student: tester)
      OpenStruct.new(active: true, currency: "usd", type: "one_time", unit_amount: course.public_price_cents,
        status: "open", payment_status: "unpaid", url: "https://checkout.example.test")
    end
    client = OpenStruct.new(v1: OpenStruct.new(prices: provider, checkout: OpenStruct.new(sessions: provider)))
    CourseCheckout.stub(:client, client) do
      2.times do |index|
        if index.positive?
          course.reload.update!(checkout_test_student: nil)
          course.course_purchases.sole.update!(status: "pending", stripe_session_id: "cs_open")
        end
        post "/api/v1/course_checkouts", params: { cohort_id: course.id, confirmed_adult: true, purchase_terms_version: course.purchase_terms_version },
          headers: auth_headers(@buyer, school_slug: "csg"), as: :json
        assert_response :unprocessable_entity
        assert_equal "Not open yet", response.parsed_body.fetch("error")
      end
    end
  end

  test "a checkout that opens just as sales close is expired and never handed to the buyer" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    course = @csg_self_paced
    tester = create_user("tester", :student)
    @csg.school_memberships.create!(user: tester, role: :student, state: :active)
    [ { public_checkout_enabled: false }, { checkout_test_student: tester }, { status: :archived } ].each_with_index do |change, index|
      course.reload.update!(public_checkout_enabled: true, checkout_test_student: nil, status: :active)
      expired = []
      with_stripe_spy(session_id: "cs_late_#{index}") do
        sessions = CourseCheckout.client.v1.checkout.sessions
        sessions.define_singleton_method(:create) do |_params, _opts|
          Cohort.find(course.id).update!(change)
          OpenStruct.new(id: "cs_late_#{index}", url: "https://checkout.example.test/late", expires_at: 1.hour.from_now.to_i)
        end
        # The answer stays the same when Stripe can't expire the session right away.
        sessions.define_singleton_method(:expire) do |id|
          expired << id
          raise Stripe::APIConnectionError if index == 1

          OpenStruct.new(id: id, status: "expired")
        end
        post "/api/v1/course_checkouts", params: { cohort_id: course.id, confirmed_adult: true, purchase_terms_version: course.purchase_terms_version },
          headers: auth_headers(@buyer, school_slug: "csg"), as: :json
      end
      assert_response :unprocessable_entity
      assert_equal({ "error" => "Not open yet" }, response.parsed_body)
      assert_equal [ "cs_late_#{index}" ], expired
      purchase = course.course_purchases.sole
      assert_equal [ index == 1 ? "pending" : "expired", "cs_late_#{index}" ], [ purchase.status, purchase.stripe_session_id ]
      assert_equal index == 1 ? 1 : 0, course.reload.seats_taken
      purchase.update!(status: "expired", checkout_url: nil)
    end
  end

  test "opening sales needs the current confirmation, and closing never does" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @env["ACTIVE_SCHOOL_SLUGS"]
    course = @csg_self_paced
    headers = auth_headers(@admin, school_slug: "csg")
    path = "/api/v1/cohorts/#{course.id}"
    course.update!(public_checkout_enabled: false)
    patch path, params: { public_checkout_enabled: true }, headers: headers, as: :json
    assert_response :unprocessable_entity
    refute course.reload.public_checkout_enabled?
    # A course switched to self-paced in the same save follows the same rule.
    @csg_guided.update!(public_checkout_enabled: false, purchase_terms_text: TERMS_V1)
    patch "/api/v1/cohorts/#{@csg_guided.id}", params: { course_delivery: "self_paced", public_checkout_enabled: true }, headers: headers, as: :json
    assert_response :unprocessable_entity
    assert @csg_guided.reload.guided?
    patch path, params: { public_checkout_enabled: true, sales_revision: 0 }, headers: headers, as: :json
    assert_response :ok
    patch path, params: { public_checkout_enabled: false }, headers: headers, as: :json
    assert_response :ok
    refute course.reload.public_checkout_enabled?
  end

  test "switching an open course to self-paced closes its sales until staff open them again" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @env["ACTIVE_SCHOOL_SLUGS"]
    course = @csg_guided
    assert course.public_checkout_enabled?
    patch "/api/v1/cohorts/#{course.id}", params: { course_delivery: "self_paced", purchase_terms_text: TERMS_V1 },
      headers: auth_headers(@admin, school_slug: "csg"), as: :json
    assert_response :ok
    assert course.reload.self_paced?
    refute course.public_checkout_enabled?
    assert_equal false, course.feature_switch_changes.last.after["public_checkout_enabled"]
  end

  test "archiving or finishing an open course closes its sales until staff open them again" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @env["ACTIVE_SCHOOL_SLUGS"]
    headers = auth_headers(@admin, school_slug: "csg")
    path = "/api/v1/cohorts/#{@csg_self_paced.id}"
    %w[archived completed].each do |status|
      @csg_self_paced.update!(status: :active, public_checkout_enabled: true)
      assert_difference -> { @csg_self_paced.feature_switch_changes.count }, 1, status do
        patch path, params: { status: status }, headers: headers, as: :json
        assert_response :ok
      end
      assert_not @csg_self_paced.reload.public_checkout_enabled?, status
      assert_not @csg_self_paced.checkout_open_to?(@buyer), status

      patch path, params: { status: "active" }, headers: headers, as: :json
      assert_response :ok
      assert_not @csg_self_paced.reload.public_checkout_enabled?, status
    end
  end

  test "moving a course's start date ahead closes sales it had open" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @env["ACTIVE_SCHOOL_SLUGS"]
    @csg_self_paced.update_columns(status: Cohort.statuses.fetch("upcoming"), start_date: Date.current - 1, public_checkout_enabled: true)
    assert @csg_self_paced.reload.checkout_open_to?(@buyer)
    patch "/api/v1/cohorts/#{@csg_self_paced.id}", params: { start_date: (Date.current + 30).iso8601 }, headers: auth_headers(@admin, school_slug: "csg"), as: :json
    assert_response :ok
    assert_not @csg_self_paced.reload.public_checkout_enabled?
  end

  test "a checkout Stripe has expired is released when sales close while it restarts" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @env["ACTIVE_SCHOOL_SLUGS"]
    headers = auth_headers(@buyer, school_slug: ("csg" if SchoolContext.enabled?))
    course = @csg_self_paced
    params = { cohort_id: course.id, purchase_terms_version: course.purchase_terms_version, confirmed_adult: true }
    with_stripe_spy do
      post "/api/v1/course_checkouts", params: params, headers: headers, as: :json
      assert_response :ok
    end
    purchase = CoursePurchase.find_by!(user: @buyer, cohort: course)
    assert_equal "pending", purchase.status

    close = -> { Cohort.where(id: course.id).update_all(public_checkout_enabled: false) }
    with_stripe_spy(retrieve_status: "expired", on_price: close) do |calls|
      post "/api/v1/course_checkouts", params: params, headers: headers, as: :json
      assert_response :unprocessable_entity
      assert_includes calls, :price_retrieve
      assert_not_includes calls, :session_create
    end
    assert_equal "expired", purchase.reload.status
  end

  test "a checkout for an archived or finished course reports that sales are closed" do
    %w[archived completed].each do |status|
      @csg_self_paced.update_columns(status: Cohort.statuses.fetch(status), public_checkout_enabled: true)
      assert_not @csg_self_paced.reload.checkout_open_to?(@buyer), status
    end
  end

  test "choosing a test student locks their account before the course" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @env["ACTIVE_SCHOOL_SLUGS"]
    locks = []
    record = ->(*, payload) { locks << payload[:sql][/FROM "(\w+)"/, 1] if payload[:sql].match?(/FOR (KEY SHARE|NO KEY UPDATE)\z/) }
    ActiveSupport::Notifications.subscribed(record, "sql.active_record") do
      patch "/api/v1/cohorts/#{@csg_self_paced.id}", params: { test_student_email: @buyer.email, sales_revision: 0 },
        headers: auth_headers(@admin, school_slug: "csg"), as: :json
    end
    assert_response :ok
    assert_equal %w[users cohorts], locks & %w[users cohorts]
  end

  private

  def create_user(name, role)
    User.create!(
      clerk_id: "purchase_terms_#{name}",
      email: "purchase-terms-#{name}@example.test",
      first_name: name.capitalize,
      role: role,
      community_terms_accepted_at: Time.current,
      community_terms_version: CommunityPolicy::VERSION
    )
  end

  def auth_headers(user, school_slug: nil)
    headers = { "Authorization" => "Bearer test_token_#{user.id}" }
    headers["X-School-Slug"] = school_slug if school_slug
    headers
  end

  def build_offering(school:, delivery:, slug:, terms:)
    curriculum = Curriculum.create!(name: "Curriculum #{slug}", status: :active, school_id: school.id)
    mod = curriculum.modules.create!(name: "Module", position: 0)
    lesson = mod.lessons.create!(title: "Lesson", position: 0)
    lesson.content_blocks.create!(block_type: :text, position: 0, body: "Fixture lesson")
    cohort = Cohort.create!(
      curriculum: curriculum,
      school_id: school.id,
      name: "Cohort #{slug}",
      public_title: "Course #{slug}",
      public_description: "Placeholder description.",
      public_image_url: "https://example.test/course.png",
      public_slug: slug,
      start_date: LearningCalendar.today(school_id: school.id),
      status: :active,
      cohort_type: :workshop,
      course_delivery: delivery,
      public_checkout_enabled: true,
      stripe_price_id: "price_#{slug.tr('-', '_')}",
      public_price_cents: 14_900,
      purchase_terms_text: terms
    )
    cohort.cohort_instructor_assignments.create!(user: @instructor)
    cohort.update!(support_instructor: @instructor)
    stamp_verified_offering_price(cohort)
    cohort
  end

  def with_stripe_spy(session_id: "cs_spy", session_url: "https://checkout.stripe.test/spy", retrieve_status: "expired", retrieve_payment_status: "unpaid", retrieve_url: nil, on_price: nil)
    calls = []
    prices = Object.new
    prices.define_singleton_method(:retrieve) do |_id|
      calls << :price_retrieve
      on_price&.call
      OpenStruct.new(active: true, currency: "usd", type: "one_time", unit_amount: 14_900)
    end
    sessions = Object.new
    sessions.define_singleton_method(:retrieve) do |_id|
      calls << :session_retrieve
      OpenStruct.new(status: retrieve_status, payment_status: retrieve_payment_status, url: retrieve_url)
    end
    sessions.define_singleton_method(:create) do |_params, _opts|
      calls << :session_create
      OpenStruct.new(id: session_id, url: session_url, expires_at: 1.hour.from_now.to_i)
    end
    client = OpenStruct.new(v1: OpenStruct.new(prices: prices, checkout: OpenStruct.new(sessions: sessions)))
    CourseCheckout.stub(:client, client) { yield calls }
  end
end
