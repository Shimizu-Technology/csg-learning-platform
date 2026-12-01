require "test_helper"
require "timeout"

class NonTransactionalTestCleanupTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  class WorkerRecord < ActiveRecord::Base
    self.abstract_class = true
  end

  class CleanupHarness
    include Minitest::Assertions
    include NonTransactionalTestCleanup
    prepend NonTransactionalConnectionGuard

    attr_accessor :assertions, :teardown_error
    attr_reader :fixtures_cleaned

    def self.use_transactional_tests = false

    def after_teardown
      @fixtures_cleaned = true
      raise teardown_error if teardown_error
    end
  end

  setup do
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    WorkerRecord.establish_connection(config.merge(max_connections: 1))
    @pool = WorkerRecord.connection_pool
    @cleanup = CleanupHarness.new
    @cleanup.assertions = 0
  end

  teardown do
    WorkerRecord.remove_connection
  end

  test "reports a late worker after fixture cleanup and closes its adapter on exit" do
    ready = Queue.new
    release = Queue.new
    late = Thread.new do
      connection = @pool.checkout
      begin
        connection.select_value("SELECT 1")
        ready << connection
        sleep
      ensure
        release.pop
        @pool.checkin(connection)
      end
    end
    connection = ready.pop(timeout: 5)
    assert connection, "worker did not acquire its adapter"
    later = Thread.new { sleep }

    @cleanup.finish_test_threads(late, later, timeout: 0.1)

    assert late.alive?
    refute later.alive?, "cleanup skipped the next worker"
    assert connection.connected?
    refute_includes @pool.connections, connection
    error = assert_raises(Minitest::Assertion) { @cleanup.after_teardown }
    assert_match(/did not exit .* of cancellation/, error.message)
    assert @cleanup.fixtures_cleaned

    release << true
    assert late.join(5)
    Timeout.timeout(5) { sleep 0.01 while connection.connected? }
    refute_includes @pool.connections, connection
  ensure
    release << true
    late&.kill&.join
    later&.kill&.join
  end

  test "a waiting checkout gets a replacement for the detached adapter" do
    ready = Queue.new
    worker = Thread.new do
      connection = @pool.checkout
      begin
        connection.select_value("SELECT 1")
        ready << connection
        sleep
      ensure
        @pool.checkin(connection)
      end
    end
    cancelled = ready.pop(timeout: 5)
    assert cancelled, "worker did not acquire its adapter"
    waiter = Thread.new do
      @pool.with_connection do |connection|
        [ connection, connection.select_value("SELECT 1") ]
      end
    end
    Timeout.timeout(5) { sleep 0.01 until @pool.stat.fetch(:waiting).positive? }

    @cleanup.finish_test_threads(worker, timeout: 0.1)

    assert waiter.join(5), "replacement did not reach the waiting checkout"
    replacement, result = waiter.value
    assert_equal 1, result
    refute_same cancelled, replacement
    assert_includes @pool.connections, replacement
    refute_includes @pool.connections, cancelled
    refute cancelled.connected?
    @cleanup.after_teardown
  ensure
    worker&.kill&.join
    waiter&.kill&.join
  end

  test "a checkin waiting for the pool lock cannot requeue an adapter detached during cancellation" do
    ready = Queue.new
    start_checkin = Queue.new
    checking_in = Queue.new
    worker = Thread.new do
      connection = @pool.checkout
      connection.select_value("SELECT 1")
      ready << connection
      start_checkin.pop
      checking_in << true
      @pool.checkin(connection)
    end
    detached = ready.pop(timeout: 5)
    assert detached, "worker did not acquire its adapter"

    @pool.synchronize do
      start_checkin << true
      assert checking_in.pop(timeout: 5), "worker did not reach checkin"
      Timeout.timeout(5) { Thread.pass until worker.status == "sleep" }
      # Pause cancellation just after detaching the adapter, before killing the
      # worker, so its pending checkin can proceed.
      worker.thread_variable_set(:discard_test_connections, [ detached ])
      @pool.remove(detached)
    end

    assert worker.join(5)
    assert detached.connected?, "checkin closed the detached adapter"
    @pool.with_connection { |replacement| refute_same detached, replacement }
    refute_includes @pool.connections, detached
  ensure
    worker&.kill&.join
    if detached
      @pool.remove(detached)
      detached.disconnect!
    end
  end

  test "keeps Rails' pinned connection checked out" do
    @pool.pin_connection!(false)
    pinned = @pool.checkout
    worker = Thread.current
    previous = worker.thread_variable_get(:discard_test_connections)
    worker.thread_variable_set(:discard_test_connections, [ pinned ])

    @pool.checkin(pinned)

    assert pinned.in_use?
    assert pinned.connected?
    assert_includes @pool.connections, pinned
  ensure
    worker&.thread_variable_set(:discard_test_connections, previous)
    @pool.unpin_connection!
  end

  test "preserves the fixture teardown exception while reporting a dead owner" do
    assert_reports_dead_owner_with_teardown_error
  end

  # Racing `silence_warnings { require ... }` calls in gems can leave the
  # process-global $VERBOSE nil for the rest of a suite run, which turns
  # Kernel#warn into a no-op. The report must still reach stderr.
  test "reports a dead owner while warnings are globally silenced" do
    verbose = $VERBOSE
    $VERBOSE = nil
    assert_reports_dead_owner_with_teardown_error
  ensure
    $VERBOSE = verbose
  end

  private

  def assert_reports_dead_owner_with_teardown_error
    ready = Queue.new
    finish = Queue.new
    worker = Thread.new do
      connection = @pool.lease_connection
      connection.select_value("SELECT 1")
      ready << connection
      finish.pop
    end
    leaked = ready.pop(timeout: 5)
    assert leaked, "worker did not acquire its adapter"
    original = RuntimeError.new("fixture cleanup failed")
    @cleanup.teardown_error = original

    # Keep the reaper from reclaiming the checkout between thread exit and teardown.
    _stdout, stderr = @pool.synchronize do
      finish << true
      worker.join
      assert_same worker, leaked.owner
      capture_io do
        assert_same original, assert_raises(RuntimeError) { @cleanup.after_teardown }
      end
    end

    assert_match(/Connections still checked out by dead test threads/, stderr)
    refute_includes @pool.connections, leaked
    refute leaked.connected?
  ensure
    finish << true
    worker&.join
  end
end
