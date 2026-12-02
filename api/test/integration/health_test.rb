require "test_helper"
require "minitest/mock"

class HealthTest < ActionDispatch::IntegrationTest
  setup { @original_render_commit = ENV["RENDER_GIT_COMMIT"] }
  teardown { ENV["RENDER_GIT_COMMIT"] = @original_render_commit }

  test "health and readiness report the short Render commit" do
    assert_revision "abc123de", for_commit: "abc123def4567890abc123def4567890abc123de"
  end

  test "health and readiness report unknown for a missing or blank Render commit" do
    [ nil, "", "  " ].each do |commit|
      assert_revision "unknown", for_commit: commit
    end
  end

  test "health and readiness reject invalid Render commits" do
    [ "abc123deZ", "ABC123DE", "abc123d", "abc123de\n", "abc123de\xFF" ].each do |commit|
      assert_revision "unknown", for_commit: commit
    end
  end

  test "other endpoints and HEAD requests do not expose the revision" do
    get "/api/v1/session"
    assert_response :unauthorized
    assert_nil response.headers["X-App-Revision"]

    get "/up"
    assert_response :success
    assert_nil response.headers["X-App-Revision"]

    [ "/health", "/api/v1/ready" ].each do |path|
      head path
      assert_response :success
      assert_nil response.headers["X-App-Revision"]
    end
  end

  test "health reports process liveness without touching the database" do
    original_connection = ActiveRecord::Base.method(:connection)
    ActiveRecord::Base.define_singleton_method(:connection) do
      raise "health must not connect to the database"
    end

    get "/health"

    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_equal({ "status" => "ok" }, JSON.parse(response.body))
  ensure
    ActiveRecord::Base.define_singleton_method(:connection, original_connection) if original_connection
  end

  test "readiness checks dependencies without exposing internals" do
    travel_to Time.utc(2026, 11, 29, 4, 17) do
      ScheduledTaskRun.create!(name: "scheduled_updates", last_succeeded_at: 17.minutes.ago,
        last_result: { sent: 42 })
      ScheduledTaskRun.create!(name: "expo_push_receipts", last_succeeded_at: 18.minutes.ago)

      get "/api/v1/ready"

      assert_response :success
      assert_equal "no-store", response.headers["Cache-Control"]
      assert_equal(
        {
          "status" => "ok",
          "checks" => { "database" => "ok", "queue" => "not_required" },
          "scheduler" => { "status" => "ok", "age_seconds" => 1_080 }
        },
        JSON.parse(response.body)
      )
    end
  end

  test "a recent failed attempt does not hide a stale success or change readiness" do
    travel_to Time.utc(2026, 11, 29, 4, 17) do
      update_run = ScheduledTaskRun.create!(name: "scheduled_updates", last_succeeded_at: 135.minutes.ago + 1.second,
        last_attempted_at: 17.minutes.ago, last_result: { status: "error" })
      ScheduledTaskRun.create!(name: "expo_push_receipts", last_succeeded_at: 17.minutes.ago)

      get "/api/v1/ready"
      assert_response :success
      assert_equal({ "status" => "ok", "age_seconds" => 8_099 }, response.parsed_body.fetch("scheduler"))

      update_run.update!(last_succeeded_at: 135.minutes.ago)
      get "/api/v1/ready"
      assert_response :success
      assert_equal "ok", response.parsed_body.fetch("status")
      assert_equal({ "status" => "stale", "age_seconds" => 8_100 }, response.parsed_body.fetch("scheduler"))
    end
  end

  test "readiness reports unknown age for missing or never-successful checkpoints" do
    ScheduledTaskRun.create!(name: "scheduled_updates", last_succeeded_at: 17.minutes.ago)

    get "/api/v1/ready"
    assert_response :success
    assert_equal({ "status" => "stale", "age_seconds" => nil }, response.parsed_body.fetch("scheduler"))

    ScheduledTaskRun.create!(name: "expo_push_receipts", last_attempted_at: 17.minutes.ago)

    get "/api/v1/ready"
    assert_response :success
    assert_equal({ "status" => "stale", "age_seconds" => nil }, response.parsed_body.fetch("scheduler"))
  end

  test "an unreadable scheduler checkpoint does not change readiness" do
    unavailable = ->(**) { raise ActiveRecord::StatementInvalid, "sensitive storage details" }
    ScheduledTaskRun.stub(:where, unavailable) { get "/api/v1/ready" }

    assert_response :success
    assert_equal "ok", response.parsed_body.fetch("status")
    assert_equal({ "status" => "stale", "age_seconds" => nil }, response.parsed_body.fetch("scheduler"))
    assert_not_includes response.body, "sensitive"
  end

  test "readiness returns service unavailable when the database is unavailable" do
    unavailable_connection = Object.new
    unavailable_connection.define_singleton_method(:select_value) do |_query|
      raise ActiveRecord::ConnectionNotEstablished, "database host with sensitive details"
    end

    original_connection = ActiveRecord::Base.method(:connection)
    ActiveRecord::Base.define_singleton_method(:connection) { unavailable_connection }
    get "/api/v1/ready"

    assert_response :service_unavailable
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_equal AppRevision.current, response.headers["X-App-Revision"]
    assert_equal(
      { "status" => "unavailable", "checks" => { "database" => "failed" } },
      JSON.parse(response.body)
    )
    assert_not_includes response.body, "sensitive"
  ensure
    ActiveRecord::Base.define_singleton_method(:connection, original_connection) if original_connection
  end

  private

  def assert_revision(expected, for_commit:)
    ENV["RENDER_GIT_COMMIT"] = for_commit

    AppRevision.stub(:current, AppRevision.from_env(ENV)) do
      [ "/health", "/api/v1/ready" ].each do |path|
        get path
        assert_response :success
        assert_equal expected, response.headers["X-App-Revision"]
      end
    end
  end
end
