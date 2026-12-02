require "test_helper"
require "rake"

class SchoolProvisioningTest < ActiveSupport::TestCase
  INPUTS = {
    "SLUG" => "provision-test", "NAME" => "Provision Test", "SHORT_NAME" => "PT",
    "TIME_ZONE" => "America/Chicago", "SUPPORT_EMAIL" => "support@example.test", "ACCENT_COLOR" => "#0f766e",
    "SITE_URL" => "https://example.test", "LOGO_URL" => "https://example.test/logo.png",
    "POLICY_VERSION" => "v1", "PRIVACY_URL" => "https://example.test/privacy",
    "TERMS_URL" => "https://example.test/terms", "DELETION_URL" => "https://example.test/delete",
    "ADMIN_EMAIL" => "first-admin@example.test"
  }.freeze
  APPLY = { "APPLY" => "1", "CONFIRM" => "provision-provision-test" }.freeze

  setup do
    Rails.application.load_tasks unless Rake::Task.task_defined?("schools:provision")
    @previous_env = ENV.to_h
    (INPUTS.keys + %w[APPLY CONFIRM DRY_RUN UPDATE UPDATE_FIELDS ACTIVE_SCHOOL_SLUGS]).each { |key| ENV.delete(key) }
    ENV.update(INPUTS)
  end

  teardown { ENV.replace(@previous_env) }

  test "dry run is stable and shows the exact planned attributes without writing" do
    assert_no_difference [ -> { School.count }, -> { SchoolCommunityPolicy.count }, -> { SchoolSetting.count }, -> { User.count }, -> { SchoolMembership.count } ] do
      output = invoke("schools:provision")
      assert_equal output, invoke("schools:provision")
      report = JSON.parse(output)
      assert_empty report.fetch("existing")
      assert_equal "dry_run", report.fetch("status")
      assert_equal "https://example.test", report.dig("writes", "school", "values", "site_url")
      assert_equal "v1", report.dig("writes", "policy", "values", "version")
      assert_equal "pending", report.dig("writes", "admin_membership", "values", "state")
      assert_includes report.fetch("admin_follow_up"), "SchoolInvitation"
      ENV.update(APPLY.merge("DRY_RUN" => "1"))
      assert_equal output, invoke("schools:provision")
    end
  end

  test "apply is idempotent and readiness passes with the default settings row" do
    ENV.update(APPLY)
    before = counts
    invoke("schools:provision")
    assert_equal before.map { |count| count + 1 }, counts
    assert_no_difference [ -> { School.count }, -> { SchoolCommunityPolicy.count }, -> { SchoolSetting.count }, -> { User.count }, -> { SchoolMembership.count } ] do
      ENV.update("NAME" => "Ignored", "POLICY_VERSION" => "ignored")
      report = JSON.parse(invoke("schools:provision"))
      assert_empty report.fetch("writes")
      assert_equal "Provision Test", report.dig("existing", "school", "name")
      assert_equal "v1", report.dig("existing", "policy", "version")
      assert_equal "student", report.dig("existing", "admin_account", "role")
    end

    assert_no_difference [ -> { School.count }, -> { SchoolCommunityPolicy.count }, -> { SchoolSetting.count }, -> { User.count }, -> { SchoolMembership.count } ] do
      readiness = JSON.parse(invoke("schools:readiness", INPUTS.fetch("SLUG"))).fetch("readiness")
      %w[brand_fields time_zone policy_version_and_urls admin_membership per_school_settings].each do |item|
        assert_equal "PASS", readiness.dig(item, "status"), item
      end
      assert_equal "pending", readiness.dig("admin_membership", "detail")
      assert_equal "SKIP", readiness.dig("logo_reachable", "status")
      assert_equal(
        { "status" => "INACTIVE", "detail" => "Inactive (expected before activation)" },
        readiness.fetch("activation")
      )
      school_id = School.find_by!(slug: INPUTS.fetch("SLUG")).id
      assert_empty SchoolSetting.find_by!(school_id: school_id).features
      assert_nil ENV["ACTIVE_SCHOOL_SLUGS"]
    end
  end

  test "schools:readiness reports activation state truthfully for inactive, active, and misconfigured flags" do
    ENV.update(APPLY)
    invoke("schools:provision")
    slug = INPUTS.fetch("SLUG")

    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    inactive = JSON.parse(invoke("schools:readiness", slug)).fetch("readiness")
    assert_equal(
      { "status" => "INACTIVE", "detail" => "Inactive (expected before activation)" },
      inactive.fetch("activation")
    )

    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,#{slug}"
    active = JSON.parse(invoke("schools:readiness", slug)).fetch("readiness")
    assert_equal(
      { "status" => "ACTIVE", "detail" => "Active (listed in ACTIVE_SCHOOL_SLUGS)" },
      active.fetch("activation")
    )

    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg #{slug}"
    misconfigured = JSON.parse(invoke("schools:readiness", slug)).fetch("readiness")
    assert_equal "FAIL", misconfigured.dig("activation", "status")
    assert_includes misconfigured.dig("activation", "detail"), "invalid slug(s)"
  end

  test "only allowlisted fields change and an existing membership is preserved" do
    ENV.update(APPLY)
    invoke("schools:provision")
    membership = School.find_by!(slug: INPUTS.fetch("SLUG")).school_memberships.sole
    membership.update!(role: :instructor, state: :paused)

    ENV.update("UPDATE" => "1", "UPDATE_FIELDS" => "NAME,POLICY_VERSION", "NAME" => "New name",
      "POLICY_VERSION" => "v2", "SHORT_NAME" => "Ignored")
    report = JSON.parse(invoke("schools:provision"))
    assert_equal %w[school policy], report.fetch("writes").keys
    assert_equal "New name", membership.school.reload.name
    assert_equal "PT", membership.school.short_name
    assert_equal "v2", SchoolCommunityPolicy.find_by!(school: membership.school).version
    assert_equal [ "instructor", "paused" ], membership.reload.attributes.values_at("role", "state")
  end

  test "a failure inserting the membership rolls back school policy and account" do
    ENV.update(APPLY)
    SchoolMembership.with_connection do |connection|
      connection.add_check_constraint :school_memberships, "role <> 'admin'", name: "provision_test_no_admins", validate: false
    end

    assert_no_difference [ -> { School.count }, -> { SchoolCommunityPolicy.count }, -> { SchoolSetting.count }, -> { User.count }, -> { SchoolMembership.count } ] do
      assert_raises(ActiveRecord::StatementInvalid) { invoke("schools:provision") }
    end
    assert_nil School.find_by(slug: INPUTS.fetch("SLUG"))
    assert_nil User.find_by(email: INPUTS.fetch("ADMIN_EMAIL"))
  end

  test "guards CSG active slugs confirmation and invalid inputs" do
    assert_no_difference [ -> { School.count }, -> { SchoolCommunityPolicy.count }, -> { SchoolSetting.count }, -> { User.count }, -> { SchoolMembership.count } ] do
      assert_refused({ "SLUG" => "csg" }, "CSG is reserved")
      assert_refused({ "SLUG" => "1" }, "CSG is reserved")
      assert_refused({ "ACTIVE_SCHOOL_SLUGS" => "another-school, provision-test" }, "already active")
      assert_refused({ "APPLY" => "1" }, "CONFIRM=provision-provision-test")
      assert_refused({ "TIME_ZONE" => "Central Time (US & Canada)" }, "IANA time zone")
      assert_refused({ "ACCENT_COLOR" => "#ffffff" }, "too light")
      assert_refused({ "SITE_URL" => "http://example.test" }, "absolute HTTPS")
      assert_refused({ "TERMS_URL" => "https://user@example.test" }, "absolute HTTPS")
      assert_refused({ "UPDATE" => "1" }, "UPDATE_FIELDS")
    end
  end

  test "archived accounts and existing accounts without memberships are listed as conflicts in both modes" do
    csg = School.create!(id: School::CSG_ID, slug: School::CSG_SLUG, name: School::CSG_NAME, time_zone: School::CSG_TIME_ZONE)
    legacy = User.create!(email: "legacy-admin@example.test", clerk_id: "legacy_admin")
    assert_empty legacy.school_memberships
    archived = User.create!(email: INPUTS.fetch("ADMIN_EMAIL"), clerk_id: "archived_admin", archived_at: Time.current)
    csg.school_memberships.create!(user: archived, role: :student, state: :revoked)

    [ {}, APPLY ].each do |mode|
      assert_provisioning_conflict(mode, "belongs to an archived account")
      assert_provisioning_conflict(mode.merge("ADMIN_EMAIL" => legacy.email), "without a school membership")
    end
    assert LegacyCsgMembership.authorize(legacy)
  end

  private

  def invoke(name, *args)
    task = Rake::Task[name]
    task.reenable
    output, = capture_io { task.invoke(*args) }
    output
  end

  def assert_refused(env, message)
    original = ENV.to_h
    ENV.update(env)
    task = Rake::Task["schools:provision"]
    task.reenable
    output, = capture_io { assert_raises(SystemExit) { task.invoke } }
    assert_includes JSON.parse(output).fetch("detail"), message
  ensure
    ENV.replace(original)
  end

  def assert_provisioning_conflict(env, message)
    original = ENV.to_h
    ENV.update(env)
    task = Rake::Task["schools:provision"]
    task.reenable
    before = counts
    output, = capture_io { assert_raises(SystemExit) { task.invoke } }
    report = JSON.parse(output)
    assert_equal "refused", report.fetch("status")
    assert_includes report.fetch("conflicts").sole, message
    assert_equal before, counts
  ensure
    ENV.replace(original)
  end

  def counts
    [ School.count, SchoolCommunityPolicy.count, SchoolSetting.count, User.count, SchoolMembership.count ]
  end
end
