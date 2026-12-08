module StudyHelperEval
  # The claim side of an evaluation turn, in place of the school's ledger
  # (StudyHelper::SpendClaims). It reserves nothing: money is counted once,
  # by the shared client against the run's EvaluationBudgetCounter (design
  # note G9). It keeps each claim's state in memory only so the turn logic
  # runs as it does in production: transport authorization reruns the
  # turn's switches, availability and freshness checks and releases the
  # claim when one fails, and a corrective call runs only after the first
  # call settled.
  class NoopClaims
    FEATURE_KEY = StudyHelper::TurnEnvelope::FEATURE_KEY

    Claim = Struct.new(
      :claim_token, :turn_envelope_id, :allocation_index, :feature_key, :school_id, :subject_user_id, :cohort_id, :status,
      keyword_init: true
    ) do
      def reserved? = status == "reserved"
      def dispatched? = status == "dispatched"
      def settled? = status == "settled"
      def released_unsent? = status == "released_unsent"
      def ambiguous_hold? = status == "ambiguous_hold"
    end

    def initialize
      @envelopes = {}
    end

    def reserve!(turn_id:, school:, learner:, cohort:, prompt_version:, teaching_guide_version:, school_context: nil, now: Time.current)
      turn_id = StudyHelper::TurnEnvelope.normalize_turn_id!(turn_id)
      return denied(:school_mismatch) if school_context && school_context.school_id != school.id
      return denied(:school_mismatch) if cohort && cohort.school_id != school.id

      claims = @envelopes[turn_id] ||= [ 1, 2 ].map do |index|
        Claim.new(
          claim_token: SecureRandom.uuid, turn_envelope_id: turn_id, allocation_index: index, feature_key: FEATURE_KEY,
          school_id: school.id, subject_user_id: learner.id, cohort_id: cohort&.id, status: "reserved"
        )
      end
      result(true, :reserved, claims: claims)
    end

    def claims_for(turn_envelope_id)
      @envelopes.fetch(StudyHelper::TurnEnvelope.normalize_turn_id!(turn_envelope_id), [])
    end

    def allocation_allowed?(claim)
      return false unless claim.feature_key == FEATURE_KEY
      return true if claim.allocation_index == 1

      claims_for(claim.turn_envelope_id).any? { |other| other.allocation_index == 1 && other.settled? }
    end

    def release_reserved!(turn_envelope_id)
      claims_for(turn_envelope_id).select(&:reserved?).each { |claim| claim.status = "released_unsent" }
    end

    # The ledger's own checks in the ledger's order, without its money.
    def authorize_transport!(claim:, school:, school_context: nil, switches_check: nil, permission_check: nil, freshness_check: nil, **)
      return denied(:school_mismatch) if claim.school_id != school.id || (school_context && school_context.school_id != school.id)
      return result(false, :claim_not_reserved, claim: claim) unless claim.reserved?

      failure = if switches_check && !switches_check.call then :switches_disabled
      elsif permission_check && !permission_check.call then :permission_revoked
      elsif freshness_check && !freshness_check.call then :stale_input
      end
      if failure
        claim.status = "released_unsent"
        return result(false, failure, claim: claim)
      end

      claim.status = "dispatched"
      result(true, :dispatched, claim: claim)
    end

    def settle!(claim:, usage:, provider_request_id: nil, **)
      return result(false, :claim_not_dispatched, claim: claim) unless claim.dispatched?

      claim.status = "settled"
      result(true, :settled, claim: claim)
    end

    def mark_ambiguous_hold!(claim:, provider_request_id: nil, **)
      claim.status = "ambiguous_hold" if claim.reserved? || claim.dispatched?
      result(true, :ambiguous_hold, claim: claim)
    end

    def release_unbilled_dispatch!(claim:, reason:, **)
      return result(false, :claim_not_dispatched, claim: claim) unless claim.dispatched?

      claim.status = "released_unsent"
      result(true, :released_unsent, claim: claim)
    end

    def reload(claim) = claim

    # How many claims ended in each state, for the report.
    def states
      @envelopes.values.flatten.map(&:status).tally
    end

    private

    def denied(status) = result(false, status)

    def result(ok, status, claim: nil, claims: nil)
      Ai::SpendLedger::Result.new(ok: ok, status: status, claim: claim, claims: claims || [ claim ].compact, ledger: nil, resets_at: nil)
    end
  end
end
