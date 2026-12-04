require "test_helper"
require "minitest/mock"

class CohortEmailSettingsTest < ActionDispatch::IntegrationTest
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID RESEND_API_KEY RESEND_FROM_EMAIL MAILER_FROM_EMAIL EMAIL_SENDER_NAME].freeze
  SETTINGS_PATH = "/api/v1/cohort_email_settings".freeze
  SUPPORT_EMAIL = "support@example.test".freeze
  REPLY_TO = "confirmed-replies@example.test".freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run
    @school = School.create!(name: "Sample School", slug: "sample-school", time_zone: "UTC", support_email: SUPPORT_EMAIL)
    @disabled = School.create!(name: "Disabled School", slug: "disabled-school", time_zone: "UTC")
    SchoolCommunityPolicy.create!(school: @school, version: "2026-12-04", privacy_url: "https://example.test/privacy",
      terms_url: "https://example.test/terms", deletion_url: "https://example.test/delete")
    @owner = create_user("owner")
    @admin = create_user("admin")
    [ @school, @disabled, School.csg ].each { |school| add_member(school, @owner, :admin) }
    add_member(@school, @admin, :admin)
    add_member(@disabled, @admin, :student)
    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{School.csg.slug},#{@school.slug}"
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s
    ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
    ENV.delete("EMAIL_SENDER_NAME")
  end

  teardown do
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "only the platform owner sees the support suggestion and can confirm it or another address" do
    assert_no_difference "SchoolSetting.count" do
      as_user(@owner) { get SETTINGS_PATH, headers: headers }
      assert_response :ok
      assert_equal({ "enabled" => false, "can_enable" => true, "reply_to_configured" => false,
        "sender_ready" => true, "suggested_support_email" => SUPPORT_EMAIL }, response.parsed_body)
      assert_equal "private, no-store", response.headers["Cache-Control"]
    end

    as_user(@admin) { get SETTINGS_PATH, headers: headers }
    assert_response :ok
    refute response.parsed_body["can_enable"]
    refute response.parsed_body.key?("suggested_support_email")
    update_settings(@admin, cohort_email_reply_to: REPLY_TO)
    assert_response :forbidden
    update_settings(@admin, enabled: true)
    assert_response :forbidden

    [ nil, {}, "", "not an address", "#{REPLY_TO}\nsecond@example.test", "#{'a' * 250}@example.test" ].each do |bad_address|
      update_settings(@owner, cohort_email_reply_to: bad_address)
      assert_response :unprocessable_entity
    end
    assert_nil SchoolSetting.find_by(school_id: @school.id)

    update_settings(@owner, cohort_email_reply_to: "  #{REPLY_TO}  ")
    assert_response :ok
    assert response.parsed_body["reply_to_configured"]
    refute_includes response.body, REPLY_TO
    assert_equal REPLY_TO, setting.cohort_email_reply_to
    assert_equal({}, setting.cohort_email_defaults)
    refute response.parsed_body["enabled"]
  end

  test "enable requires active school scope, verified sender and a confirmed address" do
    assert_no_difference "SchoolSetting.count" do
      update_settings(@owner, school: @disabled, enabled: true, cohort_email_reply_to: REPLY_TO)
      assert_response :forbidden
      ENV.delete("ACTIVE_SCHOOL_SLUGS")
      update_settings(@owner, enabled: true, cohort_email_reply_to: REPLY_TO)
      assert_response :forbidden
      assert_equal "cohort_email_unavailable", response.parsed_body["code"]
      ENV["ACTIVE_SCHOOL_SLUGS"] = @school.slug
      update_settings(@owner, enabled: true)
      assert_response :unprocessable_entity
      assert_includes response.parsed_body["error"], "Confirm a Reply-To"

      ENV["RESEND_FROM_EMAIL"] = "unverified@example.test"
      update_settings(@owner, enabled: true, cohort_email_reply_to: REPLY_TO)
      assert_response :unprocessable_entity
      assert_includes response.parsed_body["error"], "verified school sender"
    end
  end

  test "school admins can disable while only the owner can re-enable, with audit actor and time" do
    travel_to Time.utc(2026, 12, 4, 3) do
      assert_no_difference "SchoolMailDelivery.count" do
        update_settings(@owner, enabled: true, cohort_email_reply_to: REPLY_TO)
        assert_response :ok
      end
      assert response.parsed_body["enabled"]
      assert CohortEmails::Gate.new(@school, setting).enabled?
      assert_equal [ @owner.id, "platform_owner", Time.current ], event("enabled").values_at(:actor_id, :actor_kind, :created_at)
      assert_equal [ @owner.id, "platform_owner", Time.current ], event("reply_to_updated").values_at(:actor_id, :actor_kind, :created_at)
    end

    as_user(@admin) { get SETTINGS_PATH, headers: headers }
    assert_response :ok
    assert_equal [ true, true, false ], response.parsed_body.values_at("enabled", "reply_to_configured", "can_enable")
    refute_includes response.body, REPLY_TO

    # An admin must still be able to turn it off after the sender becomes unavailable.
    ENV["RESEND_FROM_EMAIL"] = "unverified@example.test"
    refute CohortEmails::Gate.new(@school, setting).enabled?
    update_settings(@admin, enabled: false)
    assert_response :ok
    refute response.parsed_body["enabled"]
    assert_equal [ @admin.id, "user" ], event("disabled").values_at(:actor_id, :actor_kind)
    assert_equal REPLY_TO, setting.cohort_email_reply_to
    update_settings(@admin, enabled: true)
    assert_response :forbidden
    ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
    update_settings(@owner, enabled: true)
    assert_response :ok
    assert response.parsed_body["enabled"]
  end

  test "other school settings preserve both school switches and Reply-To while direct email switch writes require rollout authorization" do
    path = "/api/v1/feature_settings"
    update_settings(@owner, cohort_email_reply_to: REPLY_TO)
    as_user(@admin) do
      patch path, params: { features: { cohort_emails: true } }, headers: headers, as: :json
      assert_response :forbidden
    end
    as_user(@owner) do
      patch path, params: { features: { cohort_emails: true } }, headers: headers, as: :json
      assert_response :ok
    end
    school_setting = setting
    school_setting.update!(features: school_setting.features.merge("calendar_subscriptions" => true, "class_templates" => true))
    as_user(@admin) do
      patch path, params: { features: { recordings: false }, cohort_email_reply_to: "other@example.test" }, headers: headers, as: :json
      assert_response :ok
      assert_equal [ true, true, true, false ], response.parsed_body["features"].values_at("cohort_emails", "calendar_subscriptions", "class_templates", "recordings")
      assert_equal({ "cohort_emails" => true, "calendar_subscriptions" => true, "class_templates" => true },
        school_setting.reload.features.slice("cohort_emails", "calendar_subscriptions", "class_templates"))
      assert_equal REPLY_TO, school_setting.cohort_email_reply_to
      patch path, params: { features: { cohort_emails: false } }, headers: headers, as: :json
      assert_response :ok
      refute response.parsed_body.dig("features", "cohort_emails")
    end
    assert_equal @admin.id, event("disabled").actor_id
  end

  test "school membership roles apply only in the selected school" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@school.slug},#{@disabled.slug}"
    update_settings(@owner, enabled: true, cohort_email_reply_to: REPLY_TO)
    update_settings(@admin, school: @disabled, enabled: false)
    assert_response :forbidden
    assert setting.features["cohort_emails"]
    as_user(@owner) { get SETTINGS_PATH, headers: headers(@disabled) }
    assert_response :ok
    refute response.parsed_body["enabled"]
    refute response.parsed_body["reply_to_configured"]
  end

  test "an active school instructor cannot read or update cohort email settings" do
    instructor = create_user("instructor", role: :instructor)
    add_member(@school, instructor, :instructor)

    as_user(instructor) { get SETTINGS_PATH, headers: headers }
    assert_response :forbidden
    assert_equal "Admin access required", response.parsed_body["error"]

    update_settings(instructor, enabled: false)
    assert_response :forbidden
    assert_equal "Admin access required", response.parsed_body["error"]
  end

  test "an admin without membership in the selected school cannot read or update its settings" do
    foreign_admin = create_user("foreign-admin")
    add_member(School.csg, foreign_admin, :admin)

    as_user(foreign_admin) { get SETTINGS_PATH, headers: headers }
    assert_response :forbidden
    assert_equal "school_access_required", response.parsed_body["code"]

    update_settings(foreign_admin, enabled: false)
    assert_response :forbidden
    assert_equal "school_access_required", response.parsed_body["code"]
  end

  test "legacy unscoped mode refuses cohort email reads and both feature switch writes" do
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    unscoped_headers = headers.except("X-School-Slug")

    as_user(@owner) do
      get SETTINGS_PATH, headers: unscoped_headers
      assert_response :forbidden
      assert_equal "cohort_email_unavailable", response.parsed_body["code"]

      [ true, false ].each do |enabled|
        patch "/api/v1/feature_settings", params: { features: { cohort_emails: enabled } },
          headers: unscoped_headers, as: :json
        assert_response :forbidden
        assert_equal "cohort_email_unavailable", response.parsed_body["code"]
      end
    end
  end

  test "the switch ignores stored cohort overrides and rejects new ones" do
    curriculum = Curriculum.create!(name: "Synthetic curriculum", school_id: @school.id)
    cohort = Cohort.create!(name: "Synthetic cohort", school_id: @school.id, curriculum: curriculum,
      start_date: Date.current, status: :active, settings: { features: { cohort_emails: true } })
    path = "/api/v1/cohorts/#{cohort.id}/feature_settings"
    as_user(@owner) do
      get path, headers: headers
      assert_response :ok
      refute response.parsed_body.dig("features", "cohort_emails")
      refute response.parsed_body["overrides"].key?("cohort_emails")
      [ true, false ].each do |enabled|
        patch path, params: { features: { cohort_emails: enabled } }, headers: headers, as: :json
        assert_response :unprocessable_entity
        assert_equal "School-only features cannot be overridden for a cohort", response.parsed_body["error"]
      end
    end
    as_user(@admin) { post "/api/v1/sessions", headers: headers }
    assert_response :ok
    refute response.parsed_body.dig("school", "features").key?("cohort_emails")
  end

  test "Reply-To is redacted from audit, history snapshots, and request and SQL logs" do
    log = StringIO.new
    logger = ActiveSupport::Logger.new(log)
    Rails.logger.broadcast_to(logger)
    update_settings(@owner, enabled: true, cohort_email_reply_to: REPLY_TO)
    assert_response :ok
    update_settings(@owner, cohort_email_reply_to: "updated-replies@example.test")
    assert_response :ok
    assert_equal [ nil, "[redacted]" ], SchoolAuditEvent.where(action: "cohort_email.reply_to_updated").order(:id).first.changeset.fetch("cohort_email_reply_to")
    assert_equal [ "[redacted]", "[redacted]" ], event("reply_to_updated").changeset.fetch("cohort_email_reply_to")
    change = FeatureSwitchChange.find_by!(school_id: @school.id)
    assert_equal({ "features" => { "cohort_emails" => false } }, change.before)
    assert_equal({ "features" => { "cohort_emails" => true } }, change.after)
    assert_includes log.string, "[FILTERED]"
    [ REPLY_TO, "updated-replies@example.test" ].each do |address|
      refute_includes log.string, address
      refute_includes change.to_json, address
      refute_includes event("reply_to_updated").to_json, address
    end
  ensure
    Rails.logger.stop_broadcasting_to(logger)
  end

  test "deployment-branded school can configure cohort email and keeps legacy mail headers with the switch off" do
    school = School.csg
    learner = create_user("learner", role: :student)
    add_member(school, learner, :student)
    curriculum = Curriculum.create!(name: "Synthetic legacy curriculum", school_id: school.id)
    cohort = Cohort.create!(name: "Synthetic legacy cohort", school_id: school.id, curriculum: curriculum,
      start_date: Date.current, status: :active)
    mod = CurriculumModule.create!(curriculum: curriculum, name: "Week 1", position: 0, day_offset: 0, schedule_days: "daily")
    lesson = Lesson.create!(curriculum_module: mod, title: "First lesson", position: 0, release_day: 0)
    ENV["RESEND_API_KEY"] = "re_test"
    sender = "Example School <legacy-sender@example.test>"
    ENV["RESEND_FROM_EMAIL"] = sender
    captured = []

    Resend::Emails.stub(:send, ->(payload, **_options) { captured << payload; { id: "synthetic-#{captured.length}" } }) do
      deliver_legacy_mail(learner, cohort, lesson)
      update_settings(@owner, school: school, enabled: true, cohort_email_reply_to: REPLY_TO)
      assert_response :ok
      update_settings(@owner, school: school, enabled: false)
      assert_response :ok
      deliver_legacy_mail(learner, cohort, lesson)
    end

    assert_equal 6, captured.length
    assert_equal captured.take(3), captured.drop(3)
    assert_equal [ sender ] * 6, captured.pluck(:from)
    assert captured.none? { |payload| payload.key?(:reply_to) }

    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    school_settings = SchoolSetting.current
    school_settings.update!(features: { cohort_emails: true })
    refute FeatureSwitches.for_setting(school_settings, school_slug: school.slug)["cohort_emails"]
  end

  private

  def create_user(name, role: :admin)
    User.create!(clerk_id: "cohort_email_#{name}", email: "#{name}@example.test", first_name: name.capitalize, role: role)
  end

  def add_member(school, user, role)
    school.school_memberships.create!(user: user, role: role, state: :active)
  end

  def setting = SchoolSetting.find_by!(school_id: @school.id)

  def event(action)
    SchoolAuditEvent.where(school_id: @school.id, action: "cohort_email.#{action}").order(:id).last!
  end

  def headers(school = @school)
    { "Authorization" => "Bearer test_token", "X-School-Slug" => school.slug }
  end

  def update_settings(user, school: @school, **params)
    as_user(user) { patch SETTINGS_PATH, headers: headers(school), params: params, as: :json }
  end

  def as_user(user, &block)
    ClerkAuth.stub(:verify, { "sub" => user.clerk_id, "email" => user.email }, &block)
  end

  def deliver_legacy_mail(learner, cohort, lesson)
    assert UserInviteEmailService.send_invite(user: learner, invited_by: @owner)
    assert NotificationEmailService.deliver_daily_unlock(user: learner, cohort: cohort, lessons: [ lesson ])
    assert NotificationEmailService.send_learner_nudge(user: learner, cohort: cohort, title: "A reminder",
      body: "Check your course", path: "/dashboard", essential: false)
  end
end
