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

  test "invite delivery records sent only after the email goes out, then resent" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    learner = account("ledger-learner", role: :student, clerk_id: "pending_#{SecureRandom.uuid}")
    assert @csg.school_memberships.find_by!(user: learner).pending?
    UserInvitationDispatchService.new(user: learner, invited_by: @admin).call
    assert_equal "queued", learner.reload.invite_delivery_status
    assert_empty SchoolAuditEvent.where(action: %w[invite.sent invite.resent])

    with_invite_delivery(false) { SendUserInviteEmailJob.perform_now(learner.id, @admin.id) }
    assert_equal "failed", learner.reload.invite_delivery_status
    assert_empty SchoolAuditEvent.where(action: %w[invite.sent invite.resent])

    with_invite_delivery(true) do
      SendUserInviteEmailJob.perform_now(learner.id, @admin.id)
      SendUserInviteEmailJob.perform_now(learner.id, @admin.id)
    end
    events = SchoolAuditEvent.where(action: %w[invite.sent invite.resent]).order(:id)
    assert_equal %w[invite.sent invite.resent], events.pluck(:action)
    assert_equal [ [ @csg.id, @admin.id, "user", "User", learner.id ] ] * 2,
      events.pluck(:school_id, :actor_id, :actor_kind, :subject_type, :subject_id)

    # An account that predates the membership backfill is filed under CSG.
    legacy = account("ledger-prebackfill", role: :student, clerk_id: "pending_#{SecureRandom.uuid}")
    SchoolMembership.where(user: legacy).delete_all
    with_invite_delivery(true) { SendUserInviteEmailJob.perform_now(legacy.id, @admin.id) }
    assert_equal [ @csg.id, legacy.id ], SchoolAuditEvent.where(action: "invite.sent", subject_id: legacy.id).pick(:school_id, :subject_id)
  end

  test "an accepted resend remains in the ledger after its legacy invite is superseded" do
    learner = account("ledger-superseded", role: :student, clerk_id: "pending_#{SecureRandom.uuid}")
    @csg.school_memberships.create!(user: learner, role: :student, state: :pending)
    learner.update!(invite_delivery_status: "queued", invite_sent_at: 1.day.ago)
    send_count = 0
    supersede = -> {
      send_count += 1
      learner.with_lock { LegacyCsgMembership.supersede_invite!(learner, school_id: @csg.id) }
      true
    }

    with_invite_delivery(supersede) do
      SendUserInviteEmailJob.perform_now(learner.id, @admin.id)
      assert_equal "not_sent", learner.reload.invite_delivery_status
      SendUserInviteEmailJob.perform_now(learner.id, @admin.id)
    end

    assert_equal 1, send_count
    assert_equal "not_sent", learner.reload.invite_delivery_status
    assert_nil learner.invite_sent_at
    assert_equal [ [ "invite.resent", @csg.id, @admin.id ] ],
      SchoolAuditEvent.where(subject_type: "User", subject_id: learner.id, action: %w[invite.sent invite.resent])
        .pluck(:action, :school_id, :actor_id)
  end

  test "only verified acceptance counts as redemption, with the invitee as actor" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    learner = account("ledger-accepting", role: :student, clerk_id: "pending_#{SecureRandom.uuid}")
    membership = @csg.school_memberships.find_by!(user: learner)
    original_fetch = ClerkUserProfileService.instance_method(:fetch)
    ClerkUserProfileService.define_method(:fetch) do |issuer:, clerk_user_id:|
      { email: learner.email, email_verified: true, first_name: "Accepting", external_id: nil }
    end
    begin
      post "/api/v1/sessions", headers: auth(User.new(clerk_id: "ledger-accepting-real"))
    ensure
      ClerkUserProfileService.define_method(:fetch, original_fetch)
    end
    assert_response :success
    assert_equal "ledger-accepting-real", learner.reload.clerk_id
    redeemed = latest("invite.redeemed")
    assert_equal [ @csg.id, learner.id, membership.id ], [ redeemed.school_id, redeemed.actor_id, redeemed.subject_id ]

    repaired = account("ledger-repaired", role: :student, clerk_id: "pending_#{SecureRandom.uuid}")
    repaired_membership = @csg.school_memberships.find_by!(user: repaired)
    repaired.update!(clerk_id: "ledger-repaired-real")
    assert repaired_membership.reload.active?
    assert_nil SchoolAuditEvent.find_by(action: "invite.redeemed", subject_id: repaired_membership.id)

    seeded = account("ledger-seeded", role: :student, clerk_id: "pending_#{SecureRandom.uuid}")
    seeded_membership = @csg.school_memberships.find_by!(user: seeded)
    SchoolAuditLedger.as_system("seed:test") { seeded_membership.update!(state: :active) }
    assert_nil SchoolAuditEvent.find_by(action: "invite.redeemed", subject_id: seeded_membership.id)
    assert_equal({ "state" => %w[pending active] },
      SchoolAuditEvent.find_by!(action: "membership.state_changed", subject_id: seeded_membership.id).changeset)
  end

  test "a legacy account that predates the membership backfill records its verified redemption" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    learner = account("ledger-prebackfill-accept", role: :student, clerk_id: "pending_#{SecureRandom.uuid}")
    SchoolMembership.where(user: learner).delete_all
    original_fetch = ClerkUserProfileService.instance_method(:fetch)
    ClerkUserProfileService.define_method(:fetch) do |issuer:, clerk_user_id:|
      { email: learner.email, email_verified: true, first_name: "Accepting", external_id: nil }
    end
    begin
      post "/api/v1/sessions", headers: auth(User.new(clerk_id: "ledger-prebackfill-real"))
    ensure
      ClerkUserProfileService.define_method(:fetch, original_fetch)
    end
    assert_response :success
    redeemed = SchoolAuditEvent.where(action: "invite.redeemed").to_a
    assert_equal [ [ @csg.id, learner.id, "User", learner.id ] ], redeemed.map { |row| [ row.school_id, row.actor_id, row.subject_type, row.subject_id ] }
  end

  test "platform owner observer invitation, brand, policy and settings changes are recorded" do
    post "/api/v1/schools/#{@actualize.id}/observer_invitations", params: { email: "watcher@example.test" },
      headers: auth(@owner, "csg"), as: :json
    assert_response :accepted
    invited = latest("membership.added")
    assert_equal [ @actualize.id, @owner.id, "platform_owner" ], [ invited.school_id, invited.actor_id, invited.actor_kind ]

    signed_logo = "https://cdn.example.test/logo.png?X-Amz-Signature=secret-signature"
    patch "/api/v1/schools/#{@actualize.id}", params: { school: { short_name: "Actu", support_email: "help@actualize.example.test", logo_url: signed_logo } },
      headers: auth(@owner, "csg"), as: :json
    assert_response :success
    brand = latest("school.brand_updated")
    assert_equal({ "short_name" => [ nil, "Actu" ], "support_email" => [ nil, SchoolAuditLedger::REDACTED ],
      "logo_url" => [ nil, SchoolAuditLedger::REDACTED ] }, brand.changeset)
    patch "/api/v1/schools/#{@actualize.id}", params: { school: { logo_url: "https://cdn.example.test/new.png" } }, headers: auth(@owner, "csg"), as: :json
    assert_response :success
    assert_equal({ "logo_url" => [ SchoolAuditLedger::REDACTED, SchoolAuditLedger::REDACTED ] }, latest("school.brand_updated").changeset)
    refute_includes SchoolAuditEvent.all.to_a.to_json, "help@actualize.example.test"
    refute_includes SchoolAuditEvent.all.to_a.to_json, "secret-signature"

    SchoolAuditLedger.as_system("task:test") do
      SchoolCommunityPolicy.find_by!(school: @actualize).update!(version: "2026-12-02")
    end
    policy = latest("school.policy_updated")
    assert_equal [ nil, "system", "task:test" ], [ policy.actor_id, policy.actor_kind, policy.actor_label ]
    assert_equal({ "version" => %w[2026-12-01 2026-12-02] }, policy.changeset)
    SchoolCommunityPolicy.find_by!(school: @actualize).update!(terms_url: "https://actualize.example.test/terms?token=secret-token")
    assert_equal({ "terms_url" => [ SchoolAuditLedger::REDACTED, SchoolAuditLedger::REDACTED ] }, latest("school.policy_updated").changeset)
    refute_includes SchoolAuditEvent.all.to_a.to_json, "secret-token"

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

  test "feature maps keep only known switches with boolean or integer values" do
    setting = SchoolSetting.create!(school_id: @actualize.id, features: { "recordings" => true, "legacy_note" => "contact me@example.test" })
    setting.update!(features: { "recordings" => "on", "office_hours" => false, "learner_work_export_window_days" => 7 })
    changes = latest("feature_switches.updated").changeset
    assert_equal({ "features.learner_work_export_window_days" => [ nil, 7 ], "features.office_hours" => [ nil, false ],
      "features.other" => [ SchoolAuditLedger::REDACTED ] * 2, "features.recordings" => [ true, SchoolAuditLedger::REDACTED ] }, changes)
    refute_includes changes.to_json, "me@example.test"
  end

  test "flag-off settings changes on the unowned CSG row are filed under CSG" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    SchoolSetting.where(id: 1).delete_all
    setting = SchoolSetting.create!(id: 1, school_id: nil)
    patch "/api/v1/feature_settings", params: { features: { recordings: false }, public_catalog_mode: "hidden" }, headers: auth(@admin), as: :json
    assert_response :success
    assert_nil setting.reload.school_id
    assert_equal [ [ @csg.id, @admin.id ] ] * 2,
      SchoolAuditEvent.where(action: %w[feature_switches.updated school.settings_updated]).pluck(:school_id, :actor_id)
    setting.update!(review_sla_holidays: [ Date.new(2026, 12, 25) ])
    assert_equal({ "review_sla_holidays" => [ [], [ "2026-12-25" ] ] }, latest("school.settings_updated").changeset)
  end

  test "cohort feature overrides are recorded against the cohort's school" do
    cohort = Cohort.create!(name: "Ledger cohort", school_id: @actualize.id,
      curriculum: Curriculum.create!(name: "Ledger curriculum", school_id: @actualize.id), start_date: Date.new(2026, 12, 1))
    SchoolAuditLedger::Current.set(actor: @foreign_admin) do
      cohort.update!(settings: { "features" => { "recordings" => false } })
      cohort.update!(name: "Renamed cohort")
      cohort.update!(review_response_time: "within a day")
    end
    assert_equal({ "review_response_time" => [ nil, "within a day" ] }, latest("cohort.settings_updated").changeset)
    events = SchoolAuditEvent.where(action: "feature_switches.cohort_updated")
    assert_equal 1, events.count
    assert_equal [ @actualize.id, "Cohort", cohort.id ], events.first.values_at(:school_id, :subject_type, :subject_id)
    assert_equal({ "features.recordings" => [ nil, false ] }, events.first.changeset)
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

  test "rows from a rolled-back savepoint inside a batch are not written" do
    kept = @csg.school_memberships.find_by!(user: @instructor)
    dropped = @csg.school_memberships.find_by!(user: @owner)
    SchoolAuditLedger::Current.set(actor: @admin) do
      SchoolAuditLedger.batch do
        kept.update!(role: :student)
        ApplicationRecord.transaction(requires_new: true) do
          dropped.update!(role: :instructor)
          raise ActiveRecord::Rollback
        end
      end
    end
    assert_equal [ kept.id ], SchoolAuditEvent.where(action: "membership.role_changed").pluck(:subject_id)
    assert_equal "admin", dropped.reload.role
  end

  test "a rollback swallowed inside a batch never commits a change without its row" do
    membership = @csg.school_memberships.find_by!(user: @instructor)
    ApplicationRecord.transaction do
      SchoolAuditLedger.batch do
        membership.update!(role: :student)
        raise ActiveRecord::Rollback
      end
    end
    assert_equal "instructor", membership.reload.role
    assert_empty SchoolAuditEvent.where(action: "membership.role_changed")

    SchoolAuditLedger.batch do
      ApplicationRecord.transaction(requires_new: true) do
        ApplicationRecord.transaction(requires_new: true) { membership.update!(role: :student) }
        raise ActiveRecord::Rollback
      end
    end
    assert_equal "instructor", membership.reload.role
    assert_empty SchoolAuditEvent.where(action: "membership.role_changed")
  end

  test "school directory writes lock the school without blocking foreign-key inserts, then the membership" do
    context = SchoolContext.resolve(user: @admin, selector: "csg")
    statements = capture_sql { SchoolDirectory.new(context).update(@instructor.id, role: "student") }
    school_locks = statements.grep(/FROM "schools".*FOR/)
    assert_equal 1, school_locks.size, statements.join("\n")
    assert_match(/FOR NO KEY UPDATE/, school_locks.first)
    membership_lock = statements.index { |sql| sql.match?(/FROM "school_memberships".*FOR UPDATE/) }
    assert membership_lock, statements.join("\n")
    assert_operator statements.index(school_locks.first), :<, membership_lock
  end

  test "cohort overrides set at creation are recorded, and unchanged settings cost no queries" do
    cohort = SchoolAuditLedger::Current.set(actor: @foreign_admin) do
      Cohort.create!(name: "Created with overrides", school_id: @actualize.id, review_response_time: "within a day",
        settings: { "features" => { "recordings" => false } },
        curriculum: Curriculum.create!(name: "Override curriculum", school_id: @actualize.id), start_date: Date.new(2026, 12, 1))
    end
    assert_equal [ [ "cohort.settings_updated", { "review_response_time" => [ nil, "within a day" ] } ],
      [ "feature_switches.cohort_updated", { "features.recordings" => [ nil, false ] } ] ],
      SchoolAuditEvent.where(subject_type: "Cohort", subject_id: cohort.id).order(:action).pluck(:action, :changeset)

    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    setting = SchoolSetting.where(id: 1).first || SchoolSetting.create!(id: 1, school_id: nil)
    statements = capture_sql { setting.update!(updated_at: 1.minute.from_now) }
    assert_empty statements.grep(/"schools"/), statements.join("\n")
  end

  test "actor names come from first and last names, only for current members" do
    blank = account("blank-name-person", role: :student)
    blank.update_columns(first_name: nil, last_name: "")
    former = account("ledger-former", role: :student)
    archived = account("ledger-archived", role: :student)
    [ blank, former, archived ].each { |user| @csg.school_memberships.create!(user: user, role: :student, state: :active) }
    @csg.school_memberships.find_by!(user: former).update_columns(state: "revoked")
    archived.update_columns(archived_at: Time.current)
    [ blank, former, archived ].each { |user| record(@csg, "membership.added", user) }
    record(@actualize, "membership.added", @owner)

    get "/api/v1/school_audit_events", headers: auth(@admin, "csg")
    assert_response :success
    names = body.fetch("events").to_h { |event| [ event.dig("actor", "id"), event.dig("actor", "full_name") ] }
    assert_equal "Unnamed member", names.fetch(blank.id)
    assert_equal "Former member", names.fetch(former.id)
    assert_equal "Former member", names.fetch(archived.id)
    refute_includes response.body, "blank-name-person"
    refute_includes response.body, "Ledger Former"

    get "/api/v1/school_audit_events", headers: auth(@foreign_admin, "actualize")
    owner_event = body.fetch("events").find { |event| event.dig("actor", "id") == @owner.id }
    assert_equal "Platform owner", owner_event.dig("actor", "full_name")

    get "/api/v1/school_audit_events", params: { all_schools: true }, headers: auth(@owner, "csg")
    names = body.fetch("events").to_h { |event| [ event.dig("actor", "id"), event.dig("actor", "full_name") ] }
    assert_equal "Ledger Owner Ledger", names.fetch(@owner.id)
    assert_equal "Former member", names.fetch(archived.id)
  end

  test "flag-off legacy cohorts without a school are filed under CSG" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    cohort = Cohort.create!(name: "Unowned cohort", curriculum: Curriculum.create!(name: "Unowned curriculum"),
      start_date: Date.new(2026, 12, 1))
    cohort.update_columns(school_id: nil) if cohort[:school_id]
    patch "/api/v1/cohorts/#{cohort.id}/feature_settings", params: { features: { recordings: false }, review_response_time: "within a day" },
      headers: auth(@admin), as: :json
    assert_response :success
    assert_equal [ [ "cohort.settings_updated", @csg.id ], [ "feature_switches.cohort_updated", @csg.id ] ],
      SchoolAuditEvent.where(subject_type: "Cohort", subject_id: cohort.id).order(:action).pluck(:action, :school_id)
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
    ObserverAcknowledgement.create!(school: @actualize, user: @observer, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)
    get "/api/v1/school_audit_events", headers: auth(@observer, "actualize")
    assert_response :forbidden
    assert_equal "observer_read_only", body["code"]

    get "/api/v1/school_audit_events", headers: auth(@instructor, "csg")
    assert_response :forbidden

    get "/api/v1/school_audit_events", params: { all_schools: true }, headers: auth(@admin, "csg")
    assert_response :forbidden
  end

  test "actor and request id never carry over between requests" do
    patch "/api/v1/users/#{@instructor.id}", params: { role: "student" }, headers: auth(@admin, "csg"), as: :json
    assert_response :success
    patch "/api/v1/users/#{@foreign_admin.id}", params: { role: "instructor" }, headers: auth(@owner, "actualize"), as: :json
    assert_response :forbidden
    patch "/api/v1/users/#{@instructor.id}", params: { role: "instructor" }, headers: auth(@owner, "csg"), as: :json
    assert_response :success
    @csg.school_memberships.find_by!(user: @instructor).update!(role: :student)

    rows = SchoolAuditEvent.where(action: "membership.role_changed").order(:id).pluck(:actor_id, :actor_kind, :request_id)
    assert_equal [ @admin.id, "user" ], rows[0].first(2)
    assert_equal [ @owner.id, "platform_owner" ], rows[1].first(2)
    assert_equal [ nil, "system", nil ], rows[2]
    refute_equal rows[0].last, rows[1].last
  end

  test "malformed paging and filter values are ignored rather than raising" do
    get "/api/v1/school_audit_events", params: { page: [ "1" ], per_page: { "x" => "1" }, actor_id: [ "2" ], page_size: "9" }, headers: auth(@admin, "csg")
    assert_response :success
    record(@csg, "membership.added", @admin)
    get "/api/v1/school_audit_events", params: { actor_id: "#{@admin.id}abc" }, headers: auth(@admin, "csg")
    assert_response :success
    assert_empty body.fetch("events")
    get "/api/v1/school_audit_events", params: { page: "999999999999" }, headers: auth(@admin, "csg")
    assert_response :success
    assert_equal Api::V1::SchoolAuditEventsController::MAX_PAGE, body.dig("meta", "page")
  end

  test "the platform owner without a membership in the selected school is refused by the school boundary" do
    @csg.school_memberships.find_by!(user: @owner).update!(state: :revoked)
    get "/api/v1/school_audit_events", params: { all_schools: true }, headers: auth(@owner, "csg")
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

  def with_invite_delivery(success)
    singleton = UserInviteEmailService.singleton_class
    original = UserInviteEmailService.method(:send_invite)
    configured = UserInviteEmailService.method(:configured?)
    singleton.define_method(:send_invite) { |**| success.respond_to?(:call) ? success.call : success }
    singleton.define_method(:configured?) { false }
    yield
  ensure
    singleton.define_method(:send_invite, original)
    singleton.define_method(:configured?, configured)
  end

  def auth(user, school = nil)
    { "Authorization" => "Bearer #{user.clerk_id}" }.tap { |headers| headers["X-School-Slug"] = school unless school.nil? }
  end

  def body = response.parsed_body
end
