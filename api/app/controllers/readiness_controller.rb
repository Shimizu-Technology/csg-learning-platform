class ReadinessController < ActionController::API
  SCHEDULER_HEARTBEAT_TASKS = %w[scheduled_updates expo_push_receipts].freeze
  SCHEDULER_MAX_AGE = 135.minutes

  def show
    response.set_header("X-App-Revision", AppRevision.current) if request.get?
    checks = { database: database_status }
    return render_unavailable(checks) unless checks[:database] == "ok"

    checks[:queue] = QueueReadiness.status
    return render_unavailable(checks) if checks[:queue] == "failed"

    response.set_header("Cache-Control", "no-store")
    render json: { status: "ok", checks: checks, scheduler: scheduler_freshness }
  end

  private

  def database_status
    ActiveRecord::Base.connection.select_value("SELECT 1")
    "ok"
  rescue StandardError => error
    log_failure("database", error)
    "failed"
  end

  def scheduler_freshness
    successes = ScheduledTaskRun.where(name: SCHEDULER_HEARTBEAT_TASKS).pluck(:last_succeeded_at)
    if successes.size != SCHEDULER_HEARTBEAT_TASKS.size || successes.any?(&:nil?)
      return { status: "stale", age_seconds: nil }
    end

    age = [ (Time.current - successes.min).floor, 0 ].max
    { status: age >= SCHEDULER_MAX_AGE ? "stale" : "ok", age_seconds: age }
  rescue ActiveRecord::ActiveRecordError => error
    log_failure("scheduler", error)
    { status: "stale", age_seconds: nil }
  end

  def render_unavailable(checks)
    response.set_header("Cache-Control", "no-store")
    render json: { status: "unavailable", checks: checks }, status: :service_unavailable
  end

  def log_failure(check, error)
    Rails.logger.error(
      "[Readiness] check_failed check=#{check} error_class=#{error.class.name}"
    )
  end
end
