module Ai
  # Versioned integer USD microdollar pricing ($1.00 = 1_000_000 microdollars).
  # Uses exact rational ceiling ONCE per token category so fractional rates
  # never over-round per token and missing schedules fail closed.
  module Pricing
    CURRENT_VERSION = "sonnet_5_5_v1".freeze

    # Rates expressed as exact rational [numerator, denominator] microdollars per token:
    # - input:       $2.00 / 1M tokens = 2 / 1 microdollars/token
    # - output:      $10.00 / 1M tokens = 10 / 1 microdollars/token
    # - cache_write: $2.50 / 1M tokens = 5 / 2 microdollars/token (5-min prompt cache write, 1.25x input)
    # - cache_read:  $0.20 / 1M tokens = 1 / 5 microdollars/token (0.1x input)
    SCHEDULES = {
      "sonnet_5_5_v1" => {
        model_id: "claude-sonnet-5-5",
        input: [ 2, 1 ].freeze,
        output: [ 10, 1 ].freeze,
        cache_write: [ 5, 2 ].freeze,
        cache_read: [ 1, 5 ].freeze
      }.freeze
    }.freeze

    module_function

    def schedule_for(version: CURRENT_VERSION, model_id: nil)
      schedule = SCHEDULES[version.to_s]
      if schedule.nil?
        raise Ai::PricingUnavailableError, "Unverified or missing AI price schedule: #{version.inspect}"
      end
      if model_id.present? && schedule[:model_id] != model_id.to_s
        raise Ai::PricingUnavailableError,
          "Price schedule #{version} is for #{schedule[:model_id]}, not #{model_id}"
      end

      schedule
    end

    def ceil_div_product(tokens, numerator, denominator)
      unless tokens.is_a?(Integer) && tokens >= 0
        raise ArgumentError, "tokens must be a non-negative Integer"
      end
      return 0 if tokens.zero?

      ((tokens * numerator) + denominator - 1) / denominator
    end

    def calculate_microdollars(input_tokens:, output_tokens:, cache_write_tokens: 0, cache_read_tokens: 0,
                               version: CURRENT_VERSION, model_id: nil)
      schedule = schedule_for(version: version, model_id: model_id)
      ceil_div_product(input_tokens, *schedule[:input]) +
        ceil_div_product(output_tokens, *schedule[:output]) +
        ceil_div_product(cache_write_tokens, *schedule[:cache_write]) +
        ceil_div_product(cache_read_tokens, *schedule[:cache_read])
    end

    # Computes conservative worst-case reservation cost for a feature.
    # Never assumes cache hits; when cache writes are enabled, prices the
    # cacheable prefix (or full input if unspecified) at the higher cache-write rate.
    def worst_case_microdollars(feature_key:, max_output_tokens: nil, cache_write_tokens: 0,
                                version: CURRENT_VERSION, model_id: nil)
      limits = Ai::Features.token_limits_for(feature_key)
      max_in = limits[:max_input_tokens]
      max_out = max_output_tokens.nil? ? limits[:max_output_tokens] : max_output_tokens

      unless max_out.is_a?(Integer) && max_out.positive? && max_out <= limits[:max_output_tokens]
        raise ArgumentError, "max_output_tokens must be between 1 and #{limits[:max_output_tokens]}"
      end
      unless cache_write_tokens.is_a?(Integer) && cache_write_tokens >= 0 && cache_write_tokens <= max_in
        raise ArgumentError, "cache_write_tokens must be between 0 and #{max_in}"
      end

      standard_input_tokens = max_in - cache_write_tokens
      calculate_microdollars(
        input_tokens: standard_input_tokens,
        output_tokens: max_out,
        cache_write_tokens: cache_write_tokens,
        cache_read_tokens: 0,
        version: version,
        model_id: model_id
      )
    end
  end
end
