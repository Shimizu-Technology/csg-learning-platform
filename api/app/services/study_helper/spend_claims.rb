module StudyHelper
  # The spend side of a helper turn: the turn envelope's two claims on the
  # school's ledger (TurnEnvelope over Ai::SpendLedger). TurnService,
  # ProviderCall and TurnFinisher reach the ledger only through this, and
  # production always uses this one. The evaluation runner, outside the
  # app, builds its turns with its own claim adapter that reserves nothing
  # (design note G9); nothing in the app selects it.
  module SpendClaims
    module_function

    def reserve!(**) = TurnEnvelope.reserve!(**)
    def claims_for(turn_envelope_id) = TurnEnvelope.claims_for(turn_envelope_id)
    def allocation_allowed?(claim) = TurnEnvelope.allocation_allowed?(claim)
    def release_reserved!(turn_envelope_id) = TurnEnvelope.release_reserved_claims!(turn_envelope_id)
    def authorize_transport!(**) = Ai::SpendLedger.authorize_transport!(**)
    def settle!(**) = Ai::SpendLedger.settle!(**)
    def mark_ambiguous_hold!(**) = Ai::SpendLedger.mark_ambiguous_hold!(**)
    def release_unbilled_dispatch!(**) = Ai::SpendLedger.release_unbilled_dispatch!(**)
    def reload(claim) = claim.reload

    # In production a turn runs only on the school's ledger and the shared
    # client, whatever a caller passes, as WorryingText.text= refuses a
    # stand-in. client: what the caller was given; shared_client: whether
    # it must be the shared client itself (ProviderCall) rather than absent
    # (TurnService, which then asks client_factory).
    def refuse_in_production!(spend:, client: nil, shared_client: false)
      return unless Ai::AnthropicClient.production_environment?

      client_ok = shared_client ? client.instance_of?(Ai::AnthropicClient) : client.nil?
      return if spend.equal?(SpendClaims) && client_ok

      raise Ai::EvaluationInProductionError, "In production a study helper turn uses only the school's ledger and the shared client"
    end
  end
end
