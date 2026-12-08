require "test_helper"

class PublicAiDisclosuresTest < ActionDispatch::IntegrationTest
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS CSG_PUBLIC_HOSTS NEUTRAL_HOSTS].freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @csg = School.csg
    @school_b = School.create!(slug: "school-two-pub-disc", name: "School Two Pub Disc", time_zone: "America/Chicago")

    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@csg.slug},#{@school_b.slug}"
    ENV.delete("CSG_PUBLIC_HOSTS")
    ENV.delete("NEUTRAL_HOSTS")

    @csg_student = User.create!(clerk_id: "pub_csg_student", email: "pub-csg-student@example.test", role: :student)
    @school_b_student = User.create!(clerk_id: "pub_b_student", email: "pub-b-student@example.test", role: :student)
    @csg.school_memberships.create!(user: @csg_student, role: :student, state: :active)
    @school_b.school_memberships.create!(user: @school_b_student, role: :student, state: :active)

    Ai::RetentionPurger.reset_content_purgers!
  end

  teardown do
    Ai::RetentionPurger.reset_content_purgers!
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "returns empty array when no approved disclosures exist (PR 1 default)" do
    get "/api/v1/public/ai_disclosures", headers: { "Origin" => "https://learn.codeschoolofguam.com" }
    assert_response :success
    assert_equal({ "disclosures" => [] }, response.parsed_body)
    assert_includes response.headers["Cache-Control"], "no-store"

    as_user(@csg_student, school: @csg) do
      get "/api/v1/public/ai_disclosures", headers: @headers
      assert_response :success
      assert_equal({ "disclosures" => [] }, response.parsed_body)
    end
  end

  test "active approval renders even when feature switch is OFF and omits internal fields" do
    # Ensure school switch is explicitly OFF.
    setting = SchoolSetting.for_school_id(@csg.id) || SchoolSetting.create!(id: 1, school_id: @csg.id, features: {})
    setting.update!(features: setting.features.to_h.merge("ai_grading_assistant" => false))

    AiFeatureApproval.create!(
      school: @csg,
      feature_key: "grading",
      status: "active",
      approval_reference: "INTERNAL-SECRET-REF-42",
      permitted_use: "Internal approval memo only",
      policy_version: "2026-12-v1",
      effective_on: Date.new(2026, 12, 6),
      disclosure_summary: "Approved CSG grading disclosure text."
    )

    get "/api/v1/public/ai_disclosures", headers: { "Origin" => "https://learn.codeschoolofguam.com" }
    assert_response :success
    disclosures = response.parsed_body.fetch("disclosures")
    assert_equal 1, disclosures.size

    entry = disclosures.first
    assert_equal %w[disclosure_summary effective_on feature_key policy_version school_slug status], entry.keys.sort
    assert_equal "grading", entry["feature_key"]
    assert_equal "active", entry["status"]
    assert_equal "2026-12-v1", entry["policy_version"]
    assert_equal "2026-12-06", entry["effective_on"]
    assert_equal "Approved CSG grading disclosure text.", entry["disclosure_summary"]
    assert_equal @csg.slug, entry["school_slug"]
    assert_not response.body.include?("INTERNAL-SECRET-REF-42")
  end

  test "revoked approval renders retired while retained data exists and disappears once expired" do
    now = Time.utc(2026, 12, 6, 12, 0, 0)
    AiFeatureApproval.create!(
      school: @csg,
      feature_key: "grading",
      status: "revoked",
      approval_reference: "REV-1",
      permitted_use: "Draft grading",
      policy_version: "2026-12-v1",
      effective_on: Date.new(2026, 12, 1),
      revoked_at: now - 1.day,
      disclosure_summary: "Retired grading disclosure."
    )

    # With zero unexpired claims, audit events, or registered content, retired entry is omitted.
    travel_to(now) do
      get "/api/v1/public/ai_disclosures", headers: { "Origin" => "https://learn.codeschoolofguam.com" }
      assert_response :success
      assert_equal [], response.parsed_body["disclosures"]

      # Create an unexpired audit event -> renders status: "retired".
      audit = AiAuditEvent.create!(
        school: @csg,
        feature_key: "grading",
        event_type: "approval_revoked",
        payload_meta: {},
        expires_at: now + 30.days,
        created_at: now - 1.day
      )

      get "/api/v1/public/ai_disclosures", headers: { "Origin" => "https://learn.codeschoolofguam.com" }
      assert_response :success
      disclosures = response.parsed_body["disclosures"]
      assert_equal 1, disclosures.size
      assert_equal "retired", disclosures.first["status"]
      assert_equal "Retired grading disclosure.", disclosures.first["disclosure_summary"]

      # Once audit event expires -> omitted again.
      audit.update_columns(expires_at: now - 1.second)
      get "/api/v1/public/ai_disclosures", headers: { "Origin" => "https://learn.codeschoolofguam.com" }
      assert_response :success
      assert_equal [], response.parsed_body["disclosures"]

      # Registered feature content purger probe reporting retained content -> renders status: "retired".
      Ai::RetentionPurger.register_content_purger(
        "grading",
        ->(**) { 0 },
        retained_probe: ->(school_id:, feature_key:, now:) { school_id == @csg.id && feature_key == "grading" }
      )
      get "/api/v1/public/ai_disclosures", headers: { "Origin" => "https://learn.codeschoolofguam.com" }
      assert_response :success
      assert_equal "retired", response.parsed_body["disclosures"].first["status"]
    end
  end

  test "host and session scoping isolates CSG, neutral host, and non-CSG schools" do
    AiFeatureApproval.create!(
      school: @csg,
      feature_key: "grading",
      status: "active",
      approval_reference: "CSG-REF",
      permitted_use: "Draft grading",
      policy_version: "csg-v1",
      effective_on: Date.new(2026, 12, 6),
      disclosure_summary: "CSG-only grading disclosure."
    )
    AiFeatureApproval.create!(
      school: @school_b,
      feature_key: "study_helper",
      status: "active",
      approval_reference: "SCHOOL-B-REF",
      permitted_use: "Study helper",
      policy_version: "sb-v1",
      effective_on: Date.new(2026, 12, 6),
      disclosure_summary: "School Two-only study helper disclosure."
    )

    # 1. Signed-out visitor on learn.codeschoolofguam.com sees CSG disclosure (via Origin, Host, or host param).
    get "/api/v1/public/ai_disclosures", headers: { "Origin" => "https://learn.codeschoolofguam.com" }
    assert_response :success
    assert_equal [ "csg" ], response.parsed_body["disclosures"].map { |d| d["school_slug"] }

    get "/api/v1/public/ai_disclosures", params: { host: "learn.codeschoolofguam.com" }
    assert_response :success
    assert_equal [ "csg" ], response.parsed_body["disclosures"].map { |d| d["school_slug"] }

    # 2. Signed-out visitor on class.shimizu-technology.com gets [] (even if host param tries to spoof CSG).
    get "/api/v1/public/ai_disclosures",
      headers: { "Origin" => "https://class.shimizu-technology.com" },
      params: { host: "learn.codeschoolofguam.com", school_id: @csg.id, school_slug: @csg.slug }
    assert_response :success
    assert_equal [], response.parsed_body["disclosures"]

    get "/api/v1/public/ai_disclosures", params: { host: "class.shimizu-technology.com" }
    assert_response :success
    assert_equal [], response.parsed_body["disclosures"]

    # 3. Signed-out caller CANNOT spoof arbitrary school_id or X-School-Slug for another school.
    get "/api/v1/public/ai_disclosures",
      headers: { "X-School-Slug" => @school_b.slug },
      params: { school_id: @school_b.id, school_slug: @school_b.slug, host: "school-two.example.edu" }
    assert_response :success
    assert_equal [], response.parsed_body["disclosures"]

    # 4. Signed-in CSG session on class.shimizu-technology.com sees CSG disclosure.
    as_user(@csg_student, school: @csg) do
      get "/api/v1/public/ai_disclosures",
        headers: @headers.merge("Origin" => "https://class.shimizu-technology.com")
      assert_response :success
      assert_equal [ "CSG-only grading disclosure." ], response.parsed_body["disclosures"].map { |d| d["disclosure_summary"] }
    end

    # 5. Signed-in non-CSG school session sees ONLY its own school's disclosure (never CSG's, even on CSG host!).
    as_user(@school_b_student, school: @school_b) do
      get "/api/v1/public/ai_disclosures",
        headers: @headers.merge("Origin" => "https://learn.codeschoolofguam.com")
      assert_response :success
      assert_equal [ "School Two-only study helper disclosure." ], response.parsed_body["disclosures"].map { |d| d["disclosure_summary"] }
    end

    # 6. Invalid/expired Bearer token never returns 401; falls back cleanly to signed-out host resolution.
    get "/api/v1/public/ai_disclosures",
      headers: { "Authorization" => "Bearer invalid_jwt", "Origin" => "https://class.shimizu-technology.com" }
    assert_response :success
    assert_equal [], response.parsed_body["disclosures"]
  end

  test "enforces public rate limit on ai_disclosures" do
    policy = ApiRateLimits::PUBLIC.fetch(:ai_disclosures)
    key = "rate-limit:public-api:ai_disclosures:127.0.0.1"
    ApiRateLimits::STORE.write(key, policy[:to], expires_in: policy[:within])

    get "/api/v1/public/ai_disclosures", headers: { "Origin" => "https://class.shimizu-technology.com" }
    assert_response :too_many_requests
    assert_equal policy[:within].to_i.to_s, response.headers["Retry-After"]
  end

  test "the study helper's draft entry can't be approved, so /privacy shows nothing for it" do
    approval = AiFeatureApproval.new(
      school: @csg, feature_key: "study_helper", status: "active", approval_reference: "SH-DRAFT",
      permitted_use: "Study helper pilot", policy_version: "2026-12-draft", effective_on: Date.new(2026, 12, 8),
      disclosure_summary: StudyHelper::PrivacyEntry::TEXT
    )
    assert_not approval.save
    assert_includes approval.errors[:disclosure_summary], "still has a placeholder to fill in"

    get "/api/v1/public/ai_disclosures", headers: { "Origin" => "https://learn.codeschoolofguam.com" }
    assert_response :success
    assert_equal({ "disclosures" => [] }, response.parsed_body)

    entry = StudyHelper::PrivacyEntry
    with_provider = entry::TEXT.sub(entry::PROVIDER_STATEMENT, "Verified provider statement.")
    nested = with_provider.sub(entry::ALERTS_CHECK, "[[Provider statement: confirm retention [30 days] and training terms]]")
      .sub(entry::PURGES_CHECK, "")
    [ with_provider, nested ].each do |unfilled|
      approval.disclosure_summary = unfilled
      assert_not approval.save, "an approval with a placeholder left is refused"
    end
    assert AiFeatureApproval.unfilled_placeholder?("[[Provider statement: confirm retention [30 days] and training terms]]")
    assert_equal 0, AiFeatureApproval.count

    filled = with_provider.sub(" #{entry::ALERTS_CHECK}", "").sub(" #{entry::PURGES_CHECK}", "")
    approval.disclosure_summary = filled
    assert approval.save, approval.errors.full_messages.inspect
    get "/api/v1/public/ai_disclosures", headers: { "Origin" => "https://learn.codeschoolofguam.com" }
    assert_equal [ [ "study_helper", filled ] ], response.parsed_body.fetch("disclosures").map { |entry| entry.values_at("feature_key", "disclosure_summary") }
  end

  private

  def as_user(user, school:, &block)
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| { "sub" => user.clerk_id, "email" => user.email, "iss" => "https://test.clerk.invalid" } }
    @headers = { "Authorization" => "Bearer test_token", "X-School-Slug" => school.slug }
    block.call
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
