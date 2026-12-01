require "test_helper"

# W3-A fix: the brand editor is for platform owners only (PlatformOwner: an
# admin on OWNER_ADMIN_EMAILS). Memberships and the branding fallback never
# grant it, whatever state they are in.
class SchoolBrandEditorAuthzTest < ActionDispatch::IntegrationTest
  ROLES = %i[owner admin instructor student].freeze
  STATES = %i[no_membership one_membership multiple_memberships missing_csg].freeze

  setup do
    @owner_emails = ENV["OWNER_ADMIN_EMAILS"]
    ENV["OWNER_ADMIN_EMAILS"] = "brand-owner@example.com"
    CsgSchoolBootstrap.new(apply: true).run
    @demo = School.create!(name: "Synthetic demo", slug: "synthetic-demo", time_zone: "America/Chicago")
    @other = School.create!(name: "Second synthetic", slug: "second-synthetic", time_zone: "America/New_York")
  end

  teardown do
    ENV["OWNER_ADMIN_EMAILS"] = @owner_emails
  end

  ROLES.each do |role|
    STATES.each do |state|
      test "#{role} with #{state.to_s.tr('_', ' ')}" do
        user = person(role)
        arrange(user, state)
        allowed = role == :owner && state == :no_membership

        as_user(user) { get "/api/v1/schools", headers: auth_headers }
        assert_response(allowed ? :success : :forbidden)
        assert_equal [ @demo.id, @other.id ], response.parsed_body.fetch("schools").pluck("id") - [ School::CSG_ID ] if allowed

        as_user(user) { get "/api/v1/schools/#{@demo.id}", headers: auth_headers }
        assert_response(allowed ? :success : :forbidden)

        as_user(user) { patch "/api/v1/schools/#{@demo.id}", params: { school: { short_name: "Changed" } }, headers: auth_headers, as: :json }
        assert_response(allowed ? :success : :forbidden)
        allowed ? assert_equal("Changed", @demo.reload.short_name) : assert_nil(@demo.reload.short_name)
      end
    end
  end

  test "a legacy owner with an active CSG membership retains platform access" do
    user = person(:owner)
    School.csg.school_memberships.create!(user: user, role: :admin, state: :active)
    as_user(user) { get "/api/v1/schools", headers: auth_headers }
    assert_response :success
  end

  private

  def person(role)
    email = role == :owner ? "brand-owner@example.com" : "brand-#{role}@example.com"
    User.create!(clerk_id: "brand_#{role}", email: email, first_name: role.to_s.capitalize, last_name: "Example",
                 role: role == :owner ? :admin : role)
  end

  def arrange(user, state)
    membership_role = user.admin? ? "admin" : user.role
    @demo.school_memberships.create!(user: user, role: membership_role, state: "active") unless state == :no_membership
    @other.school_memberships.create!(user: user, role: membership_role, state: "active") if state == :multiple_memberships
    return unless state == :missing_csg

    # A missing CSG row predates bootstrap, so it has no ledger history yet.
    SchoolAuditEvent.where(school_id: School::CSG_ID).delete_all
    School.where(id: School::CSG_ID).delete_all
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
