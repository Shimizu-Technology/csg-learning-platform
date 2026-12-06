module Ai
  # Nonblocking per-process concurrency limiter shared across both AI features.
  # Acquire BEFORE opening a spend reservation transaction so a busy process
  # returns :busy immediately with zero database writes.
  class ProcessSlot
    MAX_SLOTS = 1

    Result = Data.define(:acquired, :status, :feature_key, :active_feature, :value) do
      def acquired? = acquired
      def busy? = status == :busy
    end

    class << self
      def with_slot(feature_key:)
        normalized = Ai::Features.normalize!(feature_key)
        token = try_acquire(feature_key: normalized)
        unless token
          return Result.new(
            acquired: false,
            status: :busy,
            feature_key: normalized,
            active_feature: current_active_feature,
            value: nil
          )
        end

        begin
          value = yield
          Result.new(
            acquired: true,
            status: :ok,
            feature_key: normalized,
            active_feature: normalized,
            value: value
          )
        ensure
          release(token)
        end
      end

      def try_acquire(feature_key:)
        normalized = Ai::Features.normalize!(feature_key)
        mutex.synchronize do
          if @active_slots.size >= MAX_SLOTS
            @busy_by_feature[normalized] += 1
            return nil
          end

          token = SecureRandom.uuid
          @active_slots[token] = normalized
          @acquired_by_feature[normalized] += 1
          token
        end
      end

      def release(token)
        return false if token.nil?

        mutex.synchronize do
          !@active_slots.delete(token).nil?
        end
      end

      def stats
        mutex.synchronize do
          {
            max_slots: MAX_SLOTS,
            active_count: @active_slots.size,
            active_features: @active_slots.values.dup,
            acquired_by_feature: @acquired_by_feature.dup,
            busy_by_feature: @busy_by_feature.dup
          }
        end
      end

      def reset!
        mutex.synchronize do
          @active_slots = {}
          @acquired_by_feature = Ai::Features::KEYS.index_with { 0 }
          @busy_by_feature = Ai::Features::KEYS.index_with { 0 }
        end
      end

      private

      def current_active_feature
        mutex.synchronize { @active_slots.values.first }
      end

      def mutex
        @mutex ||= Mutex.new
      end
    end

    reset!
  end
end
