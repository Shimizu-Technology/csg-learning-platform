# Non-transactional fixtures must be removed after workers have stopped, even
# when a worker raises or a test fails before releasing its queues.
module NonTransactionalTestCleanup
  def self.detach_connections
    ActiveRecord::Base.connection_handler.connection_pool_list(:all).flat_map do |pool|
      pool.synchronize do
        pool.connections.select { |connection| yield(connection) }.each do |connection|
          pool.remove(connection)
        end
      end
    end
  end

  def finish_test_threads(*threads)
    threads.flatten.compact.each do |thread|
      begin
        thread.join(10)
      rescue StandardError
        # Worker errors are asserted in the test body; never skip fixture cleanup.
      ensure
        stop_test_thread(thread) if thread.alive?
      end
    end
  end

  def stop_test_thread(thread)
    thread.thread_variable_set(:discard_test_connections, true)
    # A sticky lease never reaches checkin. Detach any owned adapters before
    # the worker dies so the reaper cannot probe its interrupted socket.
    detached = NonTransactionalTestCleanup.detach_connections { |connection| connection.owner.equal?(thread) }
    thread.kill
    raise "Database test worker did not stop after cancellation" unless thread.join(10)
  ensure
    detached&.each(&:disconnect!) unless thread.alive?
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

# A worker can acquire or release a connection while cancellation is in
# progress. Never put an adapter returned by that worker back in circulation.
module DiscardCancelledTestConnections
  def checkin(connection)
    if Thread.current.thread_variable_get(:discard_test_connections)
      remove(connection)
      connection.disconnect!
    else
      super
    end
  end
end

ActiveRecord::ConnectionAdapters::ConnectionPool.prepend(DiscardCancelledTestConnections)

module NonTransactionalConnectionGuard
  def after_teardown
    super
  ensure
    unless self.class.use_transactional_tests
      leaks = NonTransactionalTestCleanup.detach_connections do |connection|
        connection.in_use? && !connection.owner.alive?
      end
      leaks.each(&:disconnect!)
      assert leaks.empty?, "Connections still checked out by dead test threads: #{leaks.map { |connection| connection.pool.db_config.name }.tally.inspect}"
    end
  end
end

ActiveSupport::TestCase.prepend(NonTransactionalConnectionGuard)
