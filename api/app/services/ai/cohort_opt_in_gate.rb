module Ai
  # Thread-safe pluggable registry of per-feature cohort opt-in preconditions.
  # Features such as `study_helper` register their own server-side course/version
  # gate here so FeatureSettingsController enforces it before allowing cohort opt-in.
  class CohortOptInGate
    class RejectedError < ArgumentError
      attr_reader :reasons, :blocks

      def initialize(message = nil, reasons: [], blocks: [])
        @reasons = Array(reasons)
        @blocks = Array(blocks)
        super(message)
      end
    end

    @mutex = Mutex.new
    @gates = {}
    @required_gates = Set.new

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

      def require_gate!(feature_key)
        normalized = Ai::Features.normalize!(feature_key)
        @mutex.synchronize do
          @required_gates.add(normalized)
        end
        normalized
      end

      def unrequire_gate!(feature_key)
        normalized = Ai::Features.normalize!(feature_key)
        @mutex.synchronize do
          @required_gates.delete(normalized)
        end
      end

      def required_gate?(feature_key)
        return false unless Ai::Features.valid?(feature_key)

        @mutex.synchronize do
          @required_gates.include?(feature_key.to_s)
        end
      end

      def reset!
        @mutex.synchronize do
          @gates.clear
          @required_gates.clear
        end
      end

      # Validates whether `cohort` in `school_id` satisfies the registered
      # opt-in precondition for `feature_key`. Features marked via
      # `require_gate!` fail closed when no gate is registered; other
      # features pass by default when no feature-specific gate is registered.
      def validate!(feature_key:, cohort:, school_id:, actor: nil)
        normalized = Ai::Features.normalize!(feature_key)
        if cohort.nil? || school_id.nil? || cohort.school_id != school_id
          raise RejectedError, "Cohort does not belong to this school."
        end

        gate, required = @mutex.synchronize { [ @gates[normalized], @required_gates.include?(normalized) ] }
        if gate.nil?
          raise RejectedError, "Cohort opt-in gate for #{normalized} is not registered." if required

          return true
        end

        result = invoke_gate(gate, feature_key: normalized, cohort: cohort, school_id: school_id, actor: actor)
        handle_gate_result!(result, feature_key: normalized)
      end

      private

      def invoke_gate(gate, feature_key:, cohort:, school_id:, actor:)
        params = gate.respond_to?(:parameters) ? gate.parameters : gate.method(:call).parameters
        has_keywords = params.any? { |kind, _| kind == :key || kind == :keyreq || kind == :keyrest }
        has_keyrest = params.any? { |kind, _| kind == :keyrest }
        accepted_keys = params.filter_map { |kind, name| name if kind == :key || kind == :keyreq }
        positional = params.select { |kind, _| kind == :req || kind == :opt }
        has_rest = params.any? { |kind, _| kind == :rest }

        kwargs = { feature_key: feature_key, cohort: cohort, school_id: school_id, actor: actor }
        positional_args = [ cohort, actor ]

        if has_keywords && positional.empty? && !has_rest
          call_kwargs = has_keyrest ? kwargs : kwargs.slice(*accepted_keys)
          gate.call(**call_kwargs)
        elsif !has_keywords && (positional.any? || has_rest)
          call_pos = has_rest ? positional_args : positional_args.first(positional.size)
          gate.call(*call_pos)
        elsif has_keywords && (positional.any? || has_rest)
          call_kwargs = has_keyrest ? kwargs : kwargs.slice(*accepted_keys)
          call_pos = has_rest ? positional_args : positional_args.first(positional.size)
          gate.call(*call_pos, **call_kwargs)
        else
          gate.call
        end
      end

      def handle_gate_result!(result, feature_key:)
        return true if result == true

        default_message = "Cohort does not meet #{feature_key} opt-in requirements."

        if result.is_a?(Hash)
          return true if result[:ok] == true || result["ok"] == true

          reasons = result.key?(:reasons) ? result[:reasons] : result["reasons"]
          blocks = result.key?(:blocks) ? result[:blocks] : result["blocks"]
          message = result[:error] || result["error"] || result[:message] || result["message"]
          if message.to_s.strip.empty?
            first_reason = Array(reasons).first
            message = first_reason.is_a?(String) && !first_reason.strip.empty? ? first_reason : default_message
          end
          raise RejectedError.new(message, reasons: reasons, blocks: blocks)
        end

        raise RejectedError, default_message
      end
    end
  end
end
