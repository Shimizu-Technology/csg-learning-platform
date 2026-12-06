module Ai
  # Explicit configuration required for non-production evaluation runs.
  # Production environments refuse EvaluationConfig before any network call.
  class EvaluationConfig
    attr_reader :api_key, :allowance_microdollars, :approval_reference

    def initialize(api_key:, allowance_microdollars:, approval_reference:)
      unless api_key.is_a?(String) && !api_key.strip.empty?
        raise ArgumentError, "EvaluationConfig requires a non-empty api_key"
      end
      unless allowance_microdollars.is_a?(Integer) && allowance_microdollars.positive?
        raise ArgumentError, "EvaluationConfig requires allowance_microdollars > 0"
      end
      unless approval_reference.is_a?(String) && !approval_reference.strip.empty?
        raise ArgumentError, "EvaluationConfig requires a non-empty approval_reference"
      end

      @api_key = api_key.dup.freeze
      @allowance_microdollars = allowance_microdollars
      @approval_reference = approval_reference.strip.dup.freeze
      freeze
    end
  end
end
