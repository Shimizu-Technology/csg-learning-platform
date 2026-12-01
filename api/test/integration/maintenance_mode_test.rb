require "test_helper"
require "base64"
require "openssl"
require "rake"
require "minitest/mock"

class MaintenanceModeTest < ActionDispatch::IntegrationTest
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
      assert_nil response.headers["X-Maintenance-Mode"]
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
    end
    assert_equal student_seen_before, @student.reload.last_seen_at
    assert_equal identity_seen_before, @student.clerk_identities.first.reload.last_seen_at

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
      assert_nil response.headers["X-Maintenance-Mode"]
      assert_equal "samback", @student.reload.handle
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

  test "github webhook accepts and stages verified deliveries during maintenance without mutating domain tables" do
    secret = "gh_maint_secret_123"
    ENV["GITHUB_APP_WEBHOOK_SECRET"] = secret
    MaintenanceMode.enable!(reason: "OK B", updated_by: "leon")

    payload = JSON.generate(
      action: "completed",
      installation: { id: 99_001 },
      repository: { id: 88_001, full_name: "csg/student-repo" },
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
