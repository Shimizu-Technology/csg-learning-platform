require "test_helper"

class SchoolMembershipAuthorizationTest < ActionDispatch::IntegrationTest
  include ActiveSupport::Testing::TimeHelpers

  setup do
    @env = ENV.to_h.slice("ACTIVE_SCHOOL_SLUGS", "PLATFORM_OWNER_USER_ID", "OWNER_ADMIN_EMAILS", "ALLOW_OPEN_SIGNUPS")
    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    @actualize = School.create!(slug: "actualize", name: "Actualize", time_zone: "America/Chicago", accent_color: "#0f766e")
    SchoolCommunityPolicy.create!(
      school: @actualize, version: "2026-12-01",
      privacy_url: "https://actualize.example.test/privacy",
      terms_url: "https://actualize.example.test/terms",
      deletion_url: "https://actualize.example.test/account-deletion"
    )
    @admin = account("school-admin", role: :student)
    @peer = account("school-peer", role: :student, first_name: "Private name")
    @foreign = account("foreign-admin", role: :admin)
    @owner = account("platform-owner", role: :admin)
    @csg.school_memberships.create!(user: @admin, role: :admin, state: :active)
    @actualize.school_memberships.create!(user: @admin, role: :student, state: :active)
    @csg.school_memberships.create!(user: @peer, role: :instructor, state: :active)
    @actualize.school_memberships.create!(user: @foreign, role: :admin, state: :active)
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s
    @new_identities = {}
    @original_verify = ClerkAuth.method(:verify)
    @original_profile = ClerkUserProfileService.instance_method(:fetch)
    test_case = self
    ClerkAuth.define_singleton_method(:verify) { |token| test_case.send(:verified_payload, token) }
    ClerkUserProfileService.define_method(:fetch) do |issuer:, clerk_user_id:|
      test_case.send(:verified_profile, issuer, clerk_user_id)
    end
  end

  teardown do
    %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID OWNER_ADMIN_EMAILS ALLOW_OPEN_SIGNUPS].each { |key| ENV[key] = @env[key] }
    ClerkAuth.define_singleton_method(:verify, @original_verify)
    ClerkUserProfileService.define_method(:fetch, @original_profile)
  end

  test "session selects explicitly, infers a sole activated membership and rejects stale selectors" do
    post "/api/v1/sessions", headers: auth(@admin)
    assert_response :forbidden
    assert_equal "school_selection_required", body["code"]
    assert_equal %w[csg actualize], body.fetch("schools").pluck("slug")
    assert_equal [ "admin", "student" ], body.fetch("schools").pluck("role")
    assert_equal [ "deployment", "school" ], body.fetch("schools").map { |school| school.dig("brand", "source") }

    post "/api/v1/sessions", headers: auth(@admin, "csg")
    assert_response :ok
    assert_equal "admin", body.dig("user", "role")
    assert_equal true, body.dig("user", "is_admin")
    assert_equal "csg", body.dig("school", "slug")
    assert_equal %w[csg actualize], body.fetch("schools").pluck("slug")

    post "/api/v1/sessions", headers: auth(@admin, "actualize")
    assert_response :ok
    assert_equal "student", body.dig("user", "role")
    assert_equal false, body.dig("user", "is_staff")
    assert_equal "America/Chicago", body.dig("school", "time_zone")
    assert_equal [ @actualize.id, "#0f766e" ], body.dig("school", "brand").values_at("school_id", "accent_color")
    assert_equal %w[csg actualize], body.fetch("schools").pluck("slug")

    post "/api/v1/sessions", headers: auth(@foreign)
    assert_response :ok
    assert_equal "actualize", body.dig("school", "slug")
    assert_equal "Actualize", body.dig("school", "name")
    assert_equal %w[actualize], body.fetch("schools").pluck("slug")
    assert_empty body["enrollments"]

    [ "csg", "stale-school", "" ].each do |selector|
      post "/api/v1/sessions", headers: auth(@foreign, selector)
      assert_response :forbidden
      assert_equal "school_access_required", body["code"]
      refute body.key?("schools")
    end

    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    post "/api/v1/sessions", headers: auth(@admin)
    assert_response :ok
    assert_equal "csg", body.dig("school", "slug")
    assert_equal %w[csg], body.fetch("schools").pluck("slug")
    post "/api/v1/sessions", headers: auth(@admin, "actualize")
    assert_response :forbidden
    refute body.key?("schools")
  end

  test "a provisioned school signs in through the school invite with its own policy and website" do
    slug = "provision-session"
    email = "provision-session@example.test"
    site = "https://provision-session.example.test"
    inputs = {
      "SLUG" => slug, "NAME" => "Synthetic School", "SHORT_NAME" => "Synthetic",
      "TIME_ZONE" => "America/Chicago", "SUPPORT_EMAIL" => "support@example.test", "ACCENT_COLOR" => "#0f766e",
      "SITE_URL" => site, "POLICY_VERSION" => "test-v1", "PRIVACY_URL" => "#{site}/privacy",
      "TERMS_URL" => "#{site}/terms", "DELETION_URL" => "#{site}/deletion",
      "ADMIN_EMAIL" => email
    }
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    assert @csg.school_memberships.exists?
    rows = { school: School, policy: SchoolCommunityPolicy, settings: SchoolSetting, admin_account: User, admin_membership: SchoolMembership }
    plan = SchoolProvisioning.new(inputs).run
    assert_equal rows.keys, plan.fetch(:writes).keys
    assert_equal [ "insert" ], plan.fetch(:writes).values.pluck(:action).uniq
    before = rows.transform_values(&:count)
    report = SchoolProvisioning.new(inputs.merge("APPLY" => "1", "CONFIRM" => "provision-#{slug}")).run
    assert_equal "applied", report.fetch(:status)
    assert_equal plan.fetch(:writes), report.fetch(:writes)
    assert_equal before.transform_values(&:succ), rows.transform_values(&:count)

    school = School.find_by!(slug: slug)
    assert_empty SchoolSetting.find_by!(school_id: school.id).features
    membership = school.school_memberships.sole
    assert_predicate membership, :pending?
    invitee = membership.user
    assert_equal [ school.id ], invitee.school_memberships.pluck(:school_id)
    refute invitee.csg_membership
    refute LegacyCsgMembership.roster(User.where(id: invitee.id)).exists?
    refute LegacyCsgMembership.authorize(invitee, accepting_invite: true)

    subject = "verified-provision-admin"
    @new_identities[subject] = { email: email, email_verified: true }
    headers = { "Authorization" => "Bearer #{subject}", SchoolContext::SELECTOR_HEADER => slug }
    post "/api/v1/sessions", headers: headers.except(SchoolContext::SELECTOR_HEADER)
    assert_response :forbidden
    assert_equal "account_not_authorized", body.fetch("code")
    refute body.key?("signup_closed"), "An account on file is never told sign-up is closed"
    assert_predicate invitee.reload, :invite_pending?

    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize,#{slug}"
    post "/api/v1/sessions", headers: headers
    assert_response :forbidden
    assert_predicate membership.reload, :pending?

    post "/api/v1/sessions", headers: headers.merge(SchoolInvitation::HEADER => SchoolInvitation.issue(membership))
    assert_response :ok
    assert_predicate membership.reload, :active?
    assert_equal "admin", body.dig("user", "role")
    assert_equal "test-v1", body.dig("user", "community_policy", "version")
    assert_equal site, body.dig("school", "site_url")

    school.update!(site_url: nil)
    post "/api/v1/sessions", headers: headers
    assert_response :ok
    assert_nil body.fetch("school").fetch("site_url")

    @csg.update!(site_url: "https://unused.example.test")
    post "/api/v1/sessions", headers: auth(@admin, "csg")
    assert_response :ok
    assert_equal SchoolBrand.current.site_url, body.dig("school", "site_url")
  end

  test "school selection responses and my_schools return only the caller's active enabled memberships" do
    @actualize.update!(short_name: "AC", logo_url: "https://cdn.actualize.test/logo.png")
    foreign_only = School.create!(slug: "foreign-only", name: "Foreign Only Academy", time_zone: "America/New_York", accent_color: "#2563eb")
    paused_school = School.create!(slug: "paused-school", name: "Paused School", time_zone: "America/Denver")
    revoked_school = School.create!(slug: "revoked-school", name: "Revoked School", time_zone: "America/Phoenix")
    pending_school = School.create!(slug: "pending-school", name: "Pending School", time_zone: "America/Chicago")
    disabled_school = School.create!(slug: "disabled-school", name: "Disabled School", time_zone: "America/Los_Angeles")

    paused_school.school_memberships.create!(user: @admin, role: :student, state: :paused)
    revoked_school.school_memberships.create!(user: @admin, role: :admin, state: :revoked)
    pending_school.school_memberships.create!(user: @admin, role: :instructor, state: :pending)
    disabled_school.school_memberships.create!(user: @admin, role: :admin, state: :active)
    foreign_only.school_memberships.create!(user: @foreign, role: :admin, state: :active)

    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize,foreign-only,paused-school,revoked-school,pending-school"

    post "/api/v1/sessions", headers: auth(@admin)
    assert_response :forbidden
    assert_equal "school_selection_required", body["code"]
    assert_equal %w[csg actualize], body.fetch("schools").pluck("slug")

    actualize_entry = body.fetch("schools").find { |school| school["slug"] == "actualize" }
    assert_equal @actualize.id, actualize_entry["id"]
    assert_equal "Actualize", actualize_entry["name"]
    assert_equal "AC", actualize_entry["short_name"]
    assert_equal "https://cdn.actualize.test/logo.png", actualize_entry["logo_url"]
    assert_equal "#0f766e", actualize_entry["accent_color"]
    assert_equal "student", actualize_entry["role"]
    assert_equal "school", actualize_entry.dig("brand", "source")
    assert_equal SchoolContext::SELECTABLE_BRAND_FIELDS.sort, actualize_entry.fetch("brand").keys.sort
    refute actualize_entry.fetch("brand").key?("action_color")
    refute actualize_entry.fetch("brand").key?("platform_byline")

    csg_entry = body.fetch("schools").find { |school| school["slug"] == "csg" }
    assert_equal @csg.id, csg_entry["id"]
    assert_equal "Code School of Guam", csg_entry["name"]
    assert_equal "Code School", csg_entry["short_name"]
    assert_nil csg_entry["logo_url"]
    assert_equal "admin", csg_entry["role"]
    assert_equal "deployment", csg_entry.dig("brand", "source")
    assert_equal SchoolContext::SELECTABLE_BRAND_FIELDS.sort, csg_entry.fetch("brand").keys.sort
    refute csg_entry.fetch("brand").key?("action_color")
    refute csg_entry.fetch("brand").key?("platform_byline")

    # Account-level my_schools works for non-platform-owner accounts without X-School-Slug
    # and omits foreign, paused, revoked, pending, and disabled schools.
    get "/api/v1/my_schools", headers: auth(@admin)
    assert_response :ok
    assert_equal body.fetch("schools").pluck("slug"), %w[csg actualize]
    assert_equal [ 0, 0 ], actualize_entry.values_at("unread_notification_count", "unread_dm_count")
    assert_equal actualize_entry, body.fetch("schools").last

    get "/api/v1/my_schools", headers: auth(@foreign)
    assert_response :ok
    assert_equal %w[actualize foreign-only], body.fetch("schools").pluck("slug")

    get "/api/v1/my_schools", headers: auth(@peer)
    assert_response :ok
    assert_equal %w[csg], body.fetch("schools").pluck("slug")
    refute body.fetch("schools").first.key?("unread_notification_count")
    refute body.fetch("schools").first.key?("unread_dm_count")

    get "/api/v1/my_schools"
    assert_response :unauthorized

    @peer.archive!
    get "/api/v1/my_schools", headers: auth(@peer)
    assert_response :forbidden
    assert_equal "account_archived", body["code"]
    refute body.key?("schools")

    # Flag off keeps my_schools empty so legacy clients never enter multi-school mode.
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    get "/api/v1/my_schools", headers: auth(@admin)
    assert_response :ok
    assert_equal '{"schools":[]}', response.body
  end

  test "unselected school_selection_required responses enforce the per-account rate limit" do
    general = ApiRateLimits::AUTHENTICATED.fetch(:all)
    key = "rate-limit:authenticated-api:all:#{@admin.id}"
    ApiRateLimits::STORE.write(key, general[:to] - 1, expires_in: general[:within])

    post "/api/v1/sessions", headers: auth(@admin)
    assert_response :forbidden
    assert_equal "school_selection_required", body["code"]
    assert_equal %w[csg actualize], body.fetch("schools").pluck("slug")
    assert_equal general[:to], ApiRateLimits::STORE.read(key)

    post "/api/v1/sessions", headers: auth(@admin)
    assert_response :too_many_requests
    assert_equal({ "error" => "Too many requests", "retry_after" => general[:within].to_i }, body)
    assert_equal general[:within].to_i.to_s, response.headers["Retry-After"]
    refute body.key?("schools")
  end

  test "non-active membership and platform owner cannot borrow legacy role" do
    assert PlatformOwner.granted_to?(@owner)
    refute PlatformOwner.granted_to?(@admin)
    ENV["OWNER_ADMIN_EMAILS"] = [ @owner.email, @admin.email ].join(",")

    post "/api/v1/sessions", headers: auth(@owner, "csg")
    assert_response :forbidden
    get "/api/v1/school_identity", headers: auth(@owner, "csg")
    assert_response :forbidden
    post "/api/v1/sessions", headers: auth(@admin, "actualize")
    assert_response :ok
    assert @admin.reload.student?, "the legacy email grant did not promote the platform account"

    membership = @csg.school_memberships.create!(user: @owner, role: :student, state: :pending)
    %w[pending paused revoked].each do |state|
      membership.update!(state: state)
      post "/api/v1/sessions", headers: auth(@owner, "csg")
      assert_response :forbidden
    end
    membership.active!
    post "/api/v1/sessions", headers: auth(@owner, "csg")
    assert_response :ok
    assert_equal "student", body.dig("user", "role")
    get "/api/v1/school_identity", headers: auth(@owner, "csg")
    assert_response :forbidden

    @peer.archive!
    post "/api/v1/sessions", headers: auth(@peer, "csg")
    assert_response :forbidden
    assert_equal "account_archived", body["code"]

    post "/api/v1/sessions", headers: { "X-School-Slug" => "csg" }
    assert_response :unauthorized
  end

  test "activated branding denies a missing context even with a membership in a disabled school" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    assert_equal @actualize.id, SchoolBranding.for(@foreign).school_id

    controller = ApplicationController.new
    user = @foreign
    controller.define_singleton_method(:current_user) { user }

    SchoolContext::Request.set(context: nil) do
      assert_raises(SchoolContext::Denied) { controller.send(:current_school_brand) }
    end
  end

  test "activated session denies a missing school context" do
    original_resolve = SchoolContext.method(:resolve)
    SchoolContext.define_singleton_method(:resolve) { |**| nil }

    post "/api/v1/sessions", headers: auth(@foreign, "actualize")
    assert_response :forbidden
    assert_equal "school_access_required", body["code"]
    assert_nil body["school"]
    assert_nil body["enrollments"]
  ensure
    SchoolContext.define_singleton_method(:resolve, original_resolve)
  end

  test "directory list, detail and writes stay within the selected school" do
    get "/api/v1/users", params: { role: "instructor", per_page: 10, include_enrollments: true }, headers: auth(@admin, "csg")
    assert_response :ok
    assert_equal 1, body.dig("meta", "total_count")
    assert_equal [ @peer.id ], body.fetch("users").pluck("id")
    assert_equal [], body.dig("users", 0, "enrollments")

    get "/api/v1/users", headers: auth(@admin, "actualize")
    assert_response :forbidden
    get "/api/v1/users/#{@peer.id}", headers: auth(@admin, "csg")
    assert_response :ok
    assert_equal "instructor", body.dig("user", "role")
    get "/api/v1/users/#{@admin.id}", headers: auth(@peer, "csg")
    assert_response :ok
    get "/api/v1/users/#{@foreign.id}", headers: auth(@peer, "csg")
    assert_response :not_found
    get "/api/v1/users/#{@foreign.id}", headers: auth(@admin, "csg")
    assert_response :not_found
    patch "/api/v1/users/#{@foreign.id}", params: { role: "student" }, headers: auth(@admin, "csg"), as: :json
    assert_response :not_found
    delete "/api/v1/users/#{@foreign.id}", headers: auth(@admin, "csg")
    assert_response :not_found
    patch "/api/v1/users/#{@foreign.id}/unarchive", headers: auth(@admin, "csg")
    assert_response :not_found
    post "/api/v1/users/#{@foreign.id}/resend_invite", headers: auth(@admin, "csg")
    assert_response :not_found

    other_membership = @actualize.school_memberships.create!(user: @peer, role: :admin, state: :active)
    # F5: accept an already-loaded name while updating only the selected membership.
    patch "/api/v1/users/#{@peer.id}", params: { role: "student", first_name: "Another name" }, headers: auth(@admin, "csg"), as: :json
    assert_response :unprocessable_entity
    assert_equal "Private name", @peer.reload.first_name
    patch "/api/v1/users/#{@peer.id}", params: { role: "student", first_name: @peer.first_name, last_name: @peer.last_name }, headers: auth(@admin, "csg"), as: :json
    assert_response :ok
    assert_equal "student", body.dig("user", "role")
    assert_equal "Private name", @peer.reload.first_name

    delete "/api/v1/users/#{@peer.id}", headers: auth(@admin, "csg")
    assert_response :ok
    assert_equal "revoked", body.dig("user", "membership_state")
    refute @peer.reload.archived?
    assert other_membership.reload.active?
    assert other_membership.admin?

    patch "/api/v1/users/#{@peer.id}/unarchive", headers: auth(@admin, "csg")
    assert_response :ok
    assert_equal "pending", body.dig("user", "membership_state")
    post "/api/v1/users/#{@peer.id}/resend_invite", headers: auth(@admin, "csg")
    assert_response :service_unavailable

    patch "/api/v1/users/#{@admin.id}", params: { role: "student" }, headers: auth(@admin, "csg"), as: :json
    assert_response :unprocessable_entity
    assert_equal "Cannot remove the last active school admin", body["error"]
  end

  test "staff detail selects its own school" do
    @peer.update!(last_sign_in_at: 1.day.ago)
    get "/api/v1/team_members/#{@peer.id}", headers: auth(@admin, "csg")
    assert_response :ok
    assert_equal "instructor", body.dig("team_member", "role")
    assert_empty body.dig("team_member", "teaching")
    assert_nil body.dig("team_member", "safety")
    assert_nil body.dig("team_member", "last_sign_in_at")
    assert_equal false, body.dig("team_member", "sign_in_visible")
    get "/api/v1/team_members/#{@foreign.id}", headers: auth(@admin, "csg")
    assert_response :not_found
    get "/api/v1/team_members/#{@foreign.id}", headers: auth(@foreign, "actualize")
    assert_response :ok
  end

  test "identity previews the implicitly resolved admin school and ignores selectors" do
    get "/api/v1/school_identity", headers: auth(@admin, "csg")
    assert_response :forbidden
    assert_equal "school_selection_required", body["code"]

    get "/api/v1/school_identity", params: { school_id: @csg.id, slug: "csg" }, headers: auth(@foreign, "csg")
    assert_response :ok
    assert_equal [ @actualize.id, "Actualize", "#0f766e" ], body.fetch("school_identity").values_at("school_id", "name", "accent_color")

    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    get "/api/v1/school_identity", headers: auth(@admin)
    assert_response :ok
    assert_equal [ School::CSG_ID, "csg", "deployment" ], body.fetch("school_identity").values_at("school_id", "slug", "source")
  end

  test "activated brand editing requires the platform account grant" do
    ENV["OWNER_ADMIN_EMAILS"] = [ @foreign.email, @owner.email ].join(",")
    school_path = "/api/v1/schools/#{@actualize.id}"
    get "/api/v1/schools", headers: auth(@foreign)
    assert_response :forbidden

    get school_path, headers: auth(@foreign)
    assert_response :forbidden
    patch school_path, params: { school: { short_name: "Denied" } }, headers: auth(@foreign), as: :json
    assert_response :forbidden
    assert_nil @actualize.reload.short_name

    get school_path, headers: auth(@owner)
    assert_response :ok
    assert_equal @actualize.id, body.dig("school", "brand", "school_id")

    patch school_path, params: { school: { short_name: "AC" } }, headers: auth(@owner), as: :json
    assert_response :ok
    assert_equal "AC", @actualize.reload.short_name

    ENV.delete("PLATFORM_OWNER_USER_ID")
    get school_path, headers: auth(@owner)
    assert_response :forbidden
    patch school_path, params: { school: { short_name: "Denied" } }, headers: auth(@owner), as: :json
    assert_response :forbidden
    assert_equal "AC", @actualize.reload.short_name
  end

  test "scoped identity keeps an app URL when the frontend origin is unconfigured" do
    original_resolve = FrontendUrlResolver.method(:resolve)
    FrontendUrlResolver.define_singleton_method(:resolve) { nil }

    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    get "/api/v1/school_identity", headers: auth(@admin)
    assert_response :ok
    assert_equal SchoolBrand.current.app_url, body.dig("school_identity", "app_url")
    assert_nil body.dig("school_identity", "frontend_origin")
  ensure
    FrontendUrlResolver.define_singleton_method(:resolve, original_resolve)
  end

  test "school invites expose the same pending state and role conflict for unknown active-elsewhere and archived emails" do
    @foreign.update!(first_name: "Zoe", last_name: "Private")
    archived = account("archived-elsewhere", role: :instructor, first_name: "Ada")
    archived.update!(last_name: "Private")
    @actualize.school_memberships.create!(user: archived, role: :instructor, state: :active)
    archived.archive!
    headers = auth(@admin, "csg")
    emails = [ "new-invite@example.test", @foreign.email, archived.email ]
    acknowledgments = []
    conflicts = []
    assert_difference("User.count", 1) do
      assert_difference("SchoolMembership.count", 3) do
        emails.each do |email|
          post "/api/v1/users", params: { email: email, role: "student" }, headers: headers, as: :json
          assert_response :accepted
          acknowledgments << response.body.dup
          assert_equal %w[message], body.keys
          post "/api/v1/users", params: { email: email, role: "instructor" }, headers: headers, as: :json
          assert_response :conflict
          conflicts << response.body.dup
        end
      end
    end
    assert_equal 1, acknowledgments.uniq.size
    assert_equal 1, conflicts.uniq.size

    get "/api/v1/users", headers: headers
    assert_response :ok
    invitees = body.fetch("users").select { |user| emails.include?(user["email"]) }
    assert_equal emails.sort, invitees.pluck("email").sort
    assert_equal invitees.pluck("id").sort, invitees.pluck("id"), "pending rows sort by id even when their stored first names differ"
    archived.update!(last_name: "Aardvark")
    get "/api/v1/users", headers: headers
    assert_response :ok
    assert_equal invitees.pluck("id"), body.fetch("users").select { |user| emails.include?(user["email"]) }.pluck("id")
    invitees.each do |invitee|
      fields = %w[membership_state role invite_pending invite_state first_name last_name archived_at last_sign_in_at]
      expected = [ "pending", "student", true, "not_sent", nil, nil, nil, nil ]
      assert_equal expected, invitee.values_at(*fields)
      get "/api/v1/users/#{invitee.fetch('id')}", headers: headers
      assert_response :ok
      assert_equal expected, body.fetch("user").values_at(*fields)
    end
    assert archived.reload.archived?
    assert @actualize.school_memberships.find_by!(user: archived).active?
  end

  test "rollback hides unredeemed CSG invites to active-elsewhere and archived accounts and prevents legacy restoration" do
    @foreign.update!(first_name: "Private active name", last_name: "Private surname")
    archived = User.create!(email: "rollback-archived-elsewhere@example.test", clerk_id: "pending_rollback_archived_elsewhere",
      first_name: "Private archived name", archived_at: 1.day.ago)
    @actualize.school_memberships.create!(user: archived, role: :student, state: :pending)
    invitees = [ @foreign, archived ]
    invitees.each do |user|
      post "/api/v1/users", params: { email: user.email, role: "student" }, headers: auth(@admin, "csg"), as: :json
      assert_response :accepted
      assert user.csg_membership.pending?
    end

    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    headers = auth(@owner)
    [ false, true ].each do |include_archived|
      get "/api/v1/users", params: { include_archived: include_archived }, headers: headers
      assert_response :ok
      assert_empty body.fetch("users").pluck("id") & invitees.map(&:id)
    end

    invitees.each do |user|
      account_before = user.reload.attributes
      membership_before = user.csg_membership.attributes
      get "/api/v1/users/#{user.id}", headers: headers
      assert_response :not_found
      patch "/api/v1/users/#{user.id}/unarchive", headers: headers
      assert_response :not_found
      assert_no_difference([ "User.count", "SchoolMembership.count" ]) do
        post "/api/v1/users", params: { email: user.email, role: "student", github_username: "new-handle", skip_invite: true }, headers: headers, as: :json
      end
      assert_response :accepted
      assert_equal %w[message], body.keys
      assert_equal account_before, user.reload.attributes
      assert_equal membership_before, user.csg_membership.attributes
      assert user.csg_membership.pending?
    end
    assert archived.reload.archived?
  end

  test "re-inviting a revoked member makes the membership pending with the requested role" do
    membership = @csg.school_memberships.find_by!(user: @peer)
    membership.revoked!

    assert_no_difference("SchoolMembership.count") do
      post "/api/v1/users", params: { email: @peer.email, role: "student" }, headers: auth(@admin, "csg"), as: :json
    end
    assert_response :accepted
    assert membership.reload.pending?
    assert membership.student?

    post "/api/v1/users", params: { email: @peer.email, role: "instructor" }, headers: auth(@admin, "csg"), as: :json
    assert_response :conflict
    assert membership.reload.student?
  end

  test "school directory normalizes email when called directly" do
    context = SchoolContext.resolve(user: @admin, selector: "csg")
    assert_no_difference("User.count") do
      membership = SchoolDirectory.new(context).invite(email: "  #{@foreign.email.upcase}  ", role: "student")
      assert_equal @foreign, membership.user
      assert membership.pending?
    end
  end

  test "pending invite binds account and school and does not expose a shared-email profile" do
    @foreign.update!(first_name: "Other school name")
    post "/api/v1/users", params: { email: @foreign.email.upcase, role: "instructor" }, headers: auth(@admin, "csg"), as: :json
    assert_response :accepted
    assert_equal %w[message], body.keys
    membership = @csg.school_memberships.find_by!(user: @foreign)
    assert membership.pending?
    assert membership.instructor?
    token = SchoolInvitation.issue(membership)

    post "/api/v1/sessions", headers: auth(@foreign, "actualize").merge("X-School-Invite" => token)
    assert_response :forbidden
    assert_equal "school_invite_invalid", body["code"]
    post "/api/v1/sessions", headers: auth(@peer, "csg").merge("X-School-Invite" => token)
    assert_response :forbidden
    assert_equal "school_invite_invalid", body["code"]
    post "/api/v1/sessions", headers: auth(@foreign, "csg").merge("X-School-Invite" => "invalid")
    assert_response :forbidden
    assert membership.reload.pending?

    delete "/api/v1/users/#{@foreign.id}", headers: auth(@admin, "csg")
    assert_response :ok
    patch "/api/v1/users/#{@foreign.id}/unarchive", headers: auth(@admin, "csg")
    assert_response :ok
    post "/api/v1/sessions", headers: auth(@foreign, "csg").merge("X-School-Invite" => token)
    assert_response :forbidden

    token = Time.use_zone("Pacific/Guam") { SchoolInvitation.issue(membership.reload) }
    post "/api/v1/sessions", headers: auth(@foreign, "csg").merge("X-School-Invite" => token)
    assert_response :ok
    assert_equal "instructor", body.dig("user", "role")
    post "/api/v1/sessions", headers: auth(@foreign, "csg").merge("X-School-Invite" => token)
    assert_response :forbidden
    assert_equal "school_invite_invalid", body["code"]
    assert membership.reload.active?
    assert @actualize.school_memberships.find_by!(user: @foreign).admin?
  end

  test "activated cohort add saves a pending student and honors the invite checkbox" do
    cohort = Cohort.create!(name: "Activated enrollment", curriculum: Curriculum.create!(name: "Activated curriculum", school_id: @csg.id),
      start_date: Date.current, school_id: @csg.id)
    headers = auth(@admin, "csg")

    existing = account("existing-learner", role: :student)
    @csg.school_memberships.create!(user: existing, role: :student, state: :active)
    post "/api/v1/cohorts/#{cohort.id}/enrollments", params: { user_id: existing.id, send_invite: false }, headers: headers, as: :json
    assert_response :created

    with_fake_invitation_delivery do |clerk_calls, mail|
      [ true, false ].each do |send_invite|
        email = "single-#{send_invite}@example.test"
        post "/api/v1/users", params: { email: email, role: "student", skip_invite: true }, headers: headers, as: :json
        assert_response :accepted
        assert_equal({ "message" => "School invitation request received" }, body)

        get "/api/v1/users", params: { role: "student" }, headers: headers
        user_id = body.fetch("users").find { |user| user["email"] == email }.fetch("id")
        post "/api/v1/cohorts/#{cohort.id}/enrollments", params: { user_id: user_id, send_invite: send_invite }, headers: headers, as: :json
        assert_response :created
        assert_equal user_id, cohort.enrollments.find(body.dig("enrollment", "id")).user_id
        if send_invite
          assert_equal({ "status" => "sent", "error" => nil }, body.fetch("invitation"))
        else
          refute body.key?("invitation")
        end
      end

      get "/api/v1/cohorts/#{cohort.id}", headers: headers
      assert_response :ok
      students = body.dig("cohort", "students").index_by { |row| row.fetch("email") }
      ready = students.fetch(existing.email)
      assert_equal [ false, "accepted", "accepted", nil, nil, nil ],
        ready.values_at("invite_pending", "invite_delivery_status", "invite_state", "invite_sent_at", "joined_at", "last_sign_in_at")
      # StaffAccessScreen in installed native builds uses this expression for admins.
      native_resend = !ready["last_sign_in_at"] && (ready["invite_pending"] || ready["invite_delivery_status"].in?(%w[failed not_sent]))
      refute native_resend
      assert_equal [ true, "not_sent" ], students.fetch("single-false@example.test").values_at("invite_pending", "invite_delivery_status")
      assert_equal [ true, "sent" ], students.fetch("single-true@example.test").values_at("invite_pending", "invite_delivery_status")
      email = "single-true@example.test"
      invite = assert_school_enrollment_invite(clerk_calls, mail, email)
      @new_identities["verified-cohort-student"] = { email: email, email_verified: true }
      post "/api/v1/sessions", headers: { "Authorization" => "Bearer verified-cohort-student", "X-School-Slug" => "csg", "X-School-Invite" => invite }
      assert_response :ok
      assert_equal cohort.id, body.fetch("enrollments").sole.dig("cohort", "id")
      assert User.find_by!(email: email).csg_membership.active?

      get "/api/v1/cohorts/#{cohort.id}", headers: headers
      assert_response :ok
      accepted = body.dig("cohort", "students").find { |row| row["email"] == email }
      assert_equal [ false, "accepted", "accepted" ], accepted.values_at("invite_pending", "invite_delivery_status", "invite_state")
      assert accepted["invite_sent_at"]

      unsent = User.find_by!(email: "single-false@example.test").csg_membership
      revision_time = unsent.updated_at
      revision = revision_time.utc.iso8601(6)
      current_attempt = { "revision" => revision }
      expired_lease = { "lease" => "expired", "lease_until" => 1.second.ago.utc.iso8601(6) }
      active_lease = { "lease" => "active", "lease_until" => 2.minutes.from_now.utc.iso8601(6) }
      attempts = {
        released: [ current_attempt, "failed" ],
        expired: [ current_attempt.merge(expired_lease), "failed" ],
        active: [ current_attempt.merge(active_lease), "not_sent" ],
        stale: [ current_attempt.merge("revision" => (revision_time - 1.second).utc.iso8601(6)), "not_sent" ],
        suppressed: [ current_attempt.merge(expired_lease, "suppressed_at" => revision), "not_sent" ],
        malformed: [ [ current_attempt ], "not_sent" ],
        invalid_lease_time: [ current_attempt.merge("lease" => "invalid", "lease_until" => "tomorrow"), "not_sent" ],
        partial_lease: [ current_attempt.merge("lease_until" => expired_lease["lease_until"]), "not_sent" ]
      }
      attempts.each do |scenario, (attempt, status)|
        unsent.update_columns(invitation_dispatch: attempt, invitation_sent_at: revision_time - 1.second)
        get "/api/v1/cohorts/#{cohort.id}", headers: headers
        assert_response :ok
        row = body.dig("cohort", "students").find { |student| student["email"] == unsent.user.email }
        assert_equal [ true, status, status, nil, nil ],
          row.values_at("invite_pending", "invite_delivery_status", "invite_state", "invite_sent_at", "invite_expires_at"), scenario
        if scenario == :suppressed
          assert_equal UserInviteEmailService::SUPPRESSED_MESSAGE, row["invite_last_error"]
        else
          assert_nil row["invite_last_error"], scenario
        end
      end

      expired_link = (User::INVITE_LINK_LIFETIME + 1.day).ago
      unsent.update_columns(updated_at: expired_link, invitation_sent_at: expired_link, invitation_dispatch: nil)
      get "/api/v1/cohorts/#{cohort.id}", headers: headers
      assert_response :ok
      row = body.dig("cohort", "students").find { |student| student["email"] == unsent.user.email }
      assert_equal [ true, "sent", "expired" ], row.values_at("invite_pending", "invite_delivery_status", "invite_state")
      assert row["invite_expires_at"]
    end
  end

  test "activated bulk enrolls a new roster without delivery and dispatches the same invitation once" do
    cohort = Cohort.create!(name: "Activated bulk", curriculum: Curriculum.create!(name: "Bulk curriculum", school_id: @csg.id),
      start_date: Date.current, school_id: @csg.id)
    headers = auth(@admin, "csg")
    url = "/api/v1/cohorts/#{cohort.id}/enrollments/bulk"
    email = "bulk-learner@example.test"
    rows = [ { email: " #{email.upcase} " } ]

    with_fake_invitation_delivery do |clerk_calls, mail|
      post url, params: { rows: rows, dispatch_only: true, send_invite: true }, headers: headers, as: :json
      assert_response :not_found
      refute User.exists?(email: email)

      post url, params: { rows: rows, send_invite: false }, headers: headers, as: :json
      assert_response :ok
      assert_equal [ "enrolled", nil ], body.fetch("results").sole.values_at("status", "invitation_status")
      learner = User.find_by!(email: email)
      assert cohort.enrollments.exists?(user: learner)
      assert learner.csg_membership.pending?
      assert_empty clerk_calls
      assert_empty mail

      2.times do
        post url, params: { rows: rows, dispatch_only: true, send_invite: true }, headers: headers, as: :json
        assert_response :ok
        assert_equal [ "already_enrolled", "sent" ], body.fetch("results").sole.values_at("status", "invitation_status")
      end

      assert_school_enrollment_invite(clerk_calls, mail, email)
    end
  end

  test "activated direct bulk enrolls and reuses an invitation sent by the school directory" do
    cohort = Cohort.create!(name: "Activated direct bulk", curriculum: Curriculum.create!(name: "Direct bulk curriculum", school_id: @csg.id),
      start_date: Date.current, school_id: @csg.id)
    headers = auth(@admin, "csg")
    email = "already-invited@example.test"

    with_fake_invitation_delivery do |clerk_calls, mail|
      post "/api/v1/users", params: { email: email, role: "student" }, headers: headers, as: :json
      assert_response :accepted
      travel UserInvitationDispatchService::QUEUE_DEDUPLICATION_WINDOW + 1.minute do
        post "/api/v1/cohorts/#{cohort.id}/enrollments/bulk", params: { rows: [ { email: email } ], send_invite: true }, headers: headers, as: :json
        assert_response :ok
        assert_equal [ "enrolled", "sent" ], body.fetch("results").sole.values_at("status", "invitation_status")
        assert cohort.enrollments.exists?(user: User.find_by!(email: email))
      end
      assert_school_enrollment_invite(clerk_calls, mail, email)
    end
  end

  test "activated bulk enrolls a foreign-only email just like a new email and invites each once" do
    cohort = Cohort.create!(name: "Cross-school bulk", curriculum: Curriculum.create!(name: "Cross-school curriculum", school_id: @csg.id),
      start_date: Date.current, school_id: @csg.id)
    headers = auth(@admin, "csg")
    url = "/api/v1/cohorts/#{cohort.id}/enrollments/bulk"
    new_email = "new-cross-school-bulk@example.test"
    foreign_membership = @foreign.school_memberships.sole
    foreign_account = @foreign.attributes
    rows = [ { email: @foreign.email, first_name: "Do not overwrite" }, { email: new_email, first_name: " New ", last_name: " Learner " } ]

    with_fake_invitation_delivery do |clerk_calls, mail|
      assert_difference "User.count", 1 do
        assert_difference [ "SchoolMembership.count", "Enrollment.count" ], 2 do
          post url, params: { rows: rows, send_invite: true }, headers: headers, as: :json
        end
      end
      assert_response :ok
      newcomer = User.find_by!(email: new_email)
      assert_equal [ "New", "Learner" ], [ newcomer.first_name, newcomer.last_name ]
      assert_equal foreign_account, @foreign.reload.attributes
      assert_equal [ @actualize.id, "admin", "active" ], foreign_membership.reload.values_at(:school_id, :role, :state)

      results = body.fetch("results")
      assert_equal 2, results.length
      [ @foreign, newcomer ].zip(results).each_with_index do |(user, result), index|
        membership = @csg.school_memberships.find_by!(user: user)
        assert_equal [ "student", "pending" ], membership.values_at(:role, :state)
        assert membership.current_invitation_sent_at
        enrollment = cohort.enrollments.find_by!(user: user)
        assert_equal({ "row" => index + 1, "email" => user.email, "user_id" => user.id, "enrollment_id" => enrollment.id,
          "status" => "enrolled", "invitation_status" => "sent" }, result)
      end

      post url, params: { rows: rows, dispatch_only: true, send_invite: true }, headers: headers, as: :json
      assert_response :ok
      assert_equal [ [ "already_enrolled", "sent" ] ] * 2, body.fetch("results").map { |row| row.values_at("status", "invitation_status") }
      assert_equal [ @foreign.email, new_email ], clerk_calls.pluck(:email)
      assert_equal [ @foreign.email, new_email ], mail.pluck(:to)
      assert_equal [ [ { name: "school_slug", value: "csg" } ] ] * 2, mail.pluck(:tags)
    end

    # A pending learner's stored name stays hidden from this school until they accept.
    @foreign.update_columns(first_name: "Stored", last_name: "Name")
    enrollment = cohort.enrollments.find_by!(user: @foreign)
    patch "/api/v1/enrollments/#{enrollment.id}", params: { status: enrollment.status }, headers: headers, as: :json
    assert_response :ok
    assert_equal "foreign-admin", body.dig("enrollment", "user_name")

    # Revoking the invitation keeps the enrollment row; the name stays hidden.
    @csg.school_memberships.find_by!(user: @foreign).update_columns(state: "revoked")
    get "/api/v1/enrollments/#{enrollment.id}", headers: headers
    assert_response :ok
    assert_equal "foreign-admin", body.dig("enrollment", "user_name")
    patch "/api/v1/enrollments/#{enrollment.id}", params: { status: enrollment.reload.status }, headers: headers, as: :json
    assert_response :ok
    assert_equal "foreign-admin", body.dig("enrollment", "user_name")
  end

  test "activated bulk re-invites revoked members and supersedes earlier invitations" do
    cohort = Cohort.create!(name: "Returning bulk", curriculum: Curriculum.create!(name: "Returning curriculum", school_id: @csg.id),
      start_date: Date.current, school_id: @csg.id)
    learner, membership = pending_legacy_csg_invite("returning-bulk", status: :sent)
    old_token = SchoolInvitation.issue(membership)
    membership.update!(role: :instructor, state: :revoked, invitation_dispatch: { "id" => "old-invite" })

    assert_no_difference [ "User.count", "SchoolMembership.count" ] do
      post "/api/v1/cohorts/#{cohort.id}/enrollments/bulk", params: { rows: [ { email: learner.email } ] }, headers: auth(@admin, "csg"), as: :json
    end
    assert_response :ok
    assert_equal "enrolled", body.fetch("results").sole.fetch("status")
    assert cohort.enrollments.exists?(user: learner)
    assert_equal [ "student", "pending", nil ], membership.reload.values_at(:role, :state, :invitation_dispatch)
    assert_equal "not_sent", learner.reload.invite_delivery_status
    assert_raises SchoolContext::Denied do
      SchoolInvitation.redeem!(user: learner, selector: "csg", token: old_token, active_slugs: [ "csg" ])
    end
  end

  test "activated bulk puts an archived learner's local membership back into pending" do
    cohort = Cohort.create!(name: "Archived bulk", curriculum: Curriculum.create!(name: "Archived curriculum", school_id: @csg.id),
      start_date: Date.current, school_id: @csg.id)
    learner = User.create!(email: "archived-bulk@example.test", clerk_id: "archived-bulk", archived_at: 1.day.ago)
    membership = @csg.school_memberships.create!(user: learner, role: :student, state: :active)
    url = "/api/v1/cohorts/#{cohort.id}/enrollments/bulk"
    headers = auth(@admin, "csg")
    rows = [ { email: learner.email } ]

    assert_no_difference [ "User.count", "SchoolMembership.count" ] do
      post url, params: { rows: rows }, headers: headers, as: :json
    end
    assert_response :ok
    assert_equal "enrolled", body.fetch("results").sole.fetch("status")
    assert cohort.enrollments.exists?(user: learner)
    assert membership.reload.pending?
    assert learner.reload.archived?

    with_fake_invitation_delivery do |clerk_calls, mail|
      post url, params: { rows: rows, dispatch_only: true, send_invite: true }, headers: headers, as: :json
      assert_response :ok
      assert_equal [ "already_enrolled", "failed" ], body.fetch("results").sole.values_at("status", "invitation_status")
      assert_empty clerk_calls
      assert_empty mail
    end
  end

  test "activated bulk rolls back with a clear batch error for staff and observer role conflicts" do
    cohort = Cohort.create!(name: "Role conflict bulk", curriculum: Curriculum.create!(name: "Role conflict curriculum", school_id: @csg.id),
      start_date: Date.current, school_id: @csg.id)
    observer = account("school-observer-bulk", role: :student)
    observer_membership = @csg.school_memberships.create!(user: observer, role: :observer, state: :active)
    staff_membership = @csg.school_memberships.find_by!(user: @peer)

    with_fake_invitation_delivery do |clerk_calls, mail|
      [ staff_membership, observer_membership ].each do |membership|
        state_before = membership.attributes
        assert_no_difference [ "User.count", "SchoolMembership.count", "Enrollment.count" ] do
          rows = [ { email: "a-new-role-conflict-bulk@example.test" }, { email: membership.user.email } ]
          post "/api/v1/cohorts/#{cohort.id}/enrollments/bulk", params: { rows: rows, send_invite: true }, headers: auth(@admin, "csg"), as: :json
        end
        assert_response :unprocessable_entity
        assert_equal [ "This school membership already exists. Change its role explicitly in Team." ], body.fetch("errors")
        assert_equal state_before, membership.reload.attributes
      end
      assert_empty clerk_calls
      assert_empty mail
    end
  end

  test "activated enrollment cannot invite across schools and rolls back a mixed bulk batch" do
    csg_cohort = Cohort.create!(name: "Invite boundary", curriculum: Curriculum.create!(name: "CSG curriculum", school_id: @csg.id),
      start_date: Date.current, school_id: @csg.id)
    foreign_cohort = Cohort.create!(name: "Foreign roster", curriculum: Curriculum.create!(name: "Foreign curriculum", school_id: @actualize.id),
      start_date: Date.current, school_id: @actualize.id)
    local = User.create!(email: "local-pending@example.test", clerk_id: "pending_local")
    @csg.school_memberships.create!(user: local, role: :student, state: :pending)
    foreign = User.create!(email: "foreign-pending@example.test", clerk_id: "pending_foreign")
    @actualize.school_memberships.create!(user: foreign, role: :student, state: :pending)
    headers = auth(@admin, "csg")

    with_fake_invitation_delivery do |clerk_calls, mail|
      assert_no_difference [ "User.count", "SchoolMembership.count", "Enrollment.count" ] do
        [ [ foreign_cohort, local ], [ csg_cohort, foreign ] ].each do |cohort, learner|
          url = "/api/v1/cohorts/#{cohort.id}/enrollments"
          post url, params: { user_id: learner.id, send_invite: true }, headers: headers, as: :json
          assert_response :not_found
          post "#{url}/bulk", params: { rows: [ { email: local.email }, { email: learner.email, user_id: learner.id } ], send_invite: true }, headers: headers, as: :json
          assert_response :not_found
        end
        post "/api/v1/cohorts/#{csg_cohort.id}/enrollments/bulk",
          params: { rows: [ { email: "a-brand-new@example.test" }, { email: local.email }, { email: foreign.email, user_id: foreign.id } ], send_invite: true },
          headers: headers, as: :json
        assert_response :not_found
      end
      assert_empty clerk_calls
      assert_empty mail
      assert_nil foreign.school_memberships.sole.current_invitation_sent_at
    end
  end

  test "activated invite sends Clerk and school-branded mail then redeems exactly one new membership" do
    @actualize.update!(support_email: "school-help@example.test", email_sender_name: "Actualize via Hafa Class")
    email = "new-school-instructor@example.test"
    with_fake_invitation_delivery do |clerk_calls, mail|
      post "/api/v1/users", params: { email: email, role: "instructor" }, headers: auth(@admin, "actualize"), as: :json
      assert_response :forbidden
      assert_empty clerk_calls
      assert_empty mail
      refute User.exists?(email: email)

      post "/api/v1/users", params: { email: email, role: "instructor" }, headers: auth(@foreign, "csg"), as: :json
      assert_response :forbidden
      assert_empty clerk_calls
      assert_empty mail
      refute User.exists?(email: email)

      post "/api/v1/users", params: { email: email, role: "instructor" }, headers: auth(@foreign, "actualize"), as: :json
      assert_response :accepted
      assert_equal %w[message], body.keys
      invitee = User.find_by!(email: email)
      membership = invitee.school_memberships.sole
      assert_equal [ @actualize.id, "pending", "instructor" ], [ membership.school_id, membership.state, membership.role ]
      assert_equal "student", invitee.role

      message = mail.sole
      assert_equal %("Actualize via Hafa Class" <noreply@shimizu-technology.com>), message[:from]
      assert_equal "You're invited to Actualize", message[:subject]
      assert_equal "school-help@example.test", message[:reply_to]
      assert_equal [ { name: "school_slug", value: "actualize" } ], message[:tags]
      assert_includes message[:html], "added you as an instructor at Actualize"
      assert_not_includes message[:html], "with your instructor."
      assert_includes message[:html], "https://clerk.example.test/invite"
      assert_equal email, clerk_calls.sole[:email]
      redirect = URI.parse(clerk_calls.sole.fetch(:redirect_url))
      assert_equal "https://learn.example.test/sign-in", redirect.to_s.split("?").first
      params = URI.decode_www_form(redirect.query).to_h
      assert_equal "actualize", params.fetch("school")

      @new_identities["verified-school-instructor"] = { email: email, email_verified: true }
      headers = { "Authorization" => "Bearer verified-school-instructor",
        "X-School-Slug" => "actualize", "X-School-Invite" => params.fetch("invite") }
      assert_no_difference("SchoolMembership.count") do
        post "/api/v1/sessions", headers: headers
        assert_response :ok
      end
      assert_equal "actualize", body.dig("school", "slug")
      assert_equal "instructor", body.dig("user", "role")
      assert membership.reload.active?
      assert_equal "verified-school-instructor", invitee.reload.clerk_id
      post "/api/v1/sessions", headers: headers
      assert_response :forbidden
      assert_equal "school_invite_invalid", body["code"]
    end
  end

  test "a pending legacy CSG delivery remains redeemable after activation" do
    email = "legacy-before-activation@example.test"
    with_fake_invitation_delivery do |clerk_calls, _mail|
      ENV.delete("ACTIVE_SCHOOL_SLUGS")
      post "/api/v1/users", params: { email: email, role: "student" }, headers: auth(@owner), as: :json
      assert_response :accepted
      assert_nil URI.parse(clerk_calls.sole.fetch(:redirect_url)).query
      membership = User.find_by!(email: email).csg_membership
      assert membership.pending?

      ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"
      post_verified_session("legacy-after-activation", email)
      assert_response :ok
      assert_equal "csg", body.dig("school", "slug")
      assert membership.reload.active?
    end
  end

  test "revoking and restoring a legacy CSG invite requires a new school token" do
    user, membership = pending_legacy_csg_invite("restored-legacy", status: "queued")
    delete "/api/v1/users/#{user.id}", headers: auth(@admin, "csg")
    assert_response :ok
    assert membership.reload.revoked?
    assert_equal "not_sent", user.reload.invite_delivery_status

    # Model a revoked legacy row from before the invalidation was introduced.
    user.update!(invite_delivery_status: "sent")
    patch "/api/v1/users/#{user.id}/unarchive", headers: auth(@admin, "csg")
    assert_response :ok
    assert_equal "not_sent", user.reload.invite_delivery_status

    post_verified_session("restored-legacy-subject", user.email)
    assert_response :forbidden
    assert membership.reload.pending?
  end

  test "a school-bound CSG re-invite supersedes a legacy delivery even after expiry" do
    user, membership = pending_legacy_csg_invite("legacy-school-resend", status: "sent")
    with_fake_invitation_delivery do |clerk_calls, _mail|
      post "/api/v1/users/#{user.id}/resend_invite", headers: auth(@admin, "csg")
      assert_response :ok
      assert_equal "not_sent", user.reload.invite_delivery_status
      assert membership.reload.invitation_sent_at
      # Even a historical delivery marker left by an older worker is insufficient.
      user.update_columns(invite_delivery_status: "sent")
      query = URI.decode_www_form(URI.parse(clerk_calls.sole.fetch(:redirect_url)).query).to_h

      travel User::INVITE_LINK_LIFETIME + 1.minute do
        @new_identities["expired-reinvite"] = { email: user.email, email_verified: true }
        headers = { "Authorization" => "Bearer expired-reinvite" }
        post "/api/v1/sessions", headers: headers.merge("X-School-Slug" => "csg", SchoolInvitation::HEADER => query.fetch("invite"))
        assert_response :forbidden
        assert_equal "school_invite_invalid", body["code"]
        assert user.reload.invite_pending?

        post "/api/v1/sessions", headers: headers
        assert_response :forbidden
        assert membership.reload.pending?
      end
    end
  end

  test "failed legacy delivery grants no CSG access on bare sign-in" do
    user, membership = pending_legacy_csg_invite("failed-legacy", status: "failed")
    post_verified_session("failed-legacy-subject", user.email)
    assert_response :forbidden
    assert membership.reload.pending?
  end

  test "wrong-school and expired grants leave a valid legacy invite redeemable" do
    user, membership = pending_legacy_csg_invite("legacy-fallback", status: "sent")
    expired = nil
    travel -(User::INVITE_LINK_LIFETIME + 1.minute) do
      expired = SchoolInvitation.issue(membership)
    end
    wrong_school = SchoolInvitation.issue(membership)
    @new_identities["legacy-fallback-subject"] = { email: user.email, email_verified: true }
    headers = { "Authorization" => "Bearer legacy-fallback-subject" }

    [ [ "actualize", wrong_school ], [ "csg", expired ] ].each do |school, token|
      post "/api/v1/sessions", headers: headers.merge("X-School-Slug" => school, SchoolInvitation::HEADER => token)
      assert_response :forbidden
      assert_equal "school_invite_invalid", body["code"]
      assert user.reload.invite_pending?
      assert_equal "sent", user.invite_delivery_status
      assert_empty user.clerk_identities
      assert membership.reload.pending?
    end

    post "/api/v1/sessions", headers: headers
    assert_response :ok
    assert_equal "csg", body.dig("school", "slug")
    assert membership.reload.active?
  end

  test "a new activated CSG invite requires its token and uses CSG reply routing" do
    email = "activated-csg@example.test"
    with_fake_invitation_delivery do |clerk_calls, mail|
      post "/api/v1/users", params: { email: email, role: "student" }, headers: auth(@admin, "csg"), as: :json
      assert_response :accepted
      assert_equal SchoolBranding.for_school(@csg).support_email, mail.sole[:reply_to]
      assert_equal [ { name: "school_slug", value: "csg" } ], mail.sole[:tags]
      assert_includes mail.sole[:html], "added you as a student at Code School of Guam"
      membership = User.find_by!(email: email).csg_membership

      post_verified_session("activated-csg-invitee", email)
      assert_response :forbidden
      assert membership.reload.pending?

      token = URI.decode_www_form(URI.parse(clerk_calls.sole.fetch(:redirect_url)).query).to_h.fetch("invite")
      post "/api/v1/sessions", headers: auth(membership.user.reload, "csg").merge(SchoolInvitation::HEADER => token)
      assert_response :ok
      assert membership.reload.active?
    end
  end

  test "platform owners send school-bound observer invites only during activation" do
    email = "school-observer-invited@example.test"
    path = "/api/v1/schools/#{@actualize.id}/observer_invitations"
    with_fake_invitation_delivery do |clerk_calls, mail|
      ENV.delete("ACTIVE_SCHOOL_SLUGS")
      post path, params: { email: email }, headers: auth(@owner), as: :json
      assert_response :forbidden
      assert_empty mail
      refute User.exists?(email: email)

      ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"
      post path, params: { email: email }, headers: auth(@owner), as: :json
      assert_response :accepted
      assert_includes mail.sole[:html], "added you as a read-only observer for Actualize."
      query = URI.decode_www_form(URI.parse(clerk_calls.sole.fetch(:redirect_url)).query).to_h
      assert_equal "actualize", query.fetch("school")
      @new_identities["invited-observer"] = { email: email, email_verified: true }
      post "/api/v1/sessions", headers: { "Authorization" => "Bearer invited-observer",
        SchoolContext::SELECTOR_HEADER => "actualize", SchoolInvitation::HEADER => query.fetch("invite") }
      assert_response :ok
      assert_equal "observer", body.dig("user", "role")
      assert_empty body.fetch("enrollments")
    end
  end

  test "existing account resends are deduplicated and a replacement link redeems in the invited school" do
    with_fake_invitation_delivery do |clerk_calls, mail|
      headers = auth(@foreign, "actualize")
      post "/api/v1/users", params: { email: @peer.email, role: "admin" }, headers: headers, as: :json
      assert_response :accepted
      membership = @peer.school_memberships.find_by!(school: @actualize)
      original_token = school_token_from_email(mail.sole)
      resend = "/api/v1/users/#{@peer.id}/resend_invite"
      2.times do
        post resend, headers: headers
        assert_response :ok
        assert_equal "sent", body.dig("invitation", "status")
      end
      assert_equal 1, mail.size
      assert_equal 1, clerk_calls.size
      assert_equal original_token, URI.decode_www_form(URI.parse(clerk_calls.sole.fetch(:redirect_url)).query).to_h.fetch("invite")
      assert_includes mail.sole[:html], "added you as an administrator at Actualize"

      travel User::INVITE_LINK_LIFETIME + 1.minute do
        post "/api/v1/sessions", headers: auth(@peer, "actualize").merge("X-School-Invite" => original_token)
        assert_response :forbidden
        assert_equal "school_invite_invalid", body["code"]
        assert membership.reload.pending?

        post resend, headers: headers
        assert_response :ok
        replacement = school_token_from_email(mail.last)
        assert_equal 2, mail.size
        assert_equal 2, clerk_calls.size
        refute_equal original_token, replacement
        post "/api/v1/sessions", headers: auth(@peer, "actualize").merge("X-School-Invite" => replacement)
        assert_response :ok
        assert_equal "actualize", body.dig("school", "slug")
        assert_equal "admin", body.dig("user", "role")
        assert_equal %w[csg actualize], body.fetch("schools").pluck("slug")
        assert membership.reload.active?
        assert @peer.school_memberships.find_by!(school: @csg).instructor?
      end
    end
  end

  test "provider calls run outside the dispatch lock and retries reuse the email key" do
    post "/api/v1/users", params: { email: @peer.email }, headers: auth(@foreign, "actualize"), as: :json
    membership = @peer.school_memberships.find_by!(school: @actualize)
    baseline = SchoolMembership.connection.open_transactions
    attempts = []
    on_clerk = -> { assert_equal baseline, SchoolMembership.connection.open_transactions }
    on_mail = ->(payload, options) do
      assert_equal baseline, SchoolMembership.connection.open_transactions
      assert membership.reload.invitation_dispatch["lease"].present?
      attempts << [ payload, options.fetch(:idempotency_key) ]
      raise Timeout::Error, "provider response lost" if attempts.one?
    end

    with_fake_invitation_delivery(on_clerk: on_clerk, on_mail: on_mail) do |clerk_calls, _mail|
      service = SchoolInvitationDispatch.new(membership: membership, invited_by: @foreign)
      refute service.call
      assert_nil membership.reload.current_invitation_sent_at
      assert service.call
      assert service.call
      assert_equal 1, clerk_calls.length
      assert_equal 2, attempts.length
      assert_equal attempts.first, attempts.last
      assert_nil membership.reload.invitation_dispatch
    end
  end

  test "a school invite to a suppressed address is skipped, the roster says why, and a reversal lets it send" do
    membership = @actualize.school_memberships.create!(user: @peer, role: :student, state: :pending)
    SchoolMailDelivery.record_acceptance(@actualize.id, @peer.email, "peer-complaint")
    event = ResendMailEvent.create!(webhook_id: "peer-complaint", provider_id: "peer-complaint", kind: "email.complained", suppress: true,
      recipient_digest: SchoolMailDelivery.recipient_digest(@peer.email))
    SchoolSendHold.trip!(@actualize.id, "email_budget", { "count" => 5_001 })

    with_fake_invitation_delivery do |_clerk_calls, mail|
      service = SchoolInvitationDispatch.new(membership: membership, invited_by: @foreign)
      refute service.call
      assert_empty mail
      assert membership.reload.invitation_suppressed?

      get "/api/v1/users", headers: auth(@foreign, "actualize")
      assert_response :ok
      row = body.fetch("users").find { |user| user["email"] == @peer.email }
      assert_equal UserInviteEmailService::SUPPRESSED_MESSAGE, row.fetch("invite_last_error")
      get "/api/v1/users/#{@peer.id}", headers: auth(@foreign, "actualize")
      assert_equal UserInviteEmailService::SUPPRESSED_MESSAGE, body.dig("user", "invite_last_error")

      SchoolMailSuppressionReversal.create!(resend_mail_event: event, operator: "test", reason: "Address confirmed")
      assert service.call, "invites ignore the school's send hold once the address is no longer suppressed"
      assert_equal 1, mail.size
      assert_not membership.reload.invitation_suppressed?
    end
  end

  test "a school resend to a suppressed address returns the reason" do
    membership = @actualize.school_memberships.create!(user: @peer, role: :student, state: :pending)
    SchoolMailDelivery.record_acceptance(@actualize.id, @peer.email, "resend-bounce")
    ResendMailEvent.create!(webhook_id: "resend-bounce", provider_id: "resend-bounce", kind: "email.bounced", suppress: true,
      recipient_digest: SchoolMailDelivery.recipient_digest(@peer.email))
    with_fake_invitation_delivery do |_clerk_calls, mail|
      post "/api/v1/users/#{@peer.id}/resend_invite", headers: auth(@foreign, "actualize"), as: :json
      assert_response :service_unavailable
      assert_equal UserInviteEmailService::SUPPRESSED_MESSAGE, body.fetch("error")
      assert_equal [ "not_sent", UserInviteEmailService::SUPPRESSED_MESSAGE ], body.fetch("invitation").values_at("status", "error")
      assert_empty mail
    end
    assert membership.reload.invitation_suppressed?
  end

  test "a failed resend after the retry window keeps the suppression reason until a send succeeds" do
    membership = @actualize.school_memberships.create!(user: @peer, role: :student, state: :pending)
    SchoolMailDelivery.record_acceptance(@actualize.id, @peer.email, "peer-bounce")
    event = ResendMailEvent.create!(webhook_id: "peer-bounce", provider_id: "peer-bounce", kind: "email.bounced", suppress: true,
      recipient_digest: SchoolMailDelivery.recipient_digest(@peer.email))
    clerk_down = false
    on_clerk = -> { raise Timeout::Error, "clerk unavailable" if clerk_down }

    with_fake_invitation_delivery(on_clerk: on_clerk) do |_clerk_calls, mail|
      service = SchoolInvitationDispatch.new(membership: membership, invited_by: @foreign)
      refute service.call
      assert membership.reload.invitation_suppressed?

      travel SchoolInvitationDispatch::SAFE_EMAIL_RETRY_WINDOW + 1.minute do
        clerk_down = true
        refute service.call, "link creation fails on the fresh attempt"
        assert membership.reload.invitation_suppressed?, "the reason survives the replaced dispatch record"
        get "/api/v1/users/#{@peer.id}", headers: auth(@foreign, "actualize")
        assert_equal UserInviteEmailService::SUPPRESSED_MESSAGE, body.dig("user", "invite_last_error")

        clerk_down = false
        SchoolMailSuppressionReversal.create!(resend_mail_event: event, operator: "test", reason: "Address fixed")
        assert service.call
        assert_equal 1, mail.size
        assert_not membership.reload.invitation_suppressed?
        get "/api/v1/users/#{@peer.id}", headers: auth(@foreign, "actualize")
        assert_nil body.dig("user", "invite_last_error")
      end
    end
  end

  test "a resend supersedes a still-unexpired grant" do
    membership = @actualize.school_memberships.create!(user: @peer, role: :student, state: :pending)
    with_fake_invitation_delivery do |_clerk_calls, mail|
      service = SchoolInvitationDispatch.new(membership: membership, invited_by: @foreign)
      assert service.call
      original = school_token_from_email(mail.sole)
      travel 11.minutes do
        assert service.call
        headers = auth(@peer, "actualize")
        post "/api/v1/sessions", headers: headers.merge(SchoolInvitation::HEADER => original)
        assert_response :forbidden
        assert_equal "school_invite_invalid", body["code"]

        membership.update_columns(invitation_dispatch: { "id" => "in-flight" })
        post "/api/v1/sessions", headers: headers.merge(SchoolInvitation::HEADER => school_token_from_email(mail.last))
        assert_response :ok
        assert membership.reload.active?
        assert_nil membership.invitation_dispatch
      end
    end
  end

  test "a lost email response can be retried after the safe window with a fresh attempt" do
    membership = @actualize.school_memberships.create!(user: @peer, role: :student, state: :pending)
    attempts = []
    on_mail = ->(_payload, options) do
      attempts << options.fetch(:idempotency_key)
      raise Timeout::Error, "response lost" if attempts.one?
    end
    with_fake_invitation_delivery(on_mail: on_mail) do |clerk_calls, mail|
      service = SchoolInvitationDispatch.new(membership: membership, invited_by: @foreign)
      refute service.call
      first_revision = membership.reload.updated_at
      travel SchoolInvitationDispatch::SAFE_EMAIL_RETRY_WINDOW + 1.minute do
        assert service.call
        assert_equal 2, clerk_calls.size
        assert_equal 2, attempts.uniq.size
        assert_operator membership.reload.invitation_sent_at, :>, first_revision
        assert_equal membership.updated_at, membership.invitation_sent_at
        assert_equal 1, mail.size
      end
    end
  end

  test "an attempt that never reached email is recreated with a current issuance time" do
    membership = @actualize.school_memberships.create!(user: @peer, role: :student, state: :pending)
    service = SchoolInvitationDispatch.new(membership: membership, invited_by: @foreign)
    with_fake_invitation_delivery(on_clerk: -> { raise Timeout::Error, "Clerk unavailable" }) do
      refute service.call
    end
    previous = membership.reload.invitation_dispatch
    assert_nil previous["email_started_at"]
    travel User::INVITE_LINK_LIFETIME + 1.minute do
      with_fake_invitation_delivery do |_clerk_calls, mail|
        assert service.call
        assert_operator membership.reload.invitation_sent_at, :>, Time.iso8601(previous.fetch("issued_at"))
        post "/api/v1/sessions", headers: auth(@peer, "actualize").merge(SchoolInvitation::HEADER => school_token_from_email(mail.sole))
        assert_response :ok
      end
    end
  end

  test "dispatch timestamps include a membership revision ahead of the current clock" do
    membership = @actualize.school_memberships.create!(user: @peer, role: :student, state: :pending)
    freeze_time do
      membership.update_columns(updated_at: Time.current + Rational(1, 1_000_000))
      with_fake_invitation_delivery do |clerk_calls, mail|
        service = SchoolInvitationDispatch.new(membership: membership, invited_by: @foreign)
        assert service.call
        assert_equal membership.updated_at, membership.reload.current_invitation_sent_at
        assert service.call
        assert_equal 1, clerk_calls.length
        assert_equal 1, mail.length
      end
    end
  end

  test "a pending invite requires a verified new Clerk identity" do
    user = account("pending_new_identity", role: :student)
    membership = @csg.school_memberships.create!(user: user, role: :instructor, state: :pending)
    token = SchoolInvitation.issue(membership)
    headers = {
      "Authorization" => "Bearer new-verified-subject",
      "X-School-Slug" => "csg", "X-School-Invite" => token
    }

    @new_identities["new-verified-subject"] = { email: user.email, email_verified: false, external_id: nil }
    post "/api/v1/sessions", headers: headers
    assert_response :forbidden
    assert_equal "identity_unverified", body["code"]
    assert membership.reload.pending?
    assert user.reload.invite_pending?

    @new_identities["new-verified-subject"][:email_verified] = true
    post "/api/v1/sessions", headers: headers
    assert_response :ok
    assert_equal "instructor", body.dig("user", "role")
    assert_equal "new-verified-subject", user.reload.clerk_id
    assert membership.reload.active?
  end

  test "the five scoped helpers deny unowned records and use the selected role" do
    cohort = legacy_cohort
    workspace = Workspace.create!(name: "Legacy community", slug: "legacy-community", workspace_type: :community)
    csg = SchoolContext.resolve(user: @admin, selector: "csg")
    actualize = SchoolContext.resolve(user: @admin, selector: "actualize")
    assert csg.frozen?
    assert csg.role.frozen?
    assert StaffCohortScope.new(@admin, context: csg).admin?
    refute StaffCohortScope.new(@admin, context: actualize).admin?
    refute StaffCohortScope.new(@foreign, context: csg).admin?
    assert_empty csg.scope(SchoolMembership).where(user: @foreign)
    assert_equal [ @foreign.id ], actualize.scope(SchoolMembership).where(user: @foreign).pluck(:user_id)
    assert_equal false, @admin.can_access_cohort?(cohort, context: csg)
    SchoolContext::Request.set(resolved: true) { assert_equal false, @admin.can_teach_cohort?(cohort, context: nil) }
    assert_raises(SchoolContext::MissingContext) { @admin.can_teach_cohort?(cohort, context: nil) }
    assert_empty @admin.accessible_cohorts(context: csg)
    refute StaffCohortScope.new(@admin, context: csg).visible?(cohort.id)
    refute LessonEditAccess.for(@admin, cohort.curriculum, context: csg).can_edit?
    assert_empty Workspace.visible_for(@admin, context: csg)
    assert_empty Workspace.visible_for(@foreign)
    [ workspace, cohort.workspace ].each do |unowned|
      refute unowned.visible_to?(@admin, context: csg)
      refute unowned.channels_manageable_by?(@admin, context: csg)
      refute unowned.visible_to?(@foreign)
      refute unowned.channels_manageable_by?(@foreign)
    end
  end

  test "CSG retains feature overrides and gates activation-only school switches" do
    overrides = FeatureSwitches::DEFAULTS.transform_values { |value| !value }
    SchoolSetting.current.update!(school_id: @csg.id, features: overrides)
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    legacy = FeatureSwitches.for_school_id(@csg.id)

    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"
    csg = SchoolContext.resolve(user: @admin, selector: "csg")
    get "/api/v1/feature_settings", headers: auth(@admin, "csg")
    assert_response :ok
    scoped = SchoolContext::Request.set(context: csg) { FeatureSwitches.for_setting(SchoolSetting.for_context(csg)) }
    by_school_id = FeatureSwitches.for_school_id(@csg.id)
    FeatureSwitches::KEYS.each do |key|
      expected = overrides.fetch(key)
      legacy_value = FeatureSwitches::SCHOOL_ONLY.include?(key) ? FeatureSwitches::DEFAULTS.fetch(key) : expected
      assert_equal legacy_value, legacy.fetch(key), key
      assert_equal expected, scoped.fetch(key), key
      assert_equal expected, by_school_id.fetch(key), key
      assert_equal expected, body.fetch("features").fetch(key), key
    end
  end

  test "school admins can read defaults and write only their selected school's settings and audit" do
    singleton = SchoolSetting.current
    singleton.update!(school_id: @csg.id, features: { "class_channels" => false })

    assert_no_difference "SchoolSetting.count" do
      get "/api/v1/feature_settings", headers: auth(@foreign, "actualize")
      assert_response :ok
      assert_equal FeatureSwitches::DEFAULTS, body.fetch("features")
      patch "/api/v1/feature_settings", params: { public_catalog_mode: "invalid" },
        headers: auth(@foreign, "actualize"), as: :json
      assert_response :unprocessable_entity
    end

    assert_difference "SchoolSetting.count", 1 do
      patch "/api/v1/feature_settings", params: { features: { recordings: false }, review_response_time: "within 3 days" },
        headers: auth(@foreign, "actualize"), as: :json
      assert_response :ok
      assert_equal false, body.dig("features", "recordings")
      assert_equal "within 3 days", body.fetch("review_response_time")
    end
    other = SchoolSetting.find_by!(school_id: @actualize.id)
    assert_equal({ "recordings" => false }, other.features)
    assert_equal({ "class_channels" => false }, singleton.reload.features)

    patch "/api/v1/feature_settings", params: { features: { class_channels: true } },
      headers: auth(@admin, "csg"), as: :json
    assert_response :ok
    assert_equal({ "class_channels" => true }, singleton.reload.features)
    assert_equal({ "recordings" => false }, other.reload.features)
    assert_equal true, FeatureSwitches.for_school_id(@csg.id).fetch("recordings")
    assert_equal false, FeatureSwitches.for_school_id(@actualize.id).fetch("recordings")

    [ [ @admin, @csg ], [ @foreign, @actualize ] ].each do |actor, school|
      get "/api/v1/feature_settings/changes", headers: auth(actor, school.slug)
      assert_response :ok
      assert_equal [ actor.id ], body.fetch("changes").map { |change| change.dig("actor", "id") }
      assert_equal [ actor.id ], FeatureSwitchChange.where(school_id: school.id).pluck(:actor_id)
    end

    patch "/api/v1/cohorts/#{legacy_cohort.id}/feature_settings", params: { features: { class_channels: false } },
      headers: auth(@foreign, "actualize"), as: :json
    assert_response :not_found
    get "/api/v1/feature_settings", headers: auth(@admin, "actualize")
    assert_response :forbidden

    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    get "/api/v1/feature_settings/changes", headers: auth(@owner)
    assert_response :ok
    assert_equal [ @admin.id ], body.fetch("changes").map { |change| change.dig("actor", "id") }
  end

  test "pre-existing settings changes stamped by the migration stay visible to activated CSG only" do
    require Rails.root.join("db/migrate/20261130120000_scope_school_settings_to_schools").to_s
    audit = FeatureSwitchChange.create!(actor: @admin, before: { features: { recordings: true } },
      after: { features: { recordings: false } })
    assert_nil audit.school_id

    migration = ScopeSchoolSettingsToSchools.new
    migration.suppress_messages { migration.send(:stamp_csg_ownership) }

    get "/api/v1/feature_settings/changes", headers: auth(@admin, "csg")
    assert_response :ok
    assert_equal [ audit.id ], body.fetch("changes").pluck("id")
    get "/api/v1/feature_settings/changes", headers: auth(@foreign, "actualize")
    assert_response :ok
    assert_empty body.fetch("changes")
  end

  test "activated sessions read their own catalog and inherited review text" do
    SchoolSetting.current.update!(school_id: @csg.id, public_catalog_mode: "hidden", review_response_time: "CSG timing")
    curriculum = Curriculum.create!(name: "Actualize curriculum", school_id: @actualize.id)
    cohort = Cohort.create!(curriculum: curriculum, school_id: @actualize.id, name: "Actualize cohort",
      start_date: Date.current, status: :active)
    cohort.enrollments.create!(user: @admin, school_id: @actualize.id)
    assert_equal SchoolSetting.column_defaults.fetch("review_response_time"), cohort.effective_review_response_time

    patch "/api/v1/feature_settings", headers: auth(@foreign, "actualize"),
      params: { public_catalog_mode: "always", review_response_time: "Actualize timing" }, as: :json
    assert_response :ok
    post "/api/v1/sessions", headers: auth(@admin, "actualize")
    assert_response :ok
    assert_equal "always", body.dig("school", "public_catalog_mode")
    assert_equal "Actualize timing", body.fetch("enrollments").sole.dig("cohort", "review_response_time")
    assert_equal "Actualize timing", cohort.effective_review_response_time

    post "/api/v1/sessions", headers: auth(@admin, "csg")
    assert_response :ok
    assert_equal "hidden", body.dig("school", "public_catalog_mode")
  end

  test "CSG can still read and claim a singleton created without ownership on a fresh install" do
    singleton = SchoolSetting.current
    singleton.update!(features: { "self_paced_peer_space" => true })
    assert_nil singleton.school_id

    get "/api/v1/feature_settings", headers: auth(@admin, "csg")
    assert_response :ok
    assert_equal true, body.dig("features", "self_paced_peer_space")
    assert_nil singleton.reload.school_id

    assert_no_difference "SchoolSetting.count" do
      patch "/api/v1/feature_settings", params: { public_catalog_mode: "always" },
        headers: auth(@admin, "csg"), as: :json
      assert_response :ok
    end
    assert_equal @csg.id, singleton.reload.school_id
    assert_equal({ "self_paced_peer_space" => true }, singleton.features)
  end

  test "settings cache keys include the school and requesting actor" do
    csg = SchoolContext.resolve(user: @admin, selector: "csg")
    peer = SchoolContext.resolve(user: @peer, selector: "csg")
    actualize = SchoolContext.resolve(user: @foreign, selector: "actualize")
    SchoolSetting.current.update!(school_id: @csg.id)
    SchoolSetting.create!(school_id: @actualize.id)

    assert_nil SchoolSetting.for_context(nil)
    SchoolSetting::RequestCache.set(scoped_settings: {}) do
      csg_setting = SchoolSetting.for_context(csg)
      assert_same csg_setting, SchoolSetting.for_context(csg)
      assert_equal @csg.id, csg_setting.school_id
      refute_same csg_setting, SchoolSetting.for_context(peer)
      assert_equal @actualize.id, SchoolSetting.for_context(actualize).school_id
    end
    assert_nil SchoolSetting::RequestCache.scoped_settings
  end

  test "profile and editor preferences remain actor-only and school enrollment output is scoped" do
    Enrollment.create!(user: @admin, cohort: legacy_cohort)
    get "/api/v1/profile", headers: auth(@admin, "actualize")
    assert_response :ok
    assert_empty body["enrollments"]
    assert_equal "student", body.dig("user", "role")

    get "/api/v1/profile", headers: auth(@owner)
    assert_response :ok
    assert_equal @owner.id, body.dig("user", "id")
    assert_empty body["enrollments"]
    assert_nil body.dig("user", "role")

    patch "/api/v1/profile", params: { user_id: @foreign.id, handle: "actor_only" }, headers: auth(@owner, "actualize"), as: :json
    assert_response :ok
    assert_equal "actor_only", @owner.reload.handle
    assert_nil @foreign.reload.handle
    patch "/api/v1/editor_preferences", params: { user_id: @foreign.id, mode: "markdown" },
      headers: auth(@owner, "actualize"), as: :json
    assert_response :ok
    assert_equal "markdown", @owner.reload.editor_mode
    assert_nil @foreign.reload.editor_mode
  end

  test "scoped handoff allows a sole CSG staff context and rejects school role mismatch and ambiguity" do
    with_fake_handoff do
      post "/api/v1/web_handoffs", params: { destination: "/admin/team" }, headers: auth(@admin, "actualize"), as: :json
      assert_response :forbidden
      post "/api/v1/web_handoffs", params: { destination: "/admin/team" }, headers: auth(@admin, "csg"), as: :json
      assert_response :forbidden
      assert_equal "school_handoff_unavailable", body["code"]
      post "/api/v1/web_handoffs", params: { destination: "/admin/team" }, headers: auth(@peer, "csg"), as: :json
      assert_response :ok
      assert_equal "#{FrontendUrlResolver.resolve.delete_suffix('/')}/admin/team", body["url"]
    end
  end

  test "only the platform owner hands off to a worrying-message alert, at any school, and only that exact path" do
    alert = "/hint-helper/alerts/12"
    with_fake_handoff do
      # The owner belongs only to another school: no CSG membership at all.
      @actualize.school_memberships.create!(user: @owner, role: :admin, state: :active)
      post "/api/v1/web_handoffs", params: { destination: alert }, headers: auth(@owner, "actualize"), as: :json
      assert_response :ok
      assert_equal "#{FrontendUrlResolver.resolve.delete_suffix('/')}#{alert}", body["url"]

      # Two schools, so not an unambiguous CSG context: still the owner's.
      @csg.school_memberships.create!(user: @owner, role: :admin, state: :active)
      %w[csg actualize].each do |school|
        post "/api/v1/web_handoffs", params: { destination: alert }, headers: auth(@owner, school), as: :json
        assert_response :ok, school
      end

      [ "#{alert}?school_slug=csg", "#{alert}#top", "/hint-helper/alerts/0", "/hint-helper/alerts", "/hint-helper/conversations/12" ].each do |path|
        post "/api/v1/web_handoffs", params: { destination: path }, headers: auth(@owner, "csg"), as: :json
        assert_response :unprocessable_entity, path
      end

      [ [ @admin, "csg" ], [ @foreign, "actualize" ], [ @peer, "csg" ] ].each do |user, school|
        post "/api/v1/web_handoffs", params: { destination: alert }, headers: auth(user, school), as: :json
        assert_response :forbidden, "#{user.email} at #{school}"
      end
    end
  end

  test "unreviewed authenticated action fails closed during activation" do
    # Every routed controller may be migrated, so un-review one for this check.
    Api::V1::DashboardController.school_access = :unmigrated
    get "/api/v1/dashboard", headers: auth(@admin, "csg")
    assert_response :forbidden
    assert_equal "school_action_unavailable", body["code"]
  ensure
    Api::V1::DashboardController.school_access = :required
  end

  test "flag off keeps legacy response bytes for accounts without memberships and equivalent CSG memberships" do
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    @foreign.update!(handle: "legacy_viewer", editor_mode: "markdown")
    SchoolMembership.delete_all
    legacy_cohort.enrollments.create!(user: @peer)
    travel_to Time.utc(2026, 11, 30, 12) do
      with_fake_handoff do
        baseline_forbidden = legacy_forbidden_responses(auth(@peer))
        baseline = legacy_api_responses(auth(@foreign))
        [ @admin, @peer, @foreign, @owner ].each do |user|
          @csg.school_memberships.create!(user: user, role: user.role, state: :active)
        end
        assert_equal [ @csg.id ], @foreign.school_memberships.active.pluck(:school_id)
        assert_equal baseline, legacy_api_responses(auth(@foreign, "stale-school"))
        assert_equal baseline_forbidden, legacy_forbidden_responses(auth(@peer, "stale-school"))
        @actualize.school_memberships.create!(user: @foreign, role: :student, state: :active)
        @actualize.school_memberships.create!(user: @peer, role: :admin, state: :active)
        assert_equal baseline, legacy_api_responses(auth(@foreign, "stale-school"))
        assert_equal baseline_forbidden, legacy_forbidden_responses(auth(@peer, "stale-school"))
        refute JSON.parse(baseline.first).key?("schools")
        baseline_forbidden.each { |raw| refute JSON.parse(raw).key?("schools") }
      end
    end
  end

  test "legacy authorized updates mirror CSG role and lifecycle only" do
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    csg_membership = @csg.school_memberships.find_by!(user: @peer)
    other_membership = @actualize.school_memberships.create!(user: @peer, role: :admin, state: :paused)
    patch "/api/v1/users/#{@peer.id}", params: { role: "instructor" }, headers: auth(@owner), as: :json
    assert_response :ok
    assert csg_membership.reload.instructor?

    delete "/api/v1/users/#{@peer.id}", headers: auth(@owner)
    assert_response :ok
    assert csg_membership.reload.revoked?
    patch "/api/v1/users/#{@peer.id}/unarchive", headers: auth(@owner)
    assert_response :ok
    assert csg_membership.reload.active?
    assert other_membership.reload.paused?
    assert other_membership.admin?
  end

  test "foreign-only invitations cannot authorize or appear in legacy CSG directories and rosters" do
    email = "actualize-only@example.test"
    post "/api/v1/users", params: { email: email, role: "student" }, headers: auth(@foreign, "actualize"), as: :json
    assert_response :accepted
    invitee = User.find_by!(email: email)
    assert invitee.invite_pending?
    assert_equal [ @actualize.id ], invitee.school_memberships.pluck(:school_id)
    @new_identities["real-clerk-invitee"] = { email: email, email_verified: true }

    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    post "/api/v1/sessions", headers: { "Authorization" => "Bearer real-clerk-invitee" }
    assert_response :forbidden
    assert_equal "account_not_authorized", body["code"]
    assert invitee.reload.invite_pending?
    assert_empty invitee.clerk_identities
    post "/api/v1/sessions", headers: auth(@foreign)
    assert_response :forbidden

    [ nil, { include_archived: true } ].each do |params|
      get "/api/v1/users", headers: auth(@owner), params: params
      assert_response :ok
      ids = body.fetch("users").pluck("id")
      assert_includes ids, @owner.id, "legacy account without membership"
      assert_includes ids, @peer.id, "account with CSG membership"
      refute_includes ids, invitee.id
      refute_includes ids, @foreign.id
    end

    [ "/api/v1/users/#{invitee.id}", "/api/v1/team_members/#{@foreign.id}" ].each do |path|
      get path, headers: auth(@owner)
      assert_response :not_found
    end
    [ invitee, @peer ].each { |user| legacy_cohort.enrollments.create!(user: user) }
    get "/api/v1/cohorts/#{legacy_cohort.id}/enrollments", headers: auth(@owner)
    assert_response :ok
    assert_equal [ @peer.id ], body.fetch("enrollments").pluck("user_id")
  end

  test "activation revocation and demotion still restrict existing CSG accounts after rollback" do
    revoked = account("legacy-revoked", role: :instructor)
    demoted = account("legacy-demoted", role: :admin)
    paused = account("legacy-paused", role: :student)
    { revoked => :instructor, demoted => :admin, paused => :student }.each do |user, role|
      @csg.school_memberships.create!(user: user, role: role, state: :active)
      post "/api/v1/sessions", headers: auth(user, "csg")
      assert_response :ok
    end
    _, agent_token = AgentPostingToken.issue!(user: demoted, name: "Rollback test")
    _, home_base_token = HomeBaseToken.issue!(user: demoted)
    delete "/api/v1/users/#{revoked.id}", headers: auth(@admin, "csg")
    assert_response :ok
    patch "/api/v1/users/#{demoted.id}", headers: auth(@admin, "csg"), params: { role: "student" }, as: :json
    assert_response :ok
    paused.csg_membership.paused!
    ENV["OWNER_ADMIN_EMAILS"] = demoted.email

    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    [ revoked, paused ].each do |user|
      post "/api/v1/sessions", headers: auth(user)
      assert_response :forbidden
      assert_equal "account_not_authorized", body["code"]
    end
    post "/api/v1/sessions", headers: auth(demoted)
    assert_response :ok
    assert_equal [ "student", false, false ], body.fetch("user").values_at("role", "is_staff", "is_admin")
    get "/api/v1/users", headers: auth(demoted)
    assert_response :forbidden
    assert_nil AgentPostingToken.authenticate(agent_token)
    assert_nil HomeBaseToken.authenticate(home_base_token)
    get "/api/v1/cohorts/#{legacy_cohort.id}", headers: auth(demoted)
    assert_response :forbidden
    assert demoted.reload.admin?, "legacy authorization leaves the stored platform role intact"
    assert demoted.csg_membership.reload.student?
    refute revoked.reload.archived?, "activation only revoked the membership"

    get "/api/v1/users", headers: auth(@owner), params: { role: "student" }
    assert_response :ok
    assert_includes body.fetch("users").map { |user| user.values_at("id", "role") }, [ demoted.id, "student" ]
    get "/api/v1/team_members/#{demoted.id}", headers: auth(@owner)
    assert_response :not_found
  end

  [ false, true ].each do |backfilled|
    test "legacy invite acceptance and open signup with CSG backfill #{backfilled ? 'present' : 'absent'}" do
      ENV.delete("ACTIVE_SCHOOL_SLUGS")
      SchoolMembership.delete_all unless backfilled
      invited_email = "legacy-pending@example.test"

      post "/api/v1/users", headers: auth(@owner), params: { email: invited_email, role: "instructor", skip_invite: true }, as: :json
      assert_response(backfilled ? :accepted : :created)
      invitee = User.find_by!(email: invited_email)
      assert invitee.invite_pending?
      if backfilled
        assert_equal [ "instructor", "pending" ], [ invitee.csg_membership.role, invitee.csg_membership.state ]
      else
        assert_equal invitee.id, body.dig("user", "id")
        assert_empty invitee.school_memberships
      end

      post_verified_session("legacy-invited", invited_email)
      assert_response :ok
      assert_equal "instructor", body.dig("user", "role")
      assert_equal "legacy-invited", invitee.reload.clerk_id
      if backfilled
        assert invitee.csg_membership.active?
        invitee.csg_membership.pending!
        post_verified_session("legacy-invited", invited_email)
        assert_response :forbidden
      else
        assert_empty invitee.school_memberships
      end

      ENV["ALLOW_OPEN_SIGNUPS"] = "true"
      signup_email = "legacy-self-signup@example.test"
      post_verified_session("legacy-self-signup", signup_email)
      assert_response :ok
      signup = User.find_by!(email: signup_email)
      if backfilled
        assert_equal [ "student", "active" ], [ signup.csg_membership.role, signup.csg_membership.state ]
      else
        assert_empty signup.school_memberships
      end
    end
  end

  test "legacy add acknowledges foreign-only and unknown emails identically" do
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    headers = auth(@owner)
    params = { role: "student", skip_invite: true }
    assert_difference([ "User.count", "SchoolMembership.count" ], 1) do
      post "/api/v1/users", headers: headers, params: params.merge(email: "new-legacy-invite@example.test"), as: :json
    end
    assert_response :accepted
    unknown_response = response.body.dup

    assert_no_difference([ "User.count", "SchoolMembership.count" ]) do
      post "/api/v1/users", headers: headers, params: params.merge(email: @foreign.email), as: :json
    end
    assert_response :accepted
    assert_equal unknown_response, response.body
    assert_nil @foreign.reload.csg_membership
    assert @foreign.admin?
  end

  test "legacy re-add restores revoked and paused CSG memberships without raising the role" do
    accepted = account("legacy-readd-accepted", role: :admin)
    pending = User.create!(email: "legacy-readd-pending@example.test", clerk_id: "pending_legacy_readd")
    revoked = @csg.school_memberships.create!(user: accepted, role: :student, state: :active)
    paused = @csg.school_memberships.create!(user: pending, role: :student, state: :paused)
    delete "/api/v1/users/#{accepted.id}", headers: auth(@admin, "csg")
    assert_response :ok
    assert revoked.reload.revoked?
    refute accepted.reload.archived?

    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    [ accepted, pending ].each do |user|
      post "/api/v1/users", headers: auth(@owner), params: { email: user.email, role: "student", skip_invite: true }, as: :json
      assert_response :created
      assert_equal user.id, body.dig("user", "id")
      assert_equal "student", body.dig("user", "role")
    end
    assert revoked.reload.active?
    assert revoked.student?
    assert paused.reload.pending?
    post "/api/v1/sessions", headers: auth(accepted)
    assert_response :ok
    assert_equal "student", body.dig("user", "role")
  end

  test "legacy unarchive restores membership access and makes an archived pending invite redeemable" do
    pending = User.create!(email: "legacy-unarchive-pending@example.test", clerk_id: "pending_legacy_unarchive", archived_at: 1.day.ago)
    membership = @csg.school_memberships.create!(user: pending, role: :student, state: :revoked)
    active = account("legacy-unarchive-active", role: :student)
    active_membership = @csg.school_memberships.create!(user: active, role: :student, state: :revoked)
    ENV.delete("ACTIVE_SCHOOL_SLUGS")

    original_dispatch = UserInvitationDispatchService.instance_method(:call)
    UserInvitationDispatchService.define_method(:call) { UserInvitationDispatchService::Result.new(status: "queued", error: nil) }
    patch "/api/v1/users/#{pending.id}/unarchive", headers: auth(@owner)
    assert_response :ok
    assert membership.reload.pending?
    refute pending.reload.archived?
    post_verified_session("legacy-unarchived", pending.email)
    assert_response :ok
    assert membership.reload.active?

    patch "/api/v1/users/#{active.id}/unarchive", headers: auth(@owner)
    assert_response :ok
    assert_equal "User restored", body["message"]
    assert active_membership.reload.active?
  ensure
    UserInvitationDispatchService.define_method(:call, original_dispatch) if original_dispatch
  end

  test "legacy last admin cannot step down until another effective admin exists" do
    demoted = account("legacy-admin-continuity", role: :admin)
    membership = @csg.school_memberships.create!(user: demoted, role: :admin, state: :active)
    patch "/api/v1/users/#{demoted.id}", headers: auth(@admin, "csg"), params: { role: "student" }, as: :json
    assert_response :ok
    assert demoted.reload.admin?
    ENV.delete("ACTIVE_SCHOOL_SLUGS")

    patch "/api/v1/users/#{@owner.id}", headers: auth(@owner), params: { role: "instructor" }, as: :json
    assert_response :unprocessable_entity
    assert_includes body.fetch("errors").join, "last active admin"

    patch "/api/v1/users/#{demoted.id}", headers: auth(@owner), params: { role: "admin" }, as: :json
    assert_response :ok
    assert membership.reload.admin?, "the explicit role write also updates an unchanged platform role"
    assert_equal "admin", body.dig("user", "role")
    patch "/api/v1/users/#{@owner.id}", headers: auth(@owner), params: { role: "instructor" }, as: :json
    assert_response :ok
  end

  test "legacy staff recipients honor an activated demotion and inactive memberships" do
    learner = account("legacy-recipient-learner", role: :student)
    enrollment = legacy_cohort.enrollments.create!(user: learner)
    demoted = account("legacy-recipient-demoted", role: :instructor)
    legacy_cohort.cohort_instructor_assignments.create!(user: demoted)
    demoted.admin!
    @csg.school_memberships.create!(user: demoted, role: :admin, state: :active)
    paused = account("legacy-recipient-paused", role: :admin)
    @csg.school_memberships.create!(user: paused, role: :admin, state: :paused)
    pending = User.create!(email: "legacy-recipient-pending@example.test", clerk_id: "pending_recipient", role: :admin)
    @csg.school_memberships.create!(user: pending, role: :admin, state: :pending)

    patch "/api/v1/users/#{demoted.id}", headers: auth(@admin, "csg"), params: { role: "student" }, as: :json
    assert_response :ok
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    assert demoted.reload.admin?

    community = Workspace.create!(name: "Recipient community", slug: "recipient-community", workspace_type: :community)
    community.workspace_memberships.create!(user: demoted)
    targets = [ legacy_cohort.workspace, community ].map do |workspace|
      workspace.channels.create!(name: "Staff only", visibility: :staff_only).recipients
    end
    targets += %i[staff global].map { |audience| Announcement.new(audience: audience).recipients }
    file = CohortFile.create!(cohort: legacy_cohort, title: "Recipient check", kind: "doc", doc_content: "Test")
    notifications = NotificationDeliveryService.new.cohort_file_to_staff(file, actor: learner, title: "Changed", body: "Test")
    report = ContentReport.create!(reporter: learner, reported_user: demoted, reason: :spam)
    admin_alerts = NotificationDeliveryService.admin_alert(report, push: false)
    candidates = [ @owner, demoted, paused, pending ].map(&:id)
    ids_by_recipient = targets.map { |relation| relation.reorder(nil).pluck(:id) }
    ids_by_recipient += [ notifications.map(&:user_id), admin_alerts.map(&:user_id), StaffContact.eligible_ids(enrollment, candidates) ]
    ids_by_recipient.each do |ids|
      assert_includes ids, @owner.id
      assert_empty ids & candidates.drop(1)
    end
  end

  test "activated staff channels use active school roles for cohort and community recipients" do
    teacher = account("activated-channel-instructor", role: :instructor)
    @csg.school_memberships.create!(user: teacher, role: :instructor, state: :active)

    # Untagged channels fail closed under activation even when a request school context is active.
    untagged_community = Workspace.create!(name: "Untagged community", slug: "untagged-channel-community", workspace_type: :community)
    untagged_channel = untagged_community.channels.create!(name: "Staff only", visibility: :staff_only)
    legacy_channel = legacy_cohort.workspace.channels.create!(name: "Staff only", visibility: :staff_only)

    csg_curriculum = Curriculum.create!(name: "CSG Staff Channel Curriculum", school_id: @csg.id)
    csg_cohort = Cohort.create!(name: "CSG Staff Channel Cohort", start_date: Date.current, status: :active,
      curriculum: csg_curriculum, school_id: @csg.id)
    csg_cohort.cohort_instructor_assignments.create!(user: teacher, school_id: @csg.id)
    cohort_ws = Workspace.create!(name: csg_cohort.name, slug: "csg-staff-cohort-#{csg_cohort.id}",
      workspace_type: :cohort, cohort: csg_cohort, school_id: @csg.id)
    community = Workspace.create!(name: "Activated community", slug: "activated-channel-community",
      workspace_type: :community, school_id: @csg.id)
    [ teacher ].each { |user| community.workspace_memberships.create!(user: user, school_id: @csg.id) }
    channels = [ cohort_ws, community ].map do |workspace|
      workspace.channels.create!(name: "Staff only", visibility: :staff_only, school_id: @csg.id)
    end

    context = SchoolContext.resolve(user: @admin, selector: "csg")
    SchoolContext::Request.set(context: context) do
      [ untagged_channel, legacy_channel ].each { |channel| assert_empty channel.recipients }
      channels.each do |channel|
        assert_equal [ @admin.id, teacher.id ].sort, channel.recipients.reorder(nil).pluck(:id).sort
      end
    end
  end

  private

  def pending_legacy_csg_invite(name, status:)
    account = User.create!(clerk_id: "pending_#{name}", email: "#{name}@example.test", invite_delivery_status: status)
    [ account, @csg.school_memberships.create!(user: account, role: :student, state: :pending) ]
  end

  def assert_school_enrollment_invite(clerk_calls, mail, email)
    message = mail.sole
    assert_equal email, message.fetch(:to)
    assert_equal [ { name: "school_slug", value: "csg" } ], message.fetch(:tags)
    assert_includes message.fetch(:html), "added you as a student"
    clerk_call = clerk_calls.sole
    assert_equal email, clerk_call.fetch(:email)
    redirect = URI.parse(clerk_call.fetch(:redirect_url))
    query = URI.decode_www_form(redirect.query).to_h
    assert_equal "/sign-in", redirect.path
    assert_equal "csg", query.fetch("school")
    assert query.fetch("invite").present?
    membership = User.find_by!(email: email).csg_membership
    assert membership.pending?
    assert membership.current_invitation_sent_at
    assert_equal "not_sent", membership.user.invite_delivery_status
    query.fetch("invite")
  end

  def with_fake_invitation_delivery(on_clerk: nil, on_mail: nil)
    env = { "RESEND_API_KEY" => "re_fake", "RESEND_FROM_EMAIL" => "CSG Learn <noreply@shimizu-technology.com>",
      "PUBLIC_FRONTEND_URL" => "https://learn.example.test" }
    previous = env.keys.index_with { |key| ENV[key] }
    ENV.update(env)
    original_configured = ClerkInvitationService.instance_method(:configured?)
    original_create = ClerkInvitationService.instance_method(:create_invitation)
    original_send = Resend::Emails.method(:send)
    clerk_calls = []
    mail = []
    ClerkInvitationService.define_method(:configured?) { true }
    ClerkInvitationService.define_method(:create_invitation) do |**params|
      on_clerk&.call
      clerk_calls << params
      { success: true, url: "https://clerk.example.test/invite" }
    end
    Resend::Emails.define_singleton_method(:send) do |params, options: {}|
      on_mail&.call(params, options)
      mail << params
      { id: "fake-message" }
    end
    yield clerk_calls, mail
  ensure
    ENV.update(previous)
    ClerkInvitationService.define_method(:configured?, original_configured)
    ClerkInvitationService.define_method(:create_invitation, original_create)
    Resend::Emails.define_singleton_method(:send, original_send)
  end

  def school_token_from_email(mail)
    link = Nokogiri::HTML(mail.fetch(:html)).at_css('a[href*="/school-invitation?"]')["href"]
    URI.decode_www_form(URI.parse(link).query).to_h.fetch("invite")
  end

  def post_verified_session(subject, email)
    @new_identities[subject] = { email: email, email_verified: true }
    post "/api/v1/sessions", headers: { "Authorization" => "Bearer #{subject}" }
  end

  def legacy_cohort
    @legacy_cohort ||= Cohort.create!(name: "Legacy CSG cohort", start_date: Date.current, status: :active,
      curriculum: Curriculum.create!(name: "Legacy CSG curriculum"))
  end

  def account(name, role:, first_name: nil)
    User.create!(email: "#{name}@example.test", clerk_id: name, role: role, first_name: first_name)
  end

  def auth(user, school = nil)
    { "Authorization" => "Bearer #{user.clerk_id}" }.tap { |headers| headers["X-School-Slug"] = school unless school.nil? }
  end

  def verified_payload(token)
    if @new_identities.key?(token)
      return { "sub" => token, "iss" => "https://test.clerk.invalid" }
    end

    user = User.find_by(clerk_id: token)
    return unless user

    { "sub" => token, "email" => user.email, "iss" => "https://test.clerk.invalid" }
  end

  def verified_profile(_issuer, subject)
    return @new_identities[subject] if @new_identities.key?(subject)

    user = User.find_by(clerk_id: subject)
    { email: user.email, email_verified: true, first_name: user.first_name, external_id: nil } if user
  end

  def body = response.parsed_body

  def with_fake_handoff
    original = ClerkWebHandoffService.instance_method(:create)
    ClerkWebHandoffService.define_method(:create) { |user:, redirect_url:| { success: true, url: redirect_url } }
    yield
  ensure
    ClerkWebHandoffService.define_method(:create, original)
  end

  def legacy_api_responses(headers)
    calls = [
      [ :post, "/api/v1/sessions", nil ],
      [ :get, "/api/v1/users", { include_enrollments: true, page: 1 } ],
      [ :get, "/api/v1/users/#{@peer.id}", nil ],
      [ :get, "/api/v1/team_members/#{@foreign.id}", nil ],
      [ :get, "/api/v1/school_identity", nil ],
      [ :patch, "/api/v1/feature_settings", { features: { class_channels: true } } ],
      [ :get, "/api/v1/profile", nil ],
      [ :patch, "/api/v1/profile", { handle: "legacy_viewer" } ],
      [ :patch, "/api/v1/editor_preferences", { mode: "markdown" } ],
      [ :post, "/api/v1/web_handoffs", { destination: "/admin/team" } ],
      [ :get, "/api/v1/cohorts/#{legacy_cohort.id}/enrollments", nil ],
      [ :get, "/api/v1/direct_conversations/available_users", { cohort_id: legacy_cohort.id } ]
    ]
    calls.map do |method, path, params|
      options = method == :get ? {} : { as: :json }
      public_send(method, path, params: params, headers: headers, **options)
      assert_response :ok
      response.body.dup
    end
  end

  def legacy_forbidden_responses(headers)
    [
      [ :get, "/api/v1/users" ],
      [ :get, "/api/v1/school_identity" ]
    ].map do |method, path|
      public_send(method, path, headers: headers)
      assert_response :forbidden
      response.body.dup
    end
  end
end
