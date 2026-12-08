module StudyHelperEval
  # The helper's provider client in a run: the shared client in evaluation
  # mode, given the run's evaluation config and counter on every call, so the
  # client alone reserves, settles and releases against the counter and each
  # call counts once. A call that would cross the allowance raises before it
  # is sent (Ai::EvaluationBudgetExceededError). Each call is booked to its
  # part of the cost: the turn's first call or its corrective call.
  class HelperClient
    def initialize(evaluation_config:, cost:, client: Ai::AnthropicClient.new)
      @evaluation_config = evaluation_config
      @cost = cost
      @client = client
    end

    def preflight_check(**request) = @client.preflight_check(**evaluation(request))

    def create_message(**request)
      @cost.book(corrective?(request) ? :corrective : :helper) { @client.create_message(**evaluation(request)) }
    end

    private

    def evaluation(request)
      request.merge(mode: :evaluation, evaluation_config: @evaluation_config, evaluation_counter: @cost.counter)
    end

    # The corrective call's system text ends with the corrective
    # instructions (StudyHelper::Prompt.corrective_system).
    def corrective?(request) = request[:system].to_s.end_with?(StudyHelper::Prompt::CORRECTIVE.strip)
  end
end
