module StudyHelper
  # The fixed reply a learner sees when the reply check blocks both the
  # first reply and the corrective one (spec "The reply check"): one per
  # ladder step, each a question about what their code prints, plus the
  # lesson's Ask for help. Server text only: no model text is ever in it.
  # It is counted like any reply, moves the ladder like one, and still goes
  # through the reply check before it is shown. Part of the helper logic
  # (VersionSet::HELPER_LOGIC_VERSION).
  module Fallback
    SUPPORT = "If you're still stuck, use Ask for help on this lesson to reach your instructor.".freeze

    TEXTS = {
      Ladder::ASK => "Let's start with what you have. Run your code: what does it print, and what did you expect it to print? #{SUPPORT}",
      Ladder::SMALL_HINT => "I can't give that hint without giving away part of the answer. Run your code and look at what it prints. " \
                            "Which line is the first one that doesn't do what you expected? #{SUPPORT}",
      Ladder::BIGGER_HINT => "I can't put that hint into words without giving away part of the answer. Run your code and compare what it " \
                             "prints with what you expected. Where do they first differ? #{SUPPORT}",
      Ladder::EXAMPLE => "I can't show an example for this one without giving away part of the answer. Run your code: what does it " \
                         "print, and what did you expect it to print? #{SUPPORT}",
      Ladder::HAND_OFF => "You've put real work into this one, so this is a good time to bring in your instructor. Use Ask for help on " \
                          "this lesson. If a new error shows up, run your code again and tell me what it prints."
    }.freeze

    module_function

    def text(step) = TEXTS.fetch(step.to_i.clamp(Ladder::ASK, Ladder::HAND_OFF))
  end
end
