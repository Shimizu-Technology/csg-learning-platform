# Platform-wide writer-pause ("maintenance") mode.
#
# Backed by the singleton `platform_maintenance_states` row (id = 1) so
# operators can toggle writes on/off within seconds via `bin/rails maintenance:on`
# and `bin/rails maintenance:off` without restarting or redeploying Render.
#
# Production runs a single Render web service with one Puma worker behind Neon's
# transaction-mode PgBouncer. A process-local monotonic-clock TTL cache (5s)
# keeps normal per-request overhead to a single in-memory check (zero DB queries
# on cache hit, and at most one single-row PK lookup every 5s per Puma process).
# If production ever scales to multiple workers or instances, every process
# converges independently against the DB row within CACHE_TTL_SECONDS.
module MaintenanceMode
  CACHE_TTL_SECONDS = 5.0
  FAIL_OPEN_TTL_SECONDS = 1.0
  DEFAULT_RETRY_AFTER_SECONDS = PlatformMaintenanceState::DEFAULT_RETRY_AFTER_SECONDS
  DEFAULT_MESSAGE = "We're doing scheduled maintenance. You can still read lessons and messages, but you can't make changes right now.".freeze

  State = Data.define(:enabled, :reason, :ends_at, :retry_after_seconds, :updated_by, :enabled_at, :disabled_at, :updated_at, :unknown) do
    def initialize(enabled:, reason:, ends_at:, retry_after_seconds:, updated_by:, enabled_at:, disabled_at:, updated_at:, unknown: false)
      super
    end

    def enabled? = enabled == true
    def unknown? = unknown == true

    def retry_after(now: Time.current)
      base = retry_after_seconds.to_i
      base = DEFAULT_RETRY_AFTER_SECONDS unless base.positive?
      return base unless ends_at

      remaining = (ends_at - now).ceil
      return base unless remaining.positive?

      [ remaining, base ].min.clamp(30, PlatformMaintenanceState::MAX_RETRY_AFTER_SECONDS)
    end

    def public_message
      DEFAULT_MESSAGE
    end

    def response_payload(now: Time.current)
      {
        error: "maintenance",
        message: public_message,
        retry_after: retry_after(now: now),
        ends_at: ends_at&.utc&.iso8601
      }
    end

    def status_payload(now: Time.current)
      if enabled?
        payload = {
          active: true,
          message: public_message,
          ends_at: ends_at&.utc&.iso8601,
          retry_after: retry_after(now: now)
        }
        payload[:unknown] = true if unknown?
        payload
      else
        {
          active: false,
          message: nil,
          ends_at: nil,
          retry_after: nil
        }
      end
    end
  end

  OFF_STATE = State.new(
    enabled: false,
    reason: nil,
    ends_at: nil,
    retry_after_seconds: DEFAULT_RETRY_AFTER_SECONDS,
    updated_by: nil,
    enabled_at: nil,
    disabled_at: nil,
    updated_at: nil,
    unknown: false
  ).freeze

  UNKNOWN_FAIL_CLOSED_STATE = State.new(
    enabled: true,
    reason: "Maintenance state unavailable (failing closed)",
    ends_at: nil,
    retry_after_seconds: 30,
    updated_by: nil,
    enabled_at: nil,
    disabled_at: nil,
    updated_at: nil,
    unknown: true
  ).freeze

  class Request < ActiveSupport::CurrentAttributes
    attribute :read_only
  end

  @mutex = Mutex.new
  @cached_state = nil
  @cached_until = 0.0
  @cache_generation = 0
  @load_sequence = 0
  @last_published_sequence = 0

  class << self
    def current(refresh: false)
      now_mono = monotonic_now
      previous_state = nil
      generation = nil
      load_seq = nil
      @mutex.synchronize do
        previous_state = @cached_state
        return previous_state if !refresh && previous_state && now_mono < @cached_until

        generation = @cache_generation
        @load_sequence += 1
        load_seq = @load_sequence
      end

      loaded, ttl = load_state_from_db(previous_state: previous_state)
      @mutex.synchronize do
        if @cache_generation == generation && load_seq > @last_published_sequence
          @cached_state = loaded
          @cached_until = monotonic_now + ttl
          @last_published_sequence = load_seq
          loaded
        else
          @cached_state || loaded
        end
      end
    end

    def enabled?
      current.enabled?
    end

    def read_only_request?
      Request.read_only == true
    end

    def reset_cache!
      @mutex.synchronize do
        @cached_state = nil
        @cached_until = 0.0
        @cache_generation += 1
      end
    end

    def enable!(reason: nil, ends_at: nil, retry_after_seconds: nil, updated_by: nil)
      now = Time.current
      operator = normalize_operator(updated_by)
      clean_reason = reason.to_s.strip.presence || "Scheduled maintenance"
      retry_after = normalize_retry_after(retry_after_seconds)
      already_enabled = false

      record = PlatformMaintenanceState.transaction do
        row = PlatformMaintenanceState.lock.find_by(id: PlatformMaintenanceState::SINGLETON_ID)
        if row
          already_enabled = row.enabled?
          row.update!(
            enabled: true,
            reason: clean_reason,
            ends_at: ends_at,
            retry_after_seconds: retry_after,
            updated_by: operator,
            enabled_at: already_enabled ? (row.enabled_at || now) : now
          )
          row
        else
          PlatformMaintenanceState.create!(
            id: PlatformMaintenanceState::SINGLETON_ID,
            enabled: true,
            reason: clean_reason,
            ends_at: ends_at,
            retry_after_seconds: retry_after,
            updated_by: operator,
            enabled_at: now
          )
        end
      end

      state = state_from_record(record)
      cache_state!(state)
      Rails.logger.warn(
        "[MaintenanceMode] action=on operator=#{operator} at=#{now.utc.iso8601} " \
        "already_enabled=#{already_enabled} ends_at=#{state.ends_at&.utc&.iso8601 || 'none'} " \
        "retry_after=#{state.retry_after_seconds} reason=#{clean_reason.inspect}"
      )
      { state: state, already_enabled: already_enabled }
    end

    def disable!(updated_by: nil, reason: nil)
      now = Time.current
      operator = normalize_operator(updated_by)
      clean_reason = reason.to_s.strip.presence
      already_disabled = false

      record = PlatformMaintenanceState.transaction do
        row = PlatformMaintenanceState.lock.find_by(id: PlatformMaintenanceState::SINGLETON_ID)
        if row
          already_disabled = !row.enabled?
          attrs = {
            enabled: false,
            ends_at: nil,
            updated_by: operator,
            disabled_at: already_disabled ? (row.disabled_at || now) : now
          }
          attrs[:reason] = clean_reason if clean_reason
          row.update!(attrs)
          row
        else
          already_disabled = true
          PlatformMaintenanceState.create!(
            id: PlatformMaintenanceState::SINGLETON_ID,
            enabled: false,
            reason: clean_reason,
            ends_at: nil,
            retry_after_seconds: DEFAULT_RETRY_AFTER_SECONDS,
            updated_by: operator,
            disabled_at: now
          )
        end
      end

      state = state_from_record(record)
      cache_state!(state)
      Rails.logger.warn(
        "[MaintenanceMode] action=off operator=#{operator} at=#{now.utc.iso8601} " \
        "already_disabled=#{already_disabled}"
      )
      { state: state, already_disabled: already_disabled }
    end

    def status
      current(refresh: true)
    end

    # Read-only lookup used during maintenance to let the PlatformOwner bypass
    # the write pause without touching last_seen_at or attaching new identities.
    def bypass_user_for_authorization(header)
      return nil if header.blank?

      token = header.split(" ").last.to_s
      return nil if token.blank?
      return nil if [ HomeBaseToken::PREFIX, AgentPostingToken::PREFIX ].any? { |prefix| token.start_with?(prefix) }

      decoded = ClerkAuth.verify(token)
      return nil unless decoded

      issuer = decoded["_clerk_issuer"] || decoded["iss"] || ClerkEnvironment.primary&.issuer
      issuer ||= "https://test.clerk.invalid" if Rails.env.test?
      clerk_id = decoded["sub"]
      return nil if issuer.blank? || clerk_id.blank?

      normalized_issuer = ClerkEnvironment.normalize_issuer(issuer)
      user = find_known_clerk_user(issuer: normalized_issuer, clerk_id: clerk_id)
      PlatformOwner.maintenance_exempt?(user) ? user : nil
    end

    private

    def find_known_clerk_user(issuer:, clerk_id:)
      identity = ClerkIdentity.includes(:user).find_by(issuer: issuer, clerk_user_id: clerk_id)
      return identity.user if identity

      legacy_environment = ClerkEnvironment.all.find(&:development?) ||
        ClerkEnvironment.all.find { |environment| environment.name == "legacy" }
      return nil unless legacy_environment&.issuer == issuer

      User.find_by(clerk_id: clerk_id)
    end

    def monotonic_now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def cache_state!(state)
      @mutex.synchronize do
        @cached_state = state
        @cached_until = monotonic_now + CACHE_TTL_SECONDS
        @cache_generation += 1
      end
    end

    def load_state_from_db(previous_state: nil)
      record = PlatformMaintenanceState.find_by(id: PlatformMaintenanceState::SINGLETON_ID)
      state = record ? state_from_record(record) : OFF_STATE
      [ state, CACHE_TTL_SECONDS ]
    rescue ActiveRecord::StatementInvalid => error
      if undefined_table_error?(error)
        Rails.logger.warn("[MaintenanceMode] state_read_failed error_class=#{error.class.name} reason=undefined_table fallback=off")
        return [ OFF_STATE, FAIL_OPEN_TTL_SECONDS ]
      end

      fail_closed_state(error, previous_state)
    rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::NoDatabaseError, ActiveRecord::ActiveRecordError => error
      fail_closed_state(error, previous_state)
    end

    def undefined_table_error?(error)
      current = error
      while current
        return true if defined?(PG::UndefinedTable) && current.is_a?(PG::UndefinedTable)

        current = current.cause
      end
      false
    end

    def fail_closed_state(error, previous_state)
      if previous_state&.enabled?
        label = previous_state.unknown? ? "fail_closed_unknown" : "cached_on"
        Rails.logger.warn("[MaintenanceMode] state_read_failed error_class=#{error.class.name} fallback=#{label}")
        return [ previous_state, FAIL_OPEN_TTL_SECONDS ]
      end

      label = previous_state ? "fail_closed_from_cached_off" : "fail_closed_empty_cache"
      Rails.logger.warn("[MaintenanceMode] state_read_failed error_class=#{error.class.name} fallback=#{label}")
      [ UNKNOWN_FAIL_CLOSED_STATE, FAIL_OPEN_TTL_SECONDS ]
    end

    def state_from_record(record)
      State.new(
        enabled: record.enabled?,
        reason: record.reason,
        ends_at: record.ends_at,
        retry_after_seconds: record.retry_after_seconds,
        updated_by: record.updated_by,
        enabled_at: record.enabled_at,
        disabled_at: record.disabled_at,
        updated_at: record.updated_at
      ).freeze
    end

    def normalize_operator(value)
      raw = value.to_s.strip.presence ||
        ENV["OPERATOR"].to_s.strip.presence ||
        ENV["USER"].to_s.strip.presence ||
        ENV["LOGNAME"].to_s.strip.presence ||
        "operator"
      raw.first(120)
    end

    def normalize_retry_after(value)
      return DEFAULT_RETRY_AFTER_SECONDS if value.nil? || value.to_s.strip.empty?

      parsed = Integer(value.to_s.strip, 10)
      unless parsed.positive? && parsed <= PlatformMaintenanceState::MAX_RETRY_AFTER_SECONDS
        raise ArgumentError, "RETRY_AFTER must be between 1 and #{PlatformMaintenanceState::MAX_RETRY_AFTER_SECONDS} seconds"
      end

      parsed
    rescue ArgumentError, TypeError
      raise ArgumentError, "RETRY_AFTER must be an integer between 1 and #{PlatformMaintenanceState::MAX_RETRY_AFTER_SECONDS} seconds"
    end
  end
end
