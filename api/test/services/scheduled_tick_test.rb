require "test_helper"
require "stringio"
require_relative "../support/non_transactional_test_cleanup"

class ScheduledTickTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper
  setup do
    @log = StringIO.new
    @logger = ActiveSupport::Logger.new(@log)
    @calls = []
    @daily = ScheduledTick::Task.new(name: "daily_probe", daily_hour: 8, call: ->(now, last) { @calls << [ now, last ] })
    @hourly = ScheduledTick::Task.new(name: "hourly_probe", daily_hour: nil, call: ->(*) { @calls << :hourly })
  end

  test "daily work waits for school 8am, catches up after missed days and runs once per school day" do
    first = Time.utc(2026, 11, 16, 21, 59) # Nov 17 07:59 Guam
    assert tick(first, [ @daily ])
    assert_empty @calls
    assert tick(first + 1.minute, [ @daily ])
    assert tick(first + 3.hours, [ @daily ])
    assert_equal 1, @calls.size
    assert tick(first + 2.days + 1.minute, [ @daily ])
    assert_equal 2, @calls.size
    assert_equal Date.new(2026, 11, 17), @calls.last.last
    assert_equal Date.new(2026, 11, 19), ScheduledTaskRun.find_by!(name: @daily.name).last_school_date
  end

  test "Guam midnight advances the school date while UTC is still yesterday in winter and summer" do
    [ 1, 7 ].each do |month|
      daily = ScheduledTick::Task.new(name: "midnight_#{month}", daily_hour: 0, call: ->(*) { @calls << month })
      midnight = Time.utc(2026, month, 15, 14)
      assert tick(midnight - 1.second, [ daily ])
      assert tick(midnight, [ daily ])
      assert tick(midnight + 9.hours, [ daily ])
      assert_equal 2, @calls.count(month)
      assert_equal Date.new(2026, month, 16), ScheduledTaskRun.find_by!(name: daily.name).last_school_date
    end
  end

  test "daily cadence follows a DST zone's local 8am rather than 24 elapsed hours" do
    previous = Rails.application.config.x.school.time_zone
    Rails.application.config.x.school.time_zone = "America/New_York"
    assert tick(Time.utc(2026, 3, 7, 13), [ @daily ])
    assert tick(Time.utc(2026, 3, 8, 11, 59), [ @daily ])
    assert_equal 1, @calls.size
    assert tick(Time.utc(2026, 3, 8, 12), [ @daily ])
    assert_equal 2, @calls.size
  ensure
    Rails.application.config.x.school.time_zone = previous
  end

  test "active Chicago and CSG unlocks use independent school dates across both 2027 DST changes" do
    original_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    chicago = School.create!(name: "Chicago unlocks", slug: "chicago-unlocks", time_zone: "America/Chicago")
    csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: Rails.application.config.x.school.time_zone)
    ENV["ACTIVE_SCHOOL_SLUGS"] = [ csg.slug, chicago.slug ].join(",")
    unlock = ScheduledTick::TASKS.find { |task| task.name == "daily_unlocks" }
    probe = unlock.with(call: ->(now, last_date, _metrics, school) { @calls << [ now, last_date, school.id ] })
    chicago_key = ScheduledTaskRun.task_key(unlock.name, school_id: chicago.id)

    [ [ Time.utc(2027, 3, 14, 12), 23.hours ], [ Time.utc(2027, 11, 7, 13), 25.hours ] ].each do |instant, interval|
      assert tick(instant - interval, [ probe ])
      assert tick(instant - 1.second, [ probe ])
      chicago_calls = @calls.count { |call| call.last == chicago.id }
      assert_equal (instant - 1.day).to_date, ScheduledTaskRun.find_by!(name: chicago_key).last_school_date
      assert tick(instant, [ probe ])
      assert tick(instant + 1.hour, [ probe ])
      assert_equal chicago_calls + 1, @calls.count { |call| call.last == chicago.id }
      assert_equal [ instant, (instant - 1.day).to_date, chicago.id ], @calls.select { |call| call.last == chicago.id }.last
      assert_equal instant.to_date, ScheduledTaskRun.find_by!(name: chicago_key).last_school_date
    end
    assert ScheduledTaskRun.exists?(name: ScheduledTaskRun.task_key(unlock.name, school_id: csg.id))
    assert_not ScheduledTaskRun.exists?(name: unlock.name)
  ensure
    ENV["ACTIVE_SCHOOL_SLUGS"] = original_slugs
  end

  test "an invalid school zone records an error and leaves valid school runs intact" do
    original_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    invalid = School.create!(name: "Invalid schedule zone", slug: "invalid-schedule-zone", time_zone: "America/Chicago")
    invalid.update_columns(time_zone: "Invalid/Zone")
    valid = School.create!(name: "Valid schedule zone", slug: "valid-schedule-zone", time_zone: "America/Chicago")
    ENV["ACTIVE_SCHOOL_SLUGS"] = [ invalid.slug, valid.slug ].join(",")
    probe = ScheduledTick::Task.new(name: "daily_unlocks", daily_hour: 7, call: ->(*) { @calls << :called })

    invalid_key = ScheduledTaskRun.task_key(probe.name, school_id: invalid.id)
    previous_date = Date.new(2027, 3, 13)
    invalid_run = ScheduledTaskRun.create!(name: invalid_key, last_school_date: previous_date)
    now = Time.utc(2027, 3, 14, 12)

    assert_not tick(now, [ probe ])
    invalid_run.reload
    assert_equal [ invalid_key, "error" ], invalid_run.last_result.values_at("name", "status")
    assert_equal previous_date, invalid_run.last_school_date
    assert_equal now, invalid_run.last_attempted_at
    assert_equal [ :called ], @calls
  ensure
    ENV["ACTIVE_SCHOOL_SLUGS"] = original_slugs
  end

  test "hourly work is checkpointed once per slot and missed slots coalesce" do
    now = Time.utc(2026, 11, 17, 1)
    assert tick(now, [ @hourly ])
    assert tick(now + 59.minutes, [ @hourly ])
    assert_equal [ :hourly ], @calls
    assert tick(now + 3.hours, [ @hourly ])
    assert_equal [ :hourly, :hourly ], @calls
  end

  test "dry run reports due work without task calls or checkpoint writes" do
    assert_no_difference("ScheduledTaskRun.count") do
      assert tick(Time.utc(2026, 11, 17), [ @daily, @hourly ], dry_run: true)
    end
    assert_empty @calls
    assert_includes @log.string, '"status":"would_run"'
    assert_equal 1, @log.string.lines.size
  end

  test "a failing task leaves its checkpoint unchanged, runs the others and returns failure" do
    failing = ScheduledTick::Task.new(name: "failure_probe", daily_hour: nil, call: ->(*) { raise "provider unavailable" })
    assert_not tick(Time.utc(2026, 11, 17), [ failing, @hourly ])
    assert_nil ScheduledTaskRun.find_by!(name: failing.name).last_succeeded_at
    assert_equal "error", ScheduledTaskRun.find_by!(name: failing.name).last_result["status"]
    assert ScheduledTaskRun.find_by(name: @hourly.name)
    assert_equal [ :hourly ], @calls
    assert_includes @log.string, '"error":"RuntimeError"'
    assert_equal 1, @log.string.lines.size
  end

  test "an unexpected exception inside cohort_emails is isolated from locked and unlocked tasks" do
    now = Time.utc(2026, 11, 17, 10)
    locked_task = ScheduledTick::Task.new(name: "cohort_iso_locked", daily_hour: nil, hold_lock: true, call: ->(*) { @calls << :locked })
    earlier_unlocked = ScheduledTick::Task.new(name: "cohort_iso_unlocked_before", daily_hour: nil, hold_lock: false, call: ->(*) { @calls << :unlocked_before })
    later_unlocked = ScheduledTick::Task.new(name: "cohort_iso_unlocked_after", daily_hour: nil, hold_lock: false, call: ->(*) { @calls << :unlocked_after })

    exploding_runner = Object.new
    exploding_runner.define_singleton_method(:call) { |**| raise StandardError, "unexpected cohort email boom" }

    previous_disabled = ENV["COHORT_EMAIL_TICK_DISABLED"]
    ENV.delete("COHORT_EMAIL_TICK_DISABLED")

    CohortEmails::TickRunner.stub(:new, ->(*, **) { exploding_runner }) do
      assert_not tick(now, [ locked_task, earlier_unlocked, ScheduledTick::COHORT_EMAILS_TASK, later_unlocked ])
    end

    assert_equal %i[locked unlocked_before unlocked_after], @calls
    [ locked_task, earlier_unlocked, later_unlocked ].each do |task|
      checkpoint = ScheduledTaskRun.find_by!(name: task.name)
      assert_equal now, checkpoint.last_succeeded_at
      assert_equal "run", checkpoint.last_result["status"]
    end

    cohort_checkpoint = ScheduledTaskRun.find_by!(name: "cohort_emails")
    assert_nil cohort_checkpoint.last_succeeded_at
    assert_equal "error", cohort_checkpoint.last_result["status"]
    assert_equal "StandardError", cohort_checkpoint.last_result["error"]
    assert_includes @log.string, '"name":"cohort_emails","status":"error"'
  ensure
    ENV["COHORT_EMAIL_TICK_DISABLED"] = previous_disabled
  end

  test "cohort_emails preserves maintenance_continuations on error unless the runner supplies a newer checkpoint" do
    prior_success = Time.utc(2026, 11, 17, 9)
    saved_cursor = { "42" => { "occurrence_id" => 101, "scheduled_at" => "2026-11-17T09:00:00.000000Z", "after_user_id" => 200 } }
    ScheduledTaskRun.create!(
      name: "cohort_emails",
      last_attempted_at: prior_success,
      last_succeeded_at: prior_success,
      last_result: { "status" => "partial", "maintenance_continuations" => saved_cursor }
    )

    previous_disabled = ENV["COHORT_EMAIL_TICK_DISABLED"]
    ENV.delete("COHORT_EMAIL_TICK_DISABLED")

    # 1. Error before TickRunner updates metrics retains the last saved maintenance_continuations cursor.
    failing_before_maint = Object.new
    failing_before_maint.define_singleton_method(:call) { |**| raise StandardError, "boom before maintenance" }
    CohortEmails::TickRunner.stub(:new, ->(*, **) { failing_before_maint }) do
      assert_not tick(Time.utc(2026, 11, 17, 10), [ ScheduledTick::COHORT_EMAILS_TASK ])
    end
    checkpoint = ScheduledTaskRun.find_by!(name: "cohort_emails")
    assert_equal prior_success, checkpoint.last_succeeded_at
    assert_equal "error", checkpoint.last_result["status"]
    assert_equal saved_cursor, checkpoint.last_result["maintenance_continuations"]

    # 2. Error after TickRunner supplies a newer maintenance_continuations checkpoint saves the newer cursor.
    newer_cursor = { "42" => { "occurrence_id" => 101, "scheduled_at" => "2026-11-17T09:00:00.000000Z", "after_user_id" => 400 } }
    failing_after_maint = Object.new
    failing_after_maint.define_singleton_method(:call) do |metrics:, **|
      metrics[:maintenance_continuations] = newer_cursor
      raise StandardError, "boom after maintenance"
    end
    CohortEmails::TickRunner.stub(:new, ->(*, **) { failing_after_maint }) do
      assert_not tick(Time.utc(2026, 11, 17, 11), [ ScheduledTick::COHORT_EMAILS_TASK ])
    end
    checkpoint.reload
    assert_equal prior_success, checkpoint.last_succeeded_at
    assert_equal "error", checkpoint.last_result["status"]
    assert_equal newer_cursor, checkpoint.last_result["maintenance_continuations"]

    # 3. Error after TickRunner explicitly clears maintenance_continuations (completed sweep) does not resurrect the stale cursor.
    failing_after_cleared_maint = Object.new
    failing_after_cleared_maint.define_singleton_method(:call) do |metrics:, **|
      metrics[:maintenance_continuations] = nil
      raise StandardError, "boom after completed maintenance"
    end
    CohortEmails::TickRunner.stub(:new, ->(*, **) { failing_after_cleared_maint }) do
      assert_not tick(Time.utc(2026, 11, 17, 12), [ ScheduledTick::COHORT_EMAILS_TASK ])
    end
    checkpoint.reload
    assert_equal prior_success, checkpoint.last_succeeded_at
    assert_equal "error", checkpoint.last_result["status"]
    assert_nil checkpoint.last_result["maintenance_continuations"]
  ensure
    ENV["COHORT_EMAIL_TICK_DISABLED"] = previous_disabled
  end

  test "cron registry excludes unsafe cross-process message recovery and needs no queue" do
    assert_equal %w[scheduled_updates intervention_follow_ups daily_unlocks expo_push_receipts learner_nudges s3_cleanup_retries learner_work_export_retention github_webhook_retention github_reconciliation submission_grade_notifications delivery_counter_retention school_mail_acceptance_recovery github_issue_deliveries db_backup_freshness study_helper_alerts ai_retention_purge cohort_emails], ScheduledTick::TASKS.map(&:name)
    original = ExpoPushReceiptJob.method(:new)
    probe = Object.new
    probe.define_singleton_method(:drain_due) { |**| [] }
    ExpoPushReceiptJob.define_singleton_method(:new) { probe }
    assert_no_enqueued_jobs { assert tick(Time.utc(2026, 11, 17), [ ScheduledTick::TASKS.find { |task| task.name == "expo_push_receipts" } ]) }
  ensure
    ExpoPushReceiptJob.define_singleton_method(:new, original) if original
  end

  test "scheduled follow-up push leaves receipt errors to the explicit receipt task" do
    original = ExpoPushReceiptJob.method(:drain_due_inline)
    calls = 0
    ExpoPushReceiptJob.define_singleton_method(:drain_due_inline) { calls += 1 }
    ExpoPushNotificationService.intervention_follow_ups([])
    assert_equal 0, calls
  ensure
    ExpoPushReceiptJob.define_singleton_method(:drain_due_inline, original) if original
  end

  private

  def tick(now, tasks, **options)
    ScheduledTick.new(now: now, tasks: tasks, logger: @logger, **options).call
  end
end

# Real committed connections: fixture-shared connections cannot model overlap.
class ScheduledTickOverlapTest < ActiveSupport::TestCase
  include NonTransactionalTestCleanup
  self.use_transactional_tests = false
  teardown { NonTransactionalTestCleanup.clean_delivery_signals! }

  test "overlapping ticks skip tasks and release their transaction lock" do
    calls = []
    task = ScheduledTick::Task.new(name: "overlap_probe", daily_hour: nil, call: ->(*) { calls << :called })
    log = StringIO.new
    logger = ActiveSupport::Logger.new(log)
    now = Time.utc(2026, 11, 17)
    thread = nil
    ScheduledTaskLockRecord.connection_pool.with_connection do |connection|
      connection.transaction do
        connection.execute("SELECT pg_advisory_xact_lock(#{ScheduledTick::LOCK_KEY})")
        thread = Thread.new do
          Rails.application.executor.wrap { ScheduledTick.new(now: now, tasks: [ task ], logger: logger).call }
        end
        assert thread.join(10), "overlapping tick must not wait on a lock"
        assert thread.value
        assert_empty calls
        assert_includes log.string, '"status":"overlap"'
      end
    end
    assert ScheduledTick.new(now: now, tasks: [ task ], logger: logger).call
    assert_equal [ :called ], calls
  ensure
    finish_test_threads(thread) if defined?(thread)
    ScheduledTaskRun.where(name: "overlap_probe").delete_all
  end

  test "github_issue_deliveries runs outside the global advisory lock transaction and dry run performs zero writes" do
    github_task = ScheduledTick::TASKS.find { |t| t.name == "github_issue_deliveries" }
    assert_equal false, github_task.hold_lock

    entered = Queue.new
    release = Queue.new
    locked_task = ScheduledTick::Task.new(name: "locked_probe", daily_hour: nil, hold_lock: true, call: ->(*) { })
    unlocked_task = ScheduledTick::Task.new(name: "unlocked_probe", daily_hour: nil, hold_lock: false, call: ->(*) {
      entered << true
      release.pop
    })

    log = StringIO.new
    logger = ActiveSupport::Logger.new(log)
    now = Time.utc(2026, 11, 17, 5)
    worker = Thread.new do
      Rails.application.executor.wrap do
        ScheduledTick.new(now: now, tasks: [ locked_task, unlocked_task ], logger: logger).call
      end
    end

    assert entered.pop, "unlocked task should start after locked task completes"

    # While unlocked_task is running, another connection MUST be able to acquire LOCK_KEY immediately!
    other_got_lock = ScheduledTaskLockRecord.connection_pool.with_connection do |connection|
      connection.transaction do
        connection.uncached { connection.select_value("SELECT pg_try_advisory_xact_lock(#{ScheduledTick::LOCK_KEY})") }
      end
    end
    assert other_got_lock, "global advisory lock must be released before unlocked tasks run"

    release << true
    assert worker.join(10)
    assert worker.value
    assert_includes log.string, '"name":"unlocked_probe","status":"run"'

    # Dry run on github_issue_deliveries performs zero writes and zero HTTP
    assert_no_difference("ScheduledTaskRun.count") do
      assert ScheduledTick.new(now: now + 2.hours, dry_run: true, tasks: [ github_task ], logger: logger).call
    end
    assert_includes log.string, '"name":"github_issue_deliveries","status":"would_run"'
  ensure
    release << true if defined?(release) && release
    finish_test_threads(worker) if defined?(worker)
    ScheduledTaskRun.where(name: %w[locked_probe unlocked_probe github_issue_deliveries]).delete_all
  end
end

class ScheduledTickTest
  test "daily unlock schedule defaults to school 7am and can be configured" do
    assert_equal 7, ScheduledTick::TASKS.find { |task| task.name == "daily_unlocks" }.daily_hour
    previous = ENV["SCHEDULED_DAILY_UNLOCK_HOUR"]
    ENV["SCHEDULED_DAILY_UNLOCK_HOUR"] = "6"
    assert_equal 6, ScheduledTick.daily_unlock_hour
    ENV["SCHEDULED_DAILY_UNLOCK_HOUR"] = "24"
    assert_raises(ArgumentError) { ScheduledTick.daily_unlock_hour }
  ensure
    ENV["SCHEDULED_DAILY_UNLOCK_HOUR"] = previous
  end

  test "dry-run environment is case insensitive and fails closed for all other values" do
    [ "1", "true", "TRUE", "Yes", " yes " ].each { |value| assert ScheduledTick.dry_run("SCHEDULED_TICK_DRY_RUN" => value) }
    [ nil, "" ].each { |value| assert_not ScheduledTick.dry_run("SCHEDULED_TICK_DRY_RUN" => value) }
    [ " ", "0", "false", "no", "treu", "2" ].each do |value|
      assert_raises(ArgumentError) { ScheduledTick.dry_run("SCHEDULED_TICK_DRY_RUN" => value) }
    end
  end

  test "metrics persist on successful and failed attempts and status exposes them" do
    require "rake"
    task = ScheduledTick::Task.new(name: "metrics_probe", daily_hour: nil,
      call: ->(_now, _last, metrics) { metrics.merge!(claimed: 3, sent: 2, failed: 1); raise "provider failure" })
    assert_not tick(Time.utc(2026, 11, 17), [ task ])
    state = ScheduledTaskRun.find_by!(name: task.name)
    assert_nil state.last_succeeded_at
    assert_equal 3, state.last_result["claimed"]
    assert_equal 2, state.last_result["sent"]
    assert_equal 1, state.last_result["failed"]
    Rails.application.load_tasks unless Rake::Task.task_defined?("scheduled:status")
    output, = capture_io { Rake::Task["scheduled:status"].reenable; Rake::Task["scheduled:status"].invoke }
    row = JSON.parse(output).find { |entry| entry["name"] == task.name }
    assert_equal state.last_result, row["last_result"]
    assert_includes @log.string, '"catch_up_days":3'
  end

  test "github_webhook_retention prunes expired deliveries in bounded batches and supports dry run" do
    now = Time.utc(2026, 11, 22, 12, 0, 0)
    task = ScheduledTick::TASKS.find { |entry| entry.name == "github_webhook_retention" }

    old_settled = GithubWebhookDelivery.create!(delivery_id: "tick-old-settled", event: "check_run", processing_state: "processed", received_at: now - 35.days, processed_at: now - 31.days)
    old_staged = GithubWebhookDelivery.create!(delivery_id: "tick-old-staged", event: "push", processing_state: "staged", received_at: now - 16.days)
    old_failed = GithubWebhookDelivery.create!(delivery_id: "tick-old-failed", event: "check_run", processing_state: "failed", received_at: now - 15.days, last_error: "err")
    fresh_staged = GithubWebhookDelivery.create!(delivery_id: "tick-fresh-staged", event: "push", processing_state: "staged", received_at: now - 2.days)

    assert_no_difference "GithubWebhookDelivery.count" do
      assert tick(now, [ task ], dry_run: true)
    end
    assert_includes @log.string, '"would_claim":3'

    assert tick(now, [ task ])
    assert_not GithubWebhookDelivery.exists?(old_settled.id)
    assert_not GithubWebhookDelivery.exists?(old_staged.id)
    assert_not GithubWebhookDelivery.exists?(old_failed.id)
    assert GithubWebhookDelivery.exists?(fresh_staged.id)
    assert_equal 3, ScheduledTaskRun.find_by!(name: "github_webhook_retention").last_result["claimed"]

    # Empty next slot is a safe zero-claim no-op.
    assert tick(now + 2.hours, [ task ])
    assert_equal 0, ScheduledTaskRun.find_by!(name: "github_webhook_retention").last_result["claimed"]
  end

  test "Solid Queue recurring path invokes the same registry including daily unlocks" do
    require "fugit"
    config = YAML.safe_load(ERB.new(Rails.root.join("config/recurring.yml").read).result)
    assert_equal "ScheduledTickJob", config.dig("production", "scheduled_tick", "class")
    assert Fugit.parse(config.dig("production", "scheduled_tick", "schedule"))
    original = ScheduledTick.method(:new)
    called = 0
    probe = Object.new
    probe.define_singleton_method(:call) { called += 1; true }
    ScheduledTick.define_singleton_method(:new) { probe }
    ScheduledTickJob.perform_now
    assert_equal 1, called
  ensure
    ScheduledTick.define_singleton_method(:new, original) if original
  end
end
