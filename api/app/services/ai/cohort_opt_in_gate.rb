module Ai
  # Thread-safe pluggable registry of per-feature cohort opt-in preconditions.
  # Features such as `study_helper` register their own server-side course/version
  # gate here so FeatureSettingsController enforces it before allowing cohort opt-in.
  class CohortOptInGate
    class RejectedError < ArgumentError; end

    @mutex = Mutex.new
    @gates = {}

    class << self
      def register(feature_key, callable = nil, &block)
        normalized = Ai::Features.normalize!(feature_key)
        gate = callable || block
        raise ArgumentError, "A callable or block is required to register a cohort opt-in gate" unless gate.respond_to?(:call)

        @mutex.synchronize do
          @gates[normalized] = gate
        end
        gate
      end

      def unregister(feature_key)
        normalized = Ai::Features.normalize!(feature_key)
        @mutex.synchronize do
          @gates.delete(normalized)
        end
      end

      def registered?(feature_key)
        return false unless Ai::Features.valid?(feature_key)

        @mutex.synchronize do
          @gates.key?(feature_key.to_s)
        end
      end

      def reset!
        @mutex.synchronize do
          @gates.clear
        end
      end

      # Validates whether `cohort` in `school_id` satisfies the registered
      # opt-in precondition for `feature_key`. Passes by default when no
      # feature-specific gate is registered.
      def validate!(feature_key:, cohort:, school_id:)
        normalized = Ai::Features.normalize!(feature_key)
        if cohort.nil? || school_id.nil? || cohort.school_id != school_id
          raise RejectedError, "Cohort does not belong to this school."
        end

        gate = @mutex.synchronize { @gates[normalized] }
        return true unless gate

        result = invoke_gate(gate, feature_key: normalized, cohort: cohort, school_id: school_id)
        if result == false
          raise RejectedError, "Cohort does not meet #{normalized} opt-in requirements."
        end

        true
      end

      private

      def invoke_gate(gate, feature_key:, cohort:, school_id:)
        params = gate.respond_to?(:parameters) ? gate.parameters : gate.method(:call).parameters
        accepts_feature_key = params.any? do |kind, name|
          kind == :keyrest || ((kind == :key || kind == :keyreq) && name == :feature_key)
        end

        if accepts_feature_key
          gate.call(feature_key: feature_key, cohort: cohort, school_id: school_id)
        else
          gate.call(cohort: cohort, school_id: school_id)
        end
      end
    end
  end
end
