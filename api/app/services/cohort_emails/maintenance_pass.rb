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

        page = expiry_page(scope.where.not(id: seen), @clock.call)
        page.each do |candidate|
          return if exhausted?(deadline, remaining)

          seen << candidate.id
          @settlement.expire(candidate)
        end
        break if page.size < PAGE_SIZE
      end
    end

    private

    def expiry_page(scope, now)
      # Literal state predicates let generic prepared plans use the partial indexes.
      state = CohortEmailRecipientDelivery.arel_table[:state]
      scans = {
        replay_deadline_at: scope.where.not(replay_body: nil),
        resolved_cutoff_at: scope.where(state.in(Settlement::CUTOFF_STATES)),
        attempt_lease_expires_at: scope.where(state.eq("authorized")).where(resolved_cutoff_at: ..now)
      }
      candidates = scans.flat_map do |timestamp, rows|
        rows.where(timestamp => ..now).order(timestamp, :id).limit(PAGE_SIZE)
          .select(:id, :school_id, :occurrence_id, :recipient_user_id, timestamp)
          .map { |row| [ row[timestamp], row ] }
      end
      candidates.sort_by { |timestamp, row| [ timestamp, row.id ] }.map(&:last).uniq(&:id).first(PAGE_SIZE)
    end

    def exhausted?(deadline, remaining)
      @monotonic.call >= deadline || (remaining && remaining.call <= 0)
    end
  end
end
