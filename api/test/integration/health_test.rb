require "test_helper"

class HealthTest < ActionDispatch::IntegrationTest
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
      ScheduledTaskRun.create!(name: "scheduled_updates", last_succeeded_at: 2.hours.ago,
        last_attempted_at: 17.minutes.ago, last_result: { status: "error" })
      ScheduledTaskRun.create!(name: "expo_push_receipts", last_succeeded_at: 17.minutes.ago)

      get "/api/v1/ready"

      assert_response :success
      assert_equal "ok", response.parsed_body.fetch("status")
      assert_equal({ "status" => "stale", "age_seconds" => 7_200 }, response.parsed_body.fetch("scheduler"))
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
    original_where = ScheduledTaskRun.method(:where)
    ScheduledTaskRun.define_singleton_method(:where) do |**_conditions|
      raise ActiveRecord::StatementInvalid, "sensitive storage details"
    end

    get "/api/v1/ready"

    assert_response :success
    assert_equal "ok", response.parsed_body.fetch("status")
    assert_equal({ "status" => "stale", "age_seconds" => nil }, response.parsed_body.fetch("scheduler"))
    assert_not_includes response.body, "sensitive"
  ensure
    ScheduledTaskRun.define_singleton_method(:where, original_where)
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
    assert_equal(
      { "status" => "unavailable", "checks" => { "database" => "failed" } },
      JSON.parse(response.body)
    )
    assert_not_includes response.body, "sensitive"
  ensure
    ActiveRecord::Base.define_singleton_method(:connection, original_connection) if original_connection
  end
end
