module Ai
  # Durable, atomic school- and feature-scoped rate-limit & count-on-success
  # daily quota service. Safe under Neon transaction pooling
  # (row-level FOR UPDATE locks + INSERT ... ON CONFLICT, zero session locks).
  class Throttles
    GRADING_LIMITS = {
      actor_minute: 5,
      actor_day: 80,
      school_minute: 20,
      attempt_dispatch: 3
    }.freeze

    DEFAULT_HOLD_TTL = 5.minutes
    ATTEMPT_WINDOW_TTL = 90.days

    Result = Data.define(:ok, :status, :scope_type, :limit, :committed_count, :held_count, :remaining, :hold_token, :reset_at) do
      def ok? = ok == true
      def throttled? = !ok?
    end

    class << self
      # Atomic admission-counted increment for a single bucket.
      def check_and_increment!(school:, feature_key:, scope_type:, scope_key:, window_key:,
                               limit:, expires_at:, now: Time.current)
        return denied(:unknown_feature) unless Ai::Features.valid?(feature_key)
        return denied(:missing_school) unless school&.persisted?
        return denied(:invalid_scope_type) unless AiThrottleBucket::SCOPE_TYPES.include?(scope_type.to_s)
        return denied(:invalid_limit) unless limit.is_a?(Integer) && limit.positive?

        AiThrottleBucket.transaction do
          bucket = upsert_and_lock_bucket!(
            school_id: school.id,
            feature_key: feature_key.to_s,
            scope_type: scope_type.to_s,
            scope_key: scope_key.to_s,
            window_key: window_key.to_s,
            expires_at: expires_at,
            now: now
          )

          if bucket.committed_count + bucket.held_count + 1 > limit
            return Result.new(
              ok: false,
              status: :throttled,
              scope_type: bucket.scope_type,
              limit: limit,
              committed_count: bucket.committed_count,
              held_count: bucket.held_count,
              remaining: 0,
              hold_token: nil,
              reset_at: bucket.expires_at
            )
          end

          bucket.committed_count += 1
          bucket.expires_at = expires_at if expires_at > bucket.expires_at
          bucket.save!

          Result.new(
            ok: true,
            status: :allowed,
            scope_type: bucket.scope_type,
            limit: limit,
            committed_count: bucket.committed_count,
            held_count: bucket.held_count,
            remaining: [ limit - (bucket.committed_count + bucket.held_count), 0 ].max,
            hold_token: nil,
            reset_at: bucket.expires_at
          )
        end
      end

      # Atomically checks and increments an arbitrary list of throttle buckets in
      # one transaction using deterministic lock order to prevent deadlocks. If
      # any bucket lacks headroom, the transaction rolls back with zero
      # increments and returns a throttled result naming the limiting scope_type.
      def check_and_increment_all!(school:, feature_key:, checks:, now: Time.current)
        return denied(:unknown_feature) unless Ai::Features.valid?(feature_key)
        return denied(:missing_school) unless school&.persisted?
        return denied(:invalid_checks) unless checks.is_a?(Array) && checks.any?

        normalized_checks = []
        checks.each do |raw|
          return denied(:invalid_checks) unless raw.is_a?(Hash)

          scope_type = (raw.key?(:scope_type) ? raw[:scope_type] : raw["scope_type"]).to_s
          scope_key = (raw.key?(:scope_key) ? raw[:scope_key] : raw["scope_key"]).to_s
          window_key = (raw.key?(:window_key) ? raw[:window_key] : raw["window_key"]).to_s
          limit = raw.key?(:limit) ? raw[:limit] : raw["limit"]
          expires_at = raw.key?(:expires_at) ? raw[:expires_at] : raw["expires_at"]

          return denied(:invalid_scope_type) unless AiThrottleBucket::SCOPE_TYPES.include?(scope_type)
          return denied(:invalid_limit) unless limit.is_a?(Integer) && limit.positive?
          return denied(:invalid_checks) if scope_key.empty? || window_key.empty? || !expires_at.respond_to?(:to_time)

          normalized_checks << {
            scope_type: scope_type,
            scope_key: scope_key,
            window_key: window_key,
            limit: limit,
            expires_at: expires_at
          }
        end

        sorted_checks = normalized_checks.sort_by { |c| [ c[:scope_type], c[:scope_key], c[:window_key] ] }
        normalized_feature = feature_key.to_s

        outcome = nil
        AiThrottleBucket.transaction(requires_new: true) do
          buckets = sorted_checks.map do |spec|
            [
              spec,
              upsert_and_lock_bucket!(
                school_id: school.id,
                feature_key: normalized_feature,
                scope_type: spec[:scope_type],
                scope_key: spec[:scope_key],
                window_key: spec[:window_key],
                expires_at: spec[:expires_at],
                now: now
              )
            ]
          end

          violated = buckets.find { |spec, bucket| bucket.committed_count + bucket.held_count + 1 > spec[:limit] }
          if violated
            spec, bucket = violated
            outcome = Result.new(
              ok: false,
              status: :throttled,
              scope_type: bucket.scope_type,
              limit: spec[:limit],
              committed_count: bucket.committed_count,
              held_count: bucket.held_count,
              remaining: 0,
              hold_token: nil,
              reset_at: bucket.expires_at
            )
            raise ActiveRecord::Rollback
          end

          buckets.each do |spec, bucket|
            bucket.committed_count += 1
            bucket.expires_at = spec[:expires_at] if spec[:expires_at] > bucket.expires_at
            bucket.save!
          end

          tightest_spec, tightest_bucket = buckets.min_by { |spec, bucket| spec[:limit] - (bucket.committed_count + bucket.held_count) }
          outcome = Result.new(
            ok: true,
            status: :allowed,
            scope_type: tightest_bucket.scope_type,
            limit: tightest_spec[:limit],
            committed_count: tightest_bucket.committed_count,
            held_count: tightest_bucket.held_count,
            remaining: [ tightest_spec[:limit] - (tightest_bucket.committed_count + tightest_bucket.held_count), 0 ].max,
            hold_token: nil,
            reset_at: tightest_bucket.expires_at
          )
        end
        outcome
      end

      # Atomically checks and increments all four grading limits in one
      # transaction so a denial on any limit rolls back all four increments.
      def check_and_increment_grading!(school:, actor_key:, attempt_key:, now: Time.current, limits: GRADING_LIMITS)
        return denied(:missing_school) unless school&.persisted?

        minute_start = now.utc.beginning_of_minute
        minute_window = minute_start.strftime("%Y%m%d%H%M")
        minute_expires = minute_start + 2.minutes

        local_now = now.in_time_zone(school.time_zone)
        day_window = local_now.strftime("%Y-%m-%d")
        day_expires = local_now.end_of_day + 1.second

        checks = [
          {
            scope_type: "actor_day",
            scope_key: actor_key.to_s,
            window_key: day_window,
            limit: limits.fetch(:actor_day),
            expires_at: day_expires
          },
          {
            scope_type: "actor_minute",
            scope_key: actor_key.to_s,
            window_key: minute_window,
            limit: limits.fetch(:actor_minute),
            expires_at: minute_expires
          },
          {
            scope_type: "attempt_dispatch",
            scope_key: attempt_key.to_s,
            window_key: "lifetime",
            limit: limits.fetch(:attempt_dispatch),
            expires_at: now + ATTEMPT_WINDOW_TTL
          },
          {
            scope_type: "school_minute",
            scope_key: "school:#{school.id}",
            window_key: minute_window,
            limit: limits.fetch(:school_minute),
            expires_at: minute_expires
          }
        ]

        check_and_increment_all!(school: school, feature_key: "grading", checks: checks, now: now)
      end

      # Atomic count-on-success daily quota hold.
      # Automatically expires any stale holds (expires_at <= now) on the bucket
      # before enforcing committed_count + held_count + 1 <= limit.
      def hold_quota!(school:, feature_key:, scope_key:, window_key:, limit:, expires_at:,
                      hold_ttl: DEFAULT_HOLD_TTL, scope_type: "actor_daily_quota", now: Time.current)
        return denied(:unknown_feature) unless Ai::Features.valid?(feature_key)
        return denied(:missing_school) unless school&.persisted?
        return denied(:invalid_scope_type) unless AiThrottleBucket::SCOPE_TYPES.include?(scope_type.to_s)
        return denied(:invalid_limit) unless limit.is_a?(Integer) && limit.positive?

        AiThrottleBucket.transaction do
          bucket = upsert_and_lock_bucket!(
            school_id: school.id,
            feature_key: feature_key.to_s,
            scope_type: scope_type.to_s,
            scope_key: scope_key.to_s,
            window_key: window_key.to_s,
            expires_at: expires_at,
            now: now
          )

          expire_stale_holds!(bucket: bucket, now: now)

          if bucket.committed_count + bucket.held_count + 1 > limit
            bucket.save! if bucket.changed?
            return Result.new(
              ok: false,
              status: :quota_exceeded,
              scope_type: bucket.scope_type,
              limit: limit,
              committed_count: bucket.committed_count,
              held_count: bucket.held_count,
              remaining: 0,
              hold_token: nil,
              reset_at: bucket.expires_at
            )
          end

          hold = AiThrottleHold.create!(
            school_id: school.id,
            feature_key: feature_key.to_s,
            bucket_id: bucket.id,
            hold_token: SecureRandom.uuid,
            status: "held",
            expires_at: now + hold_ttl
          )
          bucket.held_count += 1
          bucket.expires_at = expires_at if expires_at > bucket.expires_at
          bucket.save!

          Result.new(
            ok: true,
            status: :held,
            scope_type: bucket.scope_type,
            limit: limit,
            committed_count: bucket.committed_count,
            held_count: bucket.held_count,
            remaining: [ limit - (bucket.committed_count + bucket.held_count), 0 ].max,
            hold_token: hold.hold_token,
            reset_at: bucket.expires_at
          )
        end
      end

      # Idempotent commit of a held daily quota slot (bucket -> hold lock order).
      def commit_quota!(hold_token:, now: Time.current)
        return denied(:not_found) if hold_token.blank?

        bucket_id = AiThrottleHold.where(hold_token: hold_token).pick(:bucket_id)
        return denied(:not_found) unless bucket_id

        AiThrottleBucket.transaction do
          bucket = AiThrottleBucket.lock("FOR UPDATE").find_by(id: bucket_id)
          return denied(:not_found) unless bucket

          hold = AiThrottleHold.lock("FOR UPDATE").find_by(hold_token: hold_token)
          return denied(:not_found) unless hold

          if hold.status == "committed"
            return Result.new(
              ok: true,
              status: :already_committed,
              scope_type: bucket.scope_type,
              limit: nil,
              committed_count: bucket.committed_count,
              held_count: bucket.held_count,
              remaining: nil,
              hold_token: hold.hold_token,
              reset_at: bucket.expires_at
            )
          end
          if hold.status == "released"
            return Result.new(
              ok: false,
              status: :already_released,
              scope_type: bucket.scope_type,
              limit: nil,
              committed_count: bucket.committed_count,
              held_count: bucket.held_count,
              remaining: nil,
              hold_token: hold.hold_token,
              reset_at: bucket.expires_at
            )
          end

          hold.update!(status: "committed", updated_at: now)
          bucket.held_count = [ bucket.held_count - 1, 0 ].max
          bucket.committed_count += 1
          bucket.save!

          Result.new(
            ok: true,
            status: :committed,
            scope_type: bucket.scope_type,
            limit: nil,
            committed_count: bucket.committed_count,
            held_count: bucket.held_count,
            remaining: nil,
            hold_token: hold.hold_token,
            reset_at: bucket.expires_at
          )
        end
      end

      # Idempotent release of a held daily quota slot (bucket -> hold lock order).
      def release_quota!(hold_token:, now: Time.current)
        return denied(:not_found) if hold_token.blank?

        bucket_id = AiThrottleHold.where(hold_token: hold_token).pick(:bucket_id)
        return denied(:not_found) unless bucket_id

        AiThrottleBucket.transaction do
          bucket = AiThrottleBucket.lock("FOR UPDATE").find_by(id: bucket_id)
          return denied(:not_found) unless bucket

          hold = AiThrottleHold.lock("FOR UPDATE").find_by(hold_token: hold_token)
          return denied(:not_found) unless hold

          if hold.status == "released"
            return Result.new(
              ok: true,
              status: :already_released,
              scope_type: bucket.scope_type,
              limit: nil,
              committed_count: bucket.committed_count,
              held_count: bucket.held_count,
              remaining: nil,
              hold_token: hold.hold_token,
              reset_at: bucket.expires_at
            )
          end
          if hold.status == "committed"
            return Result.new(
              ok: false,
              status: :already_committed,
              scope_type: bucket.scope_type,
              limit: nil,
              committed_count: bucket.committed_count,
              held_count: bucket.held_count,
              remaining: nil,
              hold_token: hold.hold_token,
              reset_at: bucket.expires_at
            )
          end

          hold.update!(status: "released", updated_at: now)
          bucket.held_count = [ bucket.held_count - 1, 0 ].max
          bucket.save!

          Result.new(
            ok: true,
            status: :released,
            scope_type: bucket.scope_type,
            limit: nil,
            committed_count: bucket.committed_count,
            held_count: bucket.held_count,
            remaining: nil,
            hold_token: hold.hold_token,
            reset_at: bucket.expires_at
          )
        end
      end

      private

      def upsert_and_lock_bucket!(school_id:, feature_key:, scope_type:, scope_key:, window_key:, expires_at:, now:)
        AiThrottleBucket.with_connection do |conn|
          conn.exec_query(
            ActiveRecord::Base.sanitize_sql_array([
              <<~SQL,
                INSERT INTO ai_throttle_buckets
                  (school_id, feature_key, scope_type, scope_key, window_key, committed_count, held_count, expires_at, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, 0, 0, ?, ?, ?)
                ON CONFLICT (school_id, feature_key, scope_type, scope_key, window_key) DO NOTHING
              SQL
              school_id, feature_key, scope_type, scope_key, window_key, expires_at, now, now
            ])
          )
        end
        AiThrottleBucket.lock("FOR UPDATE").find_by!(
          school_id: school_id,
          feature_key: feature_key,
          scope_type: scope_type,
          scope_key: scope_key,
          window_key: window_key
        )
      end

      def expire_stale_holds!(bucket:, now:)
        expired_count = AiThrottleHold.where(bucket_id: bucket.id, status: "held")
          .where("expires_at <= ?", now)
          .update_all(status: "released", updated_at: now)
        return if expired_count.zero?

        bucket.held_count = [ bucket.held_count - expired_count, 0 ].max
      end

      def denied(status)
        Result.new(
          ok: false,
          status: status,
          scope_type: nil,
          limit: nil,
          committed_count: nil,
          held_count: nil,
          remaining: 0,
          hold_token: nil,
          reset_at: nil
        )
      end
    end
  end
end
