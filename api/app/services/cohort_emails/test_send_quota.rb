module CohortEmails
  class TestSendQuota
    ADMIN_LIMIT = 3
    SCHOOL_LIMIT = 20
    ADMIN_WINDOW = 10.minutes
    SCHOOL_WINDOW = 1.day
    PRECISION = 1.second

    def initialize(school_id:, user_id:)
      @school_key = SendBudget.key_for(school_id, "email_test")
      @admin_key = "email_test:s#{school_id}:u#{user_id}"
    end

    def status(now: Time.current)
      school_used = DeliveryCounter.read([ @school_key ], window: SCHOOL_WINDOW, now: now).fetch(@school_key, 0)
      snapshot(school_used, now)
    end

    def reserve(now: Time.current)
      DeliveryCounter.isolated do
        # Serialize the two checks across Puma processes, including the first
        # attempt in a new daily window. Both writes commit together.
        school_used = DeliveryCounter.increment!(@school_key, window: SCHOOL_WINDOW, now: now, by: 0)
        before = snapshot(school_used, now)
        next before if before[:retry_after].positive?

        DeliveryCounter.increment!(@admin_key, window: PRECISION, now: now)
        DeliveryCounter.increment!(@school_key, window: SCHOOL_WINDOW, now: now)
        nil
      end
    end

    private

    def snapshot(school_used, now)
      cutoff = DeliveryCounter.window_start(now - ADMIN_WINDOW, PRECISION)
      admin_attempts = DeliveryCounter.where(key: @admin_key, window_start: cutoff..).order(:window_start).pluck(:window_start, :count)
      admin_used = admin_attempts.sum(&:last)
      retry_after = [
        admin_used >= ADMIN_LIMIT ? admin_attempts.first.first + ADMIN_WINDOW + PRECISION - now : 0,
        school_used >= SCHOOL_LIMIT ? DeliveryCounter.window_start(now, SCHOOL_WINDOW) + SCHOOL_WINDOW - now : 0
      ].max.ceil

      {
        admin_remaining: [ ADMIN_LIMIT - admin_used, 0 ].max,
        school_remaining: [ SCHOOL_LIMIT - school_used, 0 ].max,
        retry_after: retry_after
      }
    end
  end
end
