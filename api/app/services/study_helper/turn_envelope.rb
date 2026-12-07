module StudyHelper
  # One spend envelope per helper turn: two allocations reserved together at the
  # per-call ceilings, keyed by the turn id. Allocation 1 is the first reply;
  # allocation 2 is the corrective reply and runs only after allocation 1
  # settled. The turn stores no claim tokens; claims are found by envelope id.
  module TurnEnvelope
    FEATURE_KEY = "study_helper".freeze
    TURN_DEADLINE_GRACE_SECONDS = 15
    CLAIM_TTL_GRACE_SECONDS = 30

    module_function

    # Two provider calls plus a grace period always fit in one turn.
    def turn_seconds
      (2 * Ai::AnthropicClient.provider_timeout_seconds) + TURN_DEADLINE_GRACE_SECONDS
    end

    # Both claims outlive the turn, so the stale sweep can't take allocation 2
    # while call 1 is still running.
    def claim_ttl_seconds
      turn_seconds + CLAIM_TTL_GRACE_SECONDS
    end

    # Worst case for one call at the helper's ceilings, with the whole input
    # priced at the cache-write rate.
    def allocation_microdollars
      Ai::Pricing.worst_case_microdollars(
        feature_key: FEATURE_KEY,
        cache_write_tokens: Ai::Features.token_limits_for(FEATURE_KEY)[:max_input_tokens]
      )
    end

    # The ledger turns a missing turn id into a random one, which would make a
    # second envelope for the same turn and leave the claims unfindable by the
    # turn's exit path. A turn id is the turn row's envelope_id, nothing else.
    def normalize_turn_id!(turn_id)
      unless turn_id.is_a?(String) && Ai::SpendLedger::UUID_FORMAT.match?(turn_id)
        raise ArgumentError, "turn_id must be the turn's envelope UUID"
      end

      turn_id.downcase
    end

    def reserve!(turn_id:, school:, learner:, cohort:, prompt_version:, teaching_guide_version:,
                 school_context: nil, now: Time.current)
      turn_id = normalize_turn_id!(turn_id)
      # Authorization checks the learner's exclusion only when the claim has a
      # subject user, so a claim without one would skip it.
      raise ArgumentError, "learner must be a persisted User" unless learner.is_a?(User) && learner.persisted?

      allocation = allocation_microdollars
      Ai::SpendLedger.reserve_turn_envelope!(
        school: school,
        feature_key: FEATURE_KEY,
        allocations: [ allocation, allocation ],
        prompt_version: prompt_version,
        teaching_guide_version: teaching_guide_version,
        subject_user: learner,
        cohort: cohort,
        dedupe_key: nil,
        dedupe_ttl: claim_ttl_seconds,
        turn_envelope_id: turn_id,
        school_context: school_context,
        now: now
      )
    end

    def claims_for(turn_envelope_id)
      AiDispatchClaim.where(feature_key: FEATURE_KEY, turn_envelope_id: normalize_turn_id!(turn_envelope_id))
        .order(:allocation_index).to_a
    end

    # Allocation 2 may run only when allocation 1 of the same envelope is
    # settled, read from the database rather than from the caller's memory.
    # An ambiguous, refused or unbilled first call never leads to a corrective
    # call.
    def allocation_allowed?(claim)
      return false unless claim.feature_key == FEATURE_KEY
      return true if claim.allocation_index == 1

      AiDispatchClaim.where(
        feature_key: FEATURE_KEY,
        turn_envelope_id: claim.turn_envelope_id,
        allocation_index: 1,
        status: "settled"
      ).exists?
    end

    # Releases every claim of the envelope that never reached authorization.
    # Runs outside any other transaction because it locks the school's ledger
    # row. Dispatched, settled and ambiguous claims are left as they are.
    def release_reserved_claims!(turn_envelope_id, now: Time.current)
      claims_for(turn_envelope_id).select(&:reserved?).map do |claim|
        Ai::SpendLedger.release_unused_allocation!(claim: claim, now: now)
      end
    end
  end
end
