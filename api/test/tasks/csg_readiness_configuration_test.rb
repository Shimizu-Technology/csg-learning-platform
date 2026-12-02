require "test_helper"
require "rake"

class CsgReadinessConfigurationTest < ActiveSupport::TestCase
  FLAGS = %w[APPLY DRY_RUN OVERWRITE ROLLBACK CONFIRM ACTIVE_SCHOOL_SLUGS].freeze

  setup do
    Rails.application.load_tasks unless Rake::Task.task_defined?("schools:configure_csg_readiness")
    @previous_env = ENV.to_h
    FLAGS.each { |key| ENV.delete(key) }
    CsgSchoolBootstrap.new(apply: true).run
    @csg = School.find(School::CSG_ID)
    @admin = User.create!(clerk_id: "csg_readiness_admin", email: "csg-readiness-admin@example.test", role: :admin)
    @csg.school_memberships.create!(user: @admin, role: :admin, state: :active)
    SchoolSetting.create_or_find_by!(id: 1) { |setting| setting.school_id = @csg.id }
    SchoolSetting.where(id: 1, school_id: nil).update_all(school_id: @csg.id)
  end

  teardown do
    ENV.replace(@previous_env)
  end

  test "dry run writes nothing and prints planned before and after per field" do
    expected_short_name = SchoolBrand.current.short_name.strip
    expected_support_email = SchoolBrand.current.support_email.strip
    expected_site_url = SchoolBrand.current.site_url.strip

    assert_no_difference [ -> { SchoolCommunityPolicy.count }, -> { SchoolAuditEvent.count } ] do
      report = JSON.parse(invoke_task)
      assert_equal "dry_run", report.fetch("mode")
      assert_equal "would_apply", report.fetch("status")
      assert_equal School::CSG_ID, report.fetch("school_id")
      assert_equal School::CSG_SLUG, report.fetch("slug")

      assert_nil report.dig("before", "school", "short_name")
      assert_nil report.dig("before", "school", "accent_color")
      assert_nil report.dig("before", "school", "support_email")
      assert_nil report.dig("before", "school", "site_url")
      assert_nil report.dig("before", "school", "logo_url")
      assert_nil report.dig("before", "policy")

      assert_equal expected_short_name, report.dig("after", "school", "short_name")
      assert_equal "#9c292b", report.dig("after", "school", "accent_color")
      assert_equal expected_support_email, report.dig("after", "school", "support_email")
      assert_equal expected_site_url, report.dig("after", "school", "site_url")
      assert_nil report.dig("after", "school", "logo_url")

      assert_equal CommunityPolicy::VERSION, report.dig("after", "policy", "version")
      assert_equal CommunityPolicy::PRIVACY_URL, report.dig("after", "policy", "privacy_url")
      assert_equal CommunityPolicy::TERMS_URL, report.dig("after", "policy", "terms_url")
      assert_equal CommunityPolicy::DELETION_URL, report.dig("after", "policy", "deletion_url")

      assert_equal({ "before" => nil, "after" => expected_short_name }, report.dig("changes", "school", "short_name"))
      assert_equal({ "before" => nil, "after" => "#9c292b" }, report.dig("changes", "school", "accent_color"))
      assert_equal({ "before" => nil, "after" => expected_support_email }, report.dig("changes", "school", "support_email"))
      assert_equal({ "before" => nil, "after" => expected_site_url }, report.dig("changes", "school", "site_url"))
      assert_equal "create", report.dig("changes", "policy", "action")
      assert_equal "PASS", report.dig("readiness", "brand_fields", "status")
      assert_equal "PASS", report.dig("readiness", "policy_version_and_urls", "status")

      # DRY_RUN=1 wins over APPLY=1 even with a valid CONFIRM.
      ENV.update("APPLY" => "1", "DRY_RUN" => "1", "CONFIRM" => CsgReadinessConfiguration::APPLY_CONFIRMATION)
      second = JSON.parse(invoke_task)
      assert_equal "dry_run", second.fetch("mode")
      assert_equal "would_apply", second.fetch("status")
    end

    @csg.reload
    assert_nil @csg.short_name
    assert_nil @csg.accent_color
    assert_nil @csg.support_email
    assert_nil @csg.site_url
    assert_nil @csg.logo_url
    assert_nil SchoolCommunityPolicy.find_by(school_id: @csg.id)
  end

  test "APPLY=1 without explicit DRY_RUN=0 stays a dry-run preview and writes nothing" do
    assert_no_difference [ -> { SchoolCommunityPolicy.count }, -> { SchoolAuditEvent.count } ] do
      ENV.delete("DRY_RUN")
      ENV.update("APPLY" => "1", "CONFIRM" => CsgReadinessConfiguration::APPLY_CONFIRMATION)
      unset_report = JSON.parse(invoke_task)
      assert_equal "dry_run", unset_report.fetch("mode")
      assert_equal "would_apply", unset_report.fetch("status")

      ENV.update("APPLY" => "1", "DRY_RUN" => "", "CONFIRM" => CsgReadinessConfiguration::APPLY_CONFIRMATION)
      empty_report = JSON.parse(invoke_task)
      assert_equal "dry_run", empty_report.fetch("mode")
      assert_equal "would_apply", empty_report.fetch("status")
    end

    @csg.reload
    assert_nil @csg.short_name
    assert_nil @csg.accent_color
    assert_nil @csg.support_email
    assert_nil @csg.site_url
    assert_nil SchoolCommunityPolicy.find_by(school_id: @csg.id)
  end

  test "normalizes padded SCHOOL_SHORT_NAME and SUPPORT_EMAIL across dry run, apply, idempotency, and rollback" do
    raw_short_name = "  Code School  "
    raw_support_email = "  #{SchoolBrand.current.support_email.strip}  "

    with_brand_env("SCHOOL_SHORT_NAME" => raw_short_name, "SUPPORT_EMAIL" => raw_support_email) do
      preview = JSON.parse(invoke_task)
      assert_equal "dry_run", preview.fetch("mode")
      assert_equal "Code School", preview.dig("after", "school", "short_name")
      assert_equal raw_support_email.strip, preview.dig("after", "school", "support_email")

      ENV.update("APPLY" => "1", "DRY_RUN" => "0", "CONFIRM" => CsgReadinessConfiguration::APPLY_CONFIRMATION)
      applied = JSON.parse(invoke_task)
      assert_equal "applied", applied.fetch("status")
      assert_equal "Code School", @csg.reload.short_name
      assert_equal raw_support_email.strip, @csg.support_email

      assert_no_difference [ -> { SchoolCommunityPolicy.count }, -> { SchoolAuditEvent.count } ] do
        repeat = JSON.parse(invoke_task)
        assert_equal "already_configured", repeat.fetch("status")
      end

      ENV.delete("APPLY")
      ENV.delete("DRY_RUN")
      ENV.update("ROLLBACK" => "1", "CONFIRM" => CsgReadinessConfiguration::ROLLBACK_CONFIRMATION)
      rolled = JSON.parse(invoke_task)
      assert_equal "rolled_back", rolled.fetch("status")
      assert_nil @csg.reload.short_name
      assert_nil @csg.support_email
    end
  end

  test "apply makes SchoolReadiness pass brand_fields and policy_version_and_urls and writes system audit rows" do
    before_readiness = SchoolProvisioning.readiness(School::CSG_SLUG)
    assert_equal "FAIL", before_readiness.dig(:brand_fields, :status)
    assert_equal "FAIL", before_readiness.dig(:policy_version_and_urls, :status)

    set_statements = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      sql = payload[:sql].to_s
      set_statements << sql if sql.match?(/\ASET\s+/i)
    end

    ENV.update("APPLY" => "1", "DRY_RUN" => "0", "CONFIRM" => CsgReadinessConfiguration::APPLY_CONFIRMATION)
    report = begin
      JSON.parse(invoke_task)
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    assert_equal "apply", report.fetch("mode")
    assert_equal "applied", report.fetch("status")
    assert_equal "PASS", report.dig("readiness", "brand_fields", "status")
    assert_equal "PASS", report.dig("readiness", "policy_version_and_urls", "status")

    # Transaction uses SET LOCAL timeouts only (safe for transaction-mode PgBouncer).
    assert_equal 2, set_statements.size
    assert set_statements.all? { |sql| sql.start_with?("SET LOCAL ") }, "Expected only SET LOCAL statements, got: #{set_statements.inspect}"
    assert set_statements.any? { |sql| sql.include?("lock_timeout") }
    assert set_statements.any? { |sql| sql.include?("statement_timeout") }

    @csg.reload
    assert_equal SchoolBrand.current.short_name.strip, @csg.short_name
    assert_equal "#9c292b", @csg.accent_color
    assert_equal SchoolBrand.current.support_email.strip, @csg.support_email
    assert_equal SchoolBrand.current.site_url.strip, @csg.site_url
    assert_nil @csg.logo_url

    policy = SchoolCommunityPolicy.find_by!(school_id: @csg.id)
    assert_equal CommunityPolicy::VERSION, policy.version
    assert_equal CommunityPolicy::PRIVACY_URL, policy.privacy_url
    assert_equal CommunityPolicy::TERMS_URL, policy.terms_url
    assert_equal CommunityPolicy::DELETION_URL, policy.deletion_url

    readiness = JSON.parse(invoke_task("schools:readiness", School::CSG_SLUG)).fetch("readiness")
    assert_equal "PASS", readiness.dig("brand_fields", "status")
    assert_equal "PASS", readiness.dig("policy_version_and_urls", "status")
    assert_equal "SKIP", readiness.dig("logo_reachable", "status")
    assert_equal(
      { "status" => "INACTIVE", "detail" => "Inactive (expected before activation)" },
      readiness.fetch("activation")
    )
    assert_equal readiness, report.fetch("readiness")

    brand_audit = SchoolAuditEvent.where(school_id: @csg.id, action: "school.brand_updated").order(:id).last
    policy_audit = SchoolAuditEvent.where(school_id: @csg.id, action: "school.policy_updated").order(:id).last
    assert_not_nil brand_audit
    assert_not_nil policy_audit
    [ brand_audit, policy_audit ].each do |event|
      assert_equal "system", event.actor_kind
      assert_nil event.actor_id
      assert_equal CsgReadinessConfiguration::APPLY_AUDIT_LABEL, event.actor_label
    end
    assert_equal [ nil, SchoolBrand.current.short_name.strip ], brand_audit.changeset.fetch("short_name")
    assert_equal [ nil, "#9c292b" ], brand_audit.changeset.fetch("accent_color")
    assert_equal [ nil, SchoolAuditLedger::REDACTED ], brand_audit.changeset.fetch("support_email")
    assert_equal [ nil, CommunityPolicy::VERSION ], policy_audit.changeset.fetch("version")
  end

  test "schools:configure_csg_readiness and schools:readiness[csg] report consistent activation state with flag off and flag on" do
    # Flag off: both tasks report INACTIVE.
    dry_run_off = JSON.parse(invoke_task)
    assert_equal(
      { "status" => "INACTIVE", "detail" => "Inactive (expected before activation)" },
      dry_run_off.dig("readiness", "activation")
    )

    # Flag on (ACTIVE_SCHOOL_SLUGS=csg, matching production): both tasks report ACTIVE, not FAIL.
    ENV["ACTIVE_SCHOOL_SLUGS"] = School::CSG_SLUG
    dry_run_on = JSON.parse(invoke_task)
    assert_equal(
      { "status" => "ACTIVE", "detail" => "Active (listed in ACTIVE_SCHOOL_SLUGS)" },
      dry_run_on.dig("readiness", "activation")
    )

    ENV.update("APPLY" => "1", "DRY_RUN" => "0", "CONFIRM" => CsgReadinessConfiguration::APPLY_CONFIRMATION)
    applied_on = JSON.parse(invoke_task)
    assert_equal "applied", applied_on.fetch("status")
    assert_equal(
      { "status" => "ACTIVE", "detail" => "Active (listed in ACTIVE_SCHOOL_SLUGS)" },
      applied_on.dig("readiness", "activation")
    )

    readiness_on = JSON.parse(invoke_task("schools:readiness", School::CSG_SLUG)).fetch("readiness")
    assert_equal applied_on.fetch("readiness"), readiness_on
    assert_equal(
      { "status" => "ACTIVE", "detail" => "Active (listed in ACTIVE_SCHOOL_SLUGS)" },
      readiness_on.fetch("activation")
    )

    # Flag off again after apply: both tasks agree on INACTIVE and keep all other checks identical.
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    repeat_off = JSON.parse(invoke_task)
    readiness_off = JSON.parse(invoke_task("schools:readiness", School::CSG_SLUG)).fetch("readiness")
    assert_equal repeat_off.fetch("readiness"), readiness_off
    assert_equal(
      { "status" => "INACTIVE", "detail" => "Inactive (expected before activation)" },
      readiness_off.fetch("activation")
    )
    assert_equal readiness_on.except("activation"), readiness_off.except("activation")
  end

  test "apply is idempotent and reports already configured with no extra writes" do
    ENV.update("APPLY" => "1", "DRY_RUN" => "0", "CONFIRM" => CsgReadinessConfiguration::APPLY_CONFIRMATION)
    first = JSON.parse(invoke_task)
    assert_equal "applied", first.fetch("status")

    assert_no_difference [ -> { SchoolCommunityPolicy.count }, -> { SchoolAuditEvent.count } ] do
      second = JSON.parse(invoke_task)
      assert_equal "apply", second.fetch("mode")
      assert_equal "already_configured", second.fetch("status")
      assert_equal "already configured", second.fetch("message")
      assert_empty second.dig("changes", "school")
      assert_equal "none", second.dig("changes", "policy", "action")
      assert_empty second.dig("changes", "policy", "fields")
      assert_equal "PASS", second.dig("readiness", "brand_fields", "status")
      assert_equal "PASS", second.dig("readiness", "policy_version_and_urls", "status")
    end
  end

  test "refuses wrong or missing confirms and invalid or conflicting flags" do
    assert_no_difference [ -> { SchoolCommunityPolicy.count }, -> { SchoolAuditEvent.count } ] do
      assert_refused({ "APPLY" => "1", "DRY_RUN" => "0" }, "confirmation_missing")
      assert_refused({ "APPLY" => "1", "DRY_RUN" => "0", "CONFIRM" => "wrong" }, "confirmation_missing")
      assert_refused({ "APPLY" => "1", "DRY_RUN" => "0", "CONFIRM" => CsgReadinessConfiguration::ROLLBACK_CONFIRMATION }, "confirmation_missing")
      assert_refused({ "ROLLBACK" => "1" }, "confirmation_missing")
      assert_refused({ "ROLLBACK" => "1", "CONFIRM" => "wrong" }, "confirmation_missing")
      assert_refused({ "ROLLBACK" => "1", "CONFIRM" => CsgReadinessConfiguration::APPLY_CONFIRMATION }, "confirmation_missing")

      assert_refused({ "APPLY" => "true" }, "invalid_flag")
      assert_refused({ "DRY_RUN" => "false" }, "invalid_flag")
      assert_refused({ "OVERWRITE" => "yes" }, "invalid_flag")
      assert_refused({ "ROLLBACK" => "2" }, "invalid_flag")

      assert_refused({ "APPLY" => "1", "ROLLBACK" => "1", "CONFIRM" => CsgReadinessConfiguration::ROLLBACK_CONFIRMATION }, "conflicting_flags")
      assert_refused({ "OVERWRITE" => "1", "ROLLBACK" => "1", "CONFIRM" => CsgReadinessConfiguration::ROLLBACK_CONFIRMATION }, "conflicting_flags")
    end
  end

  test "refuses when school 1 is missing or is not csg" do
    SchoolMembership.where(school_id: @csg.id).delete_all
    SchoolSetting.where(school_id: @csg.id).delete_all
    SchoolAuditEvent.where(school_id: @csg.id).delete_all
    @csg.delete

    assert_refused({ "APPLY" => "1", "DRY_RUN" => "0", "CONFIRM" => CsgReadinessConfiguration::APPLY_CONFIRMATION }, "csg_missing")

    # Temporarily drop the DB guard inside this test transaction to verify the task check itself.
    School.connection.execute("ALTER TABLE schools DROP CONSTRAINT schools_csg_is_id_1")
    now = Time.current
    School.insert!({ id: School::CSG_ID, name: "Wrong School", slug: "not-csg", time_zone: "UTC", created_at: now, updated_at: now })

    assert_refused({ "APPLY" => "1", "DRY_RUN" => "0", "CONFIRM" => CsgReadinessConfiguration::APPLY_CONFIRMATION }, "unexpected_school")
    assert_refused({ "ROLLBACK" => "1", "CONFIRM" => CsgReadinessConfiguration::ROLLBACK_CONFIRMATION }, "unexpected_school")
    assert_nil School.find(School::CSG_ID).short_name
    assert_nil SchoolCommunityPolicy.find_by(school_id: School::CSG_ID)
  end

  test "never replaces a different stored policy version even with OVERWRITE=1" do
    policy = SchoolCommunityPolicy.create!(
      school: @csg,
      version: "2025-01-01",
      privacy_url: CommunityPolicy::PRIVACY_URL,
      terms_url: CommunityPolicy::TERMS_URL,
      deletion_url: CommunityPolicy::DELETION_URL
    )

    assert_no_difference [ -> { SchoolCommunityPolicy.count }, -> { SchoolAuditEvent.count } ] do
      [
        {},
        { "OVERWRITE" => "1" },
        { "APPLY" => "1", "DRY_RUN" => "0", "CONFIRM" => CsgReadinessConfiguration::APPLY_CONFIRMATION },
        { "APPLY" => "1", "DRY_RUN" => "0", "OVERWRITE" => "1", "CONFIRM" => CsgReadinessConfiguration::APPLY_CONFIRMATION }
      ].each do |env|
        report = assert_refused(env, "policy_version_conflict")
        assert_includes report.fetch("detail"), "2025-01-01"
      end
    end

    assert_equal "2025-01-01", policy.reload.version
    assert_nil @csg.reload.short_name
  end

  test "refuses conflicting non-NULL values without OVERWRITE and replaces them with OVERWRITE=1" do
    @csg.update!(short_name: "Custom CSG", logo_url: "https://example.test/custom-logo.png")
    SchoolCommunityPolicy.create!(
      school: @csg,
      version: CommunityPolicy::VERSION,
      privacy_url: "https://example.test/privacy",
      terms_url: "https://example.test/terms",
      deletion_url: "https://example.test/delete"
    )

    [
      {},
      { "APPLY" => "1", "DRY_RUN" => "0", "CONFIRM" => CsgReadinessConfiguration::APPLY_CONFIRMATION }
    ].each do |env|
      report = assert_refused(env, "conflict")
      conflicts = report.fetch("conflicts").join("\n")
      assert_includes conflicts, "schools.short_name"
      assert_includes conflicts, "schools.logo_url"
      assert_includes conflicts, "school_community_policies.terms_url"
    end

    assert_equal "Custom CSG", @csg.reload.short_name
    assert_equal "https://example.test/custom-logo.png", @csg.logo_url
    assert_equal "https://example.test/terms", SchoolCommunityPolicy.find_by!(school_id: @csg.id).terms_url

    ENV.update("APPLY" => "1", "DRY_RUN" => "0", "OVERWRITE" => "1", "CONFIRM" => CsgReadinessConfiguration::APPLY_CONFIRMATION)
    applied = JSON.parse(invoke_task)
    assert_equal "applied", applied.fetch("status")
    assert_equal SchoolBrand.current.short_name.strip, @csg.reload.short_name
    assert_nil @csg.logo_url
    assert_equal CommunityPolicy::TERMS_URL, SchoolCommunityPolicy.find_by!(school_id: @csg.id).terms_url
  end

  test "rollback restores NULLs and deletes the policy created by this task" do
    ENV.update("APPLY" => "1", "DRY_RUN" => "0", "CONFIRM" => CsgReadinessConfiguration::APPLY_CONFIRMATION)
    invoke_task

    ENV.delete("APPLY")
    ENV.update("ROLLBACK" => "1", "DRY_RUN" => "1")
    preview = JSON.parse(invoke_task)
    assert_equal "rollback_dry_run", preview.fetch("mode")
    assert_equal "would_rollback", preview.fetch("status")
    assert_equal "delete", preview.dig("changes", "policy", "action")
    assert_not_nil @csg.reload.short_name
    assert_not_nil SchoolCommunityPolicy.find_by(school_id: @csg.id)

    ENV.delete("DRY_RUN")
    ENV.update("ROLLBACK" => "1", "CONFIRM" => CsgReadinessConfiguration::ROLLBACK_CONFIRMATION)
    rolled = JSON.parse(invoke_task)
    assert_equal "rollback", rolled.fetch("mode")
    assert_equal "rolled_back", rolled.fetch("status")
    assert_equal "delete", rolled.dig("changes", "policy", "action")
    assert_empty rolled.fetch("untouched")

    @csg.reload
    assert_nil @csg.short_name
    assert_nil @csg.accent_color
    assert_nil @csg.support_email
    assert_nil @csg.site_url
    assert_nil @csg.logo_url
    assert_nil SchoolCommunityPolicy.find_by(school_id: @csg.id)

    rollback_audits = SchoolAuditEvent.where(
      school_id: @csg.id,
      actor_kind: "system",
      actor_label: CsgReadinessConfiguration::ROLLBACK_AUDIT_LABEL
    )
    assert_equal 2, rollback_audits.count

    # Second rollback is a no-op.
    assert_no_difference -> { SchoolAuditEvent.count } do
      repeat = JSON.parse(invoke_task)
      assert_equal "already_rolled_back", repeat.fetch("status")
    end
  end

  test "rollback tracks NULL-origin across chained task overwrites and stops at outside writes or completed rollbacks" do
    # 1. Task sets short_name from NULL -> "CSG v1", then chained OVERWRITE=1 updates it to "CSG v2".
    with_brand_env("SCHOOL_SHORT_NAME" => "CSG v1") do
      ENV.update("APPLY" => "1", "DRY_RUN" => "0", "CONFIRM" => CsgReadinessConfiguration::APPLY_CONFIRMATION)
      invoke_task
    end

    with_brand_env("SCHOOL_SHORT_NAME" => "CSG v2") do
      ENV.update("APPLY" => "1", "DRY_RUN" => "0", "OVERWRITE" => "1", "CONFIRM" => CsgReadinessConfiguration::APPLY_CONFIRMATION)
      invoke_task
      assert_equal "CSG v2", @csg.reload.short_name

      # Rollback traces through the chained task overwrite back to NULL origin and resets to NULL.
      ENV.delete("APPLY")
      ENV.delete("OVERWRITE")
      ENV.delete("DRY_RUN")
      ENV.update("ROLLBACK" => "1", "CONFIRM" => CsgReadinessConfiguration::ROLLBACK_CONFIRMATION)
      rolled = JSON.parse(invoke_task)
      assert_equal "rolled_back", rolled.fetch("status")
      assert_nil @csg.reload.short_name
      assert_empty rolled.fetch("untouched")
    end

    # 2. If an outside write intervenes after a completed rollback (even bypassing callbacks),
    # a subsequent OVERWRITE=1 must not trace past the completed rollback back to the earlier NULL origin.
    School.where(id: @csg.id).update_all(short_name: "External SQL")
    with_brand_env("SCHOOL_SHORT_NAME" => "CSG v3") do
      ENV.delete("ROLLBACK")
      ENV.update("APPLY" => "1", "DRY_RUN" => "0", "OVERWRITE" => "1", "CONFIRM" => CsgReadinessConfiguration::APPLY_CONFIRMATION)
      invoke_task
      assert_equal "CSG v3", @csg.reload.short_name

      ENV.delete("APPLY")
      ENV.delete("OVERWRITE")
      ENV.delete("DRY_RUN")
      ENV.update("ROLLBACK" => "1", "CONFIRM" => CsgReadinessConfiguration::ROLLBACK_CONFIRMATION)
      rolled = JSON.parse(invoke_task)
      assert_equal "CSG v3", @csg.reload.short_name
      assert_equal "preexisting_value", rolled.dig("untouched", "school", "short_name")
    end

    # 3. An outside ActiveRecord write between two task writes breaks NULL-origin provenance.
    @csg.update!(accent_color: nil)
    ENV.delete("ROLLBACK")
    ENV.update("APPLY" => "1", "DRY_RUN" => "0", "OVERWRITE" => "1", "CONFIRM" => CsgReadinessConfiguration::APPLY_CONFIRMATION)
    invoke_task
    @csg.update!(accent_color: "#0f766e")
    invoke_task
    assert_equal "#9c292b", @csg.reload.accent_color

    ENV.delete("APPLY")
    ENV.delete("OVERWRITE")
    ENV.delete("DRY_RUN")
    ENV.update("ROLLBACK" => "1", "CONFIRM" => CsgReadinessConfiguration::ROLLBACK_CONFIRMATION)
    rolled = JSON.parse(invoke_task)
    assert_equal "#9c292b", @csg.reload.accent_color
    assert_equal "preexisting_value", rolled.dig("untouched", "school", "accent_color")
  end

  test "rollback reports a previously non-NULL logo_url cleared by apply as not_restorable" do
    @csg.update!(logo_url: "https://example.test/existing-logo.png")

    ENV.update("APPLY" => "1", "DRY_RUN" => "0", "OVERWRITE" => "1", "CONFIRM" => CsgReadinessConfiguration::APPLY_CONFIRMATION)
    invoke_task
    assert_nil @csg.reload.logo_url

    ENV.delete("APPLY")
    ENV.delete("OVERWRITE")
    ENV.delete("DRY_RUN")
    ENV.update("ROLLBACK" => "1", "CONFIRM" => CsgReadinessConfiguration::ROLLBACK_CONFIRMATION)
    rolled = JSON.parse(invoke_task)
    assert_equal "rolled_back", rolled.fetch("status")
    assert_nil @csg.reload.logo_url
    assert_equal "not_restorable", rolled.dig("untouched", "school", "logo_url")
    assert_nil @csg.short_name
  end

  test "rollback leaves externally created or modified fields and policies untouched" do
    # Pre-existing short_name and externally created policy matching target values.
    @csg.update!(short_name: SchoolBrand.current.short_name.strip)
    external_policy = SchoolCommunityPolicy.create!(
      school: @csg,
      version: CommunityPolicy::VERSION,
      privacy_url: CommunityPolicy::PRIVACY_URL,
      terms_url: CommunityPolicy::TERMS_URL,
      deletion_url: CommunityPolicy::DELETION_URL
    )

    ENV.update("APPLY" => "1", "DRY_RUN" => "0", "CONFIRM" => CsgReadinessConfiguration::APPLY_CONFIRMATION)
    invoke_task

    # Modify accent_color outside the task after apply.
    @csg.update!(accent_color: "#0f766e")

    ENV.delete("APPLY")
    ENV.delete("DRY_RUN")
    ENV.update("ROLLBACK" => "1", "CONFIRM" => CsgReadinessConfiguration::ROLLBACK_CONFIRMATION)
    rolled = JSON.parse(invoke_task)
    assert_equal "rolled_back", rolled.fetch("status")

    @csg.reload
    # External short_name and post-apply modified accent_color remain untouched.
    assert_equal SchoolBrand.current.short_name.strip, @csg.short_name
    assert_equal "#0f766e", @csg.accent_color
    # Fields set from NULL by this task are restored to NULL.
    assert_nil @csg.support_email
    assert_nil @csg.site_url
    # Policy created outside this task is not deleted.
    assert SchoolCommunityPolicy.exists?(external_policy.id)
    assert_equal "created_outside_task", rolled.dig("untouched", "policy")
    assert_equal "modified_outside_task", rolled.dig("untouched", "school", "accent_color")
    assert_equal "modified_outside_task", rolled.dig("untouched", "school", "short_name")
  end

  test "rollback does not delete a task-created policy if it was later modified outside the task" do
    ENV.update("APPLY" => "1", "DRY_RUN" => "0", "CONFIRM" => CsgReadinessConfiguration::APPLY_CONFIRMATION)
    invoke_task
    policy = SchoolCommunityPolicy.find_by!(school_id: @csg.id)
    policy.update!(terms_url: "https://learn.codeschoolofguam.com/custom-terms")

    ENV.delete("APPLY")
    ENV.delete("DRY_RUN")
    ENV.update("ROLLBACK" => "1", "CONFIRM" => CsgReadinessConfiguration::ROLLBACK_CONFIRMATION)
    rolled = JSON.parse(invoke_task)
    assert_equal "rolled_back", rolled.fetch("status")
    assert SchoolCommunityPolicy.exists?(policy.id)
    assert_equal "https://learn.codeschoolofguam.com/custom-terms", policy.reload.terms_url
    assert_equal "modified_outside_task", rolled.dig("untouched", "policy")
    assert_nil @csg.reload.short_name
  end

  test "rollback leaves preexisting non-NULL values overwritten with OVERWRITE=1 untouched" do
    @csg.update!(short_name: "Legacy Short")

    ENV.update("APPLY" => "1", "DRY_RUN" => "0", "OVERWRITE" => "1", "CONFIRM" => CsgReadinessConfiguration::APPLY_CONFIRMATION)
    invoke_task
    assert_equal SchoolBrand.current.short_name.strip, @csg.reload.short_name

    ENV.delete("APPLY")
    ENV.delete("OVERWRITE")
    ENV.delete("DRY_RUN")
    ENV.update("ROLLBACK" => "1", "CONFIRM" => CsgReadinessConfiguration::ROLLBACK_CONFIRMATION)
    rolled = JSON.parse(invoke_task)
    assert_equal "rolled_back", rolled.fetch("status")
    assert_equal SchoolBrand.current.short_name.strip, @csg.reload.short_name
    assert_equal "preexisting_value", rolled.dig("untouched", "school", "short_name")
    assert_nil @csg.accent_color
    assert_nil @csg.support_email
    assert_nil @csg.site_url
    assert_nil SchoolCommunityPolicy.find_by(school_id: @csg.id)
  end

  test "apply rolls back school updates if policy insert fails in the same transaction" do
    SchoolCommunityPolicy.connection.add_check_constraint(
      :school_community_policies,
      "school_id <> #{School::CSG_ID}",
      name: "csg_readiness_test_block_policy",
      validate: false
    )

    ENV.update("APPLY" => "1", "DRY_RUN" => "0", "CONFIRM" => CsgReadinessConfiguration::APPLY_CONFIRMATION)
    assert_no_difference [ -> { SchoolCommunityPolicy.count }, -> { SchoolAuditEvent.count } ] do
      assert_raises(ActiveRecord::StatementInvalid) { invoke_task }
    end

    @csg.reload
    assert_nil @csg.short_name
    assert_nil @csg.accent_color
    assert_nil @csg.support_email
    assert_nil @csg.site_url
  end

  private

  def with_brand_env(overrides)
    configured = ActiveSupport::OrderedOptions.new.merge!(SchoolBrand.configure(ENV.to_h.merge(overrides)))
    original_current = SchoolBrand.method(:current)
    SchoolBrand.define_singleton_method(:current) { configured }
    yield
  ensure
    SchoolBrand.define_singleton_method(:current, original_current)
  end

  def invoke_task(name = "schools:configure_csg_readiness", *args)
    task = Rake::Task[name]
    task.reenable
    output, = capture_io { task.invoke(*args) }
    output
  end

  def assert_refused(env, expected_reason)
    original = ENV.to_h
    FLAGS.each { |key| ENV.delete(key) }
    ENV.update(env)
    task = Rake::Task["schools:configure_csg_readiness"]
    task.reenable
    streams = [ $stdout, $stderr ]
    $stdout, $stderr = StringIO.new, StringIO.new
    error = assert_raises(SystemExit) { task.invoke }
    output = $stdout.string
    $stdout, $stderr = streams
    assert_equal 1, error.status
    parsed = JSON.parse(output.lines.last)
    assert_equal "refused", parsed.fetch("status")
    assert_equal expected_reason, parsed.fetch("reason")
    parsed
  ensure
    $stdout, $stderr = streams if streams
    ENV.replace(original)
  end
end
