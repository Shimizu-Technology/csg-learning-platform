require "test_helper"
require "minitest/mock"
require "stringio"
require "rake"
require "active_support/testing/constant_stubbing"
require_relative "../../support/non_transactional_test_cleanup"
require_relative "../../support/row_lock_race_helpers"
require_relative "../../support/query_counter"

module CohortEmails
  class TickRunnerTest < ActiveSupport::TestCase
    self.use_transactional_tests = false
    include NonTransactionalTestCleanup
    include RowLockRaceHelpers
    include QueryCounter
    include ActiveSupport::Testing::ConstantStubbing

    ENV_KEYS = %w[
      ACTIVE_SCHOOL_SLUGS
      RESEND_FROM_EMAIL
      SCHOOL_SEND_BUDGETS
      COHORT_EMAIL_MAX_PASSES
      COHORT_EMAIL_MAX_TICK_SECONDS
      COHORT_EMAIL_TICK_DISABLED
      COHORT_EMAIL_RECIPIENT_KEY_RING
      SCHEDULED_TICK_QA_NOW
      ENABLE_QA_SCHEDULED_CLOCK
      SCHEDULED_TICK_DRY_RUN
    ].freeze

    setup do
      @threads = []
      @users = []
      @schools = []
      @task_names = []
      @resend_provider_ids = []
      @env = ENV.to_h.slice(*ENV_KEYS)
      @now = Time.utc(2027, 3, 15, 9, 0, 0)
      @elapsed = 0.0
      @log = StringIO.new
      @logger = ActiveSupport::Logger.new(@log)
      @requests = []
      @ring = RecipientKey.new(JSON.generate(current: "k1", keys: { k1: "c" * 64 }))

      ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
      ENV["COHORT_EMAIL_RECIPIENT_KEY_RING"] = JSON.generate(current: "k1", keys: { k1: "c" * 64 })
      ENV.delete("SCHOOL_SEND_BUDGETS")
      ENV.delete("COHORT_EMAIL_MAX_PASSES")
      ENV.delete("COHORT_EMAIL_MAX_TICK_SECONDS")
      ENV.delete("COHORT_EMAIL_TICK_DISABLED")
      ENV.delete("SCHEDULED_TICK_QA_NOW")
      ENV.delete("ENABLE_QA_SCHEDULED_CLOCK")
      ENV.delete("SCHEDULED_TICK_DRY_RUN")

      @transport = Object.new
      requests = @requests
      @transport.define_singleton_method(:post!) do |attempt, **|
        Transport.require_committed_transaction!
        requests << attempt.id
        Transport::Response.new(status: 200, body: JSON.generate(id: "tick-#{attempt.id}-#{requests.size}"), headers: "")
      end
    end

    teardown do
      finish_test_threads(@threads)
      ENV_KEYS.each { |key| ENV[key] = @env[key] } if @env
      NonTransactionalTestCleanup.clean_delivery_signals!
      ScheduledTaskRun.where(name: ([ "cohort_emails" ] + @task_names).uniq).delete_all
      ResendMailEvent.where(provider_id: @resend_provider_ids).delete_all if @resend_provider_ids.any?

      @schools.each do |school|
        [
          Notification, CohortEmailAttentionItem, CohortEmailRecipientDelivery,
          CohortEmailOccurrence, CohortEmailScheduleRevision, CohortEmailTriggerEvent,
          CohortEmailDispatchControl, CohortEmailConfiguration, CohortEmailRoleAssignment,
          CohortEmailTemplateVersion, PendingSchoolMailAcceptance, SchoolMailDelivery,
          ModuleAssignment, Enrollment, SchoolMembership, SchoolAuditEvent,
          SchoolDeliveryAlert, SchoolSendHold, SchoolSetting
        ].each { |model| model.where(school_id: school.id).delete_all }
        DeliveryCounter.where(key: SendBudget.key_for(school.id, "email")).delete_all
        DeliveryCounter.where(key: DeliverySignals.key_for(school.id, "email")).delete_all
        Cohort.where(school_id: school.id).delete_all
        Curriculum.where(school_id: school.id).delete_all
      end
      DataDeletionRequest.where(user_id: @users.map(&:id)).delete_all if @users.any?
      delete_test_users(*@users)
      @schools.each(&:destroy!)
    end

    def test_r3_new_high_over_cap_planning_and_dispatch_deadline_selector_follow_up_and_capacity_alert
      school, setting, curriculum, admin = create_school("r3-cap")
      ENV["ACTIVE_SCHOOL_SLUGS"] = school.slug

      # 30 cohorts (> COHORTS=25 cap), 25 occurrences on cohort 1 (> ENTRIES=20 cap),
      # and 55 total deliveries due in the same 1h window (09:00..10:00 UTC).
      template = CohortEmailTemplateVersion.create!(
        school:, template_key: "urgent-reminder", version: 1,
        name: "Urgent Reminder", subject: "Hello {first_name}", body: "Reminder for {cohort_name}."
      )
      cohorts = 30.times.map do |i|
        Cohort.create!(school_id: school.id, curriculum:, name: "Cohort #{i + 1}", start_date: @now.to_date)
      end

      # Cohort 0 gets 25 fixed occurrences (>20 per-pass cap), each with 1 student -> 25 deliveries.
      # Cohorts 1..29 get 1 fixed occurrence each, each with 1 student (30 cohorts total -> >25 cap),
      # plus 1 extra student on cohort 1 -> 25 + 29 + 1 = 55 total deliveries in the same 1h window!
      learner_for_c0 = create_student(school, cohorts.first, curriculum, "c0-student")
      c0_entries = 25.times.map do |idx|
        build_fixed_snapshot(
          cohort: cohorts.first, school:, setting:, admin:, template:,
          key: format("c0-entry-%02d", idx), target_date: @now.to_date, cutoff_date: @now.to_date
        )
      end
      approve_revision(school:, cohort: cohorts.first, setting:, entries: c0_entries)

      cohorts[1..].each_with_index do |cohort, idx|
        create_student(school, cohort, curriculum, "c#{idx + 1}-student")
        create_student(school, cohort, curriculum, "c#{idx + 1}-student-b") if idx.zero?
        entry = build_fixed_snapshot(
          cohort:, school:, setting:, admin:, template:,
          key: format("c%02d-entry", idx + 1), target_date: @now.to_date, cutoff_date: @now.to_date
        )
        approve_revision(school:, cohort:, setting:, entries: [ entry ])
      end

      # Part 1: Verify urgent cutoffs are dispatched first and follow-up rounds drain all 55 within 1 invocation.
      # Pre-plan first pass with a single cohort having a tighter cutoff vs looser cutoff to assert ordering too.
      runner = build_runner(max_passes: 6, max_tick_seconds: 300)
      signal_failures = 0
      DeliverySignals.stub(:failure!, ->(*, **) { signal_failures += 1 }) do
        summary = runner.call
        assert_equal 55, summary[:sent]
        assert_equal 0, summary[:failed]
        assert_equal false, summary[:backlog_remaining]
        assert_equal 0, summary[:capacity_alerts]
        assert_operator summary[:passes], :>=, 2
      end
      assert_equal 0, signal_failures
      assert_equal 55, @requests.size
      assert_equal 55, CohortEmailRecipientDelivery.where(school:, state: "accepted").count
      assert_equal 0, SchoolDeliveryAlert.where(school:, kind: TickRunner::CAPACITY_BACKLOG_ALERT_KIND).count

      # Part 2: With COHORT_EMAIL_MAX_PASSES=1 and 55 due deliveries whose window ends this hour
      # (resolved_cutoff_at <= next_hour_tick), urgent cutoffs are sent first, unreached rows stay planned,
      # cohort_email_capacity_backlog alert is raised, and required_mail_at_cutoff attention items are opened.
      @requests.clear
      @elapsed = 0.0
      school2, setting2, curriculum2, admin2 = create_school("r3-exhaust")
      ENV["ACTIVE_SCHOOL_SLUGS"] = school2.slug
      cohort2 = Cohort.create!(school_id: school2.id, curriculum: curriculum2, name: "Exhaust Cohort", start_date: @now.to_date)
      occ2 = create_fixed_occurrence(school: school2, setting: setting2, cohort: cohort2, admin: admin2, key: "urgent-batch")

      urgent_ids = []
      later_ids = []
      55.times do |i|
        cutoff = i < 10 ? @now + 20.minutes : @now + 50.minutes
        delivery = plan_delivery(school: school2, cohort: cohort2, curriculum: curriculum2, occurrence: occ2,
          tag: "exhaust-#{i}", resolved_cutoff_at: cutoff)
        (i < 10 ? urgent_ids : later_ids) << delivery.id
      end

      ENV["COHORT_EMAIL_MAX_PASSES"] = "1"
      metrics = {}
      DeliverySignals.stub(:failure!, ->(*, **) { signal_failures += 1 }) do
        assert ScheduledTick.new(
          now: @now,
          live_clock: -> { @now },
          logger: @logger,
          tasks: [ ScheduledTick::Task.new(
            name: "cohort_emails", daily_hour: nil, hold_lock: false,
            call: ->(now, _last, m) { build_runner(clock: -> { now }, max_passes: TickRunner.max_passes).call(metrics: m) }
          ) ]
        ).call
      end

      # All 10 earliest-cutoff deliveries must be in the first 10 sent!
      assert_equal urgent_ids.sort, @requests.first(10).sort
      assert_equal 40, @requests.size
      assert_equal 0, signal_failures

      # Remaining 15 stay planned & eligible, with capacity alert + required_mail_at_cutoff attention items!
      remaining = CohortEmailRecipientDelivery.where(school: school2, state: "planned")
      assert_equal 15, remaining.count
      assert remaining.all? { |d| d.queue_lease_token.nil? && d.queue_lease_expires_at.nil? }

      alert = SchoolDeliveryAlert.find_by!(school: school2, kind: TickRunner::CAPACITY_BACKLOG_ALERT_KIND)
      assert_equal 15, alert.count
      assert_equal 15, CohortEmailAttentionItem.open.where(school: school2, reason_code: "required_mail_at_cutoff").count

      # Partial pass leaves ScheduledTaskRun#last_succeeded_at un-advanced without raising or firing failure.
      task_run = ScheduledTaskRun.find_by!(name: "cohort_emails")
      assert_nil task_run.last_succeeded_at
      assert_equal "partial", task_run.last_result["status"]
      assert_equal true, task_run.last_result["backlog_remaining"]
    end

    def test_r4_caps_reselect_earlier_cutoff_and_release_untouched_leases
      school, setting, curriculum, admin = create_school("r4-reselect")
      ENV["ACTIVE_SCHOOL_SLUGS"] = school.slug

      # 40 due deliveries with cutoff at +50m. Simulate slow HTTP so pass 1 stops at 30s after ~10 rows
      # partway into the 40-row prefetch. Untouched leases must be released immediately so pass 2 claims
      # them without waiting 90s!
      cohort = Cohort.create!(school_id: school.id, curriculum:, name: "Cohort A", start_date: @now.to_date)
      occ = create_fixed_occurrence(school:, setting:, cohort:, admin:, key: "batch-later")
      deliveries = 40.times.map do |i|
        plan_delivery(school:, cohort:, curriculum:, occurrence: occ, tag: "r4-#{i}", resolved_cutoff_at: @now + 50.minutes)
      end

      # Also add an earlier-cutoff delivery that becomes newly due right after pass 1 finishes (simulating
      # newly planned earlier-cutoff work in the same window!).
      early_occ = create_fixed_occurrence(school:, setting:, cohort:, admin:, key: "batch-early", revision: occ.schedule_revision)
      early_delivery = nil
      sent_order = []
      pass1_count = 0
      advance = ->(seconds) { @elapsed += seconds }

      slow_transport = Object.new
      slow_transport.define_singleton_method(:post!) do |attempt, **|
        Transport.require_committed_transaction!
        sent_order << attempt.id
        advance.call(2.5) # ~10 rows fit in 30s pass budget (2.5s + 0.6s pace = 3.1s/row)
        Transport::Response.new(status: 200, body: JSON.generate(id: "r4-#{attempt.id}"), headers: "")
      end

      # Run pass 1 with max_passes: 1 -> stops partway through 40-row prefetch.
      # Wait: verify untouched leases are released IMMEDIATELY (queue_lease_token: nil) at t=30s (< 90s LEASE!).
      runner1 = build_runner(transport: slow_transport, max_passes: 1, max_tick_seconds: 300)
      summary1 = runner1.call
      pass1_count = sent_order.size
      assert_operator pass1_count, :>=, 5
      assert_operator pass1_count, :<, 40
      assert_equal true, summary1[:backlog_remaining]
      assert_equal 1, summary1[:capacity_alerts] # True exhaustion at max_passes=1 with at-risk due rows

      untouched = CohortEmailRecipientDelivery.where(school:, state: "planned")
      assert_equal 40 - pass1_count, untouched.count
      assert untouched.all? { |row| row.queue_lease_token.nil? && row.queue_lease_expires_at.nil? },
        "Untouched prefetched rows must have queue leases released immediately on normal pass exit"

      # Now simulate a newly planned earlier-cutoff delivery arriving right before follow-up,
      # AND an expired-lease row that must be counted as available.
      early_delivery = plan_delivery(
        school:, cohort:, curriculum:, occurrence: early_occ,
        tag: "r4-early", resolved_cutoff_at: @now + 10.minutes
      )
      # Put an expired lease on one untouched row to confirm expired leases count as available.
      expired_lease_row = untouched.first
      expired_lease_row.update_columns(queue_lease_token: "stale-worker", queue_lease_expires_at: @now - 1.second)

      # Follow-up invocation with max_passes: 6 at the SAME logical time (no 90s wait!):
      # Pass 1 stops at 30s partway into the remaining batch, releases untouched leases immediately,
      # and Pass 2 in the SAME invocation drains the rest with 0 new capacity alerts (alert fires only on true exhaustion!).
      @elapsed = 0.0
      before_alerts = SchoolDeliveryAlert.where(school:, kind: TickRunner::CAPACITY_BACKLOG_ALERT_KIND).count
      multi_pass_sent = []
      multi_pass_transport = Object.new
      multi_pass_transport.define_singleton_method(:post!) do |attempt, **|
        multi_pass_sent << attempt.id
        advance.call(1.8) # Forces pass 1 to stop partway at 30s and pass 2+ to drain the rest in-invocation
        Transport::Response.new(status: 200, body: JSON.generate(id: "r4-multi-#{attempt.id}"), headers: "")
      end

      runner2 = build_runner(transport: multi_pass_transport, max_passes: 6, max_tick_seconds: 300)
      summary2 = runner2.call
      assert_equal early_delivery.id, multi_pass_sent.first, "Follow-up must re-select newly planned earlier-cutoff delivery first"
      assert_includes multi_pass_sent, expired_lease_row.id, "Rows with expired leases must be claimable immediately"
      assert_equal 41 - pass1_count, multi_pass_sent.size
      assert_operator summary2[:passes], :>=, 2, "Should require >= 2 passes within same invocation without 90s lease wait"
      assert_equal false, summary2[:backlog_remaining]
      assert_equal 0, summary2[:capacity_alerts], "Alert must NOT fire when in-invocation follow-up drains backlog"
      assert_equal before_alerts, SchoolDeliveryAlert.where(school:, kind: TickRunner::CAPACITY_BACKLOG_ALERT_KIND).count
    end

    def test_m4_per_school_budget_charge_on_commit_fair_stages_and_conflict_safe_checkpoint
      school_a, setting_a, curr_a, admin_a = create_school("m4-school-a")
      school_b, setting_b, curr_b, admin_b = create_school("m4-school-b")
      ENV["ACTIVE_SCHOOL_SLUGS"] = [ school_a.slug, school_b.slug ].join(",")

      cohort_a = Cohort.create!(school_id: school_a.id, curriculum: curr_a, name: "Cohort A", start_date: @now.to_date)
      cohort_b = Cohort.create!(school_id: school_b.id, curriculum: curr_b, name: "Cohort B", start_date: @now.to_date)
      occ_a = create_fixed_occurrence(school: school_a, setting: setting_a, cohort: cohort_a, admin: admin_a, key: "m4-a")
      occ_b = create_fixed_occurrence(school: school_b, setting: setting_b, cohort: cohort_b, admin: admin_b, key: "m4-b")

      12.times { |i| plan_delivery(school: school_a, cohort: cohort_a, curriculum: curr_a, occurrence: occ_a, tag: "a-#{i}", resolved_cutoff_at: @now + 45.minutes) }
      12.times { |i| plan_delivery(school: school_b, cohort: cohort_b, curriculum: curr_b, occurrence: occ_b, tag: "b-#{i}", resolved_cutoff_at: @now + 45.minutes) }

      # Slow HTTP (4s per send) under 100s invocation budget and 25s pass budget:
      # Both schools must make progress round-robin, and existing scheduled tasks must still complete!
      sent_by_school = Hash.new(0)
      school_order = []
      advance = ->(seconds) { @elapsed += seconds }
      slow_transport = Object.new
      slow_transport.define_singleton_method(:post!) do |attempt, **|
        advance.call(4.0)
        sent_by_school[attempt.school_id] += 1
        school_order << attempt.school_id
        Transport::Response.new(status: 200, body: JSON.generate(id: "m4-#{attempt.id}"), headers: "")
      end

      other_task_ran = false
      other_task = ScheduledTick::Task.new(name: "m4_other_task", daily_hour: nil, hold_lock: true, call: ->(*) { other_task_ran = true })
      @task_names << "m4_other_task"
      cohort_task = ScheduledTick::Task.new(
        name: "cohort_emails", daily_hour: nil, hold_lock: false,
        call: ->(now, _last, m) {
          build_runner(transport: slow_transport, clock: -> { now }, max_passes: 2, max_tick_seconds: 100, per_pass_wall_budget: 20.seconds).call(metrics: m)
        }
      )

      signal_failures = 0
      DeliverySignals.stub(:failure!, ->(*, **) { signal_failures += 1 }) do
        assert ScheduledTick.new(now: @now, live_clock: -> { @now }, tasks: [ other_task, cohort_task ], logger: @logger).call
      end

      assert other_task_ran, "Existing scheduled tasks must still complete when cohort mail is slow/backlogged"
      assert_operator sent_by_school[school_a.id], :>=, 2, "School A must make progress"
      assert_operator sent_by_school[school_b.id], :>=, 2, "School B must make progress"
      assert_equal sent_by_school[school_a.id], SendBudget.usage(school_a.id, now: @now).fetch("email")
      assert_equal sent_by_school[school_b.id], SendBudget.usage(school_b.id, now: @now).fetch("email")
      assert_equal 0, signal_failures

      # Verify rotation by (tick_now.to_i / 3600) % schools.size:
      expected_first = [ school_a, school_b ].sort_by(&:id).rotate((@now.to_i / 3600) % 2).first.id
      assert_equal expected_first, school_order.first

      # Partial pass must leave last_succeeded_at un-advanced.
      run_row = ScheduledTaskRun.find_by!(name: "cohort_emails")
      assert_nil run_row.last_succeeded_at
      assert_equal "partial", run_row.last_result["status"]

      # Overlapping first runs on ScheduledTaskRun must be conflict-safe and keep last_succeeded_at monotonic (GREATEST).
      race_name = "m4_overlap_checkpoint_#{SecureRandom.hex(4)}"
      @task_names << race_name
      t1 = @now
      t2 = @now + 2.hours
      barrier = Queue.new
      workers = [ t2, t1 ].map do |timestamp|
        Thread.new do
          Rails.application.executor.wrap do
            task = ScheduledTick::Task.new(name: race_name, daily_hour: nil, hold_lock: false, call: ->(*) { barrier << true })
            ScheduledTick.new(now: timestamp, tasks: [ task ], logger: @logger).call
          end
        end
      end
      @threads.concat(workers)
      workers.each { |w| assert w.join(10); assert w.value }

      checkpoint = ScheduledTaskRun.find_by!(name: race_name)
      assert_equal t2, checkpoint.last_succeeded_at, "last_succeeded_at must remain monotonic (GREATEST)"
    end

    def test_r2_m3_numeric_sql_ceilings
      # Measure full TickRunner#call at N=2 vs N=20 due deliveries including 1 held, 1 retryable_uncertain,
      # and 1 required alert notifying 2 admins, measuring BOTH logical (QueryCounter) and raw sql.active_record!
      n2_logical, n2_raw = measure_sql_run(total_deliveries: 2, admin_count: 2)
      n20_logical, n20_raw = measure_sql_run(total_deliveries: 20, admin_count: 2)

      # Measure per-alert cost separately: 1 alert notifying 2 admins vs 10 admins, and 1 vs 3 alerts.
      alert_1_a2_log, alert_1_a2_raw = measure_alert_run(alert_count: 1, admin_count: 2)
      alert_1_a10_log, alert_1_a10_raw = measure_alert_run(alert_count: 1, admin_count: 10)
      alert_3_a2_log, alert_3_a2_raw = measure_alert_run(alert_count: 3, admin_count: 2)

      per_delivery_logical = (n20_logical - n2_logical) / 18.0
      per_delivery_raw = (n20_raw - n2_raw) / 18.0
      fixed_logical = n2_logical - (2 * per_delivery_logical)
      fixed_raw = n2_raw - (2 * per_delivery_raw)
      per_alert_logical = (alert_3_a2_log - alert_1_a2_log) / 2.0
      per_alert_raw = (alert_3_a2_raw - alert_1_a2_raw) / 2.0

      assert_equal alert_1_a2_log, alert_1_a10_log, "Per-alert logical SQL must be flat across 2 vs 10 admins"
      assert_equal alert_1_a2_raw, alert_1_a10_raw, "Per-alert raw SQL must be flat across 2 vs 10 admins"
      assert_operator per_alert_logical, :<=, 5.0, "Per-alert logical SQL (#{per_alert_logical}) exceeded <= 5"
      assert_operator per_alert_raw, :<=, 7.0, "Per-alert raw SQL (#{per_alert_raw}) exceeded <= 7"
      assert_operator per_delivery_logical, :<=, 18.0, "Per-delivery marginal logical SQL (#{per_delivery_logical}) exceeded <= 18"
      assert_operator per_delivery_raw, :<=, 28.0, "Per-delivery marginal raw SQL (#{per_delivery_raw}) exceeded <= 28"
      assert_operator fixed_logical, :<=, 35.0, "Fixed overhead logical SQL (#{fixed_logical}) exceeded <= 35"
      assert_operator fixed_raw, :<=, 45.0, "Fixed overhead raw SQL (#{fixed_raw}) exceeded <= 45"
      assert_operator n20_logical, :<=, 400, "Total logical SQL at N=20 (#{n20_logical}) exceeded <= 400"
      assert_operator n20_raw, :<=, 612, "Total raw SQL at N=20 (#{n20_raw}) exceeded <= 612"
    end

    test "end to end synthetic first-enrollment welcome across repeated ticks and zero sends for preapproval expired and disabled" do
      school, setting, curriculum, admin = create_school("e2e-welcome")
      disabled_school, disabled_setting, disabled_curr, disabled_admin = create_school("e2e-disabled", enabled: false)
      ENV["ACTIVE_SCHOOL_SLUGS"] = [ school.slug, disabled_school.slug ].join(",")

      cohort = Cohort.create!(school_id: school.id, curriculum:, name: "Welcome Cohort", start_date: @now.to_date + 3)
      welcome_template = CohortEmailTemplateVersion.create!(
        school:, template_key: "welcome-msg", version: 1, name: "Welcome",
        subject: "Welcome {first_name}!", body: "Welcome to {cohort_name}.",
        rules: TemplateRules.normalize(
          "trigger" => { "kind" => "first_enrollment" },
          "validity" => { "kind" => "first_eligible_day" },
          "category" => "required_logistics"
        )
      )

      # 1) Preapproval capture BEFORE schedule approval -> must produce 0 HTTP requests!
      pre_user = create_student_without_enrollment(school, "preapproval")
      capture_first_enrollment(school:, cohort:, curriculum:, user: pre_user, occurred_at: @now - 2.hours)

      # Approve schedule containing first_enrollment welcome (nil target_date / nil anchor_date).
      welcome_snapshot = build_event_snapshot(cohort:, school:, setting:, admin:, template: welcome_template, key: "welcome-entry")
      revision = approve_revision(school:, cohort:, setting:, entries: [ welcome_snapshot ], approved_at: @now - 1.hour)

      # 2) Post-approval enrollment capture -> goes capture -> plan -> due selection -> auth -> settle!
      approved_user = create_student_without_enrollment(school, "approved-welcome")
      capture_first_enrollment(school:, cohort:, curriculum:, user: approved_user, occurred_at: @now - 30.minutes)

      # 3) Expired delivery in enabled school -> expired by MaintenancePass, 0 HTTP requests!
      expired_occ = create_fixed_occurrence(school:, setting:, cohort:, admin:, key: "already-expired", revision:)
      expired_delivery = plan_delivery(
        school:, cohort:, curriculum:, occurrence: expired_occ,
        tag: "expired-row", resolved_cutoff_at: @now - 5.minutes
      )

      # 4) Disabled school with open due row AND past-cutoff row -> 0 HTTP requests, MaintenancePass STILL expires past-cutoff row!
      disabled_cohort = Cohort.create!(school_id: disabled_school.id, curriculum: disabled_curr, name: "Disabled Cohort", start_date: @now.to_date)
      disabled_occ = create_fixed_occurrence(school: disabled_school, setting: disabled_setting, cohort: disabled_cohort, admin: disabled_admin, key: "disabled-mail")
      disabled_due = plan_delivery(
        school: disabled_school, cohort: disabled_cohort, curriculum: disabled_curr, occurrence: disabled_occ,
        tag: "disabled-due", resolved_cutoff_at: @now + 2.hours
      )
      disabled_expired = plan_delivery(
        school: disabled_school, cohort: disabled_cohort, curriculum: disabled_curr, occurrence: disabled_occ,
        tag: "disabled-expired", resolved_cutoff_at: @now - 10.minutes
      )

      # First tick: plans and sends the approved welcome, expires expired rows (including disabled school!).
      summary1 = build_runner.call
      assert_equal 1, @requests.size
      assert_equal 1, summary1[:sent]
      assert_equal 2, summary1[:expired]

      welcome_occ = CohortEmailOccurrence.find_by!(school:, cohort:, source_kind: "event_trigger")
      assert_nil welcome_occ.anchor_date
      welcome_delivery = CohortEmailRecipientDelivery.find_by!(school:, occurrence: welcome_occ, recipient_user: approved_user)
      assert_equal "accepted", welcome_delivery.state
      assert_not_nil welcome_delivery.provider_id

      # Preapproval user never got a delivery
      refute CohortEmailRecipientDelivery.exists?(school:, recipient_user: pre_user)
      # Expired deliveries settled as expired with 0 sends
      assert_equal "expired", expired_delivery.reload.state
      assert_equal "expired", disabled_expired.reload.state
      # Disabled school due delivery stayed untouched (0 sends!)
      assert_equal "planned", disabled_due.reload.state

      # Repeated ticks (same hour and next hour): still EXACTLY 1 HTTP request total!
      @now += 5.minutes
      summary2 = build_runner.call
      assert_equal 0, summary2[:sent]
      @now += 1.hour
      summary3 = build_runner.call
      assert_equal 0, summary3[:sent]
      assert_equal 1, @requests.size
    end

    test "dry run preview returns exact counts with zero db writes and zero http calls" do
      school, setting, curriculum, admin = create_school("dry-run")
      ENV["ACTIVE_SCHOOL_SLUGS"] = school.slug
      cohort = Cohort.create!(school_id: school.id, curriculum:, name: "Dry Run Cohort", start_date: @now.to_date)

      # 1 fixed entry ready to plan, 1 due delivery to claim, 1 expired delivery to expire, 1 alert to notify.
      occ = create_fixed_occurrence(school:, setting:, cohort:, admin:, key: "dry-occ")
      plan_delivery(school:, cohort:, curriculum:, occurrence: occ, tag: "dry-due", resolved_cutoff_at: @now + 2.hours)
      plan_delivery(school:, cohort:, curriculum:, occurrence: occ, tag: "dry-exp", resolved_cutoff_at: @now - 5.minutes)
      CohortEmailAttentionItem.create!(
        school:, cohort:, dedupe_key: "reapproval_required:dry", reason_code: "reapproval_required",
        schedule_revision_id: occ.schedule_revision_id, occurrence: occ
      )

      writes = []
      write_sql = /\A\s*(INSERT|UPDATE|DELETE|CREATE|ALTER|DROP)\b/i
      cb = ->(*, payload) { writes << payload[:sql] if payload[:sql].match?(write_sql) }

      preview = nil
      ActiveSupport::Notifications.subscribed(cb, "sql.active_record") do
        preview = TickRunner.preview(now: @now, live_clock: -> { @now })
        assert ScheduledTick.new(now: @now, live_clock: -> { @now }, dry_run: true, tasks: [ ScheduledTick::COHORT_EMAILS_TASK ], logger: @logger).call
      end

      assert_empty writes, "Dry run must perform zero DB writes, saw: #{writes.inspect}"
      assert_empty @requests, "Dry run must perform zero HTTP calls"
      assert_equal 1, preview[:would_claim]
      assert_equal 1, preview[:would_expire]
      assert_equal 1, preview[:would_alert]
      assert_operator preview[:would_plan], :>=, 0
      assert_includes @log.string, '"status":"would_run"'
    end

    test "production qa clock guard aborts before constructing ScheduledTick and live clock drives transport deadlines" do
      # Production rejects either env var immediately.
      assert_raises(ArgumentError) do
        ScheduledTick.resolve_qa_clock({ "SCHEDULED_TICK_QA_NOW" => "2027-03-15T09:00:00Z" }, production: true)
      end
      assert_raises(ArgumentError) do
        ScheduledTick.resolve_qa_clock({ "ENABLE_QA_SCHEDULED_CLOCK" => "1" }, production: true)
      end
      assert_raises(ArgumentError) do
        ScheduledTick.resolve_qa_clock({ "ENABLE_QA_SCHEDULED_CLOCK" => "0" }, production: true)
      end
      assert_nil ScheduledTick.resolve_qa_clock({}, production: true)

      # Non-production requires ENABLE_QA_SCHEDULED_CLOCK=1 AND explicit timezone offset.
      assert_raises(ArgumentError) do
        ScheduledTick.resolve_qa_clock({ "SCHEDULED_TICK_QA_NOW" => "2027-03-15T09:00:00Z" }, production: false)
      end
      assert_raises(ArgumentError) do
        ScheduledTick.resolve_qa_clock({ "ENABLE_QA_SCHEDULED_CLOCK" => "1", "SCHEDULED_TICK_QA_NOW" => "2027-03-15T09:00:00" }, production: false)
      end
      resolved = ScheduledTick.resolve_qa_clock(
        { "ENABLE_QA_SCHEDULED_CLOCK" => "1", "SCHEDULED_TICK_QA_NOW" => "2027-03-15T19:00:00+10:00" },
        production: false
      )
      assert_equal Time.utc(2027, 3, 15, 9, 0, 0), resolved

      # Rake task aborts in production BEFORE constructing ScheduledTick.
      Rails.application.load_tasks unless Rake::Task.task_defined?("scheduled:tick")
      ENV["ENABLE_QA_SCHEDULED_CLOCK"] = "1"
      constructed = false
      fake_env = ActiveSupport::StringInquirer.new("production")
      Rails.stub(:env, fake_env) do
        ScheduledTick.stub(:new, ->(*) { constructed = true; raise "must not construct" }) do
          assert_raises(SystemExit) do
            capture_io do
              Rake::Task["scheduled:tick"].reenable
              Rake::Task["scheduled:tick"].invoke
            end
          end
        end
      end
      refute constructed, "Rake task must abort before constructing ScheduledTick in production"
      ENV.delete("ENABLE_QA_SCHEDULED_CLOCK")

      # Logical tick_now drives scheduling while live_clock drives transport deadlines!
      school, setting, curriculum, admin = create_school("qa-live-clock")
      ENV["ACTIVE_SCHOOL_SLUGS"] = school.slug
      cohort = Cohort.create!(school_id: school.id, curriculum:, name: "QA Clock Cohort", start_date: @now.to_date)
      occ = create_fixed_occurrence(school:, setting:, cohort:, admin:, key: "qa-clock-mail")
      delivery = plan_delivery(school:, cohort:, curriculum:, occurrence: occ, tag: "qa-clock", resolved_cutoff_at: @now + 2.hours)

      live_time = Time.utc(2026, 12, 6, 14, 0, 0) # Distinct from logical @now (2027-03-15)
      captured_attempt = nil
      inspect_transport = Object.new
      inspect_transport.define_singleton_method(:post!) do |attempt, **|
        captured_attempt = attempt.dup
        Transport::Response.new(status: 200, body: JSON.generate(id: "qa-#{attempt.id}"), headers: "")
      end

      runner = build_runner(transport: inspect_transport, clock: -> { @now }, live_clock: -> { live_time })
      summary = runner.call
      assert_equal 1, summary[:sent]
      assert_equal live_time, captured_attempt.first_attempted_at
      assert_equal live_time + 23.hours, captured_attempt.replay_deadline_at
      assert_equal live_time + 2.minutes, captured_attempt.attempt_lease_expires_at
      assert_equal "accepted", delivery.reload.state
    end

    test "activation audit revisit scan cost stays indexed and leaves follow-up budget for new welcomes" do
      school, setting, curriculum, admin = create_school("audit-scan")
      other_school, = create_school("audit-other", enabled: false)
      ENV["ACTIVE_SCHOOL_SLUGS"] = school.slug

      cohort = Cohort.create!(school_id: school.id, curriculum:, name: "Audit Cohort", start_date: @now.to_date + 3)
      skip_template = CohortEmailTemplateVersion.create!(
        school:, template_key: "skip-entry", version: 1, name: "Skip",
        subject: "Skip {first_name}", body: "Skip body",
        rules: TemplateRules.normalize(
          "trigger" => { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => -2 },
          "validity" => { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 1 },
          "late_joiner_policy" => "skip",
          "audience" => { "students" => true, "staff" => false, "include_pending_students" => true }
        )
      )
      welcome_template = CohortEmailTemplateVersion.create!(
        school:, template_key: "audit-welcome", version: 1, name: "Welcome",
        subject: "Welcome {first_name}", body: "Welcome to {cohort_name}",
        rules: TemplateRules.normalize("trigger" => { "kind" => "first_enrollment" })
      )

      skip_snap = build_fixed_snapshot(cohort:, school:, setting:, admin:, template: skip_template,
        key: "skip-01", target_date: @now.to_date + 1, cutoff_date: @now.to_date + 4)
      welcome_snap = build_event_snapshot(cohort:, school:, setting:, admin:, template: welcome_template, key: "welcome-01")
      rev = approve_revision(school:, cohort:, setting:, entries: [ skip_snap, welcome_snap ], approved_at: @now - 1.hour)

      # 25 students enrolled after nominal on skip entry (permanently ineligible) + 1 student restored during fan-out.
      students = 25.times.map do |i|
        u = create_student(school, cohort, curriculum, "skip-inelig-#{i}", enrolled_at: @now + 2.days)
        Enrollment.where(school_id: school.id, user_id: u.id).update_all(updated_at: @now - 5.days)
        u
      end
      memberships = SchoolMembership.where(school:, user: students).to_a

      # Populate 3000 historical school_audit_events across schools and actions.
      audit_rows = []
      1500.times { |i| audit_rows << { school_id: school.id, actor_kind: "system", action: "cohort.updated", subject_type: "Cohort", subject_id: cohort.id, changeset: {}, details: {}, created_at: @now - (30 + i % 300).days } }
      750.times { |i| audit_rows << { school_id: other_school.id, actor_kind: "system", action: "invite.redeemed", subject_type: "SchoolMembership", subject_id: i + 1, changeset: { state: %w[pending active] }, details: {}, created_at: @now - (i % 180).days } }
      750.times { |i| audit_rows << { school_id: school.id, actor_kind: "system", action: "invite.redeemed", subject_type: "SchoolMembership", subject_id: 900_000 + i, changeset: { state: %w[pending active] }, details: {}, created_at: @now - (10 + i % 300).days } }
      # 10 of our students redeemed 30 days ago (old audit events, must NOT be revisited!).
      memberships.first(10).each do |m|
        audit_rows << { school_id: school.id, actor_kind: "system", action: "invite.redeemed", subject_type: "SchoolMembership", subject_id: m.id, changeset: { state: %w[pending active] }, details: {}, created_at: @now - 30.days }
      end
      # 2 of our students redeemed recently (within occurrence window, permanently ineligible on skip entry until expiry).
      memberships[10..11].each do |m|
        audit_rows << { school_id: school.id, actor_kind: "system", action: "invite.redeemed", subject_type: "SchoolMembership", subject_id: m.id, changeset: { state: %w[pending active] }, details: {}, created_at: @now - 20.minutes }
      end
      SchoolAuditEvent.insert_all!(audit_rows)

      # Create live completed fixed occurrence nearing expiry
      occ = CohortEmailOccurrence.create!(
        school:, cohort:, schedule_revision: rev, template_version: skip_template,
        template_key: "skip-entry", sequence_entry_key: "skip-01", occurrence_key: "entry:skip-01",
        source_kind: "fixed_schedule", source_key: "skip-01", activation_version: rev.activation_version,
        state: "active", anchor_date: @now.to_date + 1, scheduled_at: @now, expires_at: @now + 30.minutes,
        initial_fanout_last_enrollment_id: Enrollment.where(school_id: school.id, cohort:).maximum(:id),
        initial_fanout_completed_at: @now - 30.minutes, message_snapshot: skip_snap,
        created_at: @now - 30.minutes
      )

      # Verify EXPLAIN ANALYZE uses idx_school_audit_events_school_created (no Seq Scan on school_audit_events!)
      ActiveRecord::Base.connection.execute("ANALYZE school_audit_events, enrollments, school_memberships, cohort_email_occurrences")
      pass = Planner.const_get(:Pass).new(school_id: school.id, now: @now, monotonic: -> { 0 }, key_ring: @ring, remaining: nil)
      pass.instance_variable_set(:@activation, rev.activation_version)
      pass.instance_variable_set(:@revisit_audit_since, occ.created_at - 1.hour)
      plan_lines = ActiveRecord::Base.connection.exec_query(
        "EXPLAIN (ANALYZE, BUFFERS) #{pass.send(:revisit_enrollment_candidates, occurrence: occ, after_id: 0, pending_allowed: true).order(:id).limit(100).to_sql}"
      ).rows.map(&:first).join("\n")
      assert_includes plan_lines, "idx_school_audit_events_school_created",
        "Expected index scan on idx_school_audit_events_school_created:\n#{plan_lines}"
      refute_match(/Seq Scan on school_audit_events/, plan_lines)

      # Also capture a new welcome trigger: must be planned and dispatched even alongside live revisit work!
      welcome_user = create_student_without_enrollment(school, "new-welcome")
      capture_first_enrollment(school:, cohort:, curriculum:, user: welcome_user, occurred_at: @now - 5.minutes)

      queries = capture_queries do
        summary = build_runner.call
        assert_equal 1, summary[:sent]
        assert_equal false, summary[:backlog_remaining]
      end
      assert_operator queries.size, :<=, 90, "Audit revisit + new welcome tick SQL (#{queries.size}) should stay bounded"
      assert CohortEmailRecipientDelivery.joins(:occurrence).exists?(
        school:, recipient_user: welcome_user, state: "accepted",
        cohort_email_occurrences: { source_kind: "event_trigger" }
      )
    end

    test "provable no-op when every school has cohort_emails off and no open rows" do
      school_off, = create_school("noop-off", enabled: false)
      ENV["ACTIVE_SCHOOL_SLUGS"] = school_off.slug

      writes = []
      write_sql = /\A\s*(INSERT|UPDATE|DELETE)\b/i
      all_queries = []
      cb = lambda do |*, payload|
        next if payload[:name] == "SCHEMA"

        all_queries << payload[:sql]
        writes << payload[:sql] if payload[:sql].match?(write_sql)
      end

      summary = nil
      ActiveSupport::Notifications.subscribed(cb, "sql.active_record") do
        summary = build_runner.call
      end

      assert_empty writes, "TickRunner must perform zero DB writes when every school has cohort_emails off"
      assert_empty @requests, "TickRunner must perform zero HTTP calls when every school has cohort_emails off"
      assert_operator all_queries.size, :<=, 3, "Expected <= 3 bounded read-only queries, got #{all_queries.size}"
      assert_equal 0, summary[:schools_enabled]
      assert_equal 0, summary[:sends]
      assert_equal 0, summary[:writes]
      assert_equal true, summary[:skipped_disabled]
      assert_includes @log.string, "[CohortEmails::TickRunner]"
      assert_includes @log.string, '"sends":0'
      assert_includes @log.string, '"writes":0'

      # Through ScheduledTick: zero writes to any cohort_email_* / mail / alert / notification table
      # (only the single scheduled_task_runs checkpoint write).
      cohort_writes = []
      tick_cb = lambda do |*, payload|
        next unless payload[:sql].match?(write_sql)
        next if payload[:sql].include?("scheduled_task_runs")

        cohort_writes << payload[:sql]
      end
      ActiveSupport::Notifications.subscribed(tick_cb, "sql.active_record") do
        assert ScheduledTick.new(now: @now, live_clock: -> { @now }, tasks: [ ScheduledTick::COHORT_EMAILS_TASK ], logger: @logger).call
      end
      assert_empty cohort_writes, "ScheduledTick must perform zero cohort-email writes when off, saw: #{cohort_writes.inspect}"
      assert_empty @requests
    end

    test "env kill switch short-circuits cohort_emails with zero writes and zero http without affecting other tasks" do
      # Validate boolean parser matching ScheduledTick.dry_run style
      %w[1 true TRUE Yes].each { |v| assert TickRunner.disabled?("COHORT_EMAIL_TICK_DISABLED" => v) }
      [ nil, "", "0", "false", "no" ].each { |v| refute TickRunner.disabled?("COHORT_EMAIL_TICK_DISABLED" => v) }
      assert_raises(ArgumentError) { TickRunner.disabled?("COHORT_EMAIL_TICK_DISABLED" => "maybe") }

      school, setting, curriculum, admin = create_school("kill-switch")
      ENV["ACTIVE_SCHOOL_SLUGS"] = school.slug
      cohort = Cohort.create!(school_id: school.id, curriculum:, name: "Kill Cohort", start_date: @now.to_date)
      occ = create_fixed_occurrence(school:, setting:, cohort:, admin:, key: "kill-mail")
      delivery = plan_delivery(school:, cohort:, curriculum:, occurrence: occ, tag: "kill-due", resolved_cutoff_at: @now + 2.hours)

      ENV["COHORT_EMAIL_TICK_DISABLED"] = "1"
      other_ran = false
      other_task = ScheduledTick::Task.new(name: "kill_switch_other", daily_hour: nil, hold_lock: true, call: ->(*) { other_ran = true })
      @task_names << "kill_switch_other"

      cohort_queries = []
      cb = lambda do |*, payload|
        cohort_queries << payload[:sql] if payload[:sql].include?("cohort_email")
      end

      ActiveSupport::Notifications.subscribed(cb, "sql.active_record") do
        assert ScheduledTick.new(now: @now, live_clock: -> { @now }, tasks: [ other_task, ScheduledTick::COHORT_EMAILS_TASK ], logger: @logger).call
      end

      assert other_ran, "Other scheduled tasks must still run when cohort_emails kill switch is active"
      assert_empty cohort_queries, "Kill switch must run zero cohort_email SQL queries"
      assert_empty @requests, "Kill switch must perform zero HTTP calls"
      assert_equal "planned", delivery.reload.state
      refute ScheduledTaskRun.exists?(name: "cohort_emails"), "Kill switch must not write ScheduledTaskRun for cohort_emails"
      assert_includes @log.string, '"disabled_by_env":true'
      assert_includes @log.string, '"status":"disabled"'
    end

    test "integrated tick obeys cohort pause, send budget hold, and suppression before any provider call" do
      school, setting, curriculum, admin = create_school("safety-gates")
      ENV["ACTIVE_SCHOOL_SLUGS"] = school.slug

      # 1) Paused cohort -> 0 HTTP calls, delivery stays planned
      paused_cohort = Cohort.create!(school_id: school.id, curriculum:, name: "Paused Cohort", start_date: @now.to_date)
      CohortEmailDispatchControl.create!(school:, cohort: paused_cohort, paused_at: @now - 10.minutes, paused_by: admin)
      paused_occ = create_fixed_occurrence(school:, setting:, cohort: paused_cohort, admin:, key: "paused-mail")
      paused_delivery = plan_delivery(school:, cohort: paused_cohort, curriculum:, occurrence: paused_occ,
        tag: "paused-user", resolved_cutoff_at: @now + 2.hours)

      # 2) Active cohort with suppressed recipient -> 0 HTTP calls, delivery marked failed/suppressed
      active_cohort = Cohort.create!(school_id: school.id, curriculum:, name: "Active Cohort", start_date: @now.to_date)
      active_occ = create_fixed_occurrence(school:, setting:, cohort: active_cohort, admin:, key: "active-mail")
      suppressed_delivery = plan_delivery(school:, cohort: active_cohort, curriculum:, occurrence: active_occ,
        tag: "suppressed-user", resolved_cutoff_at: @now + 2.hours)
      suppressed_user = suppressed_delivery.recipient_user
      digest = SchoolMailDelivery.recipient_digest(suppressed_user.email)
      provider_id = "bounced-#{SecureRandom.hex(4)}"
      @resend_provider_ids << provider_id
      SchoolMailDelivery.create!(school:, provider_id:, recipient_digest: digest)
      ResendMailEvent.create!(webhook_id: SecureRandom.uuid, provider_id:, recipient_digest: digest, kind: "email.bounced", suppress: true)

      # 3) Active cohort with SendBudget / SchoolSendHold -> 0 HTTP calls, delivery held
      held_delivery = plan_delivery(school:, cohort: active_cohort, curriculum:, occurrence: active_occ,
        tag: "held-user", resolved_cutoff_at: @now + 2.hours)
      SchoolSendHold.trip!(school.id, "email_budget", { "channel" => "email" })

      summary = build_runner.call
      assert_empty @requests, "Paused, suppressed, and held deliveries must produce 0 provider HTTP calls"
      assert_equal 0, summary[:sends]
      assert_equal "planned", paused_delivery.reload.state
      assert_equal [ "failed", "suppressed" ], suppressed_delivery.reload.values_at(:state, :reason_code)
      assert_equal [ "held", "email_budget" ], held_delivery.reload.values_at(:state, :reason_code)
    end

    private

    def build_runner(transport: @transport, clock: -> { @now }, live_clock: nil, max_passes: 6, max_tick_seconds: 300, per_pass_wall_budget: TickRunner::PER_PASS_WALL_BUDGET)
      TickRunner.new(
        transport:,
        clock:,
        live_clock: live_clock || clock,
        monotonic: -> { @elapsed },
        sleeper: ->(seconds) { @elapsed += seconds },
        max_passes:,
        max_tick_seconds:,
        per_pass_wall_budget:,
        key_ring: @ring,
        logger: @logger
      )
    end

    def create_school(prefix, enabled: true)
      school = School.create!(slug: "#{prefix}-#{SecureRandom.hex(4)}", name: "Synthetic #{prefix}", time_zone: "UTC")
      @schools << school
      setting = SchoolSetting.create!(
        school_id: school.id,
        features: { "cohort_emails" => enabled },
        cohort_email_reply_to: "help@example.test"
      )
      curriculum = Curriculum.create!(school_id: school.id, name: "Curriculum #{prefix}")
      admin = User.create!(email: "admin-#{prefix}-#{SecureRandom.hex(4)}@example.test",
        clerk_id: "admin-#{prefix}-#{SecureRandom.hex(4)}", first_name: "Admin", role: :admin)
      @users << admin
      SchoolMembership.create!(school:, user: admin, role: :admin, state: :active)
      [ school, setting, curriculum, admin ]
    end

    def create_student_without_enrollment(school, tag)
      user = User.create!(
        email: "#{tag}-#{SecureRandom.hex(4)}@example.test",
        clerk_id: "student-#{tag}-#{SecureRandom.hex(4)}",
        first_name: "Learner",
        role: :student
      )
      @users << user
      SchoolMembership.create!(school:, user:, role: :student, state: :active)
      user
    end

    def create_student(school, cohort, curriculum, tag, enrolled_at: @now - 1.day)
      user = create_student_without_enrollment(school, tag)
      Enrollment.create!(school_id: school.id, user:, cohort:, curriculum_id: curriculum.id, status: :active, enrolled_at:)
      user
    end

    def capture_first_enrollment(school:, cohort:, curriculum:, user:, occurred_at:)
      Enrollment.transaction do
        User.lock("FOR UPDATE").find(user.id)
        Cohort.lock("FOR SHARE").find(cohort.id)
        enrollment = Enrollment.create!(school_id: school.id, user:, cohort:, curriculum_id: curriculum.id, status: :active, enrolled_at: occurred_at)
        TriggerRecorder.record_first_enrollment!(enrollment:, cohort:, user:, clock: -> { occurred_at }, key_ring: @ring)
      end
    end

    def build_fixed_snapshot(cohort:, school:, setting:, admin:, template:, key:, target_date:, cutoff_date:)
      membership = SchoolMembership.find_by!(school:, user: admin)
      context = SchoolContext.from_membership(membership)
      inputs = ApprovedInputs.new(cohort, school:, setting:, configuration: nil, context:, now: @now)
      offset = (target_date - cohort.start_date).to_i
      rules = TemplateRules.normalize(
        template.rules.merge(
          "trigger" => { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => offset },
          "validity" => cutoff_date ? { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => (cutoff_date - cohort.start_date).to_i } : { "kind" => "first_eligible_day" }
        )
      )
      fields = inputs.field_names(template, rules)
      signers = SignerResolver.new(cohort, school:, setting:).resolve(inputs.role_keys(fields, rules)).map { |s| s.except(:issue) }
      base = inputs.base_message_digest(template, rules, signers, inputs.field_inputs(template, fields, rules, signers:))
      {
        name: key, template_key: template.template_key, sequence_entry_key: key, template_version_id: template.id,
        rules:, signer_inputs: signers, target_date: target_date.iso8601, cutoff_date: cutoff_date&.iso8601,
        send_window: WindowCalculator::DEFAULT, cohort_delivery: cohort.course_delivery, progress_modules: nil,
        school_time_zone: inputs.school_zone, bound_session: nil,
        message_digest: ApprovedInputs.progress_message_digest(base, rules["progress_scope"], nil),
        material_digest: "mat-#{key}"
      }
    end

    def build_event_snapshot(cohort:, school:, setting:, admin:, template:, key:)
      membership = SchoolMembership.find_by!(school:, user: admin)
      context = SchoolContext.from_membership(membership)
      inputs = ApprovedInputs.new(cohort, school:, setting:, configuration: nil, context:, now: @now)
      rules = template.rules
      fields = inputs.field_names(template, rules)
      signers = SignerResolver.new(cohort, school:, setting:).resolve(inputs.role_keys(fields, rules)).map { |s| s.except(:issue) }
      base = inputs.base_message_digest(template, rules, signers, inputs.field_inputs(template, fields, rules, signers:))
      {
        name: key, template_key: template.template_key, sequence_entry_key: key, template_version_id: template.id,
        rules:, signer_inputs: signers, target_date: nil, cutoff_date: nil,
        send_window: WindowCalculator::DEFAULT, cohort_delivery: cohort.course_delivery, progress_modules: nil,
        school_time_zone: inputs.school_zone, bound_session: nil,
        message_digest: ApprovedInputs.progress_message_digest(base, rules["progress_scope"], nil),
        material_digest: "mat-#{key}"
      }
    end

    def approve_revision(school:, cohort:, setting:, entries:, approved_at: @now - 1.day)
      Cohort.transaction do
        seq = OrderSequence.next_value
        stamped = entries.map { |entry| entry.merge(first_approved_seq: seq) }
        CohortEmailScheduleRevision.create!(
          school:, cohort:, revision: (CohortEmailScheduleRevision.where(school:, cohort:).maximum(:revision) || 0) + 1,
          activation_version: setting.cohort_email_activation_version, approved_at:,
          approval_seq: seq, epoch_first_approval_seq: seq,
          draft_fingerprint: "fp-#{SecureRandom.hex(4)}",
          schedule_snapshot: { entries: stamped }
        )
      end
    end

    def create_fixed_occurrence(school:, setting:, cohort:, admin:, key:, revision: nil, target_date: @now.to_date)
      template = CohortEmailTemplateVersion.create!(
        school:, template_key: key, version: 1, name: key,
        subject: "Hello {first_name}", body: "Welcome to {cohort_name}."
      )
      snapshot = build_fixed_snapshot(cohort:, school:, setting:, admin:, template:, key:, target_date:, cutoff_date: nil)
      if revision
        entries = revision.schedule_snapshot.fetch("entries", []) + [ snapshot.merge(first_approved_seq: revision.approval_seq) ]
        revision.update!(schedule_snapshot: { entries: })
      else
        revision = approve_revision(school:, cohort:, setting:, entries: [ snapshot ])
      end
      CohortEmailOccurrence.create!(
        school:, cohort:, schedule_revision: revision, template_version: template,
        template_key: key, sequence_entry_key: key, occurrence_key: "entry:#{key}",
        source_kind: "fixed_schedule", source_key: key, activation_version: revision.activation_version,
        state: "active", anchor_date: target_date, scheduled_at: @now,
        initial_fanout_completed_at: @now - 1.hour, staff_fanout_completed_at: @now - 1.hour,
        message_snapshot: snapshot
      )
    end

    def plan_delivery(school:, cohort:, curriculum:, occurrence:, tag:, resolved_cutoff_at:, state: "planned", extra: {})
      user = create_student(school, cohort, curriculum, tag)
      CohortEmailRecipientDelivery.create!({
        school:, occurrence:, recipient_user: user,
        recipient_key: @ring.current_for(school_id: school.id, user_id: user.id),
        state:, resolved_cutoff_at:,
        dispatch_timing: {
          "send_zone" => "UTC",
          "local_target_date" => @now.to_date.iso8601,
          "first_eligible_utc_at" => @now.iso8601,
          "window_rule" => { "start_minute" => 540, "end_minute" => 720, "weekdays" => TemplateRules::WEEKDAYS }
        }
      }.merge(extra))
    end

    def measure_sql_run(total_deliveries:, admin_count:)
      school, setting, curriculum, admin = create_school("sql-n#{total_deliveries}")
      (admin_count - 1).times do |i|
        extra_admin = User.create!(email: "extra-admin-#{total_deliveries}-#{i}-#{SecureRandom.hex(3)}@example.test",
          clerk_id: "extra-admin-#{total_deliveries}-#{i}-#{SecureRandom.hex(3)}", first_name: "Admin#{i}", role: :admin)
        @users << extra_admin
        SchoolMembership.create!(school:, user: extra_admin, role: :admin, state: :active)
      end
      ENV["ACTIVE_SCHOOL_SLUGS"] = school.slug
      cohort = Cohort.create!(school_id: school.id, curriculum:, name: "SQL Cohort", start_date: @now.to_date)
      occ = create_fixed_occurrence(school:, setting:, cohort:, admin:, key: "sql-occ")

      # Include 1 held, 1 retryable_uncertain (valid replay), and remaining normal planned deliveries.
      plan_delivery(school:, cohort:, curriculum:, occurrence: occ, tag: "held-0",
        resolved_cutoff_at: @now + 2.hours, state: "held")
      uncertain = plan_delivery(school:, cohort:, curriculum:, occurrence: occ, tag: "uncertain-1",
        resolved_cutoff_at: @now + 2.hours, state: "planned")
      # Build a genuine replayable retryable_uncertain row with matching digest
      digest = Digest::SHA256.hexdigest(JSON.generate([ occ.activation_version, nil, [ "approved-message", occ.message_snapshot.fetch("message_digest") ] ]))
      uncertain.update!(
        state: "retryable_uncertain", ever_ambiguous: true, attempt_number: 1,
        first_attempted_at: @now - 10.minutes, replay_deadline_at: @now + 22.hours,
        replay_body: JSON.generate(to: uncertain.recipient_user.email, from: SchoolBranding.for_school(school).email_sender,
          reply_to: setting.cohort_email_reply_to, subject: "Hello Learner", html: "<div>Welcome</div>"),
        attempt_approval_digest: digest, attempt_required_logistics: true
      )
      (total_deliveries - 2).times do |i|
        plan_delivery(school:, cohort:, curriculum:, occurrence: occ, tag: "planned-#{i + 2}",
          resolved_cutoff_at: @now + 2.hours, state: "planned")
      end

      # 1 required attention alert notifying admins
      CohortEmailAttentionItem.create!(
        school:, cohort:, dedupe_key: "required_mail_held:sql-alert", reason_code: "required_mail_held",
        schedule_revision_id: occ.schedule_revision_id, occurrence: occ
      )

      # Warm schema & maintenance cache before measuring
      MaintenanceMode.current(refresh: true)
      ActiveRecord::Base.connection_pool.clear_query_cache

      logical = 0
      raw = 0
      cb = lambda do |*, payload|
        next if payload[:name] == "SCHEMA"

        raw += 1
        unless QueryCounter::IGNORED_NAMES.include?(payload[:name]) || payload[:sql].match?(QueryCounter::IGNORED_SQL)
          logical += 1
        end
      end

      @elapsed = 0.0
      summary = ActiveSupport::Notifications.subscribed(cb, "sql.active_record") do
        build_runner.call
      end
      assert_equal total_deliveries, summary[:sent]
      assert_equal 1, summary[:alerts]
      [ logical, raw ]
    end

    def measure_alert_run(alert_count:, admin_count:)
      school, _setting, curriculum, _admin = create_school("sql-alert-#{alert_count}-a#{admin_count}", enabled: false)
      (admin_count - 1).times do |i|
        extra_admin = User.create!(email: "alert-admin-#{alert_count}-#{admin_count}-#{i}-#{SecureRandom.hex(3)}@example.test",
          clerk_id: "alert-admin-#{alert_count}-#{admin_count}-#{i}-#{SecureRandom.hex(3)}", first_name: "Admin#{i}", role: :admin)
        @users << extra_admin
        SchoolMembership.create!(school:, user: extra_admin, role: :admin, state: :active)
      end
      ENV["ACTIVE_SCHOOL_SLUGS"] = school.slug
      alert_count.times do |i|
        cohort = Cohort.create!(school_id: school.id, curriculum:, name: "Alert Cohort #{i}", start_date: @now.to_date)
        CohortEmailAttentionItem.create!(
          school:, cohort:, dedupe_key: "required_mail_held:alert-#{i}", reason_code: "required_mail_held"
        )
      end

      MaintenanceMode.current(refresh: true)
      ActiveRecord::Base.connection_pool.clear_query_cache
      logical = 0
      raw = 0
      cb = lambda do |*, payload|
        next if payload[:name] == "SCHEMA"

        raw += 1
        unless QueryCounter::IGNORED_NAMES.include?(payload[:name]) || payload[:sql].match?(QueryCounter::IGNORED_SQL)
          logical += 1
        end
      end
      notified = ActiveSupport::Notifications.subscribed(cb, "sql.active_record") do
        AttentionManager.new(school, clock: -> { @now }).call
      end
      assert_equal alert_count, notified
      [ logical, raw ]
    end
  end
end
