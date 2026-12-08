module StudyHelper
  # The study helper's entry for the AI-assisted features section of /privacy,
  # as a draft. Entries reach the page the way grading's does: a platform owner
  # records the school's approval (POST /api/v1/ai_foundation/approvals) with
  # this text as its disclosure_summary, and Ai::PublicDisclosures serves it.
  # Until that approval exists the page shows nothing for the helper.
  #
  # The entry can't be approved yet: PROVIDER_STATEMENT is a placeholder until
  # the provider's data terms are verified, and AiFeatureApproval refuses a
  # disclosure_summary that still holds a [[...]] placeholder. Fill in the
  # verified statement in its own reviewed change.
  #
  # What's sent is listed from WhatsSent, the one list the disclosure, this
  # entry, the family notice and the payload are checked against.
  module PrivacyEntry
    FEATURE_KEY = "study_helper".freeze

    PROVIDER_STATEMENT = "[[Provider statement: add the verified statement of how Anthropic handles this data, " \
      "including whether it's used to train models and how long Anthropic keeps it.]]".freeze

    INTRO = "The AI study helper is a \"Get a hint\" panel on some exercise pages. It gives one hint at a time, " \
      "asks questions and helps read error messages. It doesn't write or fix exercise code. It runs on Claude, an " \
      "AI model from Anthropic, and it can make mistakes.".freeze

    WHO_FOR = "Who it's for: learners 13 and older. A learner aged 13 to 17 can use it only after staff record " \
      "that their parent or guardian has been told about it.".freeze

    SENT_INTRO = "What's sent and why: each time a learner sends the helper a message, Hafa Class sends Anthropic " \
      "the items below, so the helper can give a hint that fits this exercise and the lessons the learner has " \
      "reached:".freeze

    SENT_AFTER = "The helper's own instructions, which are the same for every learner, go with them. Nothing else " \
      "about the learner is sent: no email, account ID, grade, submission, feedback, staff note or other learner's " \
      "work. Before sending, a screen takes out passwords and keys, email addresses, web links, and the learner's " \
      "own account ID, username and full name, where it spots them. It can miss things, so learners shouldn't " \
      "include personal details.".freeze

    WHO_READS = "Who can read the conversations: the learner, the staff assigned to the learner's class, and the " \
      "school's admins. A parent or guardian of a learner aged 13 to 17 can ask to read their child's " \
      "conversations. If a message suggests someone may be hurt, the helper stops and the school is alerted right " \
      "away.".freeze

    RETENTION = "How long it's kept: conversation text is kept for up to 90 days, then deleted. Records of when " \
      "and how the helper was used, without the text, are kept for up to 12 months.".freeze

    STOPPING = "How to stop using it: the helper is optional, and a learner can stop at any time by not opening " \
      "it. To have it turned off for a learner, the learner, or the parent or guardian of a learner aged 13 to 17, " \
      "can ask the instructor or write to the privacy contact on this page.".freeze

    TEXT = [
      INTRO,
      WHO_FOR,
      [ SENT_INTRO, *WhatsSent::ITEMS.map { |item| "- #{item.entry}" } ].join("\n"),
      SENT_AFTER,
      WHO_READS,
      "What Anthropic does with it: #{PROVIDER_STATEMENT}",
      RETENTION,
      STOPPING
    ].join("\n\n").freeze

    module_function

    # False while the entry still holds a placeholder: it can't be approved.
    def ready?
      !AiFeatureApproval.unfilled_placeholder?(TEXT)
    end
  end
end
