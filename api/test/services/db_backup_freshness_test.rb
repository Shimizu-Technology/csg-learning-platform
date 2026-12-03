require "test_helper"
require "minitest/mock"

class DbBackupFreshnessTest < ActiveSupport::TestCase
  setup do
    @previous_env = ENV.to_h.slice("DB_BACKUP_BUCKET", "DB_BACKUP_PREFIX", "DB_BACKUP_MAX_AGE_HOURS")
    ENV["DB_BACKUP_BUCKET"] = "backup-test"
    ENV.delete("DB_BACKUP_PREFIX")
    ENV.delete("DB_BACKUP_MAX_AGE_HOURS")
    @client = Aws::S3::Client.new(stub_responses: true)
    @now = Time.utc(2026, 12, 3, 0, 30)
    @alerts = []
  end

  teardown do
    %w[DB_BACKUP_BUCKET DB_BACKUP_PREFIX DB_BACKUP_MAX_AGE_HOURS].each { |name| ENV[name] = @previous_env[name] }
  end

  test "checks both UTC dates and accepts a fresh backup on a later page" do
    @client.stub_responses(:list_objects_v2, [
      { is_truncated: true, next_continuation_token: "next", contents: [] },
      { contents: [ { last_modified: @now - 2.hours } ] },
      { contents: [ { last_modified: @now - 27.hours } ] }
    ])

    assert_equal({ claimed: 1, sent: 0, failed: 0 }, check)
    assert_empty @alerts
    assert_equal [
      "db-backups/neon-production/2026/12/03/",
      "db-backups/neon-production/2026/12/03/",
      "db-backups/neon-production/2026/12/02/"
    ], @client.api_requests.map { |request| request[:params][:prefix] }
  end

  test "alerts when the newest backup is older than the maximum age" do
    @client.stub_responses(:list_objects_v2, contents: [ { last_modified: @now - 27.hours } ])
    assert_equal 1, check[:sent]
    assert_equal "CSG DB backup is stale", @alerts.sole.fetch(:subject)
    assert_includes @alerts.sole.fetch(:text), "Maximum age is 26 hours"
  end

  test "alerts when no backup exists" do
    @client.stub_responses(:list_objects_v2, contents: [])
    assert_equal 1, check[:sent]
    assert_includes @alerts.sole.fetch(:text), "No backups were found"
  end

  test "skips an unset bucket" do
    ENV.delete("DB_BACKUP_BUCKET")
    assert_equal 0, check[:claimed]
    assert_empty @client.api_requests
    assert_empty @alerts
  end

  test "rate limits alerts across instances for six hours" do
    @client.stub_responses(:list_objects_v2, contents: [])
    assert_equal 1, check[:sent]
    assert_equal 0, check(@now + 6.hours - 1.second)[:sent]
    assert_equal 1, check(@now + 6.hours)[:sent]
    assert_equal 2, @alerts.size
  end

  private

  def check(now = @now)
    metrics = { claimed: 0, sent: 0, failed: 0 }
    OpsAlerts.stub(:deliver, ->(**alert) { @alerts << alert; :sent }) do
      DbBackupFreshness.new(client: @client).call(now: now, metrics: metrics)
    end
    metrics
  end
end
