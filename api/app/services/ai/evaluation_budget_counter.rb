module Ai
  # Thread-safe, isolated in-memory allowance counter for non-production
  # evaluation runs. Never touches production ai_spend_ledgers.
  # Reserves worst-case cost before every call and hard-refuses once exceeded.
  class EvaluationBudgetCounter
    attr_reader :allowance_microdollars

    def initialize(allowance_microdollars:, prior_settled_microdollars: 0, prior_held_microdollars: 0)
      unless allowance_microdollars.is_a?(Integer) && allowance_microdollars.positive?
        raise ArgumentError, "allowance_microdollars must be a positive Integer"
      end
      unless prior_settled_microdollars.is_a?(Integer) && prior_settled_microdollars >= 0
        raise ArgumentError, "prior_settled_microdollars must be a non-negative Integer"
      end
      unless prior_held_microdollars.is_a?(Integer) && prior_held_microdollars >= 0
        raise ArgumentError, "prior_held_microdollars must be a non-negative Integer"
      end

      @allowance_microdollars = allowance_microdollars
      @settled_microdollars = prior_settled_microdollars
      @held_microdollars = prior_held_microdollars
      @active_holds = {}
      @mutex = Mutex.new
    end

    def reserve!(reserved_microdollars)
      unless reserved_microdollars.is_a?(Integer) && reserved_microdollars >= 0
        raise ArgumentError, "reserved_microdollars must be a non-negative Integer"
      end

      @mutex.synchronize do
        projected = @settled_microdollars + @held_microdollars + reserved_microdollars
        if projected > @allowance_microdollars
          raise Ai::EvaluationBudgetExceededError,
            "Evaluation allowance exceeded (committed=#{@settled_microdollars + @held_microdollars}, " \
            "requested=#{reserved_microdollars}, allowance=#{@allowance_microdollars})"
        end

        token = SecureRandom.uuid
        @active_holds[token] = reserved_microdollars
        @held_microdollars += reserved_microdollars
        token
      end
    end

    def settle!(token, actual_microdollars:)
      unless actual_microdollars.is_a?(Integer) && actual_microdollars >= 0
        raise ArgumentError, "actual_microdollars must be a non-negative Integer"
      end

      @mutex.synchronize do
        reserved = @active_holds.delete(token)
        return false unless reserved

        @held_microdollars -= reserved
        @settled_microdollars += actual_microdollars
        true
      end
    end

    def release_unsent!(token)
      @mutex.synchronize do
        reserved = @active_holds.delete(token)
        return false unless reserved

        @held_microdollars -= reserved
        true
      end
    end

    def sync!(settled_microdollars:, held_microdollars:)
      unless settled_microdollars.is_a?(Integer) && settled_microdollars >= 0
        raise ArgumentError, "settled_microdollars must be a non-negative Integer"
      end
      unless held_microdollars.is_a?(Integer) && held_microdollars >= 0
        raise ArgumentError, "held_microdollars must be a non-negative Integer"
      end

      @mutex.synchronize do
        @settled_microdollars = settled_microdollars
        @held_microdollars = held_microdollars
        @active_holds.clear
      end
    end

    def snapshot
      @mutex.synchronize do
        {
          allowance_microdollars: @allowance_microdollars,
          settled_microdollars: @settled_microdollars,
          held_microdollars: @held_microdollars,
          remaining_microdollars: [ @allowance_microdollars - (@settled_microdollars + @held_microdollars), 0 ].max,
          active_holds_count: @active_holds.size
        }
      end
    end
  end
end
