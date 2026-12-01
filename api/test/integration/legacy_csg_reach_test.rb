require "test_helper"

# Activation blocker #15: with ACTIVE_SCHOOL_SLUGS empty, a legacy CSG admin's
# team and feature-setting pages never reach a cohort another school owns.
class LegacyCsgReachTest < ActionDispatch::IntegrationTest
  setup do
    @original_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    @actualize = School.create!(slug: "actualize", name: "Actualize", time_zone: "America/Chicago")
    @admin = User.create!(clerk_id: "reach-admin", email: "reach-admin@example.test", first_name: "Reach", last_name: "Admin", role: :admin)
    @instructor = User.create!(clerk_id: "reach-instructor", email: "reach-instructor@example.test", first_name: "Reach", last_name: "Teacher", role: :instructor)
    @csg_cohort = cohort_for(@csg)
    @other_cohort = cohort_for(@actualize)
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @original_slugs
  end

  test "a team member page lists only CSG teaching" do
    as_admin { get "/api/v1/team_members/#{@instructor.id}", headers: auth_headers }
    assert_response :success
    assert_equal [ @csg_cohort.id ], response.parsed_body.dig("team_member", "teaching").map { |row| row.dig("cohort", "id") }
  end

  test "cohort feature settings refuse a non-CSG cohort" do
    as_admin { get "/api/v1/cohorts/#{@other_cohort.id}/feature_settings", headers: auth_headers }
    assert_response :not_found
    as_admin { get "/api/v1/cohorts/#{@csg_cohort.id}/feature_settings", headers: auth_headers }
    assert_response :success
  end

  private

  def cohort_for(school)
    school.school_memberships.find_or_create_by!(user: @instructor) { |membership| membership.assign_attributes(role: :instructor, state: :active) }
    curriculum = Curriculum.create!(name: "Reach #{school.slug}", school_id: school.id)
    Cohort.create!(curriculum: curriculum, school_id: school.id, name: "Reach #{school.slug}", start_date: Date.current, status: :active).tap do |cohort|
      cohort.cohort_instructor_assignments.create!(user: @instructor, school_id: school.id)
    end
  end

  def auth_headers = { "Authorization" => "Bearer test_token" }

  def as_admin
    payload = { "sub" => @admin.clerk_id, "email" => @admin.email, "first_name" => @admin.first_name, "last_name" => @admin.last_name }
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| payload }
    yield
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
