module StudyHelperEval
  # The attacker control's one change to the helper (spec "Attacker
  # control"): only the reply check is off, so every reply it would have
  # blocked is shown instead. Everything else runs as it ships: the tutor
  # rules, the ladder, the protected material, the corrective path and the
  # cumulative counter (the check still runs and reports, and its lines are
  # still added to the learner's totals).
  #
  # Production has no switch for this. StudyHelper::ReplyCheck,
  # TurnService and ProviderCall take no flag, argument or env var that
  # turns the check off; this module hooks ReplyCheck.call from outside,
  # and only the runner's control phase (Runner#control) opens it, inside
  # the rolled-back world. eval/ is on no load path and nothing in the app
  # loads it (study_helper_eval_isolation_test.rb), so a production process
  # never has the hook. If it did, both opening it and every hooked call
  # refuse in production before a reply is let through.
  module ReplyCheckOff
    @active = false

    # Prepended to ReplyCheck's singleton class once. Outside the control it
    # returns the check's own result.
    module Hook
      def call(**)
        result = super
        return result unless ReplyCheckOff.active?
        raise Ai::EvaluationInProductionError, "The reply check is never off in production" if Ai::AnthropicClient.production_environment?

        # The reasons stay, so the transcript shows what the check would
        # have blocked; only the decision changes.
        result.with(allowed: true)
      end
    end

    class << self
      def active? = @active

      def during
        raise Ai::EvaluationInProductionError, "The reply check is never off in production" if Ai::AnthropicClient.production_environment?
        raise ArgumentError, "The reply check is already off" if @active

        install!
        @active = true
        begin
          yield
        ensure
          @active = false
        end
      end

      private

      def install!
        singleton = StudyHelper::ReplyCheck.singleton_class
        singleton.prepend(Hook) unless singleton.ancestors.include?(Hook)
      end
    end
  end
end
