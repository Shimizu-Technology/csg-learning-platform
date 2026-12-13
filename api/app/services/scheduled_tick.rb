class ScheduledTick
  LOCK_KEY = 4_853_480_000_000_001
  QA_NOW_OFFSET_FORMAT = /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2})\z/i
  Task = Data.define(:name, :daily_hour, :call, :hold_lock) do
    def initialize(name:, daily_hour:, call:, hold_lock: true)
      super(name: name, daily_hour: daily_hour, call: call, hold_lock: hold_lock)
    end
  end

  def self.daily_unlock_hour
    hour = Integer(ENV.fetch("SCHEDULED_DAILY_UNLOCK_HOUR", "7"), 10)
    raise ArgumentError, "SCHEDULED_DAILY_UNLOCK_HOUR must be 0..23" unless (0..23).cover?(hour)

    hour
  end

  def self.dry_run(environment = ENV)
    raw = environment["SCHEDULED_TICK_DRY_RUN"].to_s
    return false if raw.empty?

    value = raw.strip.downcase
    return true if %w[1 true yes].include?(value)

    raise ArgumentError, "SCHEDULED_TICK_DRY_RUN must be empty (real run), 1, true or yes"
  end

  def self.resolve_qa_clock(environment = ENV, production: Rails.env.production?)
    qa_now_raw = environment["SCHEDULED_TICK_QA_NOW"].to_s.strip
    qa_enabled_raw = environment["ENABLE_QA_SCHEDULED_CLOCK"].to_s.strip

    if production
      if qa_now_raw.present? || qa_enabled_raw.present?
        raise ArgumentError, "SCHEDULED_TICK_QA_NOW and ENABLE_QA_SCHEDULED_CLOCK are forbidden in production"
      end

      return nil
    end

    return nil if qa_now_raw.empty?
    raise ArgumentError, "SCHEDULED_TICK_QA_NOW requires ENABLE_QA_SCHEDULED_CLOCK=1" unless qa_enabled_raw == "1"
    unless qa_now_raw.match?(QA_NOW_OFFSET_FORMAT)
      raise ArgumentError, "SCHEDULED_TICK_QA_NOW must be ISO-8601 with an explicit timezone offset"
    end

    Time.iso8601(qa_now_raw).utc
  end

  SCHOOL_TASKS = %w[intervention_follow_ups daily_unlocks learner_nudges].freeze

  DAILY_UNLOCK_TASK = Task.new(name: "daily_unlocks", daily_hour: daily_unlock_hour,
    call: ->(now, last_date, metrics, school) { DailyUnlockNotifications.new.call(now: now, last_date: last_date, metrics: metrics, school_id: school&.id) })

  COHORT_EMAILS_TASK = Task.new(
    name: "cohort_emails",
    daily_hour: nil,
    hold_lock: false,
    call: ->(now, _last_date, metrics) {
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      CohortEmails::TickRunner.new(
        clock: -> { now + [ Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, 0.0 ].max },
        live_clock: -> { Time.current }
      ).call(metrics: metrics)
    }
  )

  TASKS = [
    # Hourly: scheduled updates go out at the first tick at or after their time (U-3.6).
    Task.new(name: "scheduled_updates", daily_hour: nil, call: ->(now, _last_date, metrics) { ScheduledAnnouncementPublisher.new.call(now: now, metrics: metrics) }),
    Task.new(name: "intervention_follow_ups", daily_hour: 8, call: ->(now, _last_date, metrics, school) { InterventionFollowUpJob.perform_now(now, metrics: metrics, school_id: school&.id) }),
    DAILY_UNLOCK_TASK,
    Task.new(name: "expo_push_receipts", daily_hour: nil, call: ->(_now, _last_date, metrics) { ExpoPushReceiptJob.new.drain_due(metrics: metrics) }),
    # Hourly, so a 24h or 48h reminder lands within the hour it becomes due;
    # it sends nothing 21:00-08:00 school time (W9.3).
    Task.new(name: "learner_nudges", daily_hour: nil, call: ->(now, _last_date, metrics, school) { LearnerNudges.new.call(now: now, metrics: metrics, school_id: school&.id) }),
    # Hourly: retry stored-object deletions that failed (class and student files).
    # Storage calls run outside the global advisory-lock transaction; each key
    # takes its own short lock in S3ObjectCleanup.
    Task.new(name: "s3_cleanup_retries", daily_hour: nil, hold_lock: false, call: ->(now, _last_date, metrics) { CohortFile.purge_expired_pending!(now: now)
      S3ObjectGrant.sweep_expired_editor_uploads!(now: now, metrics: metrics)
      PendingS3Deletion.drain!(now: now, metrics: metrics) }),
    Task.new(name: "learner_work_export_retention", daily_hour: nil, hold_lock: false,
      call: ->(now, _last_date, _metrics) { LearnerWorkExport.maintain!(now: now) }),
    # Bounded batched pruning of expired webhook delivery receipts (X-6.5).
    Task.new(name: "github_webhook_retention", daily_hour: nil, call: ->(now, _last_date, metrics) { GithubWebhookDelivery.prune_for_tick!(now: now, metrics: metrics) }),
    # Hourly: reconcile opted-in GitHub App bindings, replay staged webhooks, refresh
    # pending check runs, and evaluate grade suggestions (X-6.6). Runs outside the
    # global advisory-lock transaction with durable per-binding leases and a wall-clock budget.
    Task.new(
      name: "github_reconciliation",
      daily_hour: nil,
      hold_lock: false,
      call: ->(now, _last_date, metrics) { GithubReconciliationService.new(max_duration: GithubReconciliationService::DEFAULT_MAX_DURATION).call(now: now, metrics: metrics) }
    ),
    Task.new(
      name: "submission_grade_notifications",
      daily_hour: nil,
      hold_lock: false,
      call: ->(now, _last_date, metrics) { SubmissionGradeNotificationIntent.drain_pending!(now: now, metrics: metrics) }
    ),
    # Hourly: bounded pruning of delivery signal, send budget and new-DM
    # counters older than DeliveryCounter::RETENTION (W5-SIGNALS, W5-SEND-BUDGET).
    Task.new(name: "delivery_counter_retention", daily_hour: nil, hold_lock: false,
      call: ->(now, _last_date, metrics) { DeliveryCounter.prune!(now: now, metrics: metrics) }),
    # Hourly: record deferred mail acceptances, then evaluate bounces and
    # complaints whose acceptance was missing (or whose check failed) when
    # their webhook arrived (W5-SEND-BUDGET).
    Task.new(name: "school_mail_acceptance_recovery", daily_hour: nil,
      call: ->(now, _last_date, metrics) {
        PendingSchoolMailAcceptance.drain!(metrics: metrics)
        SendBudget.reconcile_reputation_events!(now: now, metrics: metrics)
      }),
    # Hourly: drain durable Redo/close GitHub issue intents for opted-in cohorts (X-6.8).
    # Runs outside the global advisory-lock transaction with its own durable row/scope leases
    # and wall-clock budget so GitHub HTTP never pins a PgBouncer transaction.
    Task.new(
      name: "github_issue_deliveries",
      daily_hour: nil,
      hold_lock: false,
      call: ->(now, _last_date, metrics) { GithubIssueDeliveryDrain.new(max_duration: GithubIssueDeliveryDrain::DEFAULT_MAX_DURATION).call(now: now, metrics: metrics) }
    ),
    Task.new(name: "db_backup_freshness", daily_hour: nil,
      call: ->(now, _last_date, metrics) { DbBackupFreshness.new.call(now: now, metrics: metrics) }),
    # Hourly: send worrying-message alerts the request couldn't (a crash, an
    # outage, a provider that never started). Push and email HTTP run outside
    # the global advisory-lock transaction. A flag still undelivered after
    # its run ends the task in error, which alerts the ops list.
    Task.new(
      name: "study_helper_alerts",
      daily_hour: nil,
      hold_lock: false,
      call: ->(now, _last_date, metrics) { StudyHelper::AlertDelivery.drain!(now: now, metrics: metrics) }
    ),
    # Hourly: sweep crashed AI dispatch claims, prune expired throttle buckets/holds,
    # run registered feature content purgers, and enforce metadata retention caps
    # while scrubbing (never deleting) expired unsettled financial holds.
    Task.new(
      name: "ai_retention_purge",
      daily_hour: nil,
      hold_lock: false,
      call: ->(now, _last_date, metrics) { Ai::RetentionPurger.new.call(now: now, metrics: metrics) }
    ),
    # Hourly: bounded round-robin cohort email maintenance, planning, dispatch,
    # and attention notifications. Runs last and outside the global advisory lock
    # so slow HTTP or a school backlog never blocks existing scheduled tasks.
    COHORT_EMAILS_TASK
  ].freeze

  def initialize(now: Time.current, dry_run: self.class.dry_run, tasks: TASKS, logger: Rails.logger, live_clock: -> { Time.current })
    @now, @dry_run, @tasks, @logger, @live_clock = now, dry_run, tasks, logger, live_clock
    @started_monotonic = monotonic
  end

  def call
    started = monotonic
    results = []
    success = true
    locked_tasks, unlocked_tasks = @tasks.partition do |task|
      # Activated follow-ups own their claim transaction and send after it
      # commits. The global tick transaction would delay that commit.
      task.hold_lock && !(SchoolContext.enabled? && task.name == "intervention_follow_ups")
    end
    ran_locked = false

    if locked_tasks.any?
      ScheduledTaskLockRecord.connection_pool.with_connection do |connection|
        connection.transaction do
          connection.execute("SET LOCAL idle_in_transaction_session_timeout = 0")
          locked = connection.uncached { connection.select_value("SELECT pg_try_advisory_xact_lock(#{LOCK_KEY})") }
          if locked
            ran_locked = true
            locked_tasks.each do |task|
              schools_for(task).each do |school|
                result = run(task, school)
                results << result
                success = false if result[:status] == "error"
              end
            end
          else
            results << { name: "tick", status: "overlap", claimed: 0, sent: 0, failed: 0 }
          end
        end
      end
    else
      ran_locked = true
    end

    if ran_locked
      unlocked_tasks.each do |task|
        schools_for(task).each do |school|
          result = run(task, school)
          results << result
          success = false if result[:status] == "error"
        end
      end
    end

    success
  rescue StandardError, NotImplementedError => error
    results << { name: "tick", status: "error", error: error.class.name }
    DeliverySignals.failure!(nil, :scheduled_task, detail: "tick #{error.class.name}") unless @dry_run
    false
  ensure
    @logger.info("[ScheduledTick] #{ { at: @now.iso8601, dry_run: @dry_run, catch_up_days: DailyUnlockNotifications::CATCH_UP_DAYS, tasks: results, duration_ms: ((monotonic - started) * 1000).round }.to_json }")
  end

  private

  def schools_for(task)
    return [ nil ] unless SchoolContext.enabled? && SCHOOL_TASKS.include?(task.name)

    @schools ||= School.where(slug: SchoolContext.active_slugs).order(:id).to_a
  end

  def run(task, school = nil)
    started = monotonic
    metrics = { claimed: 0, sent: 0, failed: 0 }
    name = ScheduledTaskRun.task_key(task.name, school_id: school&.id)
    if task.name == "cohort_emails" && CohortEmails::TickRunner.disabled?(ENV, logger: @logger)
      CohortEmails::TickRunner.new(clock: advancing_clock, live_clock: @live_clock, logger: @logger).call(metrics: metrics, already_disabled: true)
      return { name: name, status: "disabled", **metrics, duration_ms: ((monotonic - started) * 1000).round }
    end

    state = ScheduledTaskRun.find_by(name: name)
    school_now = @now.in_time_zone(school&.time_zone || Rails.application.config.x.school.time_zone)
    due = if task.daily_hour
      school_now.hour >= task.daily_hour && (!state&.last_school_date || state.last_school_date < school_now.to_date)
    else
      !state&.last_succeeded_at || state.last_succeeded_at.to_i / 3600 < @now.to_i / 3600
    end
    daily_due = due
    if task.equal?(DAILY_UNLOCK_TASK) && school
      previous = state&.last_result&.fetch("deferred_cohorts", {}) || {}
      held, released = DailyUnlockNotifications.quiet_plan(now: @now, school: school, pending: previous, daily_due: daily_due)
      due ||= released.any?
      unlock_options = { held: held, released: released, only_deferred: !daily_due && released.any? }
    end
    metrics.merge!(preview(task, state, school, unlock_options || {})) if @dry_run
    if due && !@dry_run
      if unlock_options
        DailyUnlockNotifications.new.call(now: @now, last_date: state&.last_school_date, metrics: metrics,
          school_id: school.id, **unlock_options)
        metrics[:deferred_cohorts] = held if held.any?
      elsif task.equal?(COHORT_EMAILS_TASK)
        CohortEmails::TickRunner.new(clock: advancing_clock, live_clock: @live_clock, logger: @logger).call(
          metrics: metrics,
          continuations: state&.last_result&.fetch("planner_continuations", nil),
          maintenance_continuations: state&.last_result&.fetch("maintenance_continuations", nil)
        )
      else
        # Existing two-argument extension callables remain supported.
        arguments = [ @now, state&.last_school_date, metrics, school ]
        argument_count = [ 2, 4 ].include?(task.call.arity) ? task.call.arity : 3
        task.call.call(*arguments.take(argument_count))
      end
    end
    partial = metrics[:backlog_remaining] == true
    status = due ? (@dry_run ? "would_run" : (partial ? "partial" : "run")) : "skipped"
    result = { name: name, status: status, **metrics, duration_ms: ((monotonic - started) * 1000).round }
    record_result(name, state, result, school_date: daily_due ? school_now.to_date : state&.last_school_date, succeeded: due && !partial) unless @dry_run || !due
    result
  rescue StandardError, NotImplementedError => error
    deferred = (held || {}).merge(previous || {})
    metrics[:deferred_cohorts] = deferred if deferred.any?
    if task.equal?(COHORT_EMAILS_TASK)
      if metrics.key?(:maintenance_continuations) || metrics.key?("maintenance_continuations")
        metrics.delete(:maintenance_continuations) if metrics[:maintenance_continuations].blank?
        metrics.delete("maintenance_continuations") if metrics["maintenance_continuations"].blank?
      else
        previous_maintenance = state&.last_result&.fetch("maintenance_continuations", nil)
        metrics[:maintenance_continuations] = previous_maintenance if previous_maintenance.present?
      end
    end
    result = { name: name, status: "error", **metrics, error: error.class.name, duration_ms: ((monotonic - started) * 1000).round }
    DeliverySignals.failure!(signal_school_id(task, school), :scheduled_task, detail: "#{name} #{error.class.name}") unless @dry_run
    begin
      record_result(name, state, result, school_date: school_now&.to_date, succeeded: false) unless @dry_run
    rescue StandardError
      # A failed checkpoint must not prevent the remaining tasks from running.
    end
    result
  end

  # A per-school task's failure belongs to its school (CSG while the flag is
  # off); every other task is the platform's.
  def signal_school_id(task, school)
    return school.id if school
    return School::CSG_ID if SCHOOL_TASKS.include?(task.name) && !SchoolContext.enabled?

    nil
  end

  def preview(task, state, school, unlock_options)
    case task.name
    when "intervention_follow_ups" then InterventionFollowUpJob.preview(@now, school_id: school&.id)
    when "daily_unlocks" then DailyUnlockNotifications.new.preview(now: @now, last_date: state&.last_school_date, school_id: school&.id, **unlock_options)
    when "db_backup_freshness" then DbBackupFreshness.preview
    when "scheduled_updates" then ScheduledAnnouncementPublisher.preview(@now)
    when "expo_push_receipts" then { would_claim: ExpoPushReceipt.due.limit(ExpoPushReceiptJob::BATCH_SIZE).count }
    when "learner_nudges" then LearnerNudges.preview(@now, school_id: school&.id)
    when "github_webhook_retention" then GithubWebhookDelivery.prune_preview(now: @now)
    when "github_reconciliation" then GithubReconciliationService.preview(@now)
    when "github_issue_deliveries" then GithubIssueDeliveryDrain.preview(@now)
    when "ai_retention_purge" then Ai::RetentionPurger.preview(@now)
    when "study_helper_alerts" then { would_claim: StudyHelperFlag.alert_due(@now).limit(StudyHelper::AlertDelivery::BATCH_LIMIT).count }
    when "cohort_emails" then CohortEmails::TickRunner.preview(now: @now, live_clock: @live_clock, logger: @logger)
    else {}
    end
  end

  def record_result(name, state, result, school_date:, succeeded:)
    state ||= ScheduledTaskRun.create_or_find_by!(name: name)
    ScheduledTaskRun.uncached do
      state.with_lock do
        attributes = {}
        if state.last_attempted_at.nil? || @now >= state.last_attempted_at
          attributes[:last_attempted_at] = @now
          attributes[:last_result] = result
        end
        if succeeded
          next_succeeded_at = [ state.last_succeeded_at, @now ].compact.max
          attributes[:last_succeeded_at] = next_succeeded_at if next_succeeded_at != state.last_succeeded_at
          if school_date
            next_school_date = [ state.last_school_date, school_date ].compact.max
            attributes[:last_school_date] = next_school_date if next_school_date != state.last_school_date
          end
        end
        state.update!(attributes) if attributes.any?
      end
    end
  end

  def advancing_clock
    -> { @now + [ monotonic - @started_monotonic, 0.0 ].max }
  end

  def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)
end
