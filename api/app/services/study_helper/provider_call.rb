module StudyHelper
  # The only study helper code that runs preflight, transport authorization and
  # the provider call for one allocation of a turn envelope, and closes the
  # claim afterwards. A claim leaves here `settled`, `ambiguous_hold` or
  # `released_unsent`, or still `reserved` when it never reached authorization
  # (TurnEnvelope.release_reserved_claims! releases that one).
  #
  # Anything other than a confirmed settle or a confirmed unbilled release ends
  # in `ambiguous_hold`, the side that keeps money held.
  #
  # `availability` (an Availability::Subject for the claim's learner) is
  # required: transport authorization reruns the availability check just
  # before the call, and a closed check refuses it (:permission_revoked) and
  # releases the claim. A caller's own permission_check runs after it.
  #
  # `spend` is the claim side (SpendClaims, the school's ledger, in
  # production).
  class ProviderCall
    Outcome = Data.define(:status, :claim, :error_code, :response) do
      def settled? = status == :settled
    end

    def self.run(claim:, school:, request:, availability:, permission_check: nil, freshness_check: nil, switches_check: nil,
                 school_context: nil, client: Ai::AnthropicClient.new, spend: SpendClaims)
      new(
        claim: claim, school: school, request: request, availability: availability, permission_check: permission_check,
        freshness_check: freshness_check, switches_check: switches_check,
        school_context: school_context, client: client, spend: spend
      ).run
    end

    def initialize(claim:, school:, request:, availability:, permission_check:, freshness_check:, switches_check:,
                   school_context:, client:, spend: SpendClaims)
      raise ArgumentError, "availability must be a StudyHelper::Availability::Subject" unless availability.is_a?(Availability::Subject)
      SpendClaims.refuse_in_production!(spend: spend, client: client, shared_client: true)

      @claim = claim
      @availability = availability
      @school = school
      @request = request.merge(feature_key: TurnEnvelope::FEATURE_KEY)
      @permission_check = permission_check
      @freshness_check = freshness_check
      @switches_check = switches_check
      @school_context = school_context
      @client = client
      @spend = spend
    end

    def run
      unless @claim.feature_key == TurnEnvelope::FEATURE_KEY
        raise ArgumentError, "StudyHelper::ProviderCall only runs #{TurnEnvelope::FEATURE_KEY} claims"
      end
      # A corrective call runs only after the first call of its envelope settled.
      return outcome(:corrective_not_allowed) unless @spend.allocation_allowed?(@claim)

      preflight = @client.preflight_check(**@request)
      return outcome(:preflight_refused, error_code: preflight.error_code) unless preflight.ok?

      authorization = @spend.authorize_transport!(
        claim: @claim,
        school: @school,
        school_context: @school_context,
        switches_check: @switches_check,
        permission_check: -> { available_for_claim? && (@permission_check.nil? || @permission_check.call) },
        freshness_check: @freshness_check
      )
      return outcome(:authorization_refused, error_code: authorization.status) unless authorization.ok?

      begin
        close_claim!(@client.create_message(**@request))
      rescue StandardError
        # An exception from the client can't tell whether the request left, and
        # one while closing the claim leaves it dispatched; either way the full
        # hold stays. A no-op on a claim that already settled or was released.
        @spend.mark_ambiguous_hold!(claim: @claim)
        raise
      end
    end

    private

    # The check is about the claim's own learner, school and cohort, never
    # the same learner somewhere else: that would bill the claim's school for
    # a turn its own check never allowed.
    def available_for_claim?
      return false unless @availability.user&.id == @claim.subject_user_id
      return false unless @availability.context&.school_id == @claim.school_id
      return false unless @claim.cohort_id.nil? || @availability.cohort&.id == @claim.cohort_id

      @availability.check.available?
    end

    def close_claim!(response)
      if response.ok?
        settlement = @spend.settle!(
          claim: @claim, usage: response.usage, provider_request_id: response.provider_request_id
        )
        return outcome(:settled, response: response) if settlement.ok?

        hold_ambiguous!(response)
        outcome(:settle_failed, error_code: settlement.status, response: response)
      elsif response.ambiguous?
        hold_ambiguous!(response)
        outcome(:ambiguous, error_code: response.error_code, response: response)
      else
        release = @spend.release_unbilled_dispatch!(
          claim: @claim, reason: "#{response.error_code}:#{response.http_status || 'none'}"
        )
        if release.ok?
          outcome(:unbilled_error, error_code: response.error_code, response: response)
        else
          hold_ambiguous!(response)
          outcome(:ambiguous, error_code: response.error_code, response: response)
        end
      end
    end

    def hold_ambiguous!(response)
      @spend.mark_ambiguous_hold!(claim: @claim, provider_request_id: response.provider_request_id)
    end

    def outcome(status, error_code: nil, response: nil)
      Outcome.new(status: status, claim: @spend.reload(@claim), error_code: error_code, response: response)
    end
  end
end
