module Ai
  # Canonical registry of recognized AI feature keys and their fail-closed limits.
  # Unknown feature keys are rejected before any database write or provider call.
  module Features
    KEYS = %w[grading study_helper].freeze

    SWITCH_KEYS = {
      "grading" => "ai_grading_assistant",
      "study_helper" => "ai_study_helper"
    }.freeze

    SWITCH_TO_FEATURE = SWITCH_KEYS.invert.freeze

    TOKEN_LIMITS = {
      "grading" => {
        max_input_tokens: 8_000,
        max_output_tokens: 1_000
      }.freeze,
      "study_helper" => {
        max_input_tokens: 10_000,
        max_output_tokens: 700
      }.freeze
    }.freeze

    DEFAULT_MONTHLY_CAPS_MICRODOLLARS = {
      "grading" => 25_000_000,
      "study_helper" => 150_000_000
    }.freeze

    module_function

    def valid?(feature_key)
      KEYS.include?(feature_key.to_s)
    end

    def normalize!(feature_key)
      key = feature_key.to_s
      return key if KEYS.include?(key)

      raise Ai::UnknownFeatureError, "Unrecognized AI feature key: #{feature_key.inspect}"
    end

    def switch_key_for(feature_key)
      SWITCH_KEYS.fetch(normalize!(feature_key))
    end

    def feature_key_for_switch(switch_key)
      SWITCH_TO_FEATURE[switch_key.to_s]
    end

    def token_limits_for(feature_key)
      TOKEN_LIMITS.fetch(normalize!(feature_key))
    end
  end
end
