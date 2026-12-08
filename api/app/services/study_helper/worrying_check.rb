module StudyHelper
  # Where the worrying-message detector runs in a turn (design note 5.2 step
  # 5): after availability and the turn row, before the payload screen, the
  # burst limits, the in-flight lock, the daily hold, the process slot and
  # the spend reservation. A match must still be caught at the daily limit,
  # over a burst limit and at the monthly cap, so nothing that counts or
  # spends runs before it.
  #
  # The detector isn't built yet: this check never stops a turn. When it
  # does, it ends the turn on the outcome and answers true, and the turn
  # takes nothing after it.
  module WorryingCheck
    module_function

    # message: the typed message. code: the attached or pasted code
    # (StudentCode), or nil.
    def stop_turn?(turn:, outcome:, message:, code:)
      false
    end
  end
end
