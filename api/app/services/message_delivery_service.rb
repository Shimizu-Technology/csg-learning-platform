class MessageDeliveryService
  # Production can run Active Job inline, so request/replay recovery—not an
  # assumed background worker—is the guaranteed execution path for delivery.
  class StaleDeliveryClaim < StandardError; end
  class DeliveryLockTimeout < StandardError; end

  DELIVERY_LEASE = 5.minutes
  LEASE_RENEWAL_INTERVAL = 1.minute
  DELIVERY_LOCK_NAMESPACE = 4_853_470_000_000_000
  DELIVERY_LOCK_WAIT = 5.seconds
  DELIVERY_LOCK_RETRY_INTERVAL = 0.05
  RECIPIENT_CHECKPOINT_BATCH_SIZE = 25

  class << self
    def created(message)
      synchronize_delivery(message) { deliver_created(message) }
    end

    def synchronize_delivery(message, wait_budget: DELIVERY_LOCK_WAIT)
      # An advisory lock orders a soft-delete state reset after any in-flight
      # create fan-out without holding an Active Record row lock over external
      # notification or Action Cable work.
      #
      # Production connects through a transaction-mode pooler, which may route
      # consecutive statements outside a transaction to different PostgreSQL
      # backends. A session lock taken on one backend could then be "unlocked"
      # on another and leak, and a nested re-acquisition would wait on the
      # caller's own lock. So the lock is transaction-scoped, held on a
      # dedicated connection whose open transaction pins one backend, and
      # nested stages reuse the lock this execution already holds.
      lock_key = DELIVERY_LOCK_NAMESPACE + message.id
      held_locks = held_delivery_locks
      return yield if held_locks.include?(lock_key)

      MessageDeliveryLockRecord.connection_pool.with_connection do |connection|
        work_started = false
        work_finished = false
        work_error = nil
        result = nil
        begin
          connection.transaction(requires_new: true) do
            # The lock transaction idles while delivery runs, and lease renewal
            # lets a live delivery outlast Neon's default 5-minute idle timeout.
            # Expiring the lock mid-delivery would let a delete overtake an
            # in-flight broadcast, so like a session lock it holds until commit,
            # rollback, or disconnect; a hung delivery fails deletes as retryable.
            connection.execute("SET LOCAL idle_in_transaction_session_timeout = 0")
            acquire_delivery_lock(connection, lock_key, wait_budget)
            held_locks << lock_key
            work_started = true
            begin
              result = yield
              work_finished = true
            rescue StandardError => error
              work_error = error
              raise
            ensure
              held_locks.delete(lock_key)
            end
          end
          result
        rescue StandardError => lock_error
          raise unless work_started
          raise if work_error && lock_error.equal?(work_error)

          # Committing or rolling back the lock transaction failed. The lock
          # outcome is unknown, so never return this connection to the pool;
          # disconnecting ends the transaction and releases its lock.
          Rails.logger.error(
            "[MessageDeliveryService] advisory_lock_release_failed message_id=#{message.id} error=#{lock_error.class}"
          )
          discard_lock_connection(connection, message)
          raise work_error if work_error
          raise lock_error unless work_finished

          result
        end
      end
    end

    private

    def held_delivery_locks
      ActiveSupport::IsolatedExecutionState[:message_delivery_locks] ||= Set.new
    end

    def acquire_delivery_lock(connection, lock_key, wait_budget)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + wait_budget.to_f
      loop do
        # Lock SELECTs mutate transaction state; a query cache hit would skip them.
        locked = ActiveModel::Type::Boolean.new.cast(
          connection.uncached { connection.select_value("SELECT pg_try_advisory_xact_lock(#{connection.quote(lock_key)})") }
        )
        return if locked

        remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
        raise DeliveryLockTimeout, "message delivery is already active" if remaining <= 0

        sleep [ DELIVERY_LOCK_RETRY_INTERVAL, remaining ].min
      end
    end

    def discard_lock_connection(connection, message)
      begin
        MessageDeliveryLockRecord.connection_pool.remove(connection)
      rescue StandardError => removal_error
        Rails.logger.error(
          "[MessageDeliveryService] advisory_connection_remove_failed message_id=#{message.id} error=#{removal_error.class}"
        )
      end
      begin
        connection.disconnect!
      rescue StandardError => disconnect_error
        Rails.logger.error(
          "[MessageDeliveryService] advisory_connection_disconnect_failed message_id=#{message.id} error=#{disconnect_error.class}"
        )
      end
    end

    def deliver_created(message)
      message.reload
      if message.deleted?
        return unless deliver_message_broadcast(message)

        deliver_thread_broadcast(message) if message.parent_message
        return
      end

      # Notifications go before the broadcast. A replay that meets a live lease
      # returns success, so if the broadcast went first, a crash during it
      # would leave push and email never attempted and nothing to retry them
      # until the lease expires and a job runner exists (AS-6).
      return unless deliver_notifications(message)
      return unless deliver_message_broadcast(message)

      deliver_thread_broadcast(message) if message.parent_message
    end

    def deliver_notifications(message)
      claim = claim_delivery(message, :notifications_delivered_at, :notifications_delivery_started_at, :notifications_delivery_claim)
      return true if claim == :complete
      return false if claim == :in_progress

      # The push and email jobs are enqueued, and inline they run, before the
      # stage is marked delivered, exactly as before after-commit enqueueing:
      # the delivery lock's transaction is still open here, and deferring them
      # to its commit would let a crash, a rollback, or a replay that hits the
      # live lease acknowledge sends that never ran. Production has no job
      # runner to recover them (AS-6).
      #
      # Fully deferring message notifications needs that runner (W9.1) and:
      # - a persisted pending state per message and channel (push, DM email,
      #   mention email), written with the stage instead of a delivered mark;
      # - a recovery drain on the runner that sends pending work after commit
      #   and marks each part delivered only once it has been attempted;
      # - per-recipient email results stored on our side, because Resend's
      #   idempotency key only deduplicates for 24 hours and a drain can run
      #   later than that.
      # See docs/DEPLOYMENT.md, "Message notifications and after-commit jobs".
      ApplicationJob.enqueue_within_transaction do
        NotificationDeliveryService.message_created(message.reload, push: message.delivery_push_requested?)
      end
      completed = complete_delivery(message, :notifications_delivered_at, :notifications_delivery_started_at, :notifications_delivery_claim, claim)
      raise StaleDeliveryClaim, "notification delivery claim expired" unless completed

      true
    rescue StandardError => delivery_error
      signal_failure(message, delivery_error)
      safely_release_delivery(message, :notifications_delivery_started_at, :notifications_delivery_claim, claim) if claim.is_a?(String)
      raise delivery_error
    end

    def deliver_message_broadcast(message)
      deliver_broadcast(
        message,
        event: :created,
        completed_attribute: :broadcasts_delivered_at,
        started_attribute: :broadcast_delivery_started_at,
        claim_attribute: :broadcast_delivery_claim,
        recipients_attribute: :broadcast_recipient_ids
      )
    end

    def deliver_thread_broadcast(message)
      deliver_broadcast(
        message,
        event: :updated,
        completed_attribute: :thread_broadcasts_delivered_at,
        started_attribute: :thread_broadcast_delivery_started_at,
        claim_attribute: :thread_broadcast_delivery_claim,
        recipients_attribute: :thread_broadcast_recipient_ids
      )
    end

    def deliver_broadcast(message, event:, completed_attribute:, started_attribute:, claim_attribute:, recipients_attribute:)
      synchronize_delivery(message) do
        deliver_broadcast_locked(
          message,
          event:,
          completed_attribute:,
          started_attribute:,
          claim_attribute:,
          recipients_attribute:
        )
      end
    end

    def deliver_broadcast_locked(message, event:, completed_attribute:, started_attribute:, claim_attribute:, recipients_attribute:)
      claim = claim_delivery(message, completed_attribute, started_attribute, claim_attribute)
      return true if claim == :complete
      return false if claim == :in_progress

      pending_ids = []
      last_checkpoint_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      delivered_ids = message.reload.delivered_recipient_ids(recipients_attribute)
      broadcast_message = event == :created ? message : Message.find_by(id: message.reload.parent_message_id)
      unless broadcast_message
        completed = complete_delivery(message, completed_attribute, started_attribute, claim_attribute, claim, recipients_attribute)
        raise StaleDeliveryClaim, "message delivery claim expired" unless completed

        return true
      end
      broadcast_event = event == :created && message.deleted? ? :deleted : event
      MessageBroadcastService.public_send(broadcast_event, broadcast_message, skip_user_ids: delivered_ids, raise_on_failure: true) do |user|
        pending_ids << user.id
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - last_checkpoint_at
        next if pending_ids.size < RECIPIENT_CHECKPOINT_BATCH_SIZE && elapsed < LEASE_RENEWAL_INTERVAL

        checkpointed = checkpoint_recipients(message, recipients_attribute, started_attribute, claim_attribute, claim, pending_ids)
        raise StaleDeliveryClaim, "message delivery claim expired" unless checkpointed

        last_checkpoint_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        pending_ids.clear
      end
      checkpointed = checkpoint_recipients(message, recipients_attribute, started_attribute, claim_attribute, claim, pending_ids)
      raise StaleDeliveryClaim, "message delivery claim expired" unless checkpointed

      completed = complete_delivery(message, completed_attribute, started_attribute, claim_attribute, claim, recipients_attribute)
      raise StaleDeliveryClaim, "message delivery claim expired" unless completed

      true
    rescue StandardError => delivery_error
      signal_failure(message, delivery_error)
      safely_checkpoint_recipients(message, recipients_attribute, started_attribute, claim_attribute, claim, pending_ids) if claim.is_a?(String) && pending_ids&.any?
      safely_release_delivery(message, started_attribute, claim_attribute, claim) if claim.is_a?(String)
      raise delivery_error
    end

    # A per-school delivery signal (W5-SIGNALS). Lease contention and a push
    # deadline are retried by design, so they are not failures.
    def signal_failure(message, error)
      return if error.is_a?(StaleDeliveryClaim) || error.is_a?(DeliveryLockTimeout) || error.is_a?(PushDeliveryNotStarted)

      school_id = message.school_id || (School::CSG_ID unless SchoolContext.enabled?)
      DeliverySignals.failure!(school_id, :message_fanout, detail: "message_id=#{message.id} error_class=#{error.class.name}")
    end

    def claim_delivery(message, completed_attribute, started_attribute, claim_attribute)
      message.with_lock do
        next :complete if message.public_send(completed_attribute).present?

        started_at = message.public_send(started_attribute)
        next :in_progress if started_at.present? && started_at > DELIVERY_LEASE.ago

        claim = SecureRandom.uuid
        message.update_columns(started_attribute => Time.current, claim_attribute => claim)
        claim
      end
    end

    def complete_delivery(message, completed_attribute, started_attribute, claim_attribute, claim, recipients_attribute = nil)
      message.with_lock do
        next false unless message.public_send(claim_attribute) == claim

        attributes = {
          completed_attribute => Time.current,
          started_attribute => nil,
          claim_attribute => nil
        }
        attributes[recipients_attribute] = [] if recipients_attribute
        message.update_columns(attributes)
        true
      end
    end

    def release_delivery(message, started_attribute, claim_attribute, claim)
      message.with_lock do
        next false unless message.public_send(claim_attribute) == claim

        message.update_columns(started_attribute => nil, claim_attribute => nil)
        true
      end
    end

    def checkpoint_recipients(message, recipients_attribute, started_attribute, claim_attribute, claim, recipient_ids)
      return true if recipient_ids.empty?

      message.with_lock do
        next false unless message.public_send(claim_attribute) == claim

        delivered_ids = message.delivered_recipient_ids(recipients_attribute)
        message.update_columns(
          recipients_attribute => (delivered_ids + recipient_ids).uniq,
          started_attribute => Time.current
        )
        true
      end
    end

    def safely_checkpoint_recipients(message, recipients_attribute, started_attribute, claim_attribute, claim, recipient_ids)
      checkpoint_recipients(message, recipients_attribute, started_attribute, claim_attribute, claim, recipient_ids)
    rescue StandardError => error
      Rails.logger.warn("MessageDeliveryService: delivery checkpoint cleanup failed: #{error.class}: #{error.message}")
    end

    def safely_release_delivery(message, started_attribute, claim_attribute, claim)
      release_delivery(message, started_attribute, claim_attribute, claim)
    rescue StandardError => error
      Rails.logger.warn("MessageDeliveryService: delivery lease cleanup failed: #{error.class}: #{error.message}")
    end
  end
end
