# How many new direct conversations one person may start per hour in one
# school (W5-SEND-BUDGET #38). Opening an existing conversation is free. The
# count is a shared DeliveryCounter, so it holds across Puma workers, unlike
# the process-local ApiRateLimits store.
#
# Enforced for schools in ACTIVE_SCHOOL_SLUGS; elsewhere (CSG while the flag
# is off) it is counted and a would-be refusal is only logged.
module NewDirectConversationLimit
  WINDOW = 1.hour

  # A learner messaging every classmate in a large cohort is about 40; a
  # staff member reaching each learner one by one at the start of a cohort
  # stays under 120. Both are far above any normal hour.
  LIMITS = { learner: 20, staff: 120 }.freeze

  # Returns nil when allowed, or the seconds until the sender may try again.
  # Its queries share one savepoint and fail open (DeliveryCounter.isolated).
  def self.check(school_id:, user:, staff:, now: Time.current)
    school_id ||= School::CSG_ID
    limit = LIMITS.fetch(staff ? :staff : :learner)
    DeliveryCounter.isolated do
      count = DeliveryCounter.increment!("dm_new:s#{school_id}:u#{user.id}", window: WINDOW, now: now)
      next nil if count <= limit

      unless SendBudget.enforced_school_id?(school_id)
        Rails.logger.warn("[NewDirectConversationLimit] would_refuse school_id=#{school_id} user_id=#{user.id} count=#{count} limit=#{limit}") if count == limit + 1
        next nil
      end

      Rails.logger.warn("[NewDirectConversationLimit] refused school_id=#{school_id} user_id=#{user.id} count=#{count} limit=#{limit}")
      window_end = DeliveryCounter.window_start(now, WINDOW) + WINDOW
      [ (window_end - now).ceil, 1 ].max
    end
  rescue ActiveRecord::ActiveRecordError => error
    Rails.logger.error("[NewDirectConversationLimit] check_failed school_id=#{school_id} error_class=#{error.class.name}")
    nil
  end
end
