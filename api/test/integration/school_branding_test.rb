require "test_helper"

# W3-A: the session, identity preview and brand editor use SchoolBranding;
# everyone without exactly one active non-CSG membership sees today's values.
class SchoolBrandingIntegrationTest < ActionDispatch::IntegrationTest
  setup do
    @active_school_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    CsgSchoolBootstrap.new(apply: true).run
    @demo = School.create!(name: "Synthetic demo", slug: "synthetic-demo", time_zone: "America/Chicago",
                           accent_color: "#0f766e", support_email: "support@example.com",
                           email_sender_name: "Synthetic demo via Hafa Class")
    SchoolCommunityPolicy.create!(
      school: @demo, version: "2026-12-01",
      privacy_url: "https://demo.example.com/privacy",
      terms_url: "https://demo.example.com/terms",
      deletion_url: "https://demo.example.com/account-deletion"
    )
    @csg_admin = User.create!(clerk_id: "brand_csg_admin", email: "brand-csg-admin@example.com", first_name: "Admin", last_name: "CSG", role: :admin)
    @demo_admin = User.create!(clerk_id: "brand_demo_admin", email: "brand-demo-admin@example.com", first_name: "Admin", last_name: "Demo", role: :admin)
    @csg_student = User.create!(clerk_id: "brand_csg_student", email: "brand-csg-student@example.com", first_name: "Student", last_name: "CSG")
    @demo_student = User.create!(clerk_id: "brand_demo_student", email: "brand-demo-student@example.com", first_name: "Student", last_name: "Demo")
    [ @demo_admin, @demo_student ].each { |user| @demo.school_memberships.create!(user: user, role: user.role, state: "active") }
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @active_school_slugs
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
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,synthetic-demo"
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

  test "regular admins can preview only their resolved school regardless of selector params" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,synthetic-demo"
    other = School.create!(name: "Other School", slug: "other-school", time_zone: "UTC")
    other.school_memberships.create!(user: @demo_admin, role: "admin", state: "paused")
    School.csg.school_memberships.create!(user: @csg_admin, role: "admin", state: "active")
    original_sender = ENV["RESEND_FROM_EMAIL"]
    ENV["RESEND_FROM_EMAIL"] = "CSG <#{SchoolBranding::SCHOOL_FROM_MAILBOX}>"

    as_user(@demo_admin) do
      get "/api/v1/school_identity", params: { school_id: other.id, slug: other.slug }, headers: auth_headers
    end
    assert_response :success
    identity = response.parsed_body.fetch("school_identity")
    assert_equal [ @demo.id, "Synthetic demo", "America/Chicago", "Synthetic demo via Hafa Class", "school" ],
                 identity.values_at("school_id", "name", "time_zone", "sender_display_name", "source")
    assert_equal %("Synthetic demo via Hafa Class" <#{SchoolBranding::SCHOOL_FROM_MAILBOX}>), identity.fetch("email_sender")
    assert_equal %w[abbreviation accent_color app_url email_sender frontend_origin logo_url name platform_name product_name
                    school_id sender_display_name short_name site_url slug source support_email time_zone time_zone_label].sort, identity.keys.sort

    as_user(@csg_admin) do
      get "/api/v1/school_identity", params: { school_id: @demo.id, slug: @demo.slug }, headers: auth_headers
    end
    assert_response :success
    assert_equal [ School::CSG_ID, "Code School of Guam", "deployment", SchoolBrand.email_sender ],
                 response.parsed_body.fetch("school_identity").values_at("school_id", "name", "source", "email_sender")

    as_user(@demo_student) { get "/api/v1/school_identity", headers: auth_headers }
    assert_response :forbidden
  ensure
    ENV["RESEND_FROM_EMAIL"] = original_sender
  end

  test "a platform owner edits a school's brand with validation; CSG is read-only" do
    owner_emails = ENV["OWNER_ADMIN_EMAILS"]
    ENV["OWNER_ADMIN_EMAILS"] = @csg_admin.email
    SchoolMailDelivery.record_acceptance(@demo.id, "blocked@example.test", "accepted_demo")
    ResendMailEvent.create!(webhook_id: "demo_complaint", provider_id: "accepted_demo",
      recipient_digest: SchoolMailDelivery.recipient_digest("blocked@example.test"), kind: "email.complained", suppress: true)
    as_user(@csg_admin) do
      patch "/api/v1/schools/#{@demo.id}", params: { school: { short_name: "Demo", accent_color: "#1D4ED8", email_sender_name: "Demo via Hafa Class", slug: "renamed" } },
                                             headers: auth_headers, as: :json
    end
    assert_response :success
    assert_equal [ "Demo", "#1d4ed8", "Demo via Hafa Class", "synthetic-demo" ], @demo.reload.slice(:short_name, :accent_color, :email_sender_name, :slug).values
    assert_equal 1, response.parsed_body.dig("school", "suppressed_email_count")
    assert_equal "Demo via Hafa Class", response.parsed_body.dig("school", "sender_display_name")
    assert_equal SchoolBranding::SCHOOL_FROM_MAILBOX, response.parsed_body.dig("school", "sender_mailbox")

    as_user(@csg_admin) { patch "/api/v1/schools/#{@demo.id}", params: { school: { accent_color: "#ffff00" } }, headers: auth_headers, as: :json }
    assert_response :unprocessable_entity
    assert_includes response.parsed_body["errors"].join, "too light"
    assert response.parsed_body.dig("field_errors", "accent_color")

    as_user(@csg_admin) { patch "/api/v1/schools/#{School::CSG_ID}", params: { school: { name: "Changed" } }, headers: auth_headers, as: :json }
    assert_response :unprocessable_entity
    assert_equal "Code School of Guam", School.csg.reload.name

    as_user(@demo_admin) { get "/api/v1/schools", headers: auth_headers }
    assert_response :forbidden, "a school admin is not a platform owner"
  ensure
    ENV["OWNER_ADMIN_EMAILS"] = owner_emails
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
