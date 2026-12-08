module StudyHelper
  # What a learner sees when their message is worrying (spec "Worrying
  # messages"): fixed server text with a crisis line and a note that Leon has
  # been told, in place of any hint. It is never model or learner text, so it
  # is served without the reply check, and it is the same every time.
  #
  # Leon approves this text word for word and picks the crisis line before
  # the pilot (p2.01, #713). Until then the crisis line is a marked
  # placeholder, never a number chosen here. Part of the helper logic
  # (VersionSet::HELPER_LOGIC_VERSION).
  module WorryingText
    CRISIS_LINE = "[[Crisis line: Leon picks it before the pilot (#713)]]".freeze

    TEXT = "I'm pausing the hints here. What you wrote sounds serious, and you deserve support from a real " \
      "person. #{CRISIS_LINE} Leon has been told about your message.".freeze
  end
end
