# Give workers a chance to stop before deleting non-transactional fixtures.
# Report cancellation timeouts after the caller has run its fixture cleanup.
module NonTransactionalTestCleanup
  # Counters, alerts and holds committed by sends in a non-transactional test
  # (W5-SIGNALS, W5-SEND-BUDGET), so later tests start from empty counts.
  def self.clean_delivery_signals!
    Notification.where(notifiable_type: "SchoolDeliveryAlert").delete_all
    SchoolDeliveryAlert.delete_all
    SchoolSendHold.delete_all
    DeliveryCounter.delete_all
  end

  def self.detach_connections
    ActiveRecord::Base.connection_handler.connection_pool_list(:all).flat_map do |pool|
      pool.synchronize do
        pool.connections.reject(&:pinned).select { |connection| yield(connection) }.each do |connection|
          pool.remove(connection)
        end
      end
    end
  end

  def finish_test_threads(*threads, timeout: 10)
    threads.flatten.compact.each do |thread|
      begin
        thread.join(timeout)
      rescue StandardError
        # Worker errors are asserted in the test body; never skip fixture cleanup.
      end
      stop_test_thread(thread, timeout) if thread.alive?
    rescue StandardError => error
      (@test_worker_cleanup_errors ||= []) << "Test worker cleanup failed: #{error.class}: #{error.message}"
    end
  end

  def stop_test_thread(thread, timeout)
    detached = []
    thread.thread_variable_set(:discard_test_connections, detached)
    # Register each adapter before removing it so an unwinding worker cannot
    # check it back in. Detach sticky leases before the reaper can see them.
    NonTransactionalTestCleanup.detach_connections do |connection|
      next false unless connection.owner.equal?(thread)

      detached << connection
      true
    end
    thread.kill
    unless thread.join(timeout)
      (@test_worker_cleanup_errors ||= []) << "Test worker #{thread.inspect} did not exit within #{timeout}s of cancellation"
    end
  ensure
    if thread.alive?
      # The adapter remains detached while the worker unwinds. Closing the
      # socket from this thread could race with the worker's query or rollback.
      Thread.new do
        begin
          thread.join
        rescue StandardError
          # The test already records the cancellation failure.
        ensure
          detached.each(&:disconnect!)
        end
      end
    else
      detached.each(&:disconnect!)
    end
  end
  private :stop_test_thread

  def delete_test_users(*users)
    ids = users.flatten.compact.map(&:id)
    # Authentication can create identities during a request. Remove them before
    # bypassing callbacks so the production last-admin guard remains unchanged.
    ClerkIdentity.where(user_id: ids).delete_all
    User.where(id: ids).delete_all
  end
end

# The cancellation helper owns the detached adapters until the worker exits.
# All other checkins, including replacements for waiting checkouts, use Rails.
module DiscardCancelledTestConnections
  def checkin(connection)
    return super if @pinned_connection.equal?(connection)

    # Cancellation records and removes adapters under the pool lock. Keep the
    # check and Rails' insertion together, using Rails' adapter-then-pool order.
    connection.lock.synchronize do
      synchronize do
        return if Thread.current.thread_variable_get(:discard_test_connections)&.include?(connection)

        super
      end
    end
  end
end

ActiveRecord::ConnectionAdapters::ConnectionPool.prepend(DiscardCancelledTestConnections)

module NonTransactionalConnectionGuard
  def after_teardown
    super
  ensure
    report_test_connection_errors($!)
  end

  private

  def report_test_connection_errors(teardown_error)
    errors = Array(@test_worker_cleanup_errors)
    unless self.class.use_transactional_tests
      leaks = NonTransactionalTestCleanup.detach_connections do |connection|
        connection.in_use? && !connection.owner.alive?
      end
      leaks.each(&:disconnect!)
      if leaks.any?
        pools = leaks.map { |connection| connection.pool.db_config.name }.tally
        errors << "Connections still checked out by dead test threads: #{pools.inspect}"
      end
    end
    if errors.any?
      if teardown_error
        report_cleanup_error(errors.join("\n"))
      else
        flunk errors.join("\n")
      end
    end
  rescue StandardError => error
    raise unless teardown_error

    report_cleanup_error("Could not check test connection cleanup: #{error.class}: #{error.message}")
  end

  # Kernel#warn is a no-op while $VERBOSE is nil. Lazy first-use code in gems
  # (for example `silence_warnings { require ... }`) saves and restores the
  # process-global $VERBOSE, so two threads racing through it can leave it nil
  # for the rest of the run. A cleanup failure report must never be silenced.
  def report_cleanup_error(message)
    $stderr.puts(message)
  end
end

ActiveSupport::TestCase.prepend(NonTransactionalConnectionGuard)
