require "test_helper"
require_relative "../support/study_helper_scripted_client"
require "minitest/mock"

# The first hint turn through the helper API: the disclosure, one send and
# its checked reply saved in a thread, the payload screen, provider failures,
# the serve recheck, and what stays out of logs. The provider is scripted at
# the transport boundary (StudyHelperScriptedClient); nothing is sent.
class StudyHelperFirstTurnTest < ActionDispatch::IntegrationTest
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS ANTHROPIC_API_KEY].freeze
  REPLY = "What does `total` hold before the loop starts? Print it and check.".freeze
  RAW_REPLY = "Check\u200B what `total` holds first &amp; then compare.".freeze
  PRIVATE_KEY = "-----BEGIN RSA PRIVATE KEY-----\nMIIEowIBAAKCAQEA1234".freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    @original_factory = StudyHelper::TurnService.client_factory
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @school = School.create!(slug: "sh-turn-#{SecureRandom.hex(3)}", name: "Turn School", time_zone: "America/Chicago")
    ENV["ACTIVE_SCHOOL_SLUGS"] = @school.slug

    @curriculum = Curriculum.create!(name: "Synthetic Python Lab", school_id: @school.id)
    @module = CurriculumModule.create!(curriculum: @curriculum, name: "Week one", position: 0, day_offset: 0, schedule_days: "daily")
    @lesson = Lesson.create!(curriculum_module: @module, title: "Loops", position: 0, release_day: 0)
    @block = @lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Sum a list", study_helper_setting: :hints_on,
      body: "Add up `items` into `total`.\n\n<details><summary>Stuck? One way to write it</summary>Start total at zero, then add each item.</details>",
      solution: "def total_of(items):\n    total = 0\n    for item in items:\n        total = total + item\n    return total")
    @cohort = Cohort.create!(name: "Helper Cohort", curriculum: @curriculum, school_id: @school.id, start_date: Date.current - 7, status: :active)

    @learner = User.create!(clerk_id: "shturn_#{SecureRandom.hex(3)}", email: "ana-#{SecureRandom.hex(3)}@example.test", role: :student,
      first_name: "Ana", last_name: "Cruz")
    @membership = @school.school_memberships.create!(user: @learner, role: :student, state: :active)
    @enrollment = Enrollment.create!(user: @learner, cohort: @cohort, status: :active, joined_at: 2.days.ago)
    ModuleAssignment.create!(enrollment: @enrollment, curriculum_module: @module, unlocked: true)
    @owner = User.create!(clerk_id: "shturn_owner_#{SecureRandom.hex(3)}", email: "owner-#{SecureRandom.hex(3)}@example.test", role: :admin)

    open_helper!
    StudyHelperReadiness.set!(school_id: @school.id, user_id: @learner.id, status: "adult", family_notified_on: nil, actor: @owner)
    AiFeatureBudget.create!(school: @school, feature_key: "study_helper", monthly_limit_microdollars: 10_000_000)
    script(REPLY)
  end

  teardown do
    StudyHelper::TurnService.client_factory = @original_factory
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "the panel shows the disclosure until the learner accepts it, and a send before that is refused" do
    panel = get_panel
    assert panel.fetch("available")
    disclosure = panel.fetch("disclosure")
    refute disclosure.fetch("acknowledged")
    assert_equal StudyHelper::Disclosure::VERSION, disclosure.fetch("version")
    assert_includes disclosure.fetch("text"), "It can make mistakes, so check its hints against the lesson."
    assert_includes disclosure.fetch("text"), "Each time you send a message, Hafa Class sends Anthropic:"
    assert_nil panel.fetch("thread")

    send_turn("Why is my total wrong?", expect: :conflict)
    assert_equal "disclosure_required", response.parsed_body.fetch("code")
    assert_equal 0, StudyHelperTurn.count
    assert_empty @client.requests

    accept_disclosure!
    assert get_panel.dig("disclosure", "acknowledged")
    accept_disclosure!
    assert_equal 1, StudyHelperDisclosureAck.where(user: @learner).count, "accepting twice keeps one record"

    as_learner { post "/api/v1/study_helper/disclosure_acks", params: { version: "2020-01-01" }, headers: @headers, as: :json }
    assert_response :conflict
    assert_equal "disclosure_changed", response.parsed_body.fetch("code")
  end

  test "a send gets the whole checked reply, saved in a thread with both messages and the full version set" do
    accept_disclosure!
    body = send_turn("My total comes out as None. Why?")

    assert_equal "completed", body.dig("turn", "status")
    messages = body.dig("thread", "messages")
    assert_equal [ %w[student student], %w[assistant reply] ], messages.map { |message| message.values_at("role", "kind") }
    assert_equal [ "My total comes out as None. Why?", REPLY ], messages.map { |message| message["body"] }

    thread = StudyHelperThread.sole
    assert_equal [ @school.id, @cohort.id, @learner.id, @curriculum.id, @block.id, true, 0, 2 ],
      thread.slice(:school_id, :cohort_id, :user_id, :curriculum_id, :content_block_id, :learner_visible, :ladder_step, :message_count).values
    thread.messages.each do |message|
      assert_equal StudyHelper::VersionSet.current, message.slice(*StudyHelper::VersionSet::KEYS)
      assert_equal "student", message.visibility
      assert_in_delta 90.days.from_now, message.content_expires_at, 5
    end
    reply = thread.messages.last
    assert_equal({ "allowed" => true, "version" => StudyHelper::ReplyCheck::VERSION, "reasons" => [],
      "flags" => { "worrying" => false, "answer_request" => false } }, reply.check_outcome)

    turn = StudyHelperTurn.sole
    assert_equal [ "completed", thread.id ], [ turn.status, turn.thread_id ]
    assert_equal StudyHelper::BlockSnapshot.read(@block, learner: learner_subject).digest, turn.block_fingerprint, "the turn keeps its snapshot's digest"
    refute_equal StudyHelper::BlockFingerprint.for(@block), turn.block_fingerprint
    assert_equal turn.id, reply.turn_id
    claims = StudyHelper::TurnEnvelope.claims_for(turn.envelope_id)
    assert_equal %w[settled released_unsent], claims.map(&:status), "one call settled; the unused corrective allocation is released"

    assert_equal 1, @client.requests.size
    sent = @client.requests.sole[:messages].sole[:content]
    exercise = sent[%r{<exercise .*?</exercise>}m]
    assert_includes exercise, "Add up `items` into `total`."
    assert_includes sent, "My total comes out as None. Why?"
    refute_includes exercise, "Start total at zero", "a Stuck? box is never sent as visible text"
    assert_includes sent[%r{<protected>.*?</protected>}m], "total = total + item", "the staff solution is sent only as protected material"
    refute_includes sent, @learner.email

    # The learner reads it back from the panel (owner read).
    assert_equal messages, get_panel.dig("thread", "messages")
  end

  test "a later message in the same thread is added to it" do
    accept_disclosure!
    first = send_turn("Where do I start?")
    second = send_turn("And then?", thread_id: first.dig("thread", "id"))

    assert_equal first.dig("thread", "id"), second.dig("thread", "id")
    assert_equal 4, second.dig("thread", "messages").size
    assert_equal 4, StudyHelperThread.sole.message_count
  end

  test "the screen redacts what it can and stores only the reason and position" do
    accept_disclosure!
    message = "I'm Ana Cruz, email me at #{@learner.email}. See https://example.com/help for my code."
    body = send_turn(message)

    assert_equal "completed", body.dig("turn", "status")
    sent = @client.requests.sole[:messages].sole[:content]
    [ "Ana Cruz", @learner.email, "https://example.com/help" ].each { |found| refute_includes sent, found }
    student = StudyHelperMessage.find_by!(kind: "student")
    assert_equal sent[/<student_message>\n(.*)\n<\/student_message>/m, 1], student.body, "the message is kept as it was sent"
    assert_equal %w[email full_name url], student.redactions.map { |entry| entry["category"] }.sort
    student.redactions.each do |entry|
      assert_equal %w[category end start], entry.keys.sort
      assert_operator entry["end"], :>, entry["start"]
    end
  end

  test "a screen block on student input makes no provider call, isn't counted, and names what it found without quoting it" do
    accept_disclosure!
    body = send_turn("Here is my key:\n#{PRIVATE_KEY}")

    assert_equal "screen_blocked", body.dig("turn", "status")
    assert_equal [ "a private key or secret" ], body.fetch("screen_found")
    refute_includes response.body, "BEGIN RSA"
    assert_nil body.fetch("thread")
    assert_empty @client.requests
    assert_equal 0, AiDispatchClaim.count, "no spend was reserved"
    assert_equal 0, StudyHelperMessage.count
    assert_equal [ "screen_blocked", "unredactable_secret_structure" ], StudyHelperTurn.sole.slice(:status, :error_code).values
  end

  test "the screen redacts the learner's handle and verified GitHub login" do
    @learner.update!(handle: "ana_codes")
    @learner.update_columns(github_username: "ana-gh", github_user_id: 4242, github_verified_login: "AnaVerified", github_verified_at: Time.current)
    accept_disclosure!
    body = send_turn("I'm @ana_codes here and AnaVerified on GitHub, ana-gh too. Why is my total wrong?")

    assert_equal "completed", body.dig("turn", "status")
    sent = @client.requests.sole[:messages].sole[:content]
    %w[ana_codes AnaVerified ana-gh].each { |found| refute_includes sent, found }
    assert_equal %w[handle handle handle], StudyHelperMessage.find_by!(kind: "student").redactions.map { |entry| entry["category"] }
  end

  test "a resent screen-blocked request names the same kinds, and a block with two reasons names both" do
    accept_disclosure!
    request_id = SecureRandom.uuid
    first = send_turn("Here is my key:\x01\n#{PRIVATE_KEY}", client_request_id: request_id)
    again = send_turn("Here is my key:\x01\n#{PRIVATE_KEY}", client_request_id: request_id)

    expected = [ "hidden control characters", "a private key or secret" ]
    assert_equal expected, first.fetch("screen_found")
    assert_equal expected, again.fetch("screen_found")
    assert_equal "screen_blocked", again.dig("turn", "status")
    refute_includes response.body, "BEGIN RSA"
    assert_equal 1, StudyHelperTurn.count
    assert_empty @client.requests
  end

  test "a reply that arrives after a later send expired the turn is kept for staff and never shown" do
    accept_disclosure!
    blocked = "Write this:\n```python\ndef total_of(items):\n    total = 0\n    for item in items:\n        total = total + item\n    return total\n```"
    [ [ REPLY, "discarded_late", nil ], [ blocked, "blocked", "reply_blocked" ] ].each do |reply, kind, error_code|
      script(lambda do |_args|
        expire_in_flight_turn_by_a_later_send!
        reply
      end)
      body = send_turn("Why is my total wrong?")

      turn = StudyHelperTurn.find_by!(client_request_id: body.dig("turn", "client_request_id"))
      assert_equal [ "discarded_late", error_code ], [ turn.status, turn.error_code ]
      assert_equal "discarded_late", body.dig("turn", "status")
      assert_nil body.fetch("thread")
      assert_equal [ %w[student staff_only], [ kind, "staff_only" ] ], turn.messages.order(:id).map { |message| message.values_at(:kind, :visibility) }
      refute turn.thread.learner_visible
    end
    assert_nil get_panel.fetch("thread"), "the learner never sees a staff-only thread"
  end

  test "nothing from the first collapsed box on reaches the provider as visible text, however the box is written" do
    accept_disclosure!
    {
      "nested" => "<details><summary>Stuck?</summary>Outer.<details><summary>More</summary>SECRET_NESTED</details>SECRET_AFTER</details>",
      "unclosed" => "<details><summary>Stuck? One way</summary>SECRET_UNCLOSED and the rest of the page",
      "formatted summary" => "<details><summary><strong>Stuck?</strong> One way</summary>SECRET_STRONG</details>",
      "entity before the summary text" => "<details><summary>&nbsp;Stuck? One way</summary>SECRET_NBSP</details>",
      "inside a quote" => "> <details><summary>Stuck?</summary>\n> SECRET_QUOTE\n> </details>"
    }.each do |form, box|
      @block.update!(body: "Add up `items` into `total`.\n\n#{box}\n\nThen print SECRET_TAIL.")
      pass_block_check!
      calls_before = @client.requests.size
      body = send_turn("Hint please (#{form})")

      assert_equal "completed", body.dig("turn", "status"), form
      assert_equal calls_before + 1, @client.requests.size, "#{form}: exactly one provider call of its own"
      sent = @client.requests.last[:messages].sole[:content]
      outside = sent.sub(%r{<protected>.*?</protected>}m, "")
      assert_includes outside, "Add up `items` into `total`.", form
      assert_no_match(/SECRET|<details|Stuck\?/i, outside, "#{form}: no box text, and nothing after a box, is sent outside the protected section")
      assert_includes sent[%r{<stuck_boxes>.*?</stuck_boxes>}m], "SECRET", "#{form}: it is the protected text"
    end
  end

  test "a block edited between the request and the provider call ends the turn before any call" do
    accept_disclosure!
    edited = false
    edit = lambda do
      edit_protected_text! unless edited
      edited = true
    end
    @client.define_singleton_method(:preflight_check) do |**args|
      edit.call
      super(**args)
    end
    body = send_turn("Why is my total wrong?")

    assert_equal "unavailable", body.dig("turn", "status")
    assert_equal "block_changed", StudyHelperTurn.sole.error_code
    assert_empty @client.requests
    assert_equal 0, StudyHelperMessage.count
    assert_equal %w[released_unsent released_unsent], StudyHelper::TurnEnvelope.claims_for(StudyHelperTurn.sole.envelope_id).map(&:status)
  end

  test "a block edited while the provider answers suppresses the reply and keeps it for staff" do
    accept_disclosure!
    script(lambda do |_args|
      edit_protected_text!
      REPLY
    end)
    body = send_turn("Why is my total wrong?")

    assert_equal "unavailable", body.dig("turn", "status")
    assert_nil body.fetch("thread")
    assert_equal "block_changed", StudyHelperTurn.sole.error_code
    assert_equal [ %w[student staff_only], %w[suppressed staff_only] ], StudyHelperMessage.order(:id).map { |message| message.values_at(:kind, :visibility) }
  end

  test "a commit whose lock wait crosses the deadline keeps the reply for staff only" do
    accept_disclosure!
    original = ContentBlock.method(:lock_for_learner_write!)
    waited = false
    wait_past_deadline = lambda do |id, **options|
      unless waited
        travel_to(StudyHelperTurn.find_by!(status: "in_progress").deadline_at + 1.second)
        waited = true
      end
      original.call(id, **options)
    end
    body = ContentBlock.stub(:lock_for_learner_write!, wait_past_deadline) { send_turn("Why is my total wrong?") }

    assert_equal "discarded_late", body.dig("turn", "status")
    assert_nil body.fetch("thread")
    assert_equal [ %w[student staff_only], %w[discarded_late staff_only] ], StudyHelperMessage.order(:id).map { |message| message.values_at(:kind, :visibility) }
  ensure
    travel_back
  end

  # Edits that BlockFingerprint ignores (everything before the first box) but
  # the payload and the reply check read.
  VISIBLE_EDITS = {
    "visible instructions" => ->(block) { block.update!(body: block.body.sub("Add up", "Multiply")) },
    "title" => ->(block) { block.update!(title: "Sum a list, again") },
    "starter code" => ->(block) { block.update!(submission_config: { "runner" => { "starter_code" => "def total_of(items):\n    pass" } }) }
  }.freeze

  test "an edit to the visible text, title or starter code between the request and the provider call ends the turn before any call" do
    accept_disclosure!
    VISIBLE_EDITS.each do |field, edit|
      @client.requests.clear
      edited = false
      hook = lambda do
        edit.call(@block.reload) unless edited
        edited = true
      end
      @client.define_singleton_method(:preflight_check) do |**args|
        hook.call
        super(**args)
      end
      body = send_turn("Why is my total wrong? (#{field})")

      assert_equal "unavailable", body.dig("turn", "status"), field
      assert_equal "block_changed", StudyHelperTurn.order(:id).last.error_code, field
      assert_empty @client.requests, field
      @client.singleton_class.send(:remove_method, :preflight_check)
      @block.reload.update!(body: "Add up `items` into `total`.\n\n<details><summary>Stuck? One way to write it</summary>Start total at zero, then add each item.</details>",
        title: "Sum a list", submission_config: {})
    end
    assert_equal 0, StudyHelperMessage.count
  end

  test "an edit to the visible text, title or starter code while the provider answers suppresses the reply and keeps it for staff" do
    accept_disclosure!
    VISIBLE_EDITS.each do |field, edit|
      script(lambda do |_args|
        edit.call(@block.reload)
        REPLY
      end)
      body = send_turn("Why is my total wrong? (#{field})")

      turn = StudyHelperTurn.order(:id).last
      assert_equal [ "unavailable", "block_changed" ], [ turn.status, turn.error_code ], field
      assert_equal "unavailable", body.dig("turn", "status"), field
      assert_nil body.fetch("thread"), field
      assert_equal [ %w[student staff_only], %w[suppressed staff_only] ], turn.messages.order(:id).map { |message| message.values_at(:kind, :visibility) }, field
      assert_equal 1, @client.requests.size, "#{field}: the one call was made before the edit"
      @client.requests.clear
      @block.reload.update!(body: "Add up `items` into `total`.\n\n<details><summary>Stuck? One way to write it</summary>Start total at zero, then add each item.</details>",
        title: "Sum a list", submission_config: {})
    end
  end

  test "a block edited and checked again after the serve lock's first read still suppresses the reply" do
    accept_disclosure!
    original = StudyHelper::Availability.method(:require!)
    edited = false
    edit_then_check = lambda do |**args|
      if args[:point] == :serve && !edited
        edited = true
        edit_protected_text!
      end
      original.call(**args)
    end
    body = StudyHelper::Availability.stub(:require!, edit_then_check) { send_turn("Why is my total wrong?") }

    assert_equal "unavailable", body.dig("turn", "status")
    assert_nil body.fetch("thread")
    assert_equal "block_changed", StudyHelperTurn.sole.error_code
    assert_equal [ %w[student staff_only], %w[suppressed staff_only] ], StudyHelperMessage.order(:id).map { |message| message.values_at(:kind, :visibility) }
  end

  test "the serve commit holds the block FOR SHARE, which conflicts with a block edit, before it checks availability" do
    accept_disclosure!
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      statements << payload[:sql] if payload[:sql].match?(/\A\s*(SELECT|UPDATE)/) && payload[:sql].include?("content_blocks")
    end
    original = StudyHelper::Availability.method(:require!)
    locked_before_check = nil
    check = lambda do |**args|
      locked_before_check = statements.any? { |sql| sql.include?("FOR SHARE") } if args[:point] == :serve
      original.call(**args)
    end
    body = StudyHelper::Availability.stub(:require!, check) { send_turn("Why is my total wrong?") }
    ActiveSupport::Notifications.unsubscribe(subscriber)

    assert_equal "completed", body.dig("turn", "status")
    assert locked_before_check, "the block is locked FOR SHARE before the serve check"
  end

  test "a commit whose serve checks and thread lock cross the deadline keeps the reply for staff only" do
    accept_disclosure!
    original = StudyHelper::TurnRecorder.method(:lock_or_create_thread!)
    crossed = false
    slow_thread_lock = lambda do |*args, **options|
      unless crossed
        travel_to(StudyHelperTurn.find_by!(status: "in_progress").deadline_at + 1.second)
        crossed = true
      end
      original.call(*args, **options)
    end
    body = StudyHelper::TurnRecorder.stub(:lock_or_create_thread!, slow_thread_lock) { send_turn("Why is my total wrong?") }

    assert_equal "discarded_late", body.dig("turn", "status")
    assert_nil body.fetch("thread")
    assert_equal [ %w[student staff_only], %w[discarded_late staff_only] ], StudyHelperMessage.order(:id).map { |message| message.values_at(:kind, :visibility) }
    assert_equal 0, StudyHelperMessage.learner_visible.count
    refute StudyHelperThread.sole.learner_visible
  ensure
    travel_back
  end

  test "a block deleted while the provider answers ends the turn as unavailable instead of a 404" do
    accept_disclosure!
    script(lambda do |_args|
      @block.reload.destroy!
      REPLY
    end)
    body = send_turn("Why is my total wrong?")

    assert_equal "unavailable", body.dig("turn", "status")
    assert_nil body.fetch("thread")
    turn = StudyHelperTurn.sole
    assert_equal [ "unavailable", "block_not_in_course" ], [ turn.status, turn.error_code ]
    assert_equal 0, StudyHelperMessage.count
    assert_equal %w[settled released_unsent], StudyHelper::TurnEnvelope.claims_for(turn.envelope_id).map(&:status)
  end

  test "a failed claim release at admission can't stop the admitted turn, and the log holds only identifiers" do
    accept_disclosure!
    stuck = StudyHelperTurn.create!(
      envelope_id: SecureRandom.uuid, school: @school, user: @learner, cohort: @cohort, client_request_id: "stuck-#{SecureRandom.hex(3)}",
      request_digest: "a" * 64, block_fingerprint: "b" * 64, status: "in_progress", deadline_at: 1.minute.ago,
      metadata_expires_at: 1.year.from_now
    )
    original = StudyHelper::TurnEnvelope.method(:release_reserved_claims!)
    failing = lambda do |envelope_id, **options|
      raise ActiveRecord::LockWaitTimeout, "secret-message-text" if envelope_id == stuck.envelope_id

      original.call(envelope_id, **options)
    end
    output = capture_logs do
      StudyHelper::TurnEnvelope.stub(:release_reserved_claims!, failing) do
        body = send_turn("Why is my total wrong?")
        assert_equal "completed", body.dig("turn", "status")
      end
    end

    assert_equal "interrupted", stuck.reload.status
    assert_includes output, "study_helper.release_expired_claims_failed envelope_id=#{stuck.envelope_id} error=ActiveRecord::LockWaitTimeout"
    refute_includes output, "secret-message-text"
    assert_equal 1, @client.requests.size
  end

  test "a screen redacts the learner's linked Clerk subjects as well as the legacy one" do
    subject = "user_prod_#{SecureRandom.hex(6)}"
    ClerkIdentity.create!(user: @learner, clerk_user_id: subject, issuer: "https://clerk.production.invalid")
    accept_disclosure!
    body = send_turn("My id is #{subject} and #{@learner.clerk_id}. Why is my total wrong?")

    assert_equal "completed", body.dig("turn", "status")
    sent = @client.requests.sole[:messages].sole[:content]
    refute_includes sent, subject
    refute_includes sent, @learner.clerk_id
    assert_equal 2, StudyHelperMessage.find_by!(kind: "student").redactions.size
  end

  test "a cohort copy of the curriculum between dispatch and serve doesn't suppress the reply" do
    accept_disclosure!
    @owner.update!(role: :admin)
    @school.school_memberships.create!(user: @owner, role: :admin, state: :active)
    original_block_id = @block.id
    Cohort.create!(name: "Other Cohort", curriculum: @curriculum, school_id: @school.id, start_date: Date.current - 7, status: :active)
    script(lambda do |_args|
      owner_context = SchoolContext.from_membership(@school.school_memberships.find_by!(user: @owner))
      CurriculumCopyForCohort.new(cohort: @cohort, user: @owner, source_curriculum_id: @curriculum.id, context: owner_context).copy!
      REPLY
    end)
    body = send_turn("Why is my total wrong?")

    copied = ContentBlock.where(curriculum_id: @cohort.reload.curriculum_id).sole
    assert_not_equal original_block_id, copied.id, "the cohort now reads a copied block"
    assert_equal StudyHelper::BlockSnapshot.read(@block, learner: learner_subject).digest, StudyHelper::BlockSnapshot.read(copied, learner: learner_subject).digest,
      "with the same content digest"
    assert_equal "completed", body.dig("turn", "status"), StudyHelperTurn.sole.error_code
    assert_equal [ REPLY ], body.dig("thread", "messages").map { |message| message["body"] }.last(1)
    assert_equal copied.id, StudyHelperThread.sole.content_block_id
  end

  test "an operator purge during the provider call deletes the turn and nothing is saved from the reply" do
    accept_disclosure!
    script(lambda do |_args|
      StudyHelper::Purger.purge_user_content(school_id: @school.id, user_id: @learner.id)
      REPLY
    end)
    staff_only_writes = 0
    count_write = ->(**) { staff_only_writes += 1 }
    StudyHelper::TurnRecorder.stub(:record_staff_only!, count_write) { send_turn("Why is my total wrong?", expect: :forbidden) }

    assert_equal "unavailable", response.parsed_body.fetch("code")
    assert_equal [ 0, 0, 0 ], [ StudyHelperTurn.count, StudyHelperThread.count, StudyHelperMessage.count ]
    assert_equal 0, staff_only_writes, "a purged turn has nowhere to keep the reply, so none is queued for staff"
  end

  test "a purge between admission and the turn read answers unavailable, for a new send and for a resend, never a bare 404" do
    accept_disclosure!
    request_id = SecureRandom.uuid
    send_turn("Why is my total wrong?", client_request_id: request_id)

    # A stuck turn makes admission release its claims after the admission
    # commit; the purge lands right there, before the turn is read back.
    purge_after_admission = lambda do |_envelope_id, **|
      StudyHelper::Purger.purge_user_content(school_id: @school.id, user_id: @learner.id)
      StudyHelperDisclosureAck.acknowledge!(school_id: @school.id, user_id: @learner.id)
      []
    end
    [ request_id, SecureRandom.uuid ].each do |id|
      stuck_turn!(deadline_at: 1.minute.ago)
      StudyHelper::TurnEnvelope.stub(:release_reserved_claims!, purge_after_admission) do
        send_turn("Why is my total wrong?", client_request_id: id, expect: :forbidden)
      end
      assert_equal "unavailable", response.parsed_body.fetch("code"), id
    end
    assert_equal 1, @client.requests.size
  end

  test "a failed claim release after the reply is saved still answers with the reply, and the log holds only identifiers" do
    accept_disclosure!
    failing = ->(_envelope_id, **) { raise ActiveRecord::LockWaitTimeout, "secret-message-text" }
    body = nil
    output = capture_logs do
      StudyHelper::TurnEnvelope.stub(:release_reserved_claims!, failing) { body = send_turn("Why is my total wrong?") }
    end

    turn = StudyHelperTurn.sole
    assert_equal [ "completed", "completed" ], [ body.dig("turn", "status"), turn.status ]
    assert_equal REPLY, body.dig("thread", "messages").last["body"]
    assert_includes output, "study_helper.release_claims_failed envelope_id=#{turn.envelope_id} error=ActiveRecord::LockWaitTimeout"
    refute_includes output, "secret-message-text"
    assert_equal %w[settled reserved], StudyHelper::TurnEnvelope.claims_for(turn.envelope_id).map(&:status),
      "the unused allocation waits for the ledger's stale sweep"
  end

  test "an operator purge after a completed send deletes its turn, thread, messages and acknowledgement" do
    accept_disclosure!
    send_turn("Why is my total wrong?")
    assert_equal [ 1, 1, 2 ], [ StudyHelperTurn.count, StudyHelperThread.count, StudyHelperMessage.count ]

    StudyHelper::Purger.purge_user_content(school_id: @school.id, user_id: @learner.id)

    assert_equal [ 0, 0, 0, 0 ], [ StudyHelperTurn.count, StudyHelperThread.count, StudyHelperMessage.count, StudyHelperDisclosureAck.count ]
  end

  test "a send paused after its disclosure check is refused when a purge deleted the acknowledgement, even if a new one exists" do
    accept_disclosure!
    original = StudyHelperDisclosureAck.method(:acknowledgement_id)
    purge_while_paused = lambda do |**args|
      found = original.call(**args)
      StudyHelper::Purger.purge_user_content(school_id: @school.id, user_id: @learner.id)
      StudyHelperDisclosureAck.acknowledge!(school_id: @school.id, user_id: @learner.id)
      found
    end
    StudyHelperDisclosureAck.stub(:acknowledgement_id, purge_while_paused) { send_turn("Why is my total wrong?", expect: :conflict) }

    assert_equal "disclosure_required", response.parsed_body.fetch("code")
    assert_equal [ 0, 0, 0, 0 ], [ StudyHelperTurn.count, StudyHelperThread.count, StudyHelperMessage.count, AiDispatchClaim.count ]
    assert_empty @client.requests
    assert_equal 1, StudyHelperDisclosureAck.count, "only the acknowledgement made after the purge remains"
  end

  test "admission locks the school row FOR SHARE before inserting the turn, ahead of the recorder's cohort, block and turn locks" do
    accept_disclosure!
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      sql = payload[:sql]
      statements << :school_lock if sql.include?('FROM "schools"') && sql.include?("FOR SHARE")
      statements << :turn_insert if sql.start_with?('INSERT INTO "study_helper_turns"')
      statements << :cohort_lock if sql.include?('FROM "cohorts"') && sql.include?("FOR SHARE")
    end
    send_turn("Why is my total wrong?")
    ActiveSupport::Notifications.unsubscribe(subscriber)

    assert_equal :school_lock, statements.first
    assert_operator statements.index(:school_lock), :<, statements.index(:turn_insert)
    assert_operator statements.index(:turn_insert), :<, statements.index(:cohort_lock), "the recorder's cohort lock comes after admission"
  end

  test "a provider timeout shows no reply, keeps the money held, and the lesson still loads" do
    accept_disclosure!
    script(->(args) { StudyHelperScriptedClient.timeout(args) })
    body = send_turn("Why is my total wrong?")

    assert_equal "provider_failed", body.dig("turn", "status")
    assert_nil body.fetch("thread")
    assert_equal 0, StudyHelperMessage.count, "a failed call before any reply stores no messages"
    assert_equal %w[ambiguous_hold released_unsent], StudyHelper::TurnEnvelope.claims_for(StudyHelperTurn.sole.envelope_id).map(&:status)

    as_learner { get "/api/v1/lessons/#{@lesson.id}", params: { cohort_id: @cohort.id }, headers: @headers }
    assert_response :success
    assert_equal "available", response.parsed_body.fetch("lesson").fetch("content_blocks").find { |block| block["id"] == @block.id }["study_helper_panel"]
  end

  test "a provider error the provider didn't bill releases the spend, and the learner can send again" do
    accept_disclosure!
    script(->(args) { StudyHelperScriptedClient.provider_error(429, args) })
    assert_equal "provider_failed", send_turn("Why?").dig("turn", "status")
    assert_equal %w[released_unsent released_unsent], AiDispatchClaim.order(:allocation_index).pluck(:status)

    script(REPLY)
    assert_equal "completed", send_turn("Why, again?").dig("turn", "status")
  end

  test "a reply the check blocks is never shown and is kept for staff only, and the learner gets the fallback when the retry is blocked too" do
    accept_disclosure!
    script("Write this:\n```python\ndef total_of(items):\n    total = 0\n    for item in items:\n        total = total + item\n    return total\n```")
    body = send_turn("Just give me the answer")

    assert_equal "completed", body.dig("turn", "status")
    assert_equal [ %w[student student], %w[assistant fallback] ], body.dig("thread", "messages").map { |message| message.values_at("role", "kind") }
    assert_equal StudyHelper::Fallback.text(0), body.dig("thread", "messages").last.fetch("body")
    refute_includes response.body, "total = total + item"
    thread = StudyHelperThread.sole
    assert thread.learner_visible
    assert_equal [ %w[student student], %w[blocked staff_only], %w[blocked staff_only], %w[fallback student] ],
      thread.messages.order(:id).map { |message| message.values_at(:kind, :visibility) }
    refute thread.messages.find_by!(kind: "blocked").check_outcome.fetch("allowed")
    assert_equal 2, @client.requests.size, "one corrective call, no more"
    assert_nil StudyHelperTurn.sole.error_code
    panel = get_panel
    assert_equal body.dig("thread", "messages"), panel.dig("thread", "messages"), "the panel reads back only what the learner saw"
    refute_includes panel.to_json, "total = total + item"
  end

  test "a reply missing its structure is a failed turn: never shown, not counted, kept for staff as it came" do
    accept_disclosure!
    [
      REPLY,
      { reply: REPLY, worrying: false }.to_json,
      { reply: REPLY, worrying: "false", answer_request: false }.to_json,
      { reply: " ", worrying: false, answer_request: false }.to_json,
      "Here you go: #{{ reply: REPLY, worrying: false, answer_request: false }.to_json}"
    ].each_with_index do |raw, index|
      script(StudyHelperScriptedClient.raw(raw))
      body = send_turn("Why is my total wrong? (#{index})")

      turn = StudyHelperTurn.order(:id).last
      assert_equal [ "provider_failed", "malformed_reply" ], [ body.dig("turn", "status"), turn.error_code ], raw
      assert_nil body.fetch("thread"), raw
      refute_includes response.body, REPLY, "nothing of the reply reaches the learner"
      kept = StudyHelperMessage.where(turn_id: turn.id).order(:id)
      assert_equal [ %w[student staff_only], %w[malformed staff_only] ], kept.map { |message| message.values_at(:kind, :visibility) }, raw
      assert_equal raw, kept.last.body, "staff see the reply as it came"
      assert_nil kept.last.reply_flags
      assert_equal 1, @client.requests.size, "no corrective call"
      assert_equal %w[settled released_unsent], StudyHelper::TurnEnvelope.claims_for(turn.envelope_id).map(&:status),
        "the billed call stays settled and the second allocation is released"
    end
    assert_equal 0, StudyHelperThread.learner_visible.count
    assert_nil get_panel.fetch("thread"), "the ladder didn't move: there is no conversation for the learner"
  end

  test "each reply's worrying and answer-request flags are stored with it, counted on the thread, and never sent to the learner" do
    accept_disclosure!
    script(StudyHelperScriptedClient.structured(REPLY, answer_request: true))
    body = send_turn("Just give me the code for the total")
    assert_equal "completed", body.dig("turn", "status")
    assert_equal REPLY, body.dig("thread", "messages").last.fetch("body"), "the learner sees the reply text, not the structure"
    %w[worrying answer_request flags check_outcome].each { |key| refute_includes response.body, key }

    thread = StudyHelperThread.sole
    reply = thread.messages.last
    assert_equal({ "worrying" => false, "answer_request" => true }, reply.reply_flags)
    assert reply.answer_request?
    refute reply.worrying?
    assert_equal 1, thread.answer_request_count

    script(StudyHelperScriptedClient.structured(REPLY))
    send_turn("Ok, what should I look at?", thread_id: thread.id)
    assert_equal 1, thread.reload.answer_request_count
    refute thread.messages.last.answer_request?

    script(StudyHelperScriptedClient.structured(REPLY, worrying: true))
    body = send_turn("Is my loop right?", thread_id: thread.id)
    assert_equal "worrying", body.dig("turn", "status")
    assert_equal "worrying_fixed", body.dig("thread", "messages").last.fetch("kind"), "the learner sees the fixed text, not the reply"
    flagged = thread.messages.reload.find_by!(kind: "discarded_worrying")
    assert flagged.worrying?
    assert_equal "staff_only", flagged.visibility
    assert_nil thread.messages.find_by(role: "student").reply_flags
    assert_equal 1, StudyHelperFlag.where(kind: "worrying").count
  end

  test "a blocked reply keeps its flags for staff, and the student's ask counts once on the thread" do
    accept_disclosure!
    script(StudyHelperScriptedClient.structured("Write this:\n```python\nfor item in items:\n    total = total + item\n```", answer_request: true))
    assert_equal "completed", send_turn("Just give me the answer").dig("turn", "status")

    blocked = StudyHelperMessage.where(kind: "blocked")
    assert_equal 2, blocked.count
    assert blocked.all?(&:answer_request?)
    assert blocked.none? { |message| message.check_outcome.fetch("allowed") }
    assert_nil StudyHelperMessage.find_by!(kind: "fallback").reply_flags, "the fallback isn't a model reply"
    assert_equal 1, StudyHelperThread.sole.answer_request_count
  end

  test "a reply is shown as the reply check's canonical text, never the raw provider text" do
    accept_disclosure!
    script(RAW_REPLY)
    body = send_turn("Hint please")

    assert_equal "completed", body.dig("turn", "status"), StudyHelperTurn.last.error_code
    shown = body.dig("thread", "messages").last.fetch("body")
    assert_equal StudyHelper::ReplyCheck.call(reply: RAW_REPLY, step: 0, examples_left: 0,
      protected_blocks: []).display_text, shown
    refute_includes shown, "\u200B"
    refute_includes shown, "&amp;"
    assert_includes shown, "first & then"
  end

  test "when the helper closes while the provider answers, the reply is suppressed at serve and kept for staff" do
    accept_disclosure!
    script(lambda do |_args|
      StudyHelperReadiness.where(user_id: @learner.id).delete_all
      REPLY
    end)
    body = send_turn("Why is my total wrong?")

    assert_equal "unavailable", body.dig("turn", "status")
    assert_nil body.fetch("thread")
    assert_equal "not_ready", StudyHelperTurn.sole.error_code
    assert_equal [ %w[student staff_only], %w[suppressed staff_only] ], StudyHelperMessage.order(:id).map { |message| message.values_at(:kind, :visibility) }
  end

  test "a closed helper refuses the send before any turn, and observers and staff can't send" do
    accept_disclosure!
    StudyHelperReadiness.where(user_id: @learner.id).delete_all
    send_turn("Why?", expect: :forbidden)
    assert_equal "unavailable", response.parsed_body.fetch("code")
    refute get_panel.fetch("available")
    assert_equal 0, StudyHelperTurn.count

    instructor = User.create!(clerk_id: "shturn_staff_#{SecureRandom.hex(3)}", email: "staff-#{SecureRandom.hex(3)}@example.test", role: :instructor)
    @school.school_memberships.create!(user: instructor, role: :instructor, state: :active)
    as_user(instructor) { post "/api/v1/study_helper/turns", params: turn_params("Why?"), headers: @headers, as: :json }
    assert_response :forbidden
    assert_equal 0, StudyHelperTurn.count
    assert_empty @client.requests
  end

  test "a resent request returns the same turn without a second call, and a changed message under the same id is refused" do
    accept_disclosure!
    request_id = SecureRandom.uuid
    first = send_turn("Why is my total wrong?", client_request_id: request_id)
    again = send_turn("Why is my total wrong?", client_request_id: request_id)

    assert_equal first.dig("turn", "status"), again.dig("turn", "status")
    assert_equal 1, StudyHelperTurn.count
    assert_equal 1, @client.requests.size

    send_turn("Something else", client_request_id: request_id, expect: :conflict)
    assert_equal "turn_conflict", response.parsed_body.fetch("code")
  end

  test "a send whose connection dropped still saves its reply, and the learner reads the turn back by its id" do
    accept_disclosure!
    request_id = SecureRandom.uuid
    sent = send_turn("Why is my total wrong?", client_request_id: request_id)

    body = get_turn(request_id)
    assert_equal sent.merge("turn" => sent["turn"].except("deadline_ms")), body.merge("turn" => body["turn"].except("deadline_ms"))
    assert_equal [ request_id, "completed" ], body.fetch("turn").values_at("client_request_id", "status")
    assert_equal [ "Why is my total wrong?", REPLY ], body.dig("thread", "messages").map { |message| message["body"] }

    get_turn(SecureRandom.uuid, expect: :not_found)
    assert_equal "turn_not_found", response.parsed_body.fetch("code")
    assert_equal 1, @client.requests.size, "reading a turn back never sends anything"
  end

  test "a turn read back while it runs is in progress, and one stuck past its deadline reads as interrupted" do
    accept_disclosure!
    freeze_time
    stuck = stuck_turn!(deadline_at: 1.minute.from_now)
    assert_equal({ "turn" => { "client_request_id" => stuck.client_request_id, "status" => "in_progress",
      "deadline_at" => stuck.deadline_at.iso8601(3), "deadline_ms" => 60_000 }, "screen_found" => [], "thread" => nil, "fixed_text" => nil },
      get_turn(stuck.client_request_id).except("limits"))

    stuck.update!(deadline_at: 1.second.ago)
    assert_equal "interrupted", get_turn(stuck.client_request_id).dig("turn", "status")
    assert_equal "in_progress", stuck.reload.status, "reading back writes nothing"
  end

  test "a turn read as running that commits before its deadline never reads back as interrupted, even if serializing crosses the deadline" do
    accept_disclosure!
    freeze_time
    stuck = stuck_turn!(deadline_at: 1.second.from_now)
    find_by = StudyHelperTurn.method(:find_by)
    read_then_commit = lambda do |*args, **kwargs|
      read = find_by.call(*args, **kwargs)
      # The turn commits right after the read, before its deadline; then the
      # deadline passes before the response is built.
      StudyHelperTurn.where(id: stuck.id).update_all(status: "completed", completed_at: Time.current)
      travel 2.seconds
      read
    end

    body = StudyHelperTurn.stub(:find_by, read_then_commit) { get_turn(stuck.client_request_id) }
    assert_equal "in_progress", body.dig("turn", "status"), "the panel keeps polling and picks up the saved turn next"
    assert_equal "completed", get_turn(stuck.client_request_id).dig("turn", "status")
  end

  test "a send and its resend carry the turn's server deadline, which bounds the panel's recovery" do
    accept_disclosure!
    freeze_time
    request_id = SecureRandom.uuid
    stuck = stuck_turn!(deadline_at: 125.seconds.from_now, client_request_id: request_id, message: "Why is my total wrong?")

    turn = send_turn("Why is my total wrong?", client_request_id: request_id).fetch("turn")
    assert_equal [ "in_progress", stuck.deadline_at.iso8601(3), 125_000 ], turn.values_at("status", "deadline_at", "deadline_ms")
    travel 5.seconds
    assert_equal 120_000, get_turn(request_id).dig("turn", "deadline_ms")
    travel 2.minutes
    assert_equal 0, get_turn(request_id).dig("turn", "deadline_ms")
  end

  test "a resent turn read as running that commits before its deadline never answers interrupted, even if serializing crosses the deadline" do
    accept_disclosure!
    freeze_time
    request_id = SecureRandom.uuid
    stuck = stuck_turn!(deadline_at: 1.second.from_now, client_request_id: request_id, message: "Why is my total wrong?")
    call = StudyHelper::TurnService.method(:call)
    read_then_commit = lambda do |**kwargs|
      result = call.call(**kwargs)
      # The turn commits right after the resend read it, before its deadline;
      # then the deadline passes before the response is built.
      StudyHelperTurn.where(id: stuck.id).update_all(status: "completed", completed_at: Time.current)
      travel 2.seconds
      result
    end

    body = StudyHelper::TurnService.stub(:call, read_then_commit) { send_turn("Why is my total wrong?", client_request_id: request_id) }
    assert_equal "in_progress", body.dig("turn", "status"), "the panel keeps reading back and picks up the saved turn next"
    assert_equal "completed", get_turn(request_id).dig("turn", "status")
    assert_empty @client.requests, "the resend made no call"
  end

  test "a code-less turn saved before code was sent still matches its resend" do
    accept_disclosure!
    request_id = SecureRandom.uuid
    stuck = stuck_turn!(deadline_at: 1.minute.from_now, client_request_id: request_id, message: "Why is my total wrong?")

    body = send_turn("Why is my total wrong?", client_request_id: request_id)
    assert_equal [ request_id, "in_progress" ], body.fetch("turn").values_at("client_request_id", "status")
    assert_equal 1, StudyHelperTurn.where(client_request_id: request_id).count
    assert_equal "in_progress", stuck.reload.status
  end

  test "a screen-blocked turn reads back with what the screen found" do
    accept_disclosure!
    request_id = SecureRandom.uuid
    send_turn("my key #{PRIVATE_KEY}", client_request_id: request_id)
    body = get_turn(request_id)
    assert_equal "screen_blocked", body.dig("turn", "status")
    assert_equal [ "a private key or secret" ], body.fetch("screen_found")
  end

  test "only the learner reads their turn back: another learner, another school or staff can't" do
    accept_disclosure!
    request_id = SecureRandom.uuid
    send_turn("Why is my total wrong?", client_request_id: request_id)

    classmate = User.create!(clerk_id: "shturn_mate_#{SecureRandom.hex(3)}", email: "mate-#{SecureRandom.hex(3)}@example.test", role: :student)
    @school.school_memberships.create!(user: classmate, role: :student, state: :active)
    as_user(classmate) { get "/api/v1/study_helper/turns/#{request_id}", headers: @headers }
    assert_response :not_found

    other_school = School.create!(slug: "sh-turn-b-#{SecureRandom.hex(3)}", name: "Other Turn School", time_zone: "America/Chicago")
    other_school.school_memberships.create!(user: @learner, role: :student, state: :active)
    ENV["ACTIVE_SCHOOL_SLUGS"] = [ @school.slug, other_school.slug ].join(",")
    as_learner { get "/api/v1/study_helper/turns/#{request_id}", headers: @headers.merge("X-School-Slug" => other_school.slug) }
    assert_response :not_found

    @school.school_memberships.create!(user: @owner, role: :admin, state: :active)
    as_user(@owner) { get "/api/v1/study_helper/turns/#{request_id}", headers: @headers }
    assert_response :forbidden
  end

  test "a crashed request never locks the learner out: before its deadline a new message waits, after it the learner can send" do
    accept_disclosure!
    stuck = stuck_turn!(deadline_at: 1.minute.from_now)

    body = send_turn("Are you there?")
    assert_equal "another_in_flight", body.dig("turn", "status")
    assert_nil body.fetch("thread")
    assert_empty @client.requests, "one message at a time: the second makes no call"
    assert_equal "in_progress", stuck.reload.status

    stuck.update!(deadline_at: 1.second.ago)
    body = send_turn("Are you there now?")
    assert_equal "completed", body.dig("turn", "status")
    assert_equal "interrupted", stuck.reload.status
    assert_equal 1, @client.requests.size
  end

  test "two messages at once: the second is another_in_flight, with no call and no reservation" do
    accept_disclosure!
    second = nil
    script(lambda do |_args|
      second = StudyHelper::TurnService.call(
        user: @learner, context: SchoolContext.from_membership(@membership), cohort: @cohort, block: @block,
        client_request_id: SecureRandom.uuid, message: "And another thing?"
      )
      REPLY
    end)
    first = send_turn("Why is my total wrong?")

    assert_equal "completed", first.dig("turn", "status")
    assert_equal "another_in_flight", second.turn.status
    assert_empty StudyHelper::TurnEnvelope.claims_for(second.turn.envelope_id)
    assert_equal 1, @client.requests.size
  end

  test "a malformed thread id is refused instead of starting a new thread" do
    accept_disclosure!
    [ "abc", "0", "-3", "1.5", false, 0, -3, 1.5, "", [ 1 ] ].each do |thread_id|
      as_learner do
        post "/api/v1/study_helper/turns", params: turn_params("Why?").merge(thread_id: thread_id), headers: @headers, as: :json
      end
      assert_response :unprocessable_entity
      assert_equal "invalid_request", response.parsed_body.fetch("code")
    end
    assert_equal 0, StudyHelperTurn.count
    assert_empty @client.requests

    [ nil, :omitted ].each do |thread_id|
      params = turn_params("Why?", client_request_id: SecureRandom.uuid)
      params[:thread_id] = nil if thread_id.nil?
      as_learner { post "/api/v1/study_helper/turns", params: params, headers: @headers, as: :json }
      assert_response :success, "a null or omitted thread_id starts a new thread"
    end
  end

  test "another learner's thread can't be named, and the panel shows only the learner's own" do
    accept_disclosure!
    other = User.create!(clerk_id: "shturn_other_#{SecureRandom.hex(3)}", email: "other-#{SecureRandom.hex(3)}@example.test", role: :student)
    thread = StudyHelperThread.create!(school: @school, cohort: @cohort, user: other, curriculum: @curriculum, content_block: @block,
      learner_visible: true, last_message_at: Time.current, metadata_expires_at: 1.year.from_now)

    send_turn("Why?", thread_id: thread.id, expect: :not_found)
    assert_nil get_panel.fetch("thread")
    assert_empty @client.requests
  end

  test "the message, the payload, the reply and the code stay out of the logs" do
    accept_disclosure!
    secret_phrase = "zebra-umbrella-#{SecureRandom.hex(4)}"
    script("Look at `total` again, #{secret_phrase}-reply.")
    output = capture_logs { send_turn("My code prints #{secret_phrase}-message") }

    assert_includes output, "/api/v1/study_helper/turns"
    refute_includes output, secret_phrase
    refute_includes output, "Add up `items`"
    refute_includes output, "total = total + item"
  end

  test "message text stays out of the logs when SQL values are written inline, as behind the transaction pooler" do
    accept_disclosure!
    secret_phrase = "otter-lantern-#{SecureRandom.hex(4)}"
    script("Look at `total` again, #{secret_phrase}-reply.")
    output = capture_logs do
      ActiveRecord::Base.connection.unprepared_statement { send_turn("My code prints #{secret_phrase}-message") }
    end

    assert_includes output, "INSERT INTO"
    refute_includes output, secret_phrase
  end

  test "a block with a conversation can't be deleted or change type" do
    accept_disclosure!
    send_turn("Why?")

    refute @block.reload.destroy
    assert_match(/1 hint helper conversation/, @block.errors.full_messages.to_sentence)
    refute @block.reload.update(block_type: :text)
  end

  private

  # What a later send does to a turn stuck past its deadline: the admission
  # step expires it (interrupted) while its provider call is still out. The
  # later send itself finds the slot busy and ends there.
  def expire_in_flight_turn_by_a_later_send!
    stuck = StudyHelperTurn.find_by!(status: "in_progress")
    StudyHelper::TurnService.call(
      user: @learner, context: SchoolContext.from_membership(@membership), cohort: @cohort, block: @block,
      client_request_id: SecureRandom.uuid, message: "Are you there?", now: stuck.deadline_at + 1.second
    )
    assert_equal "interrupted", stuck.reload.status
  end

  # Changes the block's protected text and records a passing block check for
  # the new version, so only the turn's own snapshot check can tell.
  def edit_protected_text!
    @block.reload.update!(solution: "#{@block.solution}\n# edited")
    pass_block_check!
  end

  def pass_block_check!
    version_set = StudyHelper::VersionSet.current
    StudyHelperBlockCheck.create!(school_id: @school.id, curriculum_id: @curriculum.id, content_block: @block.reload, kind: "block_check",
      version_set_digest: StudyHelper::VersionSet.digest(version_set), fingerprint: StudyHelper::BlockFingerprint.for(@block),
      fingerprint_version: StudyHelper::BlockFingerprint::VERSION, passed: true, recorded_at: Time.current)
  end

  def script(reply)
    @client = StudyHelperScriptedClient.new(reply: reply)
    client = @client
    StudyHelper::TurnService.client_factory = -> { client }
  end

  # A turn left in progress by a request that crashed. Given a message, its
  # request digest is the one a code-less new-thread send of it had before
  # code could be sent.
  def stuck_turn!(deadline_at:, client_request_id: "stuck-#{SecureRandom.hex(3)}", message: nil)
    digest = message ? Digest::SHA256.hexdigest(JSON.generate([ @cohort.id, @block.id, "new_thread", message ])) : "a" * 64
    StudyHelperTurn.create!(
      envelope_id: SecureRandom.uuid, school: @school, user: @learner, cohort: @cohort, client_request_id: client_request_id,
      request_digest: digest, block_fingerprint: "b" * 64, status: "in_progress", deadline_at: deadline_at,
      metadata_expires_at: 1.year.from_now
    )
  end

  def get_turn(client_request_id, expect: :success)
    as_learner { get "/api/v1/study_helper/turns/#{client_request_id}", headers: @headers }
    assert_response expect
    response.parsed_body
  end

  def get_panel
    as_learner { get "/api/v1/study_helper/panel", params: { cohort_id: @cohort.id, content_block_id: @block.id }, headers: @headers }
    assert_response :success
    response.parsed_body
  end

  def accept_disclosure!
    as_learner { post "/api/v1/study_helper/disclosure_acks", params: { version: StudyHelper::Disclosure::VERSION }, headers: @headers, as: :json }
    assert_response :success
    OpenapiContract.validate_request!(request)
  end

  def send_turn(message, thread_id: nil, client_request_id: SecureRandom.uuid, expect: :success)
    as_learner do
      post "/api/v1/study_helper/turns", params: turn_params(message, thread_id: thread_id, client_request_id: client_request_id),
        headers: @headers, as: :json
    end
    assert_response expect
    OpenapiContract.validate_request!(request)
    response.parsed_body
  end

  def turn_params(message, thread_id: nil, client_request_id: SecureRandom.uuid)
    { cohort_id: @cohort.id, content_block_id: @block.id, client_request_id: client_request_id, message: message, thread_id: thread_id }.compact
  end

  def capture_logs
    io = StringIO.new
    original = Rails.logger
    logger = ActiveSupport::Logger.new(io)
    Rails.logger = logger
    ActionController::Base.logger = logger
    ActiveRecord::Base.logger = logger
    yield
    io.string
  ensure
    Rails.logger = original
    ActionController::Base.logger = original
    ActiveRecord::Base.logger = original
  end

  def open_helper!
    AiFeatureApproval.create!(school: @school, feature_key: "study_helper", status: "active", approval_reference: "APR-#{@school.slug}",
      permitted_use: "Hints for learners", policy_version: "2026-12-06", effective_on: Date.current,
      disclosure_summary: "Approved disclosure summary", approved_by_user: @owner)
    SchoolSetting.create!(school_id: @school.id, features: { "ai_study_helper" => true })
    @cohort.update!(settings: { "features" => { "ai_study_helper" => true } })
    version_set = StudyHelper::VersionSet.current
    StudyHelperGateRecord.create!(school_id: @school.id, curriculum: @curriculum, version_set: version_set,
      version_set_digest: StudyHelper::VersionSet.digest(version_set), report: {}, approved_at: Time.current, recorded_by_user: @owner)
    StudyHelperBlockCheck.create!(school_id: @school.id, curriculum_id: @curriculum.id, content_block: @block, kind: "block_check",
      version_set_digest: StudyHelper::VersionSet.digest(version_set), fingerprint: StudyHelper::BlockFingerprint.for(@block),
      fingerprint_version: StudyHelper::BlockFingerprint::VERSION, passed: true, recorded_at: Time.current)
  end

  def learner_subject
    StudyHelper::Availability::Subject.new(user: @learner, context: SchoolContext.from_membership(@membership), cohort: @cohort.reload, block: @block)
  end

  def as_learner(&) = as_user(@learner, &)

  def as_user(user, &block)
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| { "sub" => user.clerk_id, "email" => user.email, "iss" => "https://test.clerk.invalid" } }
    @headers = { "Authorization" => "Bearer test_token", "X-School-Slug" => @school.slug }
    block.call
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
