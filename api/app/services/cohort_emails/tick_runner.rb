module CohortEmails
  # Bounded round-robin scheduled runner for cohort emails across schools.
  # Runs outside ScheduledTick's global advisory-lock transaction so slow HTTP
  # or a school backlog never blocks existing scheduled tasks.
  class TickRunner
    DEFAULT_MAX_PASSES = 6
    DEFAULT_MAX_TICK_SECONDS = 300
    HOUR_BOUNDARY_MARGIN = 30.seconds
    PER_PASS_WALL_BUDGET = 50.seconds
    ATTENTION_MAX_ITEMS = 100
    ATTENTION_MAX_SECONDS = 5.seconds
    CAPACITY_BACKLOG_ALERT_KIND = "cohort_email_capacity_backlog".freeze

    def self.disabled?(environment = ENV)
      raw = environment["COHORT_EMAIL_TICK_DISABLED"].to_s
      return false if raw.empty?

      value = raw.strip.downcase
      return true if %w[1 true yes].include?(value)
      return false if %w[0 false no].include?(value)

      raise ArgumentError, "COHORT_EMAIL_TICK_DISABLED must be empty, 0, false, no, 1, true or yes"
    end

    def self.max_passes(environment = ENV)
      raw = environment["COHORT_EMAIL_MAX_PASSES"].to_s.strip
      return DEFAULT_MAX_PASSES if raw.empty?

      value = Integer(raw, 10)
      raise ArgumentError, "COHORT_EMAIL_MAX_PASSES must be positive" unless value.positive?

      value
    end

    def self.max_tick_seconds(environment = ENV)
      raw = environment["COHORT_EMAIL_MAX_TICK_SECONDS"].to_s.strip
      return DEFAULT_MAX_TICK_SECONDS if raw.empty?

      value = Float(raw)
      raise ArgumentError, "COHORT_EMAIL_MAX_TICK_SECONDS must be positive" unless value.positive?

      value
    end

    def self.preview(now: Time.current, live_clock: -> { Time.current }, environment: ENV)
      if disabled?(environment)
        return { would_plan: 0, would_claim: 0, would_expire: 0, would_alert: 0, disabled_by_env: true }
      end

      new(clock: -> { now }, live_clock:, environment:).preview
    end

    def initialize(
      transport: nil,
      clock: -> { Time.current },
      live_clock: nil,
      monotonic: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) },
      sleeper: Kernel.method(:sleep),
      max_passes: nil,
      max_tick_seconds: nil,
      per_pass_wall_budget: PER_PASS_WALL_BUDGET,
      key_ring: nil,
      logger: Rails.logger,
      environment: ENV
    )
      @transport = transport
      @clock = clock
      @live_clock = live_clock || clock
      @monotonic = monotonic
      @sleeper = sleeper
      @environment = environment
      @max_passes = max_passes || self.class.max_passes(environment)
      @max_tick_seconds = max_tick_seconds || self.class.max_tick_seconds(environment)
      @per_pass_wall_budget = per_pass_wall_budget
      @key_ring = key_ring
      @logger = logger
    end

    def call(metrics: {}, continuations: nil)
      started = @monotonic.call
      tick_now = @clock.call

      if self.class.disabled?(@environment)
        summary = build_summary(tick_now:, started:, disabled_by_env: true, skipped_disabled: true)
        metrics.merge!(summary)
        @logger.info("[CohortEmails::TickRunner] #{summary.to_json}")
        return summary
      end

      Transport.require_committed_transaction!

      enabled_schools, settings_by_school, maintenance_only_schools = discover_schools
      enabled_ids = enabled_schools.map(&:id).to_set
      schools = (enabled_schools + maintenance_only_schools).sort_by(&:id)

      if schools.empty?
        summary = build_summary(
          tick_now:, started:,
          schools_enabled: 0, schools_maintenance_only: 0,
          skipped_disabled: true
        )
        metrics.merge!(summary)
        @logger.info("[CohortEmails::TickRunner] #{summary.to_json}")
        return summary
      end

      tick_hour_end = Time.at(((tick_now.to_i / 3600) + 1) * 3600).utc
      until_hour_margin = [ (tick_hour_end - HOUR_BOUNDARY_MARGIN - tick_now).to_f, 0.0 ].max
      invocation_deadline = started + [ @max_tick_seconds.to_f, until_hour_margin ].min
      invocation_remaining = -> { [ invocation_deadline - @monotonic.call, 0.0 ].max }

      start_index = (tick_now.to_i / 3600) % schools.size
      ordered_schools = schools.rotate(start_index)

      handled_ids_by_school = Hash.new { |hash, key| hash[key] = Set.new }
      continuations_by_school = normalize_continuations(continuations)
      planner_backlog_by_school = Hash.new(false)
      school_done = {}

      totals = {
        passes: 0, claimed: 0, sends: 0, sent: 0, failed: 0,
        settled: 0, planned: 0, expired: 0, alerts: 0,
        capacity_alerts: 0, writes: 0
      }

      maintenance = MaintenancePass.new(clock: @clock, live_clock: @live_clock, monotonic: @monotonic)
      planner = Planner.new(clock: @clock, monotonic: @monotonic, key_ring: @key_ring) if enabled_schools.any?
      dispatcher = nil

      @max_passes.times do
        break if invocation_remaining.call <= 0

        active_in_round = ordered_schools.reject { |school| school_done[school.id] }
        break if active_in_round.empty?

        totals[:passes] += 1
        active_in_round.each do |school|
          break if invocation_remaining.call <= 0

          pass_deadline = [ @monotonic.call + @per_pass_wall_budget.to_f, invocation_deadline ].min
          pass_remaining = -> { [ pass_deadline - @monotonic.call, 0.0 ].max }

          # Stage 1: MaintenancePass runs for every school with open A2 rows,
          # even when cohort_emails is disabled or cohorts are paused.
          maint_result = maintenance.call(school_id: school.id, remaining: pass_remaining)
          totals[:expired] += maint_result[:expired]
          totals[:writes] += maint_result[:expired]

          enabled = enabled_ids.include?(school.id)
          dispatch_stats = { claimed: 0, sends: 0, sent: 0, failed: 0, settled: 0, stopped_early: false, batch_full: false }

          # Stage 2: Planner (enabled schools only)
          if enabled && pass_remaining.call > 0
            plan_result = planner.call(
              school_id: school.id,
              continuation: continuations_by_school[school.id.to_s],
              remaining: pass_remaining,
              school: school,
              setting: settings_by_school[school.id]
            )
            if plan_result[:continuation]
              continuations_by_school[school.id.to_s] = plan_result[:continuation].deep_stringify_keys
            else
              continuations_by_school.delete(school.id.to_s)
            end
            planner_backlog_by_school[school.id] = plan_result[:backlog_remaining]
            planned_count = plan_result[:planned].to_i
            totals[:planned] += planned_count
            totals[:writes] += planned_count
          end

          # Stage 3: Dispatcher (enabled schools only; re-selects due work each pass)
          if enabled && pass_remaining.call > 0
            dispatcher ||= build_dispatcher
            dispatcher.call(
              school_id: school.id,
              handled_ids: handled_ids_by_school[school.id],
              remaining: pass_remaining,
              run_maintenance: false,
              stats: dispatch_stats
            )
            totals[:claimed] += dispatch_stats[:claimed]
            totals[:sends] += dispatch_stats[:sends]
            totals[:sent] += dispatch_stats[:sent]
            totals[:failed] += dispatch_stats[:failed]
            totals[:settled] += dispatch_stats[:settled]
            totals[:writes] += dispatch_stats[:settled]
          end

          # Stage 4: AttentionManager
          notified = 0
          if pass_remaining.call > 0 && DeliveryAlerts.notify_admins?(school)
            notified = AttentionManager.new(school, clock: @clock).call(
              max_items: ATTENTION_MAX_ITEMS,
              max_duration: [ ATTENTION_MAX_SECONDS.to_f, pass_remaining.call ].min
            )
            totals[:alerts] += notified
            totals[:writes] += notified
          end

          more_work = maint_result[:more] || notified >= ATTENTION_MAX_ITEMS
          if enabled
            more_work ||= planner_backlog_by_school[school.id] || dispatch_stats[:stopped_early] || dispatch_stats[:batch_full]
          end
          school_done[school.id] = true unless more_work
        end
      end

      backlog_remaining = handle_exhaustion(
        ordered_schools:,
        enabled_ids:,
        school_done:,
        handled_ids_by_school:,
        planner_backlog_by_school:,
        tick_now:,
        tick_hour_end:,
        totals:
      )

      summary = build_summary(
        tick_now:, started:,
        schools_enabled: enabled_schools.size,
        schools_maintenance_only: maintenance_only_schools.size,
        skipped_disabled: false,
        backlog_remaining: backlog_remaining,
        planner_continuations: continuations_by_school.presence,
        **totals
      )
      metrics.merge!(summary)
      @logger.info("[CohortEmails::TickRunner] #{summary.to_json}")
      summary
    end

    def preview
      if self.class.disabled?(@environment)
        return { would_plan: 0, would_claim: 0, would_expire: 0, would_alert: 0, disabled_by_env: true }
      end

      enabled_schools, settings_by_school, maintenance_only_schools = discover_schools
      schools = (enabled_schools + maintenance_only_schools).sort_by(&:id)
      return { would_plan: 0, would_claim: 0, would_expire: 0, would_alert: 0 } if schools.empty?

      maintenance = MaintenancePass.new(clock: @clock, live_clock: @live_clock, monotonic: @monotonic)
      planner = Planner.new(clock: @clock, monotonic: @monotonic, key_ring: @key_ring) if enabled_schools.any?

      would_expire = schools.sum { |school| maintenance.preview_count(school_id: school.id) }
      would_alert = schools.sum do |school|
        DeliveryAlerts.notify_admins?(school) ? AttentionManager.new(school, clock: @clock).preview_count(max_items: ATTENTION_MAX_ITEMS) : 0
      end
      would_plan = enabled_schools.sum do |school|
        planner.preview_count(school_id: school.id, school:, setting: settings_by_school[school.id])
      end
      would_claim = enabled_schools.sum do |school|
        DueWorkSelector.new(school_id: school.id, clock: @clock, live_clock: @live_clock).preview_count
      end

      { would_plan:, would_claim:, would_expire:, would_alert: }
    end

    private

    def discover_schools
      active_slugs = SchoolContext.active_slugs
      active_schools = active_slugs.any? ? School.where(slug: active_slugs).order(:id).to_a : []
      settings_by_school = if active_schools.any?
        SchoolSetting.where(school_id: active_schools.map(&:id)).index_by(&:school_id)
      else
        {}
      end
      enabled_schools = active_schools.select { |school| Gate.new(school, settings_by_school[school.id]).enabled? }
      maintenance_only = open_row_schools(exclude_ids: enabled_schools.map(&:id))
      [ enabled_schools, settings_by_school, maintenance_only ]
    end

    def open_row_schools(exclude_ids:)
      scope = School.order(:id)
      scope = scope.where.not(id: exclude_ids) if exclude_ids.any?
      scope.where(<<~SQL.squish).to_a
        EXISTS (
          SELECT 1 FROM cohort_email_recipient_deliveries d
          WHERE d.school_id = schools.id AND d.scrubbed = FALSE AND d.replay_body IS NOT NULL
        ) OR EXISTS (
          SELECT 1 FROM cohort_email_recipient_deliveries d
          WHERE d.school_id = schools.id AND d.scrubbed = FALSE
            AND d.state IN ('planned', 'held', 'retryable_uncertain', 'review_required')
            AND d.resolved_cutoff_at IS NOT NULL
        ) OR EXISTS (
          SELECT 1 FROM cohort_email_recipient_deliveries d
          WHERE d.school_id = schools.id AND d.scrubbed = FALSE AND d.state = 'authorized'
        ) OR EXISTS (
          SELECT 1 FROM cohort_email_attention_items a
          WHERE a.school_id = schools.id AND a.resolved_at IS NULL
            AND (a.initial_notified_at IS NULL OR a.pre_cutoff_notified_at IS NULL OR a.at_cutoff_notified_at IS NULL)
        )
      SQL
    end

    def build_dispatcher
      transport = @transport || build_default_transport
      Dispatcher.new(transport:, clock: @clock, live_clock: @live_clock, monotonic: @monotonic, sleeper: @sleeper)
    end

    def build_default_transport
      api_key = @environment["RESEND_API_KEY"].to_s
      raise ArgumentError, "RESEND_API_KEY is not configured for cohort email dispatch" if api_key.blank?

      url = @environment["COHORT_EMAIL_TRANSPORT_URL"].presence || URI.join(Resend::Request::BASE_URL, "emails").to_s
      Transport.new(url:, api_key:, clock: @clock, live_clock: @live_clock)
    end

    def handle_exhaustion(ordered_schools:, enabled_ids:, school_done:, handled_ids_by_school:, planner_backlog_by_school:, tick_now:, tick_hour_end:, totals:)
      unfinished = ordered_schools.reject { |school| school_done[school.id] }
      return false if unfinished.empty?

      backlog_remaining = false
      unfinished.each do |school|
        unless enabled_ids.include?(school.id)
          backlog_remaining = true
          next
        end

        selector = DueWorkSelector.new(school_id: school.id, clock: @clock, live_clock: @live_clock)
        backlog = selector.remaining_backlog(handled_ids: handled_ids_by_school[school.id], next_hour_tick: tick_hour_end)
        backlog_remaining = true if backlog[:total].positive? || planner_backlog_by_school[school.id]

        next unless backlog[:at_risk].positive? || backlog[:required_at_risk].any?

        backlog[:required_at_risk].each do |delivery|
          occurrence = delivery.occurrence
          CohortEmailAttentionItem.create_or_find_open!(
            cohort: occurrence.cohort,
            dedupe_key: "required_mail_at_cutoff:delivery:#{delivery.id}",
            reason_code: "required_mail_at_cutoff",
            schedule_revision_id: occurrence.schedule_revision_id,
            occurrence_id: occurrence.id,
            recipient_delivery_id: delivery.id
          )
        end

        alert = DeliveryAlerts.raise!(
          school_id: school.id,
          kind: CAPACITY_BACKLOG_ALERT_KIND,
          count: backlog[:at_risk],
          threshold: 0,
          window_start: DeliveryCounter.window_start(tick_now, 1.hour),
          now: tick_now
        )
        totals[:capacity_alerts] += 1 if alert
        totals[:writes] += backlog[:required_at_risk].size + (alert ? 1 : 0)
      end

      backlog_remaining
    end

    def normalize_continuations(continuations)
      return {} unless continuations.is_a?(Hash)

      continuations.each_with_object({}) do |(key, value), map|
        map[key.to_s] = value if value.is_a?(Hash)
      end
    end

    def build_summary(
      tick_now:, started:,
      disabled_by_env: false,
      skipped_disabled: false,
      schools_enabled: 0,
      schools_maintenance_only: 0,
      passes: 0, claimed: 0, sends: 0, sent: 0, failed: 0,
      settled: 0, planned: 0, expired: 0, alerts: 0,
      capacity_alerts: 0, writes: 0,
      backlog_remaining: false,
      planner_continuations: nil
    )
      summary = {
        at: tick_now.iso8601,
        disabled_by_env:,
        skipped_disabled:,
        schools_enabled:,
        schools_maintenance_only:,
        passes:,
        claimed:,
        sends:,
        sent:,
        failed:,
        settled:,
        planned:,
        expired:,
        alerts:,
        capacity_alerts:,
        writes:,
        backlog_remaining:,
        duration_ms: ((@monotonic.call - started) * 1000).round
      }
      summary[:planner_continuations] = planner_continuations if planner_continuations.present?
      summary
    end
  end
end
