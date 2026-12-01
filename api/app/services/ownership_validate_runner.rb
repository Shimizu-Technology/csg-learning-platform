# Run the OK B VALIDATE CONSTRAINT plan (OwnershipValidatePlan) one
# constraint at a time. Dry run by default: print the ordered plan with each
# constraint's would-block count, read-only. APPLY validates each constraint
# in its own transaction with SET LOCAL lock and statement timeouts (pooler
# safe), stops at the first failure with the constraint, its violating rows
# and a FROM= to resume, and logs how long each one took.
#
# Idempotent: the plan lists only NOT VALID constraints (pg_constraint
# convalidated = false), and each is re-checked just before it runs, so a
# rerun skips what an earlier run validated. Constraints other OK B PRs add
# NOT VALID (#466, #470, #459, #456, ...) are picked up the same way.
class OwnershipValidateRunner
  class Refused < StandardError; end

  CONFIRMATION = "validate-ownership".freeze
  LOCK_TIMEOUT = "5s".freeze
  # VALIDATE scans the whole child table; keep it bounded but larger than a
  # stamp batch's limit.
  STATEMENT_TIMEOUT = "10min".freeze
  # A zero timeout would disable the limit.
  TIMEOUT_FORMAT = /\A[1-9]\d*(ms|s|min)\z/
  FAILURES = [ ActiveRecord::LockWaitTimeout, ActiveRecord::QueryCanceled, ActiveRecord::Deadlocked,
               ActiveRecord::InvalidForeignKey, ActiveRecord::CheckViolation, ActiveRecord::StatementInvalid ].freeze

  def initialize(apply: false, confirm: nil, from: nil, lock_timeout: nil, statement_timeout: nil, output: $stdout,
    allow_open_transaction: false)
    @apply = apply
    @confirm = confirm
    @from = from.presence
    @lock_timeout = lock_timeout.presence || LOCK_TIMEOUT
    @statement_timeout = statement_timeout.presence || STATEMENT_TIMEOUT
    @output = output
    @allow_open_transaction = allow_open_transaction
  end

  def run
    refuse_unless_ready!
    plan = OwnershipValidatePlan.new(connection: connection)
    steps = plan.plan
    if @from
      start = steps.index { |step| step[:constraint] == @from }
      raise Refused, "FROM=#{@from} is not a NOT VALID constraint in the plan (already validated, or misspelled)" unless start

      # Every step in the plan is still NOT VALID, so starting later would skip
      # constraints that were never validated.
      if start.positive?
        earlier = steps.first(start).map { |step| "#{step[:table]}.#{step[:constraint]}" }
        raise Refused, "FROM=#{@from} would skip #{earlier.size} constraint(s) that are still NOT VALID: " \
          "#{earlier.first(10).join(', ')}#{' …' if earlier.size > 10}. Start without FROM= (validated constraints are skipped)"
      end
    end
    emit(event: "start", mode: mode, constraints: steps.size, from: @from, lock_timeout: @lock_timeout,
      statement_timeout: @statement_timeout)

    return dry_run(plan, steps) unless @apply

    validated = 0
    skipped = 0
    steps.each do |step|
      unless not_valid?(step)
        skipped += 1
        emit(event: "skipped", reason: "already_validated", table: step[:table], constraint: step[:constraint])
        next
      end

      violations = begin
        count(step)
      rescue *FAILURES => error
        stop(step, violations: nil, error: "pre-check failed: #{describe(error)}")
      end
      stop(step, violations: violations, error: "pre-check found violating rows") if violations.positive?

      started = monotonic
      begin
        validate(step)
      rescue *FAILURES => error
        # The pre-check just counted 0; recounting could time out the same way.
        stop(step, violations: nil, error: describe(error))
      end
      validated += 1
      emit(event: "validated", table: step[:table], constraint: step[:constraint], kind: step[:kind],
        ms: ((monotonic - started) * 1000).round)
    end
    summary = { event: "summary", mode: mode, validated: validated, skipped: skipped,
                remaining_not_valid: plan.constraints.size }
    emit(summary)
    summary
  end

  private

  def mode = @apply ? "apply" : "dry_run"

  def connection = ActiveRecord::Base.connection

  def refuse_unless_ready!
    raise Refused, "APPLY requires CONFIRM=#{CONFIRMATION}" if @apply && @confirm != CONFIRMATION
    [ @lock_timeout, @statement_timeout ].each do |value|
      raise Refused, "Timeouts must look like 500ms, 5s or 10min (got #{value.inspect})" unless TIMEOUT_FORMAT.match?(value)
    end
    if @apply && connection.transaction_open? && !@allow_open_transaction
      raise Refused, "Run APPLY outside any transaction so each VALIDATE commits on its own"
    end
  end

  def dry_run(plan, steps)
    total = 0
    failed = 0
    steps.each do |step|
      violations = begin
        count(step)
      rescue *FAILURES => error
        failed += 1
        emit(event: "plan", table: step[:table], constraint: step[:constraint], kind: step[:kind], would_block: nil,
          error: "pre-check failed: #{describe(error)}", precheck: step[:precheck], validate: step[:validate])
        next
      end
      total += violations
      emit(event: "plan", table: step[:table], constraint: step[:constraint], kind: step[:kind], would_block: violations,
        precheck: step[:precheck], validate: step[:validate])
    end
    summary = { event: "summary", mode: mode, constraints: steps.size, violating_rows: total, precheck_failures: failed,
                ready: total.zero? && failed.zero?, not_valid_total: plan.constraints.size }
    emit(summary)
    summary
  end

  # One transaction per constraint: the timeouts are SET LOCAL, so they hold
  # through PgBouncer's transaction pooling and end with the commit.
  def validate(step)
    ActiveRecord::Base.transaction(requires_new: true) do
      connection.execute("SET LOCAL lock_timeout = #{connection.quote(@lock_timeout)}")
      connection.execute("SET LOCAL statement_timeout = #{connection.quote(@statement_timeout)}")
      connection.execute(step[:validate])
    end
  end

  def not_valid?(step)
    connection.select_value(<<~SQL.squish) == false
      SELECT convalidated FROM pg_constraint
      WHERE conname = #{connection.quote(step[:constraint])} AND conrelid = to_regclass(#{connection.quote(step[:table])})
    SQL
  end

  # Read-only and rolled back, so its timeout never outlives it.
  def count(step)
    result = nil
    ActiveRecord::Base.transaction(requires_new: true) do
      connection.execute("SET TRANSACTION READ ONLY") if connection.open_transactions == 1
      connection.execute("SET LOCAL lock_timeout = #{connection.quote(@lock_timeout)}")
      connection.execute("SET LOCAL statement_timeout = #{connection.quote(@statement_timeout)}")
      result = connection.select_value(step[:precheck]).to_i
      raise ActiveRecord::Rollback
    end
    result
  end

  # violations is nil when it could not be counted (the pre-check itself failed
  # or the VALIDATE failed after a zero pre-check).
  def stop(step, violations:, error:)
    resume = "bin/rails schools:ownership_validate APPLY=1 CONFIRM=#{CONFIRMATION} FROM=#{step[:constraint]}"
    emit(event: "stopped", table: step[:table], constraint: step[:constraint], kind: step[:kind],
      violating_rows: violations, error: error, precheck: step[:precheck], resume: resume)
    rows = violations.nil? ? "violating rows not counted" : "#{violations} violating row(s)"
    raise Refused, "Stopped at #{step[:table]}.#{step[:constraint]} (#{rows}; #{error}). " \
      "Fix the cause, then resume with: #{resume}"
  end

  def describe(error) = "#{error.class.name}: #{error.message.lines.first.to_s.strip}"

  def emit(payload) = @output.puts(JSON.generate(payload))

  def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)
end
