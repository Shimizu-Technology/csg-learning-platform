# Shared, time-windowed counts for delivery signals, send budgets and the
# new-DM limit (W5-SIGNALS #37, W5-SEND-BUDGET #38).
#
# Every increment is a single INSERT ... ON CONFLICT DO UPDATE ... RETURNING,
# so concurrent Puma workers and the inline job runner agree on the total.
# It needs no session state, advisory lock or Redis, which keeps it safe
# behind Neon's transaction-mode pooler.
class DeliveryCounter < ApplicationRecord
  RETENTION = 8.days
  PRUNE_BATCH = 5_000

  # Runs counter, budget, hold and alert writes in their own savepoint (or
  # their own transaction when none is open). A failed statement then rolls
  # back only that savepoint, and the caller's business transaction, such as
  # an announcement being posted, stays usable. Callers rescue outside it.
  def self.isolated(&block)
    transaction(requires_new: true, &block)
  end

  # Runs the block once no transaction is open: right away, or after the
  # outermost transaction commits (on: :commit) or ends either way (on: :any).
  # Counter writes therefore never hold a counter row lock for the length of
  # someone else's transaction, such as a message delivery that is calling
  # Resend. The block never raises.
  def self.after_transaction(on: :any, &block)
    transaction = current_transaction
    return run_guarded(&block) unless transaction.open?

    transaction.after_commit { after_transaction(on: on, &block) }
    transaction.after_rollback { after_transaction(on: on, &block) } if on == :any
  end

  def self.run_guarded
    yield
  rescue StandardError => error
    Rails.logger.error("[DeliveryCounter] deferred_write_failed error_class=#{error.class.name}")
  end
  private_class_method :run_guarded

  # Returns the count after adding `by` to the key's current window.
  def self.increment!(key, window:, now: Time.current, by: 1)
    window_start = window_start(now, window)
    sql = sanitize_sql_array([ <<~SQL.squish, key, window_start, by, now ])
      INSERT INTO delivery_counters (key, window_start, count, updated_at)
      VALUES (?, ?, ?, ?)
      ON CONFLICT (key, window_start)
      DO UPDATE SET count = delivery_counters.count + EXCLUDED.count, updated_at = EXCLUDED.updated_at
      RETURNING count
    SQL
    write(sql).first.first.to_i
  end

  # Runs counting SQL in its own savepoint. select_* calls go through the
  # query cache, which would replay a cached count or RETURNING value, so
  # this uses exec_query and then clears the connection's cache.
  def self.write(sql, name = "DeliveryCounter Upsert")
    isolated do
      with_connection do |connection|
        connection.exec_query(sql, name).rows
      ensure
        connection.clear_query_cache
      end
    end
  end

  # Current-window counts for many keys in one query: { key => count }.
  def self.read(keys, window:, now: Time.current)
    return {} if keys.empty?

    where(key: keys, window_start: window_start(now, window)).pluck(:key, :count).to_h
  end

  # Windows are aligned to the epoch in UTC, so every process agrees on them.
  def self.window_start(now, window)
    seconds = window.to_i
    Time.at((now.to_i / seconds) * seconds).utc
  end

  # Bounded batched delete for the hourly tick.
  def self.prune!(now: Time.current, metrics: {})
    cutoff = now - RETENTION
    ids = where(window_start: ...cutoff).order(:window_start).limit(PRUNE_BATCH).pluck(:id)
    deleted = ids.empty? ? 0 : where(id: ids).delete_all
    metrics[:claimed] = metrics.fetch(:claimed, 0) + deleted
    metrics
  end
end
