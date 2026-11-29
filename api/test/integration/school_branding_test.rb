require "test_helper"

# W3-A: the session, identity preview and brand editor use SchoolBranding;
# everyone without exactly one active non-CSG membership sees today's values.
class SchoolBrandingIntegrationTest < ActionDispatch::IntegrationTest
  setup do
    CsgSchoolBootstrap.new(apply: true).run
    @demo = School.create!(name: "Synthetic demo", slug: "synthetic-demo", time_zone: "America/Chicago",
                           accent_color: "#0f766e", support_email: "support@example.com",
                           email_sender_name: "Synthetic demo via Hafa Class")
    @csg_admin = User.create!(clerk_id: "brand_csg_admin", email: "brand-csg-admin@example.com", first_name: "Admin", last_name: "CSG", role: :admin)
    @demo_admin = User.create!(clerk_id: "brand_demo_admin", email: "brand-demo-admin@example.com", first_name: "Admin", last_name: "Demo", role: :admin)
    @csg_student = User.create!(clerk_id: "brand_csg_student", email: "brand-csg-student@example.com", first_name: "Student", last_name: "CSG")
    @demo_student = User.create!(clerk_id: "brand_demo_student", email: "brand-demo-student@example.com", first_name: "Student", last_name: "Demo")
    [ @demo_admin, @demo_student ].each { |user| @demo.school_memberships.create!(user: user, role: user.role, state: "active") }
  end

  test "CSG session payload keeps today's values and adds the deployment brand" do
    as_user(@csg_student) { post "/api/v1/sessions", headers: auth_headers }
    assert_response :success
    school = response.parsed_body.fetch("school")

    assert_equal [ "Code School of Guam", "CSG Learn", "codeschoolofguam@gmail.com", "https://codeschoolofguam.com/", "Pacific/Guam", "ChST" ],
                 school.values_at("name", "product_name", "support_email", "site_url", "time_zone", "time_zone_label")
    brand = school.fetch("brand")
    assert_equal "deployment", brand["source"]
    assert_nil brand["logo_url"]
    assert_nil brand["accent_color"]
    assert_equal "Hafa Class", brand["platform_name"]
    assert_not brand.key?("sender_name"), "the sender stays server-side"
  end

  test "a demo member's session carries the school brand and zone" do
    as_user(@demo_student) { post "/api/v1/sessions", headers: auth_headers }
    assert_response :success
    school = response.parsed_body.fetch("school")

    assert_equal [ "Synthetic demo", "Synthetic demo", "support@example.com", "America/Chicago" ],
                 school.values_at("name", "product_name", "support_email", "time_zone")
    assert_equal({ "source" => "school", "school_id" => @demo.id, "slug" => "synthetic-demo", "accent_color" => "#0f766e",
                   "platform_byline" => "Hafa Class by Shimizu Technology" },
                 school.fetch("brand").slice("source", "school_id", "slug", "accent_color", "platform_byline"))
    assert_not_includes response.body, "Code School of Guam"
  end

  test "identity preview shows the admin's resolved school" do
    as_user(@demo_admin) { get "/api/v1/school_identity", headers: auth_headers }
    assert_response :success
    identity = response.parsed_body.fetch("school_identity")
    assert_equal [ "Synthetic demo", "America/Chicago", "Synthetic demo via Hafa Class", "school" ],
                 identity.values_at("name", "time_zone", "sender_display_name", "source")

    as_user(@csg_admin) { get "/api/v1/school_identity", headers: auth_headers }
    assert_equal [ "Code School of Guam", "deployment" ], response.parsed_body.fetch("school_identity").values_at("name", "source")
  end

  test "platform admins see every school; a school admin sees only theirs" do
    as_user(@csg_admin) { get "/api/v1/schools", headers: auth_headers }
    assert_response :success
    rows = response.parsed_body.fetch("schools")
    assert_equal [ School::CSG_ID, @demo.id ], rows.pluck("id")
    assert_equal [ false, true ], rows.pluck("editable")

    as_user(@demo_admin) { get "/api/v1/schools", headers: auth_headers }
    assert_equal [ @demo.id ], response.parsed_body.fetch("schools").pluck("id")

    as_user(@demo_admin) { patch "/api/v1/schools/#{School::CSG_ID}", params: { school: { name: "Changed" } }, headers: auth_headers, as: :json }
    assert_response :not_found
    assert_equal "Code School of Guam", School.csg.reload.name
  end

  test "admins edit a school's brand with validation; CSG is read-only; others are forbidden" do
    as_user(@csg_admin) do
      patch "/api/v1/schools/#{@demo.id}", params: { school: { short_name: "Demo", accent_color: "#1D4ED8", email_sender_name: "Demo via Hafa Class", slug: "renamed" } },
                                             headers: auth_headers, as: :json
    end
    assert_response :success
    assert_equal [ "Demo", "#1d4ed8", "Demo via Hafa Class", "synthetic-demo" ], @demo.reload.slice(:short_name, :accent_color, :email_sender_name, :slug).values
    assert_equal "Demo via Hafa Class", response.parsed_body.dig("school", "sender_display_name")

    as_user(@csg_admin) { patch "/api/v1/schools/#{@demo.id}", params: { school: { accent_color: "#ffff00" } }, headers: auth_headers, as: :json }
    assert_response :unprocessable_entity
    assert_includes response.parsed_body["errors"].join, "too light"
    assert response.parsed_body.dig("field_errors", "accent_color")

    as_user(@csg_admin) { patch "/api/v1/schools/#{School::CSG_ID}", params: { school: { name: "Changed" } }, headers: auth_headers, as: :json }
    assert_response :unprocessable_entity
    assert_equal "Code School of Guam", School.csg.reload.name

    as_user(@demo_student) { get "/api/v1/schools", headers: auth_headers }
    assert_response :forbidden
  end

  private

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
