require "pg"

# Makes reads and writes of a table (delivery_counters by default) fail
# with a real PostgreSQL error: a second connection holds an ACCESS
# EXCLUSIVE lock on it while the test's own transaction waits at most
# `timeout` for it (LockNotAvailable).
# The test transaction is aborted by that error unless the write ran in its
# own savepoint, which is what callers must prove.
module LockedDeliveryCounters
  LOCKABLE_TABLES = %w[delivery_counters school_send_holds].freeze

  def with_locked_delivery_counters(timeout: "150ms", table: "delivery_counters")
    raise ArgumentError, "unexpected table #{table}" unless LOCKABLE_TABLES.include?(table)

    params = ActiveRecord::Base.connection.raw_connection.conninfo_hash.compact.reject { |_, value| value.to_s.empty? }
    locker = PG.connect(**params.slice(:host, :port, :dbname, :user, :password))
    begin
      locker.exec("BEGIN")
      # The test transaction must not already hold a lock on the table (for
      # example from a delete in setup), or this would wait on it forever.
      locker.exec("SET LOCAL lock_timeout = '5s'")
      locker.exec("LOCK TABLE #{table} IN ACCESS EXCLUSIVE MODE")
      ActiveRecord::Base.connection.execute("SET LOCAL lock_timeout = '#{timeout}'")
      yield
    ensure
      # Each cleanup step runs even if the one before it raises.
      begin
        ActiveRecord::Base.connection.execute("SET LOCAL lock_timeout = 0")
      ensure
        begin
          locker.exec("ROLLBACK")
        ensure
          locker.close
        end
      end
    end
  end
end
