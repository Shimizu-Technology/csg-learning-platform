module CohortEmails
  class MaintenancePass
    PAGE_SIZE = 50
    MAX_PAGES = 4
    MAX_SECONDS = 5

    def initialize(clock: -> { Time.current }, monotonic: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
      @clock, @monotonic = clock, monotonic
      @settlement = Settlement.new(clock:)
    end

    # Invoked independently of send eligibility. Each row has a short,
    # ordered transaction that rechecks its expiry under L11.
    def call(school_id:, remaining: nil)
      Transport.require_committed_transaction!
      deadline = @monotonic.call + MAX_SECONDS
      scope = CohortEmailRecipientDelivery.where(school_id:, scrubbed: false)
      seen = []
      MAX_PAGES.times do
        break if exhausted?(deadline, remaining)

        now = @clock.call
        replay = scope.where.not(replay_body: nil).where(replay_deadline_at: ..now)
        cutoff = scope.where(state: Settlement::RETRY_STATES, resolved_cutoff_at: ..now)
        page = replay.or(cutoff).where.not(id: seen).order(:id).limit(PAGE_SIZE)
          .select(:id, :occurrence_id, :recipient_user_id).includes(:occurrence).to_a
        page.each do |candidate|
          return if exhausted?(deadline, remaining)

          seen << candidate.id
          @settlement.expire(candidate)
        end
        break if page.size < PAGE_SIZE
      end
    end

    private

    def exhausted?(deadline, remaining)
      @monotonic.call >= deadline || (remaining && remaining.call <= 0)
    end
  end
end
