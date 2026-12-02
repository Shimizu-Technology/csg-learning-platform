require "test_helper"

# Verifies that applying `schools:configure_csg_readiness` produces zero
# user-visible change across SchoolBranding, web/mobile session and school
# payloads, and existing CSG users' community policy carry-forward — both with
# ACTIVE_SCHOOL_SLUGS unset and with ACTIVE_SCHOOL_SLUGS=csg.
class CsgReadinessNoUserVisibleChangeTest < ActionDispatch::IntegrationTest
  setup do
    @previous_env = ENV.to_h
    ENV.delete("ACTIVE_SCHOOL_SLUGS")

    CsgSchoolBootstrap.new(apply: true).run
    @csg = School.find(School::CSG_ID)
    SchoolSetting.create_or_find_by!(id: 1) { |setting| setting.school_id = @csg.id }
    SchoolSetting.where(id: 1, school_id: nil).update_all(school_id: @csg.id)

    @accepted_at = Time.utc(2026, 9, 1, 12, 0, 0)
    @student = User.create!(
      clerk_id: "csg_readiness_student",
      email: "csg-readiness-student@example.test",
      first_name: "Legacy",
      last_name: "Learner",
      role: :student,
      community_terms_version: CommunityPolicy::VERSION,
      community_terms_accepted_at: @accepted_at
    )
    @admin = User.create!(
      clerk_id: "csg_readiness_staff",
      email: "csg-readiness-staff@example.test",
      first_name: "Legacy",
      last_name: "Admin",
      role: :admin,
      community_terms_version: CommunityPolicy::VERSION,
      community_terms_accepted_at: @accepted_at
    )
    @csg.school_memberships.create!(user: @student, role: :student, state: :active)
    @csg.school_memberships.create!(user: @admin, role: :admin, state: :active)
  end

  teardown do
    ENV.replace(@previous_env)
  end

  test "CSG branding, web/mobile serialized payloads, and legacy policy acceptance are byte-identical before and after apply" do
    travel_to Time.utc(2026, 12, 2, 10, 0, 0) do
      before_flag_off = capture_snapshots(active_slugs: nil)
      before_flag_on = capture_snapshots(active_slugs: "csg")

      assert_equal true, before_flag_off[:policy_accepted]
      assert_equal true, before_flag_on[:policy_accepted]
      assert_equal 0, CommunityPolicyAcceptance.count

      result = CsgReadinessConfiguration.new(
        "APPLY" => "1",
        "DRY_RUN" => "0",
        "CONFIRM" => CsgReadinessConfiguration::APPLY_CONFIRMATION
      ).run
      assert_equal "applied", result.fetch(:status)

      after_flag_off = capture_snapshots(active_slugs: nil)
      after_flag_on = capture_snapshots(active_slugs: "csg")

      assert_equal before_flag_off, after_flag_off
      assert_equal before_flag_on, after_flag_on

      # Existing CSG users are not re-gated and still rely on legacy carry-forward.
      assert_equal true, after_flag_on[:policy_accepted]
      assert_equal true, JSON.parse(after_flag_on[:session_get]).dig("user", "community_policy", "accepted")
      assert_equal true, JSON.parse(after_flag_on[:session_post]).dig("user", "community_policy", "accepted")
      assert_equal 0, CommunityPolicyAcceptance.count
    end
  end

  private

  def capture_snapshots(active_slugs:)
    ENV["ACTIVE_SCHOOL_SLUGS"] = active_slugs
    csg = School.find(School::CSG_ID)
    context = SchoolContext.enabled? ? SchoolContext.for_school(@student, csg.id) : nil

    brand_for_school = SchoolBranding.for_school(csg)
    brand_for_student = SchoolBranding.for(@student)
    policy_accepted = CommunityPolicy.accepted?(@student, context: context)
    policy_json = JSON.generate(CommunityPolicy.as_json(@student, context: context))

    session_get = as_user(@student) do
      get "/api/v1/session", headers: auth_headers
      assert_response :success
      response.body
    end

    session_post = as_user(@student) do
      post "/api/v1/sessions", headers: auth_headers
      assert_response :success
      response.body
    end

    my_schools = as_user(@student) do
      get "/api/v1/my_schools", headers: auth_headers
      assert_response :success
      response.body
    end

    school_identity = as_user(@admin) do
      get "/api/v1/school_identity", headers: auth_headers
      assert_response :success
      response.body
    end

    {
      brand_for_school: brand_for_school,
      brand_for_school_json: JSON.generate(brand_for_school.as_json),
      brand_for_student: brand_for_student,
      brand_for_student_json: JSON.generate(brand_for_student.as_json),
      policy_accepted: policy_accepted,
      policy_json: policy_json,
      session_get: session_get,
      session_post: session_post,
      my_schools: my_schools,
      school_identity: school_identity
    }
  end

  def auth_headers
    { "Authorization" => "Bearer test_token" }
  end

  def as_user(user)
    payload = { "sub" => user.clerk_id, "email" => user.email, "first_name" => user.first_name, "last_name" => user.last_name }
    original_verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| payload }
    yield
  ensure
    ClerkAuth.define_singleton_method(:verify, original_verify)
  end
end
