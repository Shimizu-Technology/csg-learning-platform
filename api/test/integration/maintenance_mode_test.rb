require "test_helper"
require "base64"
require "openssl"
require "rake"
require "minitest/mock"
require "stringio"
require_relative "../support/github_app_fixtures"

class MaintenanceModeTest < ActionDispatch::IntegrationTest
  include GithubAppFixtures
  ENV_KEYS = %w[
    ACTIVE_SCHOOL_SLUGS
    PLATFORM_OWNER_USER_ID
    OWNER_ADMIN_EMAILS
    RESEND_WEBHOOK_SECRET
    STRIPE_WEBHOOK_SECRET
    STRIPE_RESTRICTED_KEY
    COURSE_CHECKOUT_ENABLED
    GITHUB_APP_WEBHOOK_SECRET
    REASON
    ENDS_AT
    DURATION_MINUTES
    RETRY_AFTER
    OPERATOR
  ].freeze

  setup do
    @saved_env = ENV_KEYS.index_with { |key| ENV[key] }
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    MaintenanceMode.reset_cache!

    @owner = User.create!(
      clerk_id: "clerk_maint_owner",
      email: "maint-owner@example.test",
      first_name: "Leon",
      last_name: "Owner",
      role: :admin
    )
    @admin = User.create!(
      clerk_id: "clerk_maint_admin",
      email: "maint-admin@example.test",
      first_name: "Ada",
      last_name: "Admin",
      role: :admin
    )
    @student = User.create!(
      clerk_id: "clerk_maint_student",
      email: "maint-student@example.test",
      first_name: "Sam",
      last_name: "Student",
      role: :student
    )

    [ @owner, @admin, @student ].each do |user|
      ClerkIdentity.create!(
        user: user,
        issuer: "https://test.clerk.invalid",
        clerk_user_id: user.clerk_id,
        last_seen_at: 2.hours.ago
      )
      user.update_column(:last_seen_at, 2.hours.ago)
    end

    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s
    ENV["OWNER_ADMIN_EMAILS"] = "#{@owner.email},#{@admin.email}"
  end

  teardown do
    @saved_env.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    MaintenanceMode.reset_cache!
  end

  test "default off returns inactive status, allows writes, and uses in-process cache" do
    get "/api/v1/maintenance"
    assert_response :ok
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_equal({ "active" => false, "message" => nil, "ends_at" => nil, "retry_after" => nil }, response.parsed_body)
    assert_nil response.headers["X-Maintenance-Mode"]

    with_clerk_user(@student) do
      patch "/api/v1/profile", params: { handle: "samstudent" }, headers: auth_headers, as: :json
      assert_response :ok
      assert_equal "false", response.headers["X-Maintenance-Mode"]
    end

    # Second read within CACHE_TTL_SECONDS hits the in-process cache (0 DB queries).
    queries = []
    subscriber = ->(_name, _start, _finish, _id, payload) do
      queries << payload[:sql] if payload[:sql].include?("platform_maintenance_states")
    end
    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      5.times { refute MaintenanceMode.enabled? }
    end
    assert_empty queries
  end

  test "when maintenance is on, non-owner writes return 503 with Retry-After and JSON payload, while reads and health keep working without DB writes" do
    ends_at = Time.utc(2026, 12, 2, 4, 30, 0)
    MaintenanceMode.enable!(
      reason: "OK B data window",
      ends_at: ends_at,
      retry_after_seconds: 300,
      updated_by: "leon"
    )

    get "/api/v1/maintenance"
    assert_response :ok
    assert_equal true, response.parsed_body["active"]
    assert_equal ends_at.iso8601, response.parsed_body["ends_at"]
    assert_kind_of String, response.parsed_body["message"]
    assert_operator response.parsed_body["retry_after"], :>, 0

    # Health and readiness stay 200 OK
    get "/health"
    assert_response :ok
    get "/up"
    assert_response :ok
    get "/api/v1/ready"
    assert_response :ok

    # Non-owner writes (student and non-owner admin) are refused with 503
    [ @student, @admin ].each do |user|
      with_clerk_user(user) do
        patch "/api/v1/profile", params: { handle: "blocked#{user.id}" }, headers: auth_headers, as: :json
        assert_response :service_unavailable
        assert_equal "no-store", response.headers["Cache-Control"]
        assert_equal "true", response.headers["X-Maintenance-Mode"]
        assert_equal response.parsed_body["retry_after"].to_s, response.headers["Retry-After"]
        assert_equal "maintenance", response.parsed_body["error"]
        assert_includes response.parsed_body["message"], "scheduled maintenance"
        assert_equal ends_at.iso8601, response.parsed_body["ends_at"]

        post "/api/v1/sessions", headers: auth_headers
        assert_response :service_unavailable
        assert_equal "maintenance", response.parsed_body["error"]

        post "/api/v1/cable_token", headers: auth_headers
        assert_response :service_unavailable
        assert_equal "maintenance", response.parsed_body["error"]

        post "/api/v1/presence", headers: auth_headers
        assert_response :service_unavailable
        assert_equal "maintenance", response.parsed_body["error"]
      end
    end

    # Unauthenticated write is also refused with 503
    post "/api/v1/sessions"
    assert_response :service_unavailable
    assert_equal "maintenance", response.parsed_body["error"]

    # Non-owner GETs keep working and perform zero auth/last_seen DB writes
    student_seen_before = @student.reload.last_seen_at
    identity_seen_before = @student.clerk_identities.first.last_seen_at
    with_clerk_user(@student) do
      get "/api/v1/profile", headers: auth_headers
      assert_response :ok
      assert_equal "true", response.headers["X-Maintenance-Mode"]

      get "/api/v1/session", headers: auth_headers
      assert_response :ok
      assert_equal @student.id, response.parsed_body.dig("user", "id")
      assert_equal false, response.parsed_body.dig("user", "maintenance_exempt")
    end
    assert_equal student_seen_before, @student.reload.last_seen_at
    assert_equal identity_seen_before, @student.clerk_identities.first.reload.last_seen_at

    with_clerk_user(@owner) do
      get "/api/v1/session", headers: auth_headers
      assert_response :ok
      assert_equal true, response.parsed_body.dig("user", "maintenance_exempt")
    end

    # Unknown Clerk user on GET cannot lazily create a user row during maintenance
    assert_no_difference [ "User.count", "ClerkIdentity.count" ] do
      ClerkAuth.stub(:verify, { "sub" => "clerk_brand_new", "iss" => "https://test.clerk.invalid", "email" => "new@example.test" }) do
        get "/api/v1/profile", headers: auth_headers
        assert_response :service_unavailable
        assert_equal "maintenance", response.parsed_body["error"]
      end
    end

    # Platform owner is exempt from maintenance and can write/verify
    with_clerk_user(@owner) do
      patch "/api/v1/profile", params: { handle: "leonverified" }, headers: auth_headers, as: :json
      assert_response :ok
      assert_equal "leonverified", @owner.reload.handle

      post "/api/v1/sessions", headers: auth_headers
      assert_response :ok
    end

    # Turning maintenance off restores writes immediately
    MaintenanceMode.disable!(updated_by: "leon")
    with_clerk_user(@student) do
      patch "/api/v1/profile", params: { handle: "samback" }, headers: auth_headers, as: :json
      assert_response :ok
      assert_equal "false", response.headers["X-Maintenance-Mode"]
      assert_equal "samback", @student.reload.handle
    end
  end

  test "a revalidation after maintenance ends overrides a cached maintenance header" do
    with_clerk_user(@student) do
      get "/api/v1/notifications", headers: auth_headers
      assert_response :ok
      etag = response.headers["ETag"]
      assert etag.present?, "API GETs carry an ETag, so clients revalidate them with If-None-Match"

      MaintenanceMode.enable!(updated_by: "leon", reason: "test")
      get "/api/v1/notifications", headers: auth_headers
      assert_response :ok
      assert_equal "true", response.headers["X-Maintenance-Mode"]
      assert_equal "no-store", response.headers["Cache-Control"], "responses during maintenance must not be cached"

      MaintenanceMode.disable!(updated_by: "leon")
      get "/api/v1/notifications", headers: auth_headers.merge("If-None-Match" => etag)
      assert_response :not_modified
      assert_equal "false", response.headers["X-Maintenance-Mode"], "the 304 must replace a cached true"
    end
  end

  test "platform owner fallback uses OWNER_ADMIN_EMAILS when PLATFORM_OWNER_USER_ID is unset" do
    ENV.delete("PLATFORM_OWNER_USER_ID")
    ENV["OWNER_ADMIN_EMAILS"] = @owner.email
    MaintenanceMode.enable!(reason: "Pre-activation check", updated_by: "leon")

    with_clerk_user(@owner) do
      patch "/api/v1/profile", params: { handle: "legacyowner" }, headers: auth_headers, as: :json
      assert_response :ok
    end

    with_clerk_user(@admin) do
      patch "/api/v1/profile", params: { handle: "otheradmin" }, headers: auth_headers, as: :json
      assert_response :service_unavailable
      assert_equal "maintenance", response.parsed_body["error"]
    end
  end

  test "stripe webhook returns 503 with Retry-After during maintenance so Stripe retries without dropping events" do
    ENV["COURSE_CHECKOUT_ENABLED"] = "true"
    ENV["STRIPE_RESTRICTED_KEY"] = "rk_test_123"
    ENV["STRIPE_WEBHOOK_SECRET"] = "whsec_test_stripe_secret"
    MaintenanceMode.enable!(reason: "OK B", retry_after_seconds: 180, updated_by: "leon")

    fake_event = Struct.new(:type, :data).new("checkout.session.completed", Struct.new(:object).new(Struct.new(:id).new("cs_123")))

    Stripe::Webhook.stub(:construct_event, fake_event) do
      post "/api/v1/course_checkout_webhooks",
        params: '{"id":"evt_1"}',
        headers: { "Content-Type" => "application/json", "Stripe-Signature" => "t=1,v1=abc" }
      assert_response :service_unavailable
      assert_equal "180", response.headers["Retry-After"]
      assert_equal "maintenance", response.parsed_body["error"]
    end

    # Invalid signature still returns 400
    post "/api/v1/course_checkout_webhooks",
      params: '{"id":"evt_bad"}',
      headers: { "Content-Type" => "application/json", "Stripe-Signature" => "invalid" }
    assert_response :bad_request
  end

  test "resend webhook returns 503 with Retry-After during maintenance so Svix retries without writing" do
    key = "test signing key"
    ENV["RESEND_WEBHOOK_SECRET"] = "whsec_#{Base64.strict_encode64(key)}"
    MaintenanceMode.enable!(reason: "OK B", retry_after_seconds: 240, updated_by: "leon")

    body = JSON.generate(
      type: "email.bounced",
      data: { email_id: "email_maint_1", to: [ "student@example.test" ], bounce: { type: "Permanent" } }
    )
    id = "msg_maint_1"
    timestamp = Time.now.to_i.to_s
    sig = Base64.strict_encode64(OpenSSL::HMAC.digest("SHA256", key, "#{id}.#{timestamp}.#{body}"))

    assert_no_difference "ResendMailEvent.count" do
      post "/api/v1/webhooks/resend", params: body, headers: {
        "Content-Type" => "application/json",
        "svix-id" => id,
        "svix-timestamp" => timestamp,
        "svix-signature" => "v1,#{sig}"
      }
      assert_response :service_unavailable
      assert_equal "240", response.headers["Retry-After"]
      assert_equal "maintenance", response.parsed_body["error"]
    end

    # Unsigned request still returns 401
    post "/api/v1/webhooks/resend", params: body, headers: { "Content-Type" => "application/json" }
    assert_response :unauthorized
  end

  test "github webhook stages verified deliveries for eligible bindings and marks orphaned repos ignored during maintenance" do
    secret = "gh_maint_secret_123"
    ENV["GITHUB_APP_WEBHOOK_SECRET"] = secret

    build_github_app_fixture
    SchoolSetting.current.update!(features: { "github_app" => true, "github_webhooks" => true })
    @cohort.update!(settings: { "features" => { "github_app" => true, "github_webhooks" => true } })
    @binding.update!(
      repository_id: 88_001,
      github_user_id: "24680",
      github_username: "app-learner",
      verification_state: "verified",
      verified_at: Time.current,
      checked_at: Time.current
    )
    @installation.update!(installation_id: 99_001)

    MaintenanceMode.enable!(reason: "OK B", updated_by: "leon")

    payload = JSON.generate(
      action: "completed",
      installation: { id: 99_001 },
      repository: { id: 88_001, full_name: "app-learner/prework-exercises" },
      check_run: {
        id: 77_001,
        name: "rspec",
        status: "completed",
        conclusion: "success",
        head_sha: "a" * 40,
        app: { slug: "github-actions" }
      }
    )
    sig = "sha256=#{OpenSSL::HMAC.hexdigest('SHA256', secret, payload)}"
    headers = {
      "Content-Type" => "application/json",
      "X-Hub-Signature-256" => sig,
      "X-GitHub-Delivery" => "deliv-maint-1",
      "X-GitHub-Event" => "check_run"
    }

    assert_no_difference "GithubCheckRun.count" do
      assert_difference "GithubWebhookDelivery.count", 1 do
        post "/api/v1/webhooks/github", params: payload, headers: headers
        assert_response :ok
        assert_equal "staged", response.parsed_body["status"]
        assert_equal false, response.parsed_body["duplicate"]
      end
    end

    delivery = GithubWebhookDelivery.find_by!(delivery_id: "deliv-maint-1")
    assert_equal "staged", delivery.processing_state
    assert_nil delivery.processed_at

    # Duplicate delivery is idempotent
    post "/api/v1/webhooks/github", params: payload, headers: headers
    assert_response :ok
    assert_equal "staged", response.parsed_body["status"]
    assert_equal true, response.parsed_body["duplicate"]

    # Delivery for a repo with no eligible binding is marked ignored immediately (not stuck staged forever)
    orphan_payload = JSON.generate(
      action: "completed",
      installation: { id: 99_999 },
      repository: { id: 88_999, full_name: "nobody/untracked-repo" },
      check_run: {
        id: 77_002,
        name: "rspec",
        status: "completed",
        conclusion: "success",
        head_sha: "b" * 40,
        app: { slug: "github-actions" }
      }
    )
    orphan_sig = "sha256=#{OpenSSL::HMAC.hexdigest('SHA256', secret, orphan_payload)}"
    orphan_headers = {
      "Content-Type" => "application/json",
      "X-Hub-Signature-256" => orphan_sig,
      "X-GitHub-Delivery" => "deliv-maint-orphan",
      "X-GitHub-Event" => "check_run"
    }

    assert_no_difference "GithubCheckRun.count" do
      assert_difference "GithubWebhookDelivery.count", 1 do
        post "/api/v1/webhooks/github", params: orphan_payload, headers: orphan_headers
        assert_response :ok
        assert_equal "ignored", response.parsed_body["status"]
        assert_equal false, response.parsed_body["duplicate"]
      end
    end

    orphan_delivery = GithubWebhookDelivery.find_by!(delivery_id: "deliv-maint-orphan")
    assert_equal "ignored", orphan_delivery.processing_state
    assert_not_nil orphan_delivery.processed_at
  end

  test "db read errors fail closed when cache is empty or cached off, keep cached on, and only treat PG::UndefinedTable as off" do
    timeout_error = ActiveRecord::StatementInvalid.new("PG::QueryCanceled: ERROR: canceling statement due to statement timeout")

    # 1. Empty cache (e.g. fresh process mid-deploy) + ConnectionNotEstablished fails closed without 500ing GET /maintenance
    MaintenanceMode.reset_cache!
    PlatformMaintenanceState.stub(:find_by, ->(*_args, **_kwargs) { raise ActiveRecord::ConnectionNotEstablished, "pooler down" }) do
      state = MaintenanceMode.current
      assert state.enabled?
      assert state.unknown?

      get "/api/v1/maintenance"
      assert_response :ok
      assert_equal true, response.parsed_body["active"]
      assert_equal true, response.parsed_body["unknown"]

      with_clerk_user(@student) do
        patch "/api/v1/profile", params: { handle: "coldbootleak" }, headers: auth_headers, as: :json
        assert_response :service_unavailable
        assert_equal "maintenance", response.parsed_body["error"]
      end
    end

    # 2. Cached OFF + subsequent query timeout fails closed (another process may have turned maintenance on)
    MaintenanceMode.reset_cache!
    refute MaintenanceMode.enabled?
    MaintenanceMode.instance_variable_set(:@cached_until, 0.0)
    PlatformMaintenanceState.stub(:find_by, ->(*_args, **_kwargs) { raise timeout_error }) do
      state = MaintenanceMode.current
      assert state.enabled?
      assert state.unknown?

      get "/api/v1/maintenance"
      assert_response :ok
      assert_equal true, response.parsed_body["active"]
      assert_equal true, response.parsed_body["unknown"]

      with_clerk_user(@student) do
        patch "/api/v1/profile", params: { handle: "cachedoffleak" }, headers: auth_headers, as: :json
        assert_response :service_unavailable
        assert_equal "maintenance", response.parsed_body["error"]
      end
    end

    # 3. Cached ON + subsequent statement timeout or ConnectionNotEstablished keeps cached ON (preserving ends_at, unknown: false)
    ends_at = Time.utc(2026, 12, 2, 4, 30, 0)
    MaintenanceMode.enable!(reason: "OK B", ends_at: ends_at, updated_by: "leon")
    assert MaintenanceMode.enabled?

    MaintenanceMode.instance_variable_set(:@cached_until, 0.0)
    PlatformMaintenanceState.stub(:find_by, ->(*_args, **_kwargs) { raise timeout_error }) do
      assert MaintenanceMode.enabled?
      refute MaintenanceMode.current.unknown?
      with_clerk_user(@student) do
        patch "/api/v1/profile", params: { handle: "timeoutleak" }, headers: auth_headers, as: :json
        assert_response :service_unavailable
        assert_equal "maintenance", response.parsed_body["error"]
      end
      get "/api/v1/maintenance"
      assert_response :ok
      assert_equal true, response.parsed_body["active"]
      assert_equal ends_at.iso8601, response.parsed_body["ends_at"]
      assert_nil response.parsed_body["unknown"]
    end

    MaintenanceMode.instance_variable_set(:@cached_until, 0.0)
    PlatformMaintenanceState.stub(:find_by, ->(*_args, **_kwargs) { raise ActiveRecord::ConnectionNotEstablished, "neon hiccup" }) do
      assert MaintenanceMode.enabled?
      get "/api/v1/maintenance"
      assert_response :ok
      assert_equal true, response.parsed_body["active"]
      assert_nil response.parsed_body["unknown"]
    end

    # 4. Only PG::UndefinedTable (table missing, pre-migration rolling deploy) falls back to OFF
    MaintenanceMode.instance_variable_set(:@cached_until, 0.0)
    undefined_table_error = begin
      begin
        raise PG::UndefinedTable, 'ERROR: relation "platform_maintenance_states" does not exist'
      rescue PG::UndefinedTable
        raise ActiveRecord::StatementInvalid, "relation does not exist"
      end
    rescue ActiveRecord::StatementInvalid => wrapped
      wrapped
    end
    PlatformMaintenanceState.stub(:find_by, ->(*_args, **_kwargs) { raise undefined_table_error }) do
      refute MaintenanceMode.enabled?
      get "/api/v1/maintenance"
      assert_response :ok
      assert_equal false, response.parsed_body["active"]
      assert_nil response.parsed_body["unknown"]
    end
  end

  test "GET endpoints perform zero DB writes during maintenance while returning normal responses" do
    curriculum = Curriculum.create!(name: "Maint Read Curriculum", status: :active)
    mod = CurriculumModule.create!(curriculum: curriculum, name: "Module 1", position: 1)
    lesson = Lesson.create!(curriculum_module: mod, title: "Lesson 1", position: 1, release_day: 0, published: true)
    cohort = Cohort.create!(
      name: "Maint Cohort",
      curriculum: curriculum,
      start_date: 1.week.ago.to_date,
      status: :active,
      course_delivery: :self_paced,
      self_paced_access_months: 6,
      self_paced_support_weeks: 4,
      settings: { "features" => { "announcements" => true } }
    )
    enrollment = Enrollment.create!(user: @student, cohort: cohort, status: :active, joined_at: nil, first_opened_at: nil)
    ModuleAssignment.create!(enrollment: enrollment, curriculum_module: mod, unlocked: true)
    announcement = Announcement.create!(
      title: "Maint Notice",
      body: "Read-only during window",
      audience: :cohort,
      cohort: cohort,
      author: @admin,
      status: :published,
      published_at: 1.hour.ago
    )
    notification = Notification.create!(
      user: @student,
      actor: @admin,
      notifiable: announcement,
      notification_type: :announcement,
      title: announcement.title,
      body: announcement.body,
      path: "/announcements/#{announcement.id}",
      read_at: nil
    )
    hb_token, raw_hb_token = HomeBaseToken.issue!(user: @admin)
    hb_token.update_column(:last_used_at, 1.day.ago)
    hb_last_used_before = hb_token.reload.last_used_at

    # Ensure SchoolSetting row 1 exists before enabling maintenance
    SchoolSetting.current.update!(features: { "announcements" => true })

    MaintenanceMode.enable!(reason: "OK B", updated_by: "leon")

    assert_zero_sql_writes("GET /api/v1/announcements/:id") do
      with_clerk_user(@student) do
        get "/api/v1/announcements/#{announcement.id}", headers: auth_headers
        assert_response :ok
        assert_equal announcement.id, response.parsed_body.dig("announcement", "id")
      end
    end
    assert_nil notification.reload.read_at

    assert_zero_sql_writes("GET /api/v1/cohorts/:id/home") do
      with_clerk_user(@student) do
        get "/api/v1/cohorts/#{cohort.id}/home", headers: auth_headers
        assert_response :ok
        assert_equal cohort.id, response.parsed_body.dig("home", "cohort", "id")
      end
    end
    assert_nil enrollment.reload.joined_at

    assert_zero_sql_writes("GET /api/v1/weekly_plan") do
      with_clerk_user(@student) do
        get "/api/v1/weekly_plan", params: { cohort_id: cohort.id }, headers: auth_headers
        assert_response :ok
        assert_equal true, response.parsed_body.dig("weekly_plan", "enrolled")
      end
    end
    assert_nil enrollment.reload.joined_at
    assert_nil enrollment.reload.first_opened_at

    assert_zero_sql_writes("GET /api/v1/dashboard") do
      with_clerk_user(@student) do
        get "/api/v1/dashboard", params: { cohort_id: cohort.id }, headers: auth_headers
        assert_response :ok
        assert_equal true, response.parsed_body.dig("dashboard", "enrolled")
      end
    end
    assert_nil enrollment.reload.joined_at
    assert_nil enrollment.reload.first_opened_at

    assert_zero_sql_writes("GET /api/v1/lessons/:id") do
      with_clerk_user(@student) do
        get "/api/v1/lessons/#{lesson.id}", params: { cohort_id: cohort.id }, headers: auth_headers
        assert_response :ok
        assert_equal lesson.id, response.parsed_body.dig("lesson", "id")
      end
    end
    assert_nil enrollment.reload.first_opened_at

    assert_zero_sql_writes("GET /api/v1/home_base/digest") do
      get "/api/v1/home_base/digest", headers: { "Authorization" => "Bearer #{raw_hb_token}" }
      assert_response :ok
      assert_equal "true", response.headers["X-Maintenance-Mode"]
      assert response.parsed_body.key?("generated_at")
    end
    assert_equal hb_last_used_before, hb_token.reload.last_used_at
  end

  test "observer GET under school activation skips SchoolAccessAudit writes and logs skip during maintenance" do
    school = School.csg || School.create!(id: School::CSG_ID, slug: School::CSG_SLUG, name: "Code School of Guam", time_zone: "UTC")
    SchoolSetting.current.update!(school_id: school.id, features: { "grade_progress_csv" => true })
    ENV["ACTIVE_SCHOOL_SLUGS"] = school.slug

    observer = User.create!(
      clerk_id: "clerk_maint_observer",
      email: "maint-observer@example.test",
      first_name: "Olive",
      last_name: "Observer",
      role: :student
    )
    ClerkIdentity.create!(user: observer, issuer: "https://test.clerk.invalid", clerk_user_id: observer.clerk_id, last_seen_at: 2.hours.ago)
    SchoolMembership.create!(school: school, user: observer, role: :observer, state: :active)
    ObserverAcknowledgement.create!(school: school, user: observer, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)

    curriculum = Curriculum.create!(name: "Observer Maint Curriculum", status: :active, school_id: school.id)
    cohort = Cohort.create!(
      name: "Observer Maint Cohort",
      curriculum: curriculum,
      school_id: school.id,
      start_date: 1.week.ago.to_date,
      status: :active,
      settings: { "features" => { "grade_progress_csv" => true } }
    )

    MaintenanceMode.enable!(reason: "OK B", updated_by: "leon")

    log_io = StringIO.new
    original_logger = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(log_io)
    begin
      assert_no_difference "SchoolAccessAudit.count" do
        assert_zero_sql_writes("observer GET /api/v1/cohorts/:id/grade_progress") do
          with_clerk_user(observer) do
            get "/api/v1/cohorts/#{cohort.id}/grade_progress", headers: auth_headers.merge("X-School-Slug" => school.slug)
            assert_response :ok
          end
        end
      end
    ensure
      Rails.logger = original_logger
    end

    assert_includes log_io.string, "[MaintenanceMode] observer_access_audit_skipped"
    assert_includes log_io.string, "kind=grade_progress_csv"
  end

  test "stale DB read in current does not overwrite a newer cached ON state from enable!" do
    MaintenanceMode.reset_cache!
    injected = false
    original_find_by = PlatformMaintenanceState.method(:find_by)

    PlatformMaintenanceState.stub(:find_by, ->(*args, **kwargs) {
      if !injected
        injected = true
        # Simulate another thread calling enable! while this reader's DB lookup was in flight.
        MaintenanceMode.send(:cache_state!, MaintenanceMode::State.new(
          enabled: true,
          reason: "Concurrent enable",
          ends_at: nil,
          retry_after_seconds: 300,
          updated_by: "leon",
          enabled_at: Time.current,
          disabled_at: nil,
          updated_at: Time.current
        ).freeze)
        # Return stale OFF snapshot from before enable! committed.
        return nil
      end
      original_find_by.call(*args, **kwargs)
    }) do
      state = MaintenanceMode.current
      assert state.enabled?, "stale OFF DB load must not overwrite newer cached ON state"
      assert_equal "Concurrent enable", state.reason
    end

    # Subsequent cached read must still observe ON, not the stale OFF load.
    assert MaintenanceMode.enabled?
    assert_equal "Concurrent enable", MaintenanceMode.current.reason
  end

  test "concurrent cache misses under the same generation do not let an older OFF read overwrite a newer ON read" do
    MaintenanceMode.reset_cache!
    original_find_by = PlatformMaintenanceState.method(:find_by)
    calls = 0

    PlatformMaintenanceState.stub(:find_by, ->(*args, **kwargs) {
      calls += 1
      if calls == 1
        # Simulate a second concurrent cache miss that starts after this one and
        # finishes first with an ON record from PostgreSQL (same cache generation).
        MaintenanceMode.current(refresh: true)
        return nil
      end
      if calls == 2
        return PlatformMaintenanceState.new(
          id: PlatformMaintenanceState::SINGLETON_ID,
          enabled: true,
          reason: "Newer concurrent miss ON",
          retry_after_seconds: 300,
          updated_by: "leon",
          enabled_at: Time.current,
          updated_at: Time.current
        )
      end
      original_find_by.call(*args, **kwargs)
    }) do
      state = MaintenanceMode.current
      assert state.enabled?, "older cache-miss OFF read must not overwrite newer cache-miss ON read"
      assert_equal "Newer concurrent miss ON", state.reason
    end

    assert MaintenanceMode.enabled?
    assert_equal "Newer concurrent miss ON", MaintenanceMode.current.reason
  end

  test "legacy paused enrollment skips capture on GET during maintenance but captures before an exempt owner edit" do
    curriculum = Curriculum.create!(name: "Maint Paused Curriculum", status: :active)
    mod = CurriculumModule.create!(curriculum: curriculum, name: "Week 1", position: 0, day_offset: 0, schedule_days: "daily", total_days: 5)
    lesson = Lesson.create!(
      curriculum_module: mod,
      title: "Paused Snapshot Lesson",
      lesson_type: :reading,
      position: 0,
      release_day: 0,
      published: true
    )
    lesson.update_columns(created_at: 40.days.ago)
    cohort = Cohort.create!(
      name: "Maint Paused Cohort",
      curriculum: curriculum,
      start_date: 30.days.ago.to_date,
      status: :active
    )

    paused_student = User.create!(
      clerk_id: "clerk_paused_maint",
      email: "paused_maint@example.com",
      first_name: "Paused",
      last_name: "Student",
      role: :student
    )
    ClerkIdentity.create!(
      user: paused_student,
      issuer: "https://test.clerk.invalid",
      clerk_user_id: paused_student.clerk_id,
      last_seen_at: 2.hours.ago
    )
    paused_student.update_column(:last_seen_at, 2.hours.ago)

    enrollment = Enrollment.create!(
      user: paused_student,
      cohort: cohort,
      status: :paused,
      enrolled_at: 30.days.ago,
      paused_at: 1.day.ago,
      read_cutoff_at: 1.day.ago
    )
    # Simulate a legacy row paused before paused_lesson_ids existed.
    enrollment.update_columns(paused_lesson_ids: nil, paused_library_cutoff_at: nil)
    assignment = ModuleAssignment.create!(
      enrollment: enrollment,
      curriculum_module: mod,
      unlocked: true
    )
    assignment.update_columns(created_at: 30.days.ago, updated_at: 30.days.ago, availability_changed_at: 30.days.ago)

    MaintenanceMode.enable!(reason: "OK B", updated_by: "leon")

    with_clerk_user(paused_student) do
      assert_zero_sql_writes("GET /api/v1/lessons/:id (paused student)") do
        get "/api/v1/lessons/#{lesson.id}", params: { cohort_id: cohort.id }, headers: auth_headers
        assert_response :success
      end
    end
    assert_nil enrollment.reload.paused_lesson_ids

    # Exempt platform owner edit must still snapshot the legacy paused row before changing release_day.
    with_clerk_user(@owner) do
      patch "/api/v1/lessons/#{lesson.id}",
        params: { release_day: 2, base_updated_at: lesson.reload.updated_at.iso8601(6) },
        headers: auth_headers,
        as: :json
      assert_response :success
    end

    enrollment.reload
    assert_not_nil enrollment.paused_lesson_ids
    assert_includes enrollment.paused_lesson_ids, lesson.id
    assert_not_nil enrollment.paused_library_cutoff_at
  end

  test "GET /api/v1/direct_conversations/available_users skips lazy workspace creation during maintenance" do
    curriculum = Curriculum.create!(name: "Maint DM Curriculum", status: :active)
    cohort_without_workspace = Cohort.create!(
      name: "Maintenance No Workspace Cohort",
      curriculum: curriculum,
      start_date: Date.current - 7.days,
      status: :active
    )
    cohort_without_workspace.workspace&.destroy!
    cohort_without_workspace.reload
    assert_nil cohort_without_workspace.workspace

    Enrollment.create!(user: @student, cohort: cohort_without_workspace, status: :active, enrolled_at: 1.week.ago)
    outsider = User.create!(
      clerk_id: "clerk_outsider_maint",
      email: "outsider_maint@example.com",
      first_name: "Outside",
      last_name: "Student",
      role: :student
    )
    ClerkIdentity.create!(
      user: outsider,
      issuer: "https://test.clerk.invalid",
      clerk_user_id: outsider.clerk_id,
      last_seen_at: 2.hours.ago
    )
    outsider.update_column(:last_seen_at, 2.hours.ago)

    MaintenanceMode.enable!(reason: "OK B", updated_by: "leon")

    with_clerk_user(@student) do
      assert_no_difference [ "Workspace.count", "Channel.count" ] do
        assert_zero_sql_writes("GET /api/v1/direct_conversations/available_users") do
          get "/api/v1/direct_conversations/available_users",
            params: { cohort_id: cohort_without_workspace.id },
            headers: auth_headers
          assert_response :success
        end
      end
      assert_equal [], response.parsed_body["users"]
    end

    with_clerk_user(outsider) do
      assert_no_difference [ "Workspace.count", "Channel.count" ] do
        get "/api/v1/direct_conversations/available_users",
          params: { cohort_id: cohort_without_workspace.id },
          headers: auth_headers
        assert_response :forbidden
      end
    end
  end

  test "scheduled:tick exits cleanly with a log line without running tasks while maintenance is on" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("scheduled:tick")
    Rake::Task["scheduled:tick"].reenable
    MaintenanceMode.enable!(reason: "OK B", updated_by: "leon")

    tick_constructed = false
    ScheduledTick.stub(:new, ->(*_args, **_kwargs) { tick_constructed = true; raise "should not run" }) do
      out, = capture_io { Rake::Task["scheduled:tick"].invoke }
      assert_includes out, "[ScheduledTick] skipped_during_maintenance"
    end
    refute tick_constructed
  end

  test "action cable rejects non-owner token consumption without writing and suppresses non-owner typing" do
    student_token = CableToken.issue_for(@student)
    owner_token = CableToken.issue_for(@owner)
    student_nonce = CableTokenNonce.find_by!(user: @student)

    MaintenanceMode.enable!(reason: "OK B", updated_by: "leon")

    assert_nil CableToken.consume(student_token)
    assert_nil student_nonce.reload.used_at

    assert_equal @owner, CableToken.consume(owner_token)

    broadcast_called = false
    MessageTypingBroadcastService.stub(:call, ->(**) { broadcast_called = true }) do
      channel = UserMessagesChannel.allocate
      channel.define_singleton_method(:current_user) { @student }
      channel.instance_variable_set(:@student, @student)
      channel.typing({ "target_type" => "channel", "target_id" => 1, "active" => true })
    end
    refute broadcast_called
  end

  test "rake tasks maintenance:on, maintenance:status, and maintenance:off are idempotent and log who and when" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("maintenance:on")
    %w[maintenance:on maintenance:status maintenance:off].each { |name| Rake::Task[name].reenable }

    ENV["REASON"] = "OK B production migration"
    ENV["DURATION_MINUTES"] = "90"
    ENV["RETRY_AFTER"] = "300"
    ENV["OPERATOR"] = "leon-test"

    on_out, = capture_io { Rake::Task["maintenance:on"].invoke }
    assert_includes on_out, "status=ON"
    assert_includes on_out, "OK B production migration"
    assert_includes on_out, "leon-test"
    first_enabled_at = PlatformMaintenanceState.find(1).enabled_at
    assert_not_nil first_enabled_at

    # Idempotent second invocation preserves original enabled_at
    Rake::Task["maintenance:on"].reenable
    on_again_out, = capture_io { Rake::Task["maintenance:on"].invoke }
    assert_includes on_again_out, "already enabled"
    assert_equal first_enabled_at, PlatformMaintenanceState.find(1).enabled_at

    status_out, = capture_io { Rake::Task["maintenance:status"].invoke }
    assert_includes status_out, "status=ON"
    assert_includes status_out, "enabled:             true"

    off_out, = capture_io { Rake::Task["maintenance:off"].invoke }
    assert_includes off_out, "status=OFF"
    refute MaintenanceMode.status.enabled?

    # Idempotent second off invocation
    Rake::Task["maintenance:off"].reenable
    off_again_out, = capture_io { Rake::Task["maintenance:off"].invoke }
    assert_includes off_again_out, "already disabled"
  end

  private

  def auth_headers
    { "Authorization" => "Bearer test_token" }
  end

  def assert_zero_sql_writes(label)
    writes = []
    subscriber = ->(_name, _start, _finish, _id, payload) do
      sql = payload[:sql].to_s.strip
      next if payload[:name] == "SCHEMA"
      writes << sql if sql.match?(/\A(INSERT|UPDATE|DELETE)\b/i)
    end
    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") { yield }
    assert_empty writes, "#{label} performed unexpected SQL writes during maintenance: #{writes.inspect}"
  end

  def with_clerk_user(user, &block)
    decoded = {
      "sub" => user.clerk_id,
      "iss" => "https://test.clerk.invalid",
      "email" => user.email,
      "first_name" => user.first_name,
      "last_name" => user.last_name
    }
    ClerkAuth.stub(:verify, decoded, &block)
  end
end
