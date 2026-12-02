require "test_helper"

class TimeZonePreferencesTest < ActionDispatch::IntegrationTest
  setup do
    @user = User.create!(clerk_id: "tz_learner", email: "tz-learner@example.invalid", first_name: "Zone", last_name: "Learner")
    @user.clerk_identities.create!(issuer: "https://test.clerk.invalid", clerk_user_id: @user.clerk_id)
    @original_verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |token| { "sub" => token, "iss" => "https://test.clerk.invalid" } }
  end

  teardown do
    ClerkAuth.define_singleton_method(:verify, @original_verify)
  end

  test "automatic detection initializes the account and a new session carries the saved zone" do
    save("America/Chicago", "auto")
    assert_response :success
    assert_equal [ "America/Chicago", "auto" ], @user.reload.attributes.values_at("time_zone", "time_zone_source")

    post "/api/v1/sessions", headers: headers
    assert_response :success
    assert_equal [ "America/Chicago", "auto" ], response.parsed_body.fetch("user").values_at("time_zone", "time_zone_source")
  end

  test "passive detection cannot overwrite manual selection and the account can restore Automatic" do
    save("America/Chicago", "manual")
    assert_response :success
    save("INVALID", "auto")
    assert_response :unprocessable_entity
    assert_equal "America/Chicago", @user.reload.time_zone

    save("America/Denver", "auto")
    assert_response :success
    assert_equal [ "America/Chicago", "manual" ], response.parsed_body.values_at("time_zone", "time_zone_source")
    assert_equal "America/Chicago", @user.reload.time_zone

    save("America/Denver", "auto", explicit: true)
    assert_response :success
    assert_equal [ "America/Denver", "auto" ], @user.reload.attributes.values_at("time_zone", "time_zone_source")
  end

  test "invalid IANA names and sources leave the account unchanged" do
    [ [ "Central Time", "manual" ], [ "", "manual" ], [ nil, "manual" ], [ "America/Chicago", "unknown" ] ].each do |zone, source|
      save(zone, source)
      assert_response :unprocessable_entity
    end
    refute @user.reload.time_zone
  end

  test "an observer can update only their own zone" do
    previous = ENV["ACTIVE_SCHOOL_SLUGS"]
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    school = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: "CSG", time_zone: SchoolTime.configure.fetch(:time_zone))
    @school_slug = school.slug
    school.school_memberships.create!(user: @user, role: :observer, state: :active)
    ObserverAcknowledgement.create!(school: school, user: @user, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)
    other = User.create!(clerk_id: "tz_other", email: "tz-other@example.invalid")
    save("America/Chicago", "manual", user_id: other.id, role: "admin")
    assert_response :success
    assert_equal [ "America/Chicago", "manual", "student" ], @user.reload.attributes.values_at("time_zone", "time_zone_source", "role")
    assert_nil other.reload.time_zone
  ensure
    ENV["ACTIVE_SCHOOL_SLUGS"] = previous
  end

  test "the write requires authentication" do
    patch "/api/v1/time_zone_preferences", params: { time_zone: "America/Chicago", time_zone_source: "manual" }, as: :json
    assert_response :unauthorized
  end

  private

  def headers
    { "Authorization" => "Bearer #{@user.clerk_id}", **(@school_slug ? { "X-School-Slug" => @school_slug } : {}) }
  end

  def save(zone, source, **extras)
    patch "/api/v1/time_zone_preferences", headers: headers, params: { time_zone: zone, time_zone_source: source, **extras }, as: :json
  end
end
