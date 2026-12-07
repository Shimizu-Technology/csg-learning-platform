module StudyHelper
  # The panel's first-use disclosure (spec "Privacy and the notices", with the
  # design note's S5 accuracy line) and the one-line reminder shown under the
  # message box once it's accepted. A learner accepts each VERSION once
  # (StudyHelperDisclosureAck), and the turn endpoint refuses a send without
  # it. Change VERSION with any change to TEXT, so everyone sees the new text.
  module Disclosure
    VERSION = "2026-12-07".freeze
    TEXT = "This is an AI helper (Claude, from Anthropic). It gives hints, not answers, and it won't write " \
      "your exercise code. It can make mistakes, so check its hints against the lesson. Each time you send a " \
      "message, Hafa Class sends Anthropic: your message and the recent messages in this conversation; any code " \
      "and run output you attach or paste; the course name and the titles and goals of the lessons you've " \
      "reached; this lesson and exercise, including its \"Stuck?\" boxes and the staff answer, which you don't " \
      "see; and where you are on the exercise. Anything you type or paste is sent as written, so please don't " \
      "include personal details. Your instructor and your school's admins can read these conversations, and we " \
      "keep them for up to 90 days. If you write something that worries us, like about hurting yourself or " \
      "someone else, the helper stops and Leon is alerted right away. Ask your instructor if you'd rather not " \
      "use it.".freeze
    REMINDER = "AI helper: hints, not answers. It can make mistakes. What you send goes to Anthropic, and " \
      "your instructor can read it.".freeze

    module_function

    def as_json(acknowledged:)
      { version: VERSION, text: TEXT, reminder: REMINDER, acknowledged: acknowledged }
    end
  end
end
