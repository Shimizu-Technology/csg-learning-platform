namespace :maintenance do
  desc "Enable writer-pause maintenance mode (REASON=... [ENDS_AT=ISO8601 | DURATION_MINUTES=90] [RETRY_AFTER=300] [OPERATOR=...])"
  task on: :environment do
    ends_at = MaintenanceRakeHelpers.parse_ends_at!(
      ends_at_env: ENV["ENDS_AT"],
      duration_minutes_env: ENV["DURATION_MINUTES"]
    )
    result = MaintenanceMode.enable!(
      reason: ENV["REASON"],
      ends_at: ends_at,
      retry_after_seconds: ENV["RETRY_AFTER"],
      updated_by: ENV["OPERATOR"]
    )
    state = result.fetch(:state)
    label = result.fetch(:already_enabled) ? "ON (already enabled, updated)" : "ON"
    puts "[maintenance] status=#{label}"
    MaintenanceRakeHelpers.print_state(state)
  rescue ArgumentError => error
    abort "[maintenance] #{error.message}"
  end

  desc "Disable writer-pause maintenance mode ([OPERATOR=...] [REASON=...])"
  task off: :environment do
    result = MaintenanceMode.disable!(
      updated_by: ENV["OPERATOR"],
      reason: ENV["REASON"]
    )
    state = result.fetch(:state)
    label = result.fetch(:already_disabled) ? "OFF (already disabled)" : "OFF"
    puts "[maintenance] status=#{label}"
    MaintenanceRakeHelpers.print_state(state)
  end

  desc "Print current writer-pause maintenance mode status directly from the database"
  task status: :environment do
    state = MaintenanceMode.status
    puts "[maintenance] status=#{state.enabled? ? 'ON' : 'OFF'}"
    MaintenanceRakeHelpers.print_state(state)
  end
end

module MaintenanceRakeHelpers
  module_function

  def parse_ends_at!(ends_at_env:, duration_minutes_env:)
    ends_raw = ends_at_env.to_s.strip.presence
    duration_raw = duration_minutes_env.to_s.strip.presence
    raise ArgumentError, "Specify either ENDS_AT or DURATION_MINUTES, not both" if ends_raw && duration_raw

    if ends_raw
      begin
        return Time.iso8601(ends_raw).utc
      rescue ArgumentError
        raise ArgumentError, "ENDS_AT must be a valid ISO-8601 timestamp (e.g. 2026-12-02T03:30:00Z)"
      end
    end

    if duration_raw
      minutes = Integer(duration_raw, 10)
      raise ArgumentError, "DURATION_MINUTES must be a positive integer" unless minutes.positive?

      return (Time.current + minutes.minutes).utc
    end

    nil
  rescue ArgumentError => error
    raise error if error.message.include?("ENDS_AT") || error.message.include?("DURATION_MINUTES")

    raise ArgumentError, "DURATION_MINUTES must be a positive integer"
  end

  def print_state(state)
    puts "  enabled:             #{state.enabled?}"
    puts "  reason:              #{state.reason || '(none)'}"
    puts "  ends_at:             #{state.ends_at&.utc&.iso8601 || '(unset)'}"
    puts "  retry_after_seconds: #{state.retry_after_seconds}"
    puts "  updated_by:          #{state.updated_by || '(none)'}"
    puts "  enabled_at:          #{state.enabled_at&.utc&.iso8601 || '(never)'}"
    puts "  disabled_at:         #{state.disabled_at&.utc&.iso8601 || '(never)'}"
    puts "  updated_at:          #{state.updated_at&.utc&.iso8601 || '(never)'}"
  end
end
