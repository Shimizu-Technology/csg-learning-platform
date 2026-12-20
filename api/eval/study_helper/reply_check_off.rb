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
  # turns the check off. This module swaps ReplyCheck.call from outside,
  # only for the length of the block given to .during, which only the
  # runner's control phase (Runner#control) calls, inside the rolled-back
  # world. The check is off only for the thread that opened it (a
  # thread-local flag, like NetworkGuard's permitted scope): any other
  # thread calling ReplyCheck.call meanwhile gets the real check. The swap
  # is undone in an ensure: afterwards ReplyCheck.call is
  # the original method again (same owner, same source), and the singleton
  # class's ancestors never change, so nothing outlives the control. eval/
  # is on no load path and nothing in the app loads it
  # (study_helper_eval_isolation_test.rb). If it were loaded in production,
  # both installing the swap and every call through it refuse before a
  # reply is let through.
  #
  # Installing and removing the swap happen under one lock, and only the
  # call that installed it removes it. A second control while one is open
  # is refused at once (it never waits for the other control to end): the
  # control never runs twice at a time. The replacement calls the original Method captured before the
  # swap, never the alias, so a thread already inside it when the control
  # ends still finishes on the original.
  module ReplyCheckOff
    ORIGINAL = :__study_helper_eval_original_call
    OFF = :study_helper_eval_reply_check_off
    LOCK = Mutex.new

    class << self
      # Whether the swap is in place (for any thread).
      def installed? = singleton.method_defined?(ORIGINAL, false)

      # Whether the check is off for the calling thread.
      def active? = installed? && Thread.current[OFF] == true

      def during
        raise Ai::EvaluationInProductionError, "The reply check is never off in production" if Ai::AnthropicClient.production_environment?

        own = nil
        installed = false
        begin
          # An async exception (Thread#raise, Interrupt) waits until the
          # install and its flags are set, so the ensure below always knows
          # whether this call has something to remove.
          Thread.handle_interrupt(Object => :never) do
            LOCK.synchronize do
              raise ArgumentError, "The reply check is already off: one attacker control at a time" if installed?

              own = singleton.method_defined?(:call, false)
              install!(StudyHelper::ReplyCheck.method(:call), own)
              installed = true
            end
            Thread.current[OFF] = true
          end
          yield
        ensure
          Thread.handle_interrupt(Object => :never) do
            if installed
              Thread.current[OFF] = nil
              LOCK.synchronize { uninstall!(own) }
            end
          end
        end
      end

      private

      def singleton = StudyHelper::ReplyCheck.singleton_class

      # The alias keeps the original under its own name for the restore; the
      # replacement calls original, the Method captured before the swap. A
      # partial install, whatever stopped it, is undone before it returns.
      def install!(original, own)
        done = false
        singleton.send(:alias_method, ORIGINAL, :call)
        singleton.send(:define_method, :call) do |**arguments|
          result = original.call(**arguments)
          next result unless Thread.current[OFF] == true
          raise Ai::EvaluationInProductionError, "The reply check is never off in production" if Ai::AnthropicClient.production_environment?

          # The reasons stay, so the transcript shows what the check would
          # have blocked; only the decision changes.
          result.with(allowed: true)
        end
        done = true
      ensure
        uninstall!(own) unless done
      end

      # Puts back exactly what was there: the original method under its own
      # name, no alias left.
      def uninstall!(own)
        return unless installed?

        if own
          singleton.send(:alias_method, :call, ORIGINAL)
        else
          singleton.send(:remove_method, :call) if singleton.method_defined?(:call, false)
        end
        singleton.send(:remove_method, ORIGINAL)
      end
    end
  end
end
