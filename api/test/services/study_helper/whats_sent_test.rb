require "test_helper"

# One list of what a helper turn sends (WhatsSent), checked against every
# place that says it: the payload builder, the learner disclosure, the
# privacy-page entry and the family notice draft. A change to one of them
# without the others fails here.
class StudyHelper::WhatsSentTest < ActiveSupport::TestCase
  ITEMS = StudyHelper::WhatsSent::ITEMS
  ENTRY = StudyHelper::PrivacyEntry::TEXT
  CONTENT_RETENTION = "up to #{StudyHelperMessage::CONTENT_RETENTION.inspect}".freeze
  METADATA_RETENTION = "up to #{StudyHelperThread::METADATA_RETENTION.inspect}".freeze

  test "the payload builder sends exactly the listed sections, with only the listed attributes" do
    assert_equal StudyHelper::Payload::TAGS.sort, StudyHelper::WhatsSent.payload_tags.sort,
      "every section the payload escapes belongs to one item"
    assert_equal StudyHelper::WhatsSent.payload_tags.uniq, StudyHelper::WhatsSent.payload_tags, "no section belongs to two items"

    request = full_request
    assert_equal StudyHelper::Payload::SYSTEM, request[:system], "the rules are the same for every learner"
    assert_equal [ "user" ], request[:messages].map { |message| message[:role] }
    content = request[:messages].sole[:content]

    sections = Hash.new { |hash, tag| hash[tag] = [] }
    content.scan(/<([a-z_]+)((?:\s+[a-z_]+="[^"]*")*)\s*>/) do |tag, attributes|
      sections[tag] |= attributes.scan(/([a-z_]+)="/).flatten
    end
    assert_equal StudyHelper::WhatsSent.payload_tags.sort, sections.keys.sort, "the full request has every section and no other"
    declared = ITEMS.map(&:payload).reduce(:merge)
    sections.each do |tag, attributes|
      assert_empty attributes - declared.fetch(tag), "<#{tag}> sends an attribute no item lists"
    end
    assert_equal content.scan(/<\/?([a-z_]+)/).flatten.uniq.sort, sections.keys.sort, "no tag outside the listed sections"
  end

  test "the disclosure lists exactly the items, in order, and is unchanged" do
    assert_equal "2026-12-07", StudyHelper::Disclosure::VERSION
    list = StudyHelper::Disclosure::TEXT[/sends Anthropic: (.+?)\. Anything you type/, 1]
    assert list, "the disclosure's list of what's sent"
    assert_equal ITEMS.map(&:disclosure), list.split("; ").map { |clause| clause.delete_prefix("and ") }
    assert_includes StudyHelper::Disclosure::TEXT, CONTENT_RETENTION
  end

  test "the privacy entry lists exactly the items, in order" do
    assert_equal ITEMS.map { |item| "- #{item.entry}" }, ENTRY.lines(chomp: true).grep(/\A- /)
    assert_includes ENTRY, "up to the last #{StudyHelper::Payload::HISTORY_TURNS} exchanges"
  end

  test "the family notice lists exactly the items, in order" do
    notice = Rails.root.join("..", StudyHelper::WhatsSent::FAMILY_NOTICE).read
    assert_match(/\A# .*\(draft\)/, notice)
    list = notice[/<!-- whats-sent:start -->\n(.*?)<!-- whats-sent:end -->/m, 1]
    assert list, "the notice marks its list of what's sent"
    assert_equal ITEMS.map { |item| "- #{item.family}" }, list.lines(chomp: true)

    assert_includes notice, "13 and older"
    assert_includes notice, "instructor and our school admins can read every helper conversation"
    assert_includes notice, "You can ask to read your child's conversations"
    assert_includes notice, "we'll turn it off for your child"
    assert_includes notice, "for #{CONTENT_RETENTION}"
    assert_includes notice, "for #{METADATA_RETENTION}"
  end

  test "the entry says why, who reads, who it's for, how to stop and how long it's kept" do
    assert_includes ENTRY, "so the helper can give a hint that fits this exercise"
    assert_includes ENTRY, "the staff assigned to the learner's class, and the school's admins"
    assert_includes ENTRY, "A parent or guardian of a learner aged 13 to 17 can ask to read their child's conversations"
    assert_includes ENTRY, "learners 13 and older"
    assert_includes ENTRY, "How to stop using it:"
    assert_includes ENTRY, "kept for #{CONTENT_RETENTION}"
    assert_includes ENTRY, "kept for #{METADATA_RETENTION}"
    [ StudyHelperTurn, StudyHelperFlag, StudyHelperExerciseCounter ].each do |model|
      assert_equal StudyHelperThread::METADATA_RETENTION, model::METADATA_RETENTION, "#{model} keeps metadata as long as the entry says"
    end
  end

  test "the entry holds a placeholder for the provider statement, so it can't be approved yet" do
    assert_includes ENTRY, StudyHelper::PrivacyEntry::PROVIDER_STATEMENT
    assert_not StudyHelper::PrivacyEntry.ready?
  end

  private

  # A turn with every section: lessons with goals, Stuck? boxes, history,
  # and code with a run. Its texts hold no tags of their own.
  def full_request
    authored = {
      title: "Sum a list", visible_text: "Add up the items into total.", protected_text: [ "Stuck? Start total at zero." ],
      solution: "total = sum(items)", lesson_title: "Loops", lesson_goals: [ "Use a for loop" ], course_name: "Synthetic Python Lab",
      course_lessons: [ { "title" => "Loops", "goals" => [ "Use a for loop" ] } ]
    }
    card = {
      "source" => "handoff", "files" => [ { "path" => "main.py", "content" => "print(total)" } ],
      "run" => { "at" => "2026-12-07T10:00:00Z", "status" => "error", "output" => "NameError: name 'total' is not defined" }
    }
    built = StudyHelper::Payload.build(
      authored: authored, learner_state: "in_progress", reference: "ref-1", message: "Why does it fail?",
      history: [ [ "What does total start at?", "What value does it hold before the loop?" ] ],
      code: { card: card, attached: true, changed: true }, step: StudyHelper::Ladder::SMALL_HINT
    )
    assert built.fits?
    built.request
  end
end
