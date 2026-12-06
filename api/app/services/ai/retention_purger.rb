module Ai
  # Hourly automated retention purge and crashed-claim sweep registered in
  # ScheduledTick::TASKS as `ai_retention_purge`.
  #
  # Ordered steps per run:
  #   1. Crashed-claim dedupe sweep (via shared Ai::SpendLedger.sweep_expired_claim!):
  #      lock stale reserved/dispatched claims past dedupe_expires_at with
  #      FOR UPDATE SKIP LOCKED; move reserved -> released_unsent (releasing
  #      held_microdollars in claim -> ledger lock order) and dispatched ->
  #      ambiguous_hold (preserving full held_microdollars), clear dedupe_key,
  #      and record stale_claim_swept audit events.
  #   2. Throttle cleanup: release/delete expired ai_throttle_holds (decrementing
  #      held_count on unexpired buckets under row lock) and delete expired
  #      ai_throttle_buckets.
  #   3. Feature content purge: invoke registered per-feature 90-day content purgers.
  #   4. Metadata purge & unsettled-hold scrubbing (<=12-month cap):
  #      - Invoke registered per-feature metadata purgers.
  #      - Delete expired ai_audit_events (NEVER altering ai_learner_exclusions).
  #      - Delete expired finalized ai_dispatch_claims (settled/released_unsent/reconciled).
  #      - Retain expired unsettled ai_dispatch_claims (reserved/dispatched/ambiguous_hold)
  #        for financial reconciliation while nulling requester_user_id, subject_user_id,
  #        cohort_id, dedupe_key, and fingerprint.
  class RetentionPurger
    DEFAULT_BATCH_SIZE = 200

    Entry = Data.define(:purger, :retained_probe)

    @mutex = Mutex.new
    @content_purgers = {}
    @metadata_purgers = {}

    class << self
      def register_content_purger(feature_key, callable = nil, retained_probe: nil, &block)
        normalized = Ai::Features.normalize!(feature_key)
        purger = callable || block
        raise ArgumentError, "A callable or block is required to register a content purger" unless purger.respond_to?(:call)
        if retained_probe && !retained_probe.respond_to?(:call)
          raise ArgumentError, "retained_probe must respond to #call"
        end

        @mutex.synchronize do
          @content_purgers[normalized] = Entry.new(purger: purger, retained_probe: retained_probe)
        end
        purger
      end

      def unregister_content_purger(feature_key)
        normalized = Ai::Features.normalize!(feature_key)
        @mutex.synchronize do
          @content_purgers.delete(normalized)
        end
      end

      def reset_content_purgers!
        @mutex.synchronize do
          @content_purgers.clear
        end
      end

      def registered_content_purgers
        @mutex.synchronize do
          @content_purgers.dup
        end
      end

      def register_metadata_purger(feature_key, callable = nil, &block)
        normalized = Ai::Features.normalize!(feature_key)
        purger = callable || block
        raise ArgumentError, "A callable or block is required to register a metadata purger" unless purger.respond_to?(:call)

        @mutex.synchronize do
          @metadata_purgers[normalized] = purger
        end
        purger
      end

      def unregister_metadata_purger(feature_key)
        normalized = Ai::Features.normalize!(feature_key)
        @mutex.synchronize do
          @metadata_purgers.delete(normalized)
        end
      end

      def reset_metadata_purgers!
        @mutex.synchronize do
          @metadata_purgers.clear
        end
      end

      def registered_metadata_purgers
        @mutex.synchronize do
          @metadata_purgers.dup
        end
      end

      def has_retained_content?(school_id:, feature_key:, now: Time.current)
        return false unless school_id && Ai::Features.valid?(feature_key)

        normalized = feature_key.to_s
        entry = @mutex.synchronize { @content_purgers[normalized] }
        return false unless entry

        if entry.retained_probe
          !!invoke_callable(entry.retained_probe, school_id: school_id, feature_key: normalized, now: now)
        elsif entry.purger.respond_to?(:has_retained_content?)
          !!entry.purger.has_retained_content?(school_id: school_id, feature_key: normalized, now: now)
        else
          false
        end
      end

      def preview(now = Time.current)
        stale_claims = AiDispatchClaim.stale_active(now: now).count
        expired_holds = AiThrottleHold.where("expires_at <= ?", now).count
        expired_buckets = AiThrottleBucket.where("expires_at <= ?", now).count
        expired_audits = AiAuditEvent.where("expires_at <= ?", now).count
        expired_finalized = AiDispatchClaim.where(status: AiDispatchClaim::TERMINAL_STATUSES)
          .where("metadata_expires_at <= ?", now).count
        expired_unsettled_scrub = expired_unsettled_claims_needing_scrub(now: now).count

        {
          would_claim: stale_claims + expired_holds + expired_buckets + expired_audits +
            expired_finalized + expired_unsettled_scrub,
          stale_claims_due: stale_claims,
          expired_throttle_holds_due: expired_holds,
          expired_throttle_buckets_due: expired_buckets,
          expired_audit_events_due: expired_audits,
          expired_finalized_claims_due: expired_finalized,
          expired_unsettled_claims_to_scrub: expired_unsettled_scrub
        }
      end

      def expired_unsettled_claims_needing_scrub(now:)
        AiDispatchClaim.unsettled
          .where("metadata_expires_at <= ?", now)
          .where(
            "requester_user_id IS NOT NULL OR subject_user_id IS NOT NULL OR " \
            "cohort_id IS NOT NULL OR dedupe_key IS NOT NULL OR fingerprint IS NOT NULL"
          )
      end

      def invoke_callable(callable, **kwargs)
        params = callable.respond_to?(:parameters) ? callable.parameters : callable.method(:call).parameters
        accepts_any_key = params.any? { |kind, _name| kind == :keyrest }
        accepted_keys = params.filter_map { |kind, name| name if kind == :key || kind == :keyreq }

        if accepts_any_key
          callable.call(**kwargs)
        elsif accepted_keys.any?
          callable.call(**kwargs.slice(*accepted_keys))
        else
          callable.call
        end
      end
    end

    def call(now: Time.current, metrics: nil, batch_size: DEFAULT_BATCH_SIZE)
      raise ArgumentError, "batch_size must be a positive integer" unless batch_size.is_a?(Integer) && batch_size.positive?

      counts = {
        stale_claims_swept: 0,
        throttle_holds_released: 0,
        throttle_holds_deleted: 0,
        throttle_buckets_deleted: 0,
        feature_content_purged: 0,
        feature_metadata_purged: 0,
        audit_events_deleted: 0,
        finalized_claims_deleted: 0,
        unsettled_claims_scrubbed: 0,
        errors: 0
      }
      first_error = nil

      capture_error = lambda do |step_name, error|
        counts[:errors] += 1
        first_error ||= error
        Rails.error.report(error, context: { task: "ai_retention_purge", step: step_name })
      end

      run_step = lambda do |step_name, &block|
        block.call
      rescue StandardError => e
        capture_error.call(step_name, e)
        nil
      end

      swept = run_step.call("sweep_stale_claims") { sweep_stale_claims!(now: now, batch_size: batch_size) }
      counts[:stale_claims_swept] = swept if swept

      throttle_result = run_step.call("cleanup_throttles") { cleanup_throttles!(now: now, batch_size: batch_size) }
      if throttle_result
        counts[:throttle_holds_released], counts[:throttle_holds_deleted], counts[:throttle_buckets_deleted] = throttle_result
      end

      counts[:feature_content_purged] = purge_registered_feature_content!(
        now: now,
        batch_size: batch_size,
        on_error: capture_error
      )
      counts[:feature_metadata_purged] = purge_registered_feature_metadata!(
        now: now,
        batch_size: batch_size,
        on_error: capture_error
      )

      audit_deleted = run_step.call("delete_expired_audit_events") { delete_expired_audit_events!(now: now, batch_size: batch_size) }
      counts[:audit_events_deleted] = audit_deleted if audit_deleted

      finalized_deleted = run_step.call("delete_expired_finalized_claims") { delete_expired_finalized_claims!(now: now, batch_size: batch_size) }
      counts[:finalized_claims_deleted] = finalized_deleted if finalized_deleted

      unsettled_scrubbed = run_step.call("scrub_expired_unsettled_claims") { scrub_expired_unsettled_claims!(now: now, batch_size: batch_size) }
      counts[:unsettled_claims_scrubbed] = unsettled_scrubbed if unsettled_scrubbed

      if metrics.is_a?(Hash)
        total = counts[:stale_claims_swept] +
          counts[:throttle_holds_released] +
          counts[:throttle_holds_deleted] +
          counts[:throttle_buckets_deleted] +
          counts[:feature_content_purged] +
          counts[:feature_metadata_purged] +
          counts[:audit_events_deleted] +
          counts[:finalized_claims_deleted] +
          counts[:unsettled_claims_scrubbed]
        metrics[:claimed] = metrics.fetch(:claimed, 0) + total
        metrics.merge!(counts)
      end

      raise first_error if first_error

      counts
    end

    private

    def sweep_stale_claims!(now:, batch_size:)
      swept = 0
      after_id = 0

      loop do
        claims = AiDispatchClaim.stale_active(now: now)
          .where("id > ?", after_id)
          .order(:id)
          .limit(batch_size)
          .to_a
        break if claims.empty?

        claims.each do |claim|
          swept += 1 if Ai::SpendLedger.sweep_expired_claim!(claim, now: now, reason: "retention_purge")
        end

        break if claims.size < batch_size

        after_id = claims.last.id
      end

      swept
    end

    def cleanup_throttles!(now:, batch_size:)
      released = release_and_delete_expired_active_holds!(now: now, batch_size: batch_size)
      deleted_holds = delete_expired_inactive_holds!(now: now, batch_size: batch_size)
      deleted_buckets = delete_expired_buckets!(now: now, batch_size: batch_size)
      [ released, released + deleted_holds, deleted_buckets ]
    end

    def release_and_delete_expired_active_holds!(now:, batch_size:)
      released_total = 0
      after_bucket_id = 0

      loop do
        bucket_ids = AiThrottleHold.stale(now: now)
          .where("bucket_id > ?", after_bucket_id)
          .distinct
          .order(:bucket_id)
          .limit(batch_size)
          .pluck(:bucket_id)
        break if bucket_ids.empty?

        bucket_ids.each do |bucket_id|
          AiThrottleBucket.transaction do
            bucket = AiThrottleBucket.lock("FOR UPDATE SKIP LOCKED").find_by(id: bucket_id)
            next unless bucket

            expired_ids = AiThrottleHold.where(bucket_id: bucket.id, status: "held")
              .where("expires_at <= ?", now)
              .pluck(:id)
            next if expired_ids.empty?

            deleted = AiThrottleHold.where(id: expired_ids).delete_all
            next if deleted.zero?

            bucket.held_count = [ bucket.held_count - deleted, 0 ].max
            bucket.save!
            released_total += deleted
          end
        end

        break if bucket_ids.size < batch_size

        after_bucket_id = bucket_ids.last
      end

      released_total
    end

    def delete_expired_inactive_holds!(now:, batch_size:)
      deleted_total = 0

      loop do
        ids = AiThrottleHold.where(status: %w[committed released])
          .where("expires_at <= ?", now)
          .order(:id)
          .limit(batch_size)
          .pluck(:id)
        break if ids.empty?

        deleted_total += AiThrottleHold.where(id: ids).delete_all
        break if ids.size < batch_size
      end

      deleted_total
    end

    def delete_expired_buckets!(now:, batch_size:)
      deleted_total = 0
      after_id = 0

      loop do
        batch_count = 0
        last_id = after_id

        AiThrottleBucket.transaction do
          buckets = AiThrottleBucket.where("expires_at <= ?", now)
            .where("id > ?", after_id)
            .order(:id)
            .limit(batch_size)
            .lock("FOR UPDATE SKIP LOCKED")
            .to_a
          break if buckets.empty?

          last_id = buckets.last.id
          batch_count = buckets.size
          deleted_total += AiThrottleBucket.where(id: buckets.map(&:id)).delete_all
        end

        break if batch_count < batch_size

        after_id = last_id
      end

      deleted_total
    end

    def purge_registered_feature_content!(now:, batch_size:, on_error:)
      purged_total = 0
      purgers = self.class.registered_content_purgers

      purgers.keys.sort.each do |feature_key|
        entry = purgers.fetch(feature_key)
        result = self.class.invoke_callable(
          entry.purger,
          feature_key: feature_key,
          now: now,
          batch_size: batch_size
        )
        purged_total += extract_purged_count(result)
      rescue StandardError => e
        on_error.call("feature_content_purge:#{feature_key}", e)
      end

      purged_total
    end

    def purge_registered_feature_metadata!(now:, batch_size:, on_error:)
      purged_total = 0
      purgers = self.class.registered_metadata_purgers

      purgers.keys.sort.each do |feature_key|
        purger = purgers.fetch(feature_key)
        result = self.class.invoke_callable(
          purger,
          feature_key: feature_key,
          now: now,
          batch_size: batch_size
        )
        purged_total += extract_purged_count(result)
      rescue StandardError => e
        on_error.call("feature_metadata_purge:#{feature_key}", e)
      end

      purged_total
    end

    def extract_purged_count(result)
      return result if result.is_a?(Integer) && result >= 0
      if result.is_a?(Hash)
        value = result[:purged] || result["purged"] || result[:deleted] || result["deleted"]
        return value if value.is_a?(Integer) && value >= 0
      end
      0
    end

    def delete_expired_audit_events!(now:, batch_size:)
      deleted_total = 0

      loop do
        ids = AiAuditEvent.where("expires_at <= ?", now)
          .order(:id)
          .limit(batch_size)
          .pluck(:id)
        break if ids.empty?

        # Deletion of expired audit events NEVER modifies ai_learner_exclusions.
        deleted_total += AiAuditEvent.where(id: ids).delete_all
        break if ids.size < batch_size
      end

      deleted_total
    end

    def delete_expired_finalized_claims!(now:, batch_size:)
      deleted_total = 0

      loop do
        ids = AiDispatchClaim.where(status: AiDispatchClaim::TERMINAL_STATUSES)
          .where("metadata_expires_at <= ?", now)
          .order(:id)
          .limit(batch_size)
          .pluck(:id)
        break if ids.empty?

        deleted_total += AiDispatchClaim.where(id: ids).delete_all
        break if ids.size < batch_size
      end

      deleted_total
    end

    def scrub_expired_unsettled_claims!(now:, batch_size:)
      scrubbed_total = 0
      after_id = 0

      loop do
        batch_count = 0
        last_id = after_id

        AiDispatchClaim.transaction do
          claims = self.class.expired_unsettled_claims_needing_scrub(now: now)
            .where("id > ?", after_id)
            .order(:id)
            .limit(batch_size)
            .lock("FOR UPDATE SKIP LOCKED")
            .to_a
          break if claims.empty?

          last_id = claims.last.id
          batch_count = claims.size
          scrubbed_total += AiDispatchClaim.where(id: claims.map(&:id)).update_all(
            requester_user_id: nil,
            subject_user_id: nil,
            cohort_id: nil,
            dedupe_key: nil,
            fingerprint: nil,
            updated_at: now
          )
        end

        break if batch_count < batch_size

        after_id = last_id
      end

      scrubbed_total
    end
  end
end
