require "test_helper"
require_relative "../support/non_transactional_test_cleanup"
require "timeout"

class MessageDeliveryConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  teardown { NonTransactionalTestCleanup.clean_delivery_signals! }
  include NonTransactionalTestCleanup

  def setup
    @curriculum = Curriculum.create!(name: "Concurrent delivery curriculum")
    @cohort = Cohort.create!(curriculum: @curriculum, name: "Concurrent delivery cohort", start_date: Date.current, status: :active)
    @author = User.create!(clerk_id: "concurrent_delivery_author", email: "concurrent-delivery-author@example.com", first_name: "Concurrent", last_name: "Author", role: :student)
    @recipient = User.create!(clerk_id: "concurrent_delivery_recipient", email: "concurrent-delivery-recipient@example.com", first_name: "Concurrent", last_name: "Recipient", role: :student)
    Enrollment.create!(user: @author, cohort: @cohort, status: :active)
    Enrollment.create!(user: @recipient, cohort: @cohort, status: :active)
  end

  def teardown
    begin
      @cohort&.destroy!
      @curriculum&.destroy!
    ensure
      User.where(clerk_id: %w[concurrent_delivery_author concurrent_delivery_recipient]).destroy_all
    end
  end

  test "concurrent retries serialize created and thread broadcasts" do
    channel = @cohort.channels.find_by!(name: "Class Chat")
    root = Message.create!(channel: channel, author: @author, body: "Root")
    reply = Message.create!(channel: channel, author: @author, parent_message: root, body: "Reply")

    original_notifications = NotificationDeliveryService.method(:message_created)
    notification_calls = 0
    count_lock = Mutex.new
    NotificationDeliveryService.define_singleton_method(:message_created) do |_message, push: false|
      count_lock.synchronize { notification_calls += 1 }
      sleep 0.02
      []
    end

    original_broadcast = UserMessagesChannel.method(:broadcast_to)
    broadcasts = Hash.new(0)
    UserMessagesChannel.define_singleton_method(:broadcast_to) do |user, payload|
      key = [ payload.fetch(:event), payload.fetch(:message).fetch(:id), user.id ]
      count_lock.synchronize { broadcasts[key] += 1 }
      sleep 0.02
    end

    ready = Queue.new
    release = Queue.new
    errors = Queue.new
    threads = 2.times.map do
      Thread.new do
        begin
          ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
            ready << true
            release.pop
            MessageDeliveryService.created(Message.find(reply.id))
          end
        rescue StandardError => e
          errors << e
        end
      end
    end
    Timeout.timeout(10) { 2.times { ready.pop } }
    2.times { release << true }
    threads.each { |thread| assert thread.join(5), "concurrent delivery did not finish" }

    collected_errors = []
    collected_errors << errors.pop(true) until errors.empty?
    assert_empty collected_errors, collected_errors.map(&:message).join("; ")
    assert_equal 1, notification_calls
    [ @author.id, @recipient.id ].each do |user_id|
      assert_equal 1, broadcasts[[ "created", reply.id, user_id ]]
      assert_equal 1, broadcasts[[ "updated", root.id, user_id ]]
    end
    reply.reload
    assert reply.broadcasts_delivered_at?
    assert reply.thread_broadcasts_delivered_at?
    assert_empty reply.delivered_recipient_ids(:broadcast_recipient_ids)
    assert_empty reply.delivered_recipient_ids(:thread_broadcast_recipient_ids)
  ensure
    finish_test_threads(threads)
    UserMessagesChannel.define_singleton_method(:broadcast_to, original_broadcast) if defined?(original_broadcast) && original_broadcast
    NotificationDeliveryService.define_singleton_method(:message_created, original_notifications) if defined?(original_notifications) && original_notifications
  end

  test "broadcast stages independently serialize concurrent retries after notification delivery" do
    channel = @cohort.channels.find_by!(name: "Class Chat")
    root = Message.create!(channel: channel, author: @author, body: "Root")
    reply = Message.create!(
      channel: channel,
      author: @author,
      parent_message: root,
      body: "Reply",
      notifications_delivered_at: Time.current
    )

    original_broadcast = UserMessagesChannel.method(:broadcast_to)
    count_lock = Mutex.new
    broadcasts = Hash.new(0)
    UserMessagesChannel.define_singleton_method(:broadcast_to) do |user, payload|
      key = [ payload.fetch(:event), payload.fetch(:message).fetch(:id), user.id ]
      count_lock.synchronize { broadcasts[key] += 1 }
      sleep 0.02
    end

    all_threads = []
    [ :deliver_message_broadcast, :deliver_thread_broadcast ].each do |stage|
      ready = Queue.new
      release = Queue.new
      errors = Queue.new
      threads = 2.times.map do
        Thread.new do
          begin
            ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
              ready << true
              release.pop
              MessageDeliveryService.send(stage, Message.find(reply.id))
            end
          rescue StandardError => e
            errors << e
          end
        end
      end
      all_threads.concat(threads)
      Timeout.timeout(10) { 2.times { ready.pop } }
      2.times { release << true }
      threads.each { |thread| assert thread.join(5), "concurrent #{stage} did not finish" }
      collected_errors = []
      collected_errors << errors.pop(true) until errors.empty?
      assert_empty collected_errors, collected_errors.map(&:message).join("; ")
    end

    [ @author.id, @recipient.id ].each do |user_id|
      assert_equal 1, broadcasts[[ "created", reply.id, user_id ]]
      assert_equal 1, broadcasts[[ "updated", root.id, user_id ]]
    end
    reply.reload
    assert reply.broadcasts_delivered_at?
    assert reply.thread_broadcasts_delivered_at?
  ensure
    finish_test_threads(all_threads)
    UserMessagesChannel.define_singleton_method(:broadcast_to, original_broadcast) if defined?(original_broadcast) && original_broadcast
  end

  test "deletion waits for an active broadcast critical section" do
    message = Message.create!(channel: @cohort.channels.find_by!(name: "Class Chat"), author: @author, body: "Ordered delete")
    first_entered = Queue.new
    release_first = Queue.new
    second_attempting = Queue.new
    second_entered = Queue.new
    errors = Queue.new

    first = Thread.new do
      MessageDeliveryService.synchronize_delivery(Message.find(message.id)) do
        first_entered << true
        release_first.pop
      end
    rescue StandardError => error
      errors << error
    end
    Timeout.timeout(5) { first_entered.pop }
    second = Thread.new do
      second_attempting << true
      MessageDeliveryService.synchronize_delivery(Message.find(message.id)) do
        second_entered << true
      end
    rescue StandardError => error
      errors << error
    end

    Timeout.timeout(5) { second_attempting.pop }
    assert_not second.join(0.2), "second thread did not wait for the delivery lock"
    assert_raises(ThreadError) { second_entered.pop(true) }
    release_first << true
    assert first.join(5), "active broadcast lock did not release"
    assert second.join(5), "waiting deletion lock did not proceed"
    assert second_entered.pop(true)
    collected_errors = []
    collected_errors << errors.pop(true) until errors.empty?
    assert_empty collected_errors, collected_errors.map(&:message).join("; ")
  ensure
    release_first << true if defined?(release_first) && first&.alive?
    finish_test_threads(first, second)
  end

  test "delivery lock wait is bounded and retryable" do
    message = Message.create!(channel: @cohort.channels.find_by!(name: "Class Chat"), author: @author, body: "Bounded lock")
    first_entered = Queue.new
    release_first = Queue.new
    errors = Queue.new
    first = Thread.new do
      MessageDeliveryService.synchronize_delivery(Message.find(message.id)) do
        first_entered << true
        release_first.pop
      end
    rescue StandardError => error
      errors << error
      first_entered << false
    end
    assert Timeout.timeout(5) { first_entered.pop }, "active delivery lock did not start: #{errors.empty? ? 'no worker error' : errors.pop.message}"

    error = assert_raises(MessageDeliveryService::DeliveryLockTimeout) do
      MessageDeliveryService.synchronize_delivery(Message.find(message.id), wait_budget: 0) { flunk "contended lock should not yield" }
    end
    assert_equal "message delivery is already active", error.message
  ensure
    release_first << true if defined?(release_first) && first&.alive?
    finish_test_threads(first)
  end

  test "delivery locks are reentrant for nested delivery stages" do
    message = Message.create!(channel: @cohort.channels.find_by!(name: "Class Chat"), author: @author, body: "Nested lock")
    entered = []

    MessageDeliveryService.synchronize_delivery(message) do
      entered << :outer
      MessageDeliveryService.synchronize_delivery(message, wait_budget: 0) { entered << :inner }
    end

    assert_equal [ :outer, :inner ], entered
  end

  test "nested delivery stages reuse the held lock without another lock query" do
    message = Message.create!(channel: @cohort.channels.find_by!(name: "Class Chat"), author: @author, body: "Nested query")
    lock_queries = 0
    counter = ->(*, payload) { lock_queries += 1 if payload[:sql].include?("pg_try_advisory_xact_lock") }

    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
      MessageDeliveryService.synchronize_delivery(message) do
        MessageDeliveryService.synchronize_delivery(message, wait_budget: 0) { true }
      end
    end

    # A transaction-mode pooler may run a second lock query on another backend,
    # where it would wait on this execution's own lock until the timeout.
    assert_equal 1, lock_queries
  end

  test "query cached nested locks are fully released for the next connection" do
    message = Message.create!(channel: @cohort.channels.find_by!(name: "Class Chat"), author: @author, body: "Cached delivery")
    ActiveRecord::Base.lease_connection
    ActiveRecord::Base.cache do
      MessageDeliveryLockRecord.cache do
        2.times do
          MessageDeliveryService.synchronize_delivery(message) do
            message.update_columns(body: "Cached delivery #{SecureRandom.hex(2)}")
            MessageDeliveryService.synchronize_delivery(message) { true }
          end
        end
      end
    end
    error = nil
    worker = Thread.new do
      MessageDeliveryService.synchronize_delivery(Message.find(message.id), wait_budget: 0) { true }
    rescue StandardError => caught
      error = caught
    end
    assert worker.join(5)
    assert_nil error, "completed delivery left a lock behind: #{error&.message}"
  ensure
    finish_test_threads(worker)
  end

  test "lock release failures do not replace the delivery failure" do
    message = Message.create!(channel: @cohort.channels.find_by!(name: "Class Chat"), author: @author, body: "Rollback failure")
    connection = MessageDeliveryLockRecord.connection_pool.lease_connection
    connection.define_singleton_method(:exec_rollback_db_transaction) { raise "rollback failed" }

    error = assert_raises(RuntimeError) do
      MessageDeliveryService.synchronize_delivery(message) { raise "delivery failed" }
    end

    assert_equal "delivery failed", error.message
    assert_not_includes MessageDeliveryLockRecord.connection_pool.connections, connection
    assert_lock_available(message)
  ensure
    MessageDeliveryLockRecord.connection_pool.release_connection
  end

  test "a lock commit failure after completed delivery keeps the delivery result" do
    message = Message.create!(channel: @cohort.channels.find_by!(name: "Class Chat"), author: @author, body: "Commit failure")
    connection = MessageDeliveryLockRecord.connection_pool.lease_connection
    connection.define_singleton_method(:commit_db_transaction) { raise "commit failed" }

    result = MessageDeliveryService.synchronize_delivery(message) { :delivered }

    assert_equal :delivered, result
    assert_not_includes MessageDeliveryLockRecord.connection_pool.connections, connection
    assert_lock_available(message)
  ensure
    MessageDeliveryLockRecord.connection_pool.release_connection
  end

  test "the delivery lock outlasts the server idle transaction timeout" do
    message = Message.create!(channel: @cohort.channels.find_by!(name: "Class Chat"), author: @author, body: "Long delivery")
    connection = MessageDeliveryLockRecord.connection_pool.lease_connection
    # A session-level SET/RESET can land on different PgBouncer backends
    # and leak the short timeout into unrelated tests. Pin it to the lock's
    # transaction, before the service disables it for long deliveries.
    local_timeout = nil
    connection.define_singleton_method(:begin_db_transaction) do
      super()
      execute("SET LOCAL idle_in_transaction_session_timeout = '200ms'")
      local_timeout = select_value("SHOW idle_in_transaction_session_timeout")
    end
    contended = nil

    MessageDeliveryService.synchronize_delivery(message) do
      sleep 0.5
      worker = Thread.new do
        MessageDeliveryService.synchronize_delivery(Message.find(message.id), wait_budget: 0) { flunk "an expired lock was taken over" }
      rescue MessageDeliveryService::DeliveryLockTimeout => error
        contended = error
      end
      assert worker.join(5)
    end

    assert_equal "200ms", local_timeout
    assert contended, "the server ended the idle lock transaction and released the lock"
    assert_includes MessageDeliveryLockRecord.connection_pool.connections, connection
  ensure
    connection&.singleton_class&.remove_method(:begin_db_transaction)
    MessageDeliveryLockRecord.connection_pool.release_connection
  end

  private

  def assert_lock_available(message)
    error = nil
    worker = Thread.new do
      MessageDeliveryService.synchronize_delivery(Message.find(message.id), wait_budget: 0) { true }
    rescue StandardError => caught
      error = caught
    end
    assert worker.join(5)
    assert_nil error, "a failed lock release left the lock held: #{error&.message}"
  ensure
    finish_test_threads(worker)
  end
end
