require "test_helper"

# W5-AUDIT: the school audit ledger records who changed what in a school, in
# the same transaction as the change, and admins read only their school.
class SchoolAuditEventsTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  ZONE = "America/Chicago".freeze

  setup do
    @env = ENV.to_h.slice("ACTIVE_SCHOOL_SLUGS", "PLATFORM_OWNER_USER_ID", "OWNER_ADMIN_EMAILS")
    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: ZONE)
    @actualize = School.create!(slug: "actualize", name: "Actualize", time_zone: ZONE, accent_color: "#0f766e")
    SchoolCommunityPolicy.create!(school: @actualize, version: "2026-12-01",
      privacy_url: "https://actualize.example.test/privacy", terms_url: "https://actualize.example.test/terms",
      deletion_url: "https://actualize.example.test/account-deletion")
    @admin = account("ledger-admin", role: :admin)
    @foreign_admin = account("ledger-foreign-admin", role: :admin)
    @instructor = account("ledger-instructor", role: :instructor)
    @observer = account("ledger-observer", role: :student)
    @owner = account("ledger-owner", role: :admin)
    @csg.school_memberships.create!(user: @admin, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @instructor, role: :instructor, state: :active)
    @csg.school_memberships.create!(user: @owner, role: :admin, state: :active)
    @actualize.school_memberships.create!(user: @foreign_admin, role: :admin, state: :active)
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s
    @actualize.school_memberships.create!(user: @observer, role: :observer, state: :active)
    SchoolAuditEvent.delete_all
    @original_verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |token| { "sub" => token, "iss" => "https://test.clerk.invalid" } }
  end

  teardown do
    %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID OWNER_ADMIN_EMAILS].each { |key| ENV[key] = @env[key] }
    ClerkAuth.define_singleton_method(:verify, @original_verify)
  end

  test "membership invite, role change, removal, restore and revoke are recorded for the selected school and actor" do
    post "/api/v1/users", params: { email: "new.person@example.test", role: "student" }, headers: auth(@foreign_admin, "actualize"), as: :json
    assert_response :accepted
    membership = @actualize.school_memberships.joins(:user).find_by!(users: { email: "new.person@example.test" })

    added = SchoolAuditEvent.find_by!(action: "membership.added", subject_id: membership.id)
    assert_equal [ @actualize.id, @foreign_admin.id, "user" ], [ added.school_id, added.actor_id, added.actor_kind ]
    assert_equal({ "role" => [ nil, "student" ], "state" => [ nil, "pending" ] }, added.changeset)
    assert_equal({ "user_id" => membership.user_id }, added.details)
    assert added.request_id.present?
    refute_includes added.attributes.to_json, "new.person@example.test"

    delete "/api/v1/users/#{membership.user_id}", headers: auth(@foreign_admin, "actualize")
    assert_response :success
    assert_equal({ "state" => %w[pending revoked] }, latest("invite.revoked").changeset)

    patch "/api/v1/users/#{membership.user_id}/unarchive", headers: auth(@foreign_admin, "actualize")
    assert_response :success
    assert_equal({ "state" => %w[revoked pending] }, latest("membership.restored").changeset)

    membership.update!(state: :active)
    patch "/api/v1/users/#{membership.user_id}", params: { role: "instructor" }, headers: auth(@foreign_admin, "actualize"), as: :json
    assert_response :success
    role_change = latest("membership.role_changed")
    assert_equal [ @actualize.id, @foreign_admin.id ], [ role_change.school_id, role_change.actor_id ]
    assert_equal({ "role" => %w[student instructor] }, role_change.changeset)

    delete "/api/v1/users/#{membership.user_id}", headers: auth(@foreign_admin, "actualize")
    assert_response :success
    assert_equal({ "state" => %w[active revoked] }, latest("membership.removed").changeset)
    assert_equal [ @actualize.id ], SchoolAuditEvent.distinct.pluck(:school_id)
  end

  test "invite redemption is recorded with the invitee as actor" do
    invitee = account("ledger-invitee", role: :student)
    membership = SchoolAuditLedger::Current.set(actor: @foreign_admin) do
      @actualize.school_memberships.create!(user: invitee, role: :student, state: :pending)
    end
    token = SchoolInvitation.issue(membership)

    post "/api/v1/sessions", headers: auth(invitee, "actualize").merge(SchoolInvitation::HEADER => token)
    assert_response :success
    redeemed = latest("invite.redeemed")
    assert_equal [ @actualize.id, invitee.id, membership.id ], [ redeemed.school_id, redeemed.actor_id, redeemed.subject_id ]
    assert_equal({ "state" => %w[pending active] }, redeemed.changeset)
  end

  test "invite delivery records sent then resent under the account's CSG membership" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    learner = account("ledger-learner", role: :student, clerk_id: "pending_#{SecureRandom.uuid}")
    assert @csg.school_memberships.find_by!(user: learner).pending?
    SchoolAuditLedger::Current.set(actor: @admin) do
      UserInvitationDispatchService.new(user: learner, invited_by: @admin).call
      learner.update_columns(invite_delivery_status: "sent", invite_sent_at: 1.hour.ago)
      UserInvitationDispatchService.new(user: learner, invited_by: @admin).call
    end

    events = SchoolAuditEvent.where(action: %w[invite.sent invite.resent]).order(:id)
    assert_equal %w[invite.sent invite.resent], events.pluck(:action)
    assert_equal [ [ @csg.id, @admin.id, "User", learner.id ] ] * 2, events.pluck(:school_id, :actor_id, :subject_type, :subject_id)
  end

  test "platform owner observer invitation, brand, policy and settings changes are recorded" do
    post "/api/v1/schools/#{@actualize.id}/observer_invitations", params: { email: "watcher@example.test" },
      headers: auth(@owner, "csg"), as: :json
    assert_response :accepted
    invited = latest("membership.added")
    assert_equal [ @actualize.id, @owner.id, "platform_owner" ], [ invited.school_id, invited.actor_id, invited.actor_kind ]

    patch "/api/v1/schools/#{@actualize.id}", params: { school: { short_name: "Actu", support_email: "help@actualize.example.test" } },
      headers: auth(@owner, "csg"), as: :json
    assert_response :success
    brand = latest("school.brand_updated")
    assert_equal({ "short_name" => [ nil, "Actu" ], "support_email" => [ nil, SchoolAuditLedger::REDACTED ] }, brand.changeset)
    refute_includes brand.attributes.to_json, "help@actualize.example.test"

    SchoolAuditLedger.as_system("task:test") do
      SchoolCommunityPolicy.find_by!(school: @actualize).update!(version: "2026-12-02")
    end
    policy = latest("school.policy_updated")
    assert_equal [ nil, "system", "task:test" ], [ policy.actor_id, policy.actor_kind, policy.actor_label ]
    assert_equal({ "version" => %w[2026-12-01 2026-12-02] }, policy.changeset)

    patch "/api/v1/feature_settings", params: { features: { recordings: false }, public_catalog_mode: "hidden" },
      headers: auth(@foreign_admin, "actualize"), as: :json
    assert_response :success
    features = latest("feature_switches.updated")
    settings = latest("school.settings_updated")
    assert_equal [ @actualize.id, @foreign_admin.id ], [ features.school_id, features.actor_id ]
    assert_equal [ nil, false ], features.changeset.fetch("features.recordings")
    assert_equal [ "automatic", "hidden" ], settings.changeset.fetch("public_catalog_mode")
    assert_equal features.request_id, settings.request_id
  end

  test "cohort feature overrides are recorded against the cohort's school" do
    cohort = Cohort.create!(name: "Ledger cohort", school_id: @actualize.id,
      curriculum: Curriculum.create!(name: "Ledger curriculum", school_id: @actualize.id), start_date: Date.new(2026, 12, 1))
    SchoolAuditLedger::Current.set(actor: @foreign_admin) do
      cohort.update!(settings: { "features" => { "learner_work_exports" => false } })
      cohort.update!(name: "Renamed cohort")
    end
    events = SchoolAuditEvent.where(action: "feature_switches.cohort_updated")
    assert_equal 1, events.count
    assert_equal [ @actualize.id, "Cohort", cohort.id ], events.first.values_at(:school_id, :subject_type, :subject_id)
    assert_equal({ "features.learner_work_exports" => [ nil, false ] }, events.first.changeset)
  end

  test "a failed ledger write rolls back the change" do
    membership = @csg.school_memberships.find_by!(user: @instructor)
    original = SchoolAuditEvent.method(:insert_all!)
    SchoolAuditEvent.define_singleton_method(:insert_all!) { |*| raise ActiveRecord::StatementInvalid, "ledger unavailable" }
    context = SchoolContext.resolve(user: @admin, selector: "csg")
    assert_raises(ActiveRecord::StatementInvalid) { SchoolDirectory.new(context).update(@instructor.id, role: "student") }
    assert_equal "instructor", membership.reload.role
    assert_raises(ActiveRecord::StatementInvalid) do
      SchoolAuditLedger.batch { @csg.school_memberships.find_by!(user: @owner).update!(role: :student) }
    end
    assert_equal "admin", @csg.school_memberships.find_by!(user: @owner).role
  ensure
    SchoolAuditEvent.define_singleton_method(:insert_all!, original)
  end

  test "bulk membership changes write the ledger in one statement without reads" do
    people = Array.new(20) { |index| account("ledger-bulk-#{index}", role: :student) }
    memberships = people.map { |person| @actualize.school_memberships.create!(user: person, role: :student, state: :active) }
    SchoolAuditEvent.delete_all

    statements = capture_sql do
      SchoolAuditLedger::Current.set(actor: @foreign_admin) do
        SchoolAuditLedger.batch { memberships.each { |membership| membership.update!(state: :revoked) } }
      end
    end
    ledger = statements.grep(/school_audit_events/)
    assert_equal 1, ledger.size, ledger.join("\n")
    assert_match(/\AINSERT INTO "school_audit_events"/, ledger.first)
    assert_equal 20, SchoolAuditEvent.where(action: "membership.removed", school_id: @actualize.id).count

    single = capture_sql do
      SchoolAuditLedger::Current.set(actor: @foreign_admin) { memberships.first.update!(state: :active) }
    end
    assert_equal 1, single.grep(/school_audit_events/).size
  end

  test "legacy bulk enrollment adds exactly one ledger insert per new membership and no other queries" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    cohort = Cohort.create!(name: "Legacy cohort", school_id: @csg.id,
      curriculum: Curriculum.create!(name: "Legacy curriculum", school_id: @csg.id), start_date: Date.new(2026, 12, 1))
    rows = ->(prefix) { Array.new(5) { |index| { email: "#{prefix}-#{index}@example.test" } } }
    # Warm per-cohort defaults so both measured runs do the same work.
    post "/api/v1/cohorts/#{cohort.id}/enrollments/bulk", params: { rows: rows.call("warm") }, headers: auth(@admin), as: :json
    assert_response :success

    without_ledger = count_queries_without_ledger do
      post "/api/v1/cohorts/#{cohort.id}/enrollments/bulk", params: { rows: rows.call("quiet") }, headers: auth(@admin), as: :json
    end
    assert_response :success
    SchoolAuditEvent.delete_all

    statements = capture_sql do
      post "/api/v1/cohorts/#{cohort.id}/enrollments/bulk", params: { rows: rows.call("loud") }, headers: auth(@admin), as: :json
    end
    assert_response :success
    assert_equal 5, statements.grep(/school_audit_events/).size
    assert_equal without_ledger + 5, statements.size
    assert_equal [ [ @csg.id, @admin.id ] ] * 5, SchoolAuditEvent.where(action: "membership.added").pluck(:school_id, :actor_id)
  end

  test "admins read only their selected school's ledger with filters and pagination" do
    record(@csg, "membership.role_changed", @admin)
    record(@csg, "membership.added", @instructor)
    record(@actualize, "membership.added", @foreign_admin)

    get "/api/v1/school_audit_events", headers: auth(@admin, "csg")
    assert_response :success
    assert_equal [ @csg.id ], body.fetch("events").pluck("school_id").uniq
    assert_equal 2, body.dig("meta", "total_count")
    refute body.dig("meta", "all_schools")

    get "/api/v1/school_audit_events", params: { event_action: "membership.added" }, headers: auth(@admin, "csg")
    assert_equal [ [ "membership.added", @instructor.id ] ], body.fetch("events").map { |event| [ event["action"], event.dig("actor", "id") ] }

    get "/api/v1/school_audit_events", params: { actor_id: @admin.id, per_page: 1, page: 1 }, headers: auth(@admin, "csg")
    assert_equal [ "membership.role_changed" ], body.fetch("events").pluck("action")
    assert_equal({ "page" => 1, "per_page" => 1, "total_count" => 1, "total_pages" => 1, "all_schools" => false }, body.fetch("meta"))
    assert_equal @admin.full_name, body.fetch("events").first.dig("actor", "full_name")
    refute_includes response.body, @admin.email

    get "/api/v1/school_audit_events", headers: auth(@foreign_admin, "actualize")
    assert_equal [ @actualize.id ], body.fetch("events").pluck("school_id")

    get "/api/v1/school_audit_events", headers: auth(@foreign_admin, "csg")
    assert_response :forbidden
  end

  test "observers, instructors and non-owner admins asking for all schools are denied" do
    get "/api/v1/school_audit_events", headers: auth(@observer, "actualize")
    assert_response :forbidden
    assert_equal "observer_read_only", body["code"]

    get "/api/v1/school_audit_events", headers: auth(@instructor, "csg")
    assert_response :forbidden

    get "/api/v1/school_audit_events", params: { all_schools: true }, headers: auth(@admin, "csg")
    assert_response :forbidden
  end

  test "the platform owner can read every school's ledger" do
    record(@csg, "membership.added", @admin)
    record(@actualize, "membership.added", @foreign_admin)

    get "/api/v1/school_audit_events", params: { all_schools: true }, headers: auth(@owner, "csg")
    assert_response :success
    assert_equal [ @csg.id, @actualize.id ].sort, body.fetch("events").pluck("school_id").sort
    assert body.dig("meta", "all_schools")

    ENV["PLATFORM_OWNER_USER_ID"] = "#{@owner.id}0"
    get "/api/v1/school_audit_events", params: { all_schools: true }, headers: auth(@owner, "csg")
    assert_response :forbidden
  end

  test "with the flag off, legacy admins read CSG's ledger and changes are filed under CSG" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    record(@actualize, "membership.added", @foreign_admin)

    patch "/api/v1/users/#{@instructor.id}", params: { role: "student" }, headers: auth(@admin), as: :json
    assert_response :success
    change = latest("membership.role_changed")
    assert_equal [ @csg.id, @admin.id, { "role" => %w[instructor student] } ], [ change.school_id, change.actor_id, change.changeset ]

    get "/api/v1/school_audit_events", headers: auth(@admin)
    assert_response :success
    assert_equal [ @csg.id ], body.fetch("events").pluck("school_id").uniq

    get "/api/v1/school_audit_events", headers: auth(@instructor)
    assert_response :forbidden
  end

  private

  def account(name, role:, clerk_id: name)
    user = User.create!(email: "#{name}@example.test", clerk_id: clerk_id, role: role, first_name: name.titleize, last_name: "Ledger")
    user.clerk_identities.find_or_create_by!(issuer: "https://test.clerk.invalid", clerk_user_id: clerk_id) unless clerk_id.start_with?("pending_")
    user
  end

  def record(school, action, actor)
    SchoolAuditLedger::Current.set(actor: actor) do
      SchoolAuditLedger.record!(school_id: school.id, action: action, subject_type: "SchoolMembership", subject_id: 1)
    end
  end

  def latest(action) = SchoolAuditEvent.where(action: action).order(:id).last

  def capture_sql
    statements = []
    callback = ->(*, payload) { statements << payload[:sql] unless %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|ROLLBACK|SAVEPOINT|RELEASE)/) }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
    statements
  end

  def count_queries_without_ledger(&block)
    original = SchoolAuditEvent.method(:insert_all!)
    SchoolAuditEvent.define_singleton_method(:insert_all!) { |*| nil }
    capture_sql(&block).size
  ensure
    SchoolAuditEvent.define_singleton_method(:insert_all!, original)
  end

  def auth(user, school = nil)
    { "Authorization" => "Bearer #{user.clerk_id}" }.tap { |headers| headers["X-School-Slug"] = school unless school.nil? }
  end

  def body = response.parsed_body
end
