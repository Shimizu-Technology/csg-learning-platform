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

  # A tag token: exactly a lowercase tag name, then attributes as
  # name="value" pairs. Anything else between < and > fails.
  TOKEN = /\A<(\/)?([a-z_]+)((?: [a-z_]+="[^"<>]*")*)>\z/

  test "the payload builder sends exactly the listed sections, with exactly the listed attributes" do
    assert_equal StudyHelper::Payload::TAGS.sort, StudyHelper::WhatsSent.payload_tags.sort,
      "every section the payload escapes belongs to one item"
    assert_equal StudyHelper::WhatsSent.payload_tags.uniq, StudyHelper::WhatsSent.payload_tags, "no section belongs to two items"

    whole = full_request
    trimmed = full_request(output: long_output)
    assert_includes content(trimmed), 'trimmed="start"', "the second request trims its run output"

    declared = ITEMS.map(&:payload).reduce(:merge)
    emitted = Hash.new { |hash, tag| hash[tag] = [] }
    [ whole, trimmed ].each do |request|
      assert_equal StudyHelper::Payload::SYSTEM, request[:system], "the rules are the same for every learner"
      assert_equal [ "user" ], request[:messages].map { |message| message[:role] }
      sections(content(request), declared).each { |tag, attributes| emitted[tag] |= attributes }
    end
    assert_equal declared.keys.sort, emitted.keys.sort, "the requests have every listed section and no other"
    declared.each do |tag, attributes|
      assert_equal attributes.sort, emitted[tag].sort, "<#{tag}> sends exactly the attributes its item lists"
    end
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

  test "the entry holds placeholders for the provider statement, alerts and purges, each blocking approval" do
    placeholders = StudyHelper::PrivacyEntry.then { |entry| [ entry::ALERTS_CHECK, entry::PROVIDER_STATEMENT, entry::PURGES_CHECK ] }
    assert_equal ENTRY.scan(AiFeatureApproval::PLACEHOLDER), placeholders, "the entry's placeholders, in order"
    assert_not StudyHelper::PrivacyEntry.ready?
    placeholders.each do |kept|
      others_filled = (placeholders - [ kept ]).reduce(ENTRY) { |text, placeholder| text.sub(placeholder, "Done.") }
      assert AiFeatureApproval.unfilled_placeholder?(others_filled), "#{kept} alone still blocks approval"
    end
    assert_includes ENTRY, "the school is alerted right away. #{StudyHelper::PrivacyEntry::ALERTS_CHECK}"
    assert_includes ENTRY, "kept for #{METADATA_RETENTION}. #{StudyHelper::PrivacyEntry::PURGES_CHECK}"
  end

  private

  # Every tag in the content, read strictly: each "<" starts a token that is
  # exactly a listed open or close tag, attributes only on open tags, and the
  # tags nest. Returns each tag's attribute names.
  def sections(content, declared)
    tokens = content.scan(/<[^>]*>/)
    assert_equal content.count("<"), tokens.size, "every < starts a whole tag"
    found = Hash.new { |hash, tag| hash[tag] = [] }
    open = []
    tokens.each do |token|
      match = TOKEN.match(token)
      assert match, "#{token} isn't a well-formed tag"
      closing, tag, attributes = match.captures
      assert declared.key?(tag), "<#{tag}> isn't a listed section"
      if closing
        assert_empty attributes, "#{token} closes with attributes"
        assert_equal tag, open.pop, "#{token} closes the open tag"
      else
        open << tag
        names = attributes.scan(/ ([a-z_]+)="[^"<>]*"/).flatten
        assert_equal names.uniq, names, "#{token} repeats an attribute"
        found[tag] |= names
      end
    end
    assert_empty open, "every tag closes"
    found
  end

  def content(request) = request[:messages].sole[:content]

  # A run output too long for the helper's input ceiling, so its start is
  # trimmed.
  def long_output
    (1..4_000).map { |line| "line #{line} of the run output, value #{line * 7}" }.join("\n") + "\nNameError: name 'total' is not defined"
  end

  # A turn with every section: lessons with goals, Stuck? boxes, history,
  # and code in two files with a run. Its texts hold no tags of their own.
  def full_request(output: "NameError: name 'total' is not defined")
    authored = {
      title: "Sum a list", visible_text: "Add up the items into total.", protected_text: [ "Stuck? Start total at zero." ],
      solution: "total = sum(items)", lesson_title: "Loops", lesson_goals: [ "Use a for loop" ], course_name: "Synthetic Python Lab",
      course_lessons: [ { "title" => "Loops", "goals" => [ "Use a for loop" ] }, { "title" => "Lists", "goals" => [ "Index a list" ] } ]
    }
    card = {
      "source" => "handoff",
      "files" => [ { "path" => "main.py", "content" => "print(total)" }, { "path" => "helpers.py", "content" => "items = []" } ],
      "run" => { "at" => "2026-12-07T10:00:00Z", "status" => "error", "output" => output }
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
