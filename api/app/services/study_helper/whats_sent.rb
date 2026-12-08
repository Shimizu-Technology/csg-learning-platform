module StudyHelper
  # The one list of what a helper turn sends the provider, item by item. Every
  # place that says what's sent is checked against it
  # (test/services/study_helper/whats_sent_test.rb):
  # - payload: the sections of Payload's user message that carry the item,
  #   each with the attributes it may have. The test builds a full request and
  #   fails on any section or attribute not listed here.
  # - disclosure: the item's clause in Disclosure::TEXT, word for word, in
  #   order. The disclosure's list must hold exactly these clauses.
  # - entry: the item's line in the privacy-page entry (PrivacyEntry), and,
  #   written to a parent or guardian (Item#family), in the family notice
  #   draft (FAMILY_NOTICE).
  # Adding, removing or changing an item in one place without the others
  # fails that test.
  #
  # The system prompt (Payload::SYSTEM) also goes with every turn. It is the
  # helper's own instructions, the same for every learner, and holds nothing
  # about the learner, so it isn't an item; the entry says it goes along.
  module WhatsSent
    Item = Data.define(:key, :payload, :disclosure, :entry) do
      # The item's line in the family notice: the entry's line, written to a
      # parent or guardian.
      def family = entry.gsub("The learner", "Your child").gsub("the learner", "your child")
    end

    ITEMS = [
      Item.new(
        key: :messages,
        payload: { "student_message" => [], "conversation" => [], "turn" => [], "student" => [], "helper" => [] },
        disclosure: "your message and the recent messages in this conversation",
        entry: "The learner's message, and the recent messages in the same conversation (up to the last 6 exchanges)."
      ),
      Item.new(
        key: :code,
        payload: { "student_code" => %w[source sent_with changed], "file" => %w[path], "run" => %w[status at trimmed] },
        disclosure: "any code and run output you attach or paste",
        entry: "Any code and run output the learner attaches or pastes."
      ),
      Item.new(
        key: :course,
        payload: { "course" => %w[name], "lesson" => %w[title] },
        disclosure: "the course name and the titles and goals of the lessons you've reached",
        entry: "The course name, and the titles and goals of the lessons the learner has reached."
      ),
      Item.new(
        key: :exercise,
        payload: { "exercise" => %w[lesson title], "lesson_goals" => [], "protected" => [], "staff_solution" => [], "stuck_boxes" => [] },
        disclosure: "this lesson and exercise, including its \"Stuck?\" boxes and the staff answer, which you don't see",
        entry: "The lesson and exercise the learner is on, including its \"Stuck?\" boxes and the staff answer, which the learner doesn't see."
      ),
      Item.new(
        key: :position,
        payload: { "learner" => %w[reference state ladder_step step] },
        disclosure: "where you are on the exercise",
        entry: "Where the learner is on the exercise and which hint step they're on, with a random reference in place of their name or account."
      )
    ].freeze

    # The family notice draft for parents or guardians of learners aged 13 to 17.
    FAMILY_NOTICE = "docs/features/study-helper-family-notice.md".freeze

    module_function

    def payload_tags
      ITEMS.flat_map { |item| item.payload.keys }
    end
  end
end
