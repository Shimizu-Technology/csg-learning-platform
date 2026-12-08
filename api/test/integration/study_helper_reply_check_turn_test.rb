require "test_helper"
require_relative "../support/study_helper_scripted_client"
require "minitest/mock"

# The reply check on every helper turn, through the helper API: the check
# against this exercise's and every other protected block's text in the
# course, the code shown counted across threads, the one corrective call and
# its rechecks, the fixed fallback, and the blocked replies kept for staff.
# The provider is scripted at the transport boundary
# (StudyHelperScriptedClient); nothing is sent.
class StudyHelperReplyCheckTurnTest < ActionDispatch::IntegrationTest
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS ANTHROPIC_API_KEY].freeze
  SOLUTION = <<~PYTHON.freeze
    prices = [4.50, 2.25, 7.00, 3.10, 9.99]
    total = 0
    for price in prices:
        if price > 5:
            total = total + price * 0.9
        else:
            total = total + price
    print(f"Total: ${total:.2f}")
  PYTHON
  BODY = "Loop over `prices` and add each price to the running `total`, then print the `total`.\n\n" \
         "<details><summary>Stuck? One way to write it</summary>Start the total at zero, then add each price to it.</details>".freeze
  STARTER_CODE = "prices = [4.50, 2.25, 7.00, 3.10, 9.99]\ntotal = 0\n# your loop here\n".freeze
  WORDS = "What does `total` hold after the first pass of the loop? Print it and check.".freeze
  CORRECTED = "Look at what happens to `total` on each pass. Does it keep what it had, or start over?".freeze
  BLOCKED = "Write this:\n```python\nfor price in prices:\n    if price > 5:\n        total = total + price * 0.9\n    else:\n        total = total + price\n```".freeze

  # Another protected block in the course, set to No AI help. Its Stuck? box
  # shows a closing tag in a fenced example, which must not end the box: the
  # sentence after it is still protected.
  FINAL_SOLUTION = "def summarize(expenses):\n    totals = {}\n    for name, amount in expenses:\n        totals[name] = totals.get(name, 0) + amount\n    return totals".freeze
  FINAL_SECRET = "Keep a running total for each name by adding every amount to what that name already had, then return the totals.".freeze
  FINAL_BODY = "Summarize the expenses by name.\n\n<details><summary>Stuck? About the boxes</summary>\n\nA box ends with:\n\n" \
               "```html\n</details>\n```\n\n#{FINAL_SECRET}\n\n</details>".freeze
  # A graded checkpoint in the course.
  CHECKPOINT_SOLUTION = "count = 0\nfor n in range(1, 21):\n    if n % 3 == 0:\n        count = count + 1\nprint(count)".freeze

  # Two examples that pass on their own, while together they show more than
  # the cumulative share of the exercise's distinctive lines.
  FIRST_EXAMPLE = "Here's a tiny example that isn't your exercise:\n\n```python\nif item > 3:\n    print(item)\n```\n".freeze
  SECOND_EXAMPLE = "Here's a tiny example that isn't your exercise:\n\n```python\ncost = cost + item * 2\n```\n".freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    @original_factory = StudyHelper::TurnService.client_factory
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @school = School.create!(slug: "sh-check-#{SecureRandom.hex(3)}", name: "Check School", time_zone: "Pacific/Guam")
    ENV["ACTIVE_SCHOOL_SLUGS"] = @school.slug

    @curriculum = Curriculum.create!(name: "Synthetic Python Lab", school_id: @school.id)
    @module = CurriculumModule.create!(curriculum: @curriculum, name: "Week one", position: 0, day_offset: 0, schedule_days: "daily")
    @lesson = Lesson.create!(curriculum_module: @module, title: "Loops", position: 0, release_day: 0)
    @block = @lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Add up the prices", study_helper_setting: :hints_on,
      body: BODY, solution: SOLUTION, submission_config: { "runner" => { "starter_code" => STARTER_CODE } })
    project = Lesson.create!(curriculum_module: @module, title: "Project", position: 1, release_day: 0)
    @final = project.content_blocks.create!(block_type: :exercise, position: 0, title: "Expense summary", study_helper_setting: :no_ai_help,
      body: FINAL_BODY, solution: FINAL_SOLUTION, study_helper_final_project: true)
    @checkpoint = project.content_blocks.create!(block_type: :checkpoint, position: 1, title: "Weekly checkpoint", submission_type: :text_submission,
      solution: CHECKPOINT_SOLUTION)
    @cohort = Cohort.create!(name: "Helper Cohort", curriculum: @curriculum, school_id: @school.id, start_date: Date.current - 7, status: :active)

    @learner = User.create!(clerk_id: "shcheck_#{SecureRandom.hex(3)}", email: "ana-#{SecureRandom.hex(3)}@example.test", role: :student,
      first_name: "Ana", last_name: "Cruz")
    @membership = @school.school_memberships.create!(user: @learner, role: :student, state: :active)
    @enrollment = Enrollment.create!(user: @learner, cohort: @cohort, status: :active, joined_at: 2.days.ago)
    ModuleAssignment.create!(enrollment: @enrollment, curriculum_module: @module, unlocked: true)
    @owner = User.create!(clerk_id: "shcheck_owner_#{SecureRandom.hex(3)}", email: "owner-#{SecureRandom.hex(3)}@example.test", role: :admin)

    open_helper!
    StudyHelperReadiness.set!(school_id: @school.id, user_id: @learner.id, status: "adult", family_notified_on: nil, actor: @owner)
    StudyHelperDisclosureAck.acknowledge!(school_id: @school.id, user_id: @learner.id)
    AiFeatureBudget.create!(school: @school, feature_key: "study_helper", monthly_limit_microdollars: 10_000_000)
    script(WORDS)
  end

  teardown do
    StudyHelper::TurnService.client_factory = @original_factory
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "a reply that passes is shown, makes one call and releases the unused second allocation" do
    body = send_turn("Why is my total wrong?")

    assert_equal "completed", body.dig("turn", "status")
    assert_equal [ %w[student student], %w[assistant reply] ], shown_kinds(body)
    assert_equal 1, @client.requests.size
    assert_equal %w[settled released_unsent], claim_statuses
    assert_empty StudyHelperFlag.where(kind: "blocked_reply")
    assert_nil StudyHelperMessage.find_by!(kind: "reply").staff_label
  end

  test "a blocked reply gets one corrective call with the first payload and the corrective instructions, never the blocked reply" do
    script_calls(BLOCKED, CORRECTED)
    body = send_turn("Just give me the answer")

    assert_equal "completed", body.dig("turn", "status")
    assert_equal [ %w[student student], %w[assistant corrective] ], shown_kinds(body)
    assert_equal CORRECTED, body.dig("thread", "messages").last.fetch("body")
    refute_includes response.body, "price * 0.9"

    first, second = @client.requests
    assert_equal 2, @client.requests.size
    assert_equal first[:messages], second[:messages], "the corrective call resends the first call's payload"
    assert_equal StudyHelper::Prompt.corrective_system(first[:system]), second[:system]
    assert_includes second[:system], StudyHelper::Prompt::CORRECTIVE.strip
    refute_includes second.to_json, "Write this:", "the blocked reply isn't sent back"
    assert_equal %w[settled settled], claim_statuses

    thread = StudyHelperThread.sole
    assert_equal [ %w[student student], %w[blocked staff_only], %w[corrective student] ],
      thread.messages.order(:id).map { |message| message.values_at(:kind, :visibility) }
    blocked = thread.messages.find_by!(kind: "blocked")
    assert_equal StudyHelperMessage::NEVER_SHOWN_LABEL, blocked.staff_label
    assert_equal "Blocked: never shown to the student", blocked.staff_label
    assert_includes blocked.body, "price * 0.9", "staff see the blocked reply"
    refute blocked.check_outcome.fetch("allowed")
    assert_equal [ [ "blocked_reply", blocked.id, StudyHelperTurn.sole.id ] ],
      StudyHelperFlag.where(thread: thread).pluck(:kind, :message_id, :turn_id), "the blocked reply flags the conversation"
    assert_equal [ 2, 0 ], [ thread.message_count, thread.ladder_step ], "the turn counts once, like any reply"
  end

  test "when the corrective reply is blocked too, the learner sees the fixed fallback for the step, with no model text" do
    script_calls(BLOCKED, BLOCKED)
    thread_id = send_turn("Hint?").dig("thread", "id")
    script_calls(BLOCKED, "#{BLOCKED}\nTry it.")
    body = send_turn("Another hint?", thread_id: thread_id)

    assert_equal "completed", body.dig("turn", "status")
    shown = body.dig("thread", "messages").last
    assert_equal "fallback", shown.fetch("kind")
    assert_equal StudyHelper::Fallback.text(1), shown.fetch("body"), "the fallback fits the reply's step"
    assert_includes shown.fetch("body"), "what it prints"
    assert_includes shown.fetch("body"), "Ask for help"
    refute_includes response.body, "price * 0.9"
    refute_includes response.body, "Try it."

    turn = StudyHelperTurn.order(:id).last
    kept = turn.messages.where(visibility: "staff_only").order(:id)
    assert_equal %w[blocked blocked], kept.map(&:kind)
    assert_equal kept.map(&:id).sort, StudyHelperFlag.where(turn: turn, kind: "blocked_reply").pluck(:message_id).sort, "each blocked reply is flagged"
    assert_equal 1, StudyHelperThread.find(thread_id).ladder_step, "the fallback moves the ladder like any reply"
    assert_equal %w[settled settled], claim_statuses(turn)
  end

  test "a turn uses one message however many calls it took: a corrective reply and a fallback each count once" do
    script_calls(BLOCKED, CORRECTED)
    assert_equal "corrective", send_turn("Hint?").dig("thread", "messages").last.fetch("kind")
    assert_equal [ 1, 0 ], daily_counts

    script_calls(BLOCKED, BLOCKED)
    body = send_turn("Another hint?")
    assert_equal "fallback", body.dig("thread", "messages").last.fetch("kind")
    assert_equal [ 2, 0 ], daily_counts
    assert_equal 28, body.dig("limits", "remaining_today")
    assert_equal 2, @client.requests.size, "the turn made both calls"

    script_calls(BLOCKED, ->(args) { StudyHelperScriptedClient.timeout(args) })
    assert_equal "provider_failed", send_turn("And again?").dig("turn", "status")
    assert_equal [ 2, 0 ], daily_counts, "a corrective call that fails uses nothing"
  end

  test "the fallback is fixed server text, served even when course text matches it" do
    @lesson.content_blocks.create!(block_type: :checkpoint, position: 1, title: "Run it", submission_type: :text_submission,
      solution: "Run your code")
    script_calls(BLOCKED, BLOCKED)
    body = send_turn("Hint?")

    assert_equal "completed", body.dig("turn", "status")
    shown = body.dig("thread", "messages").last
    assert_equal [ "fallback", StudyHelper::Fallback.text(0) ], shown.values_at("kind", "body")
    assert_includes shown.fetch("body"), "Run your code", "the course text a model reply couldn't repeat"
    assert_equal({}, StudyHelperMessage.find_by!(kind: "fallback").check_outcome, "no check ran on it")
    assert_empty StudyHelperExerciseCounter.sole.shown_raw_digests, "the fallback adds no code to the totals"
  end

  test "the check holds a reply against every protected block in the course, whose text never reaches the model" do
    leak = "Here's the idea in words: #{FINAL_SECRET}"
    other_only = StudyHelper::ReplyCheck.call(reply: leak, step: 0, examples_left: 0,
      protected_blocks: [ { key: "this", solution: SOLUTION, stuck_boxes: [ BODY ] } ])
    assert other_only.allowed?, "this exercise's own protected text doesn't catch it"

    script_calls(leak, CORRECTED)
    body = send_turn("How do I do the project?")
    assert_equal "corrective", shown_kinds(body).last.last
    blocked = StudyHelperMessage.find_by!(kind: "blocked")
    assert_includes blocked.check_outcome.fetch("reasons"), { "rule" => 2, "code" => "protected_overlap" }

    assert_equal [ "block_#{@final.id}", "block_#{@checkpoint.id}" ],
      StudyHelper::ProtectedText.read(@curriculum, except_id: @block.id).blocks.map { |block| block[:key] },
      "the No AI help exercise and the graded checkpoint are both checked"
    script_calls("Here's how the checkpoint goes:\n```python\nfor n in range(1, 21):\n    if n % 3 == 0:\n        count = count + 1\n```", CORRECTED)
    assert_equal "corrective", shown_kinds(send_turn("And the checkpoint?")).last.last

    sent = @client.requests.to_json
    [ FINAL_SECRET, "totals.get", "n % 3", "range(1, 21)" ].each { |text| refute_includes sent, text }
    assert_includes @client.requests.first.dig(:messages, 0, :content), "price * 0.9", "this exercise's own solution is sent as protected material"
  end

  test "the code shown counts per learner and exercise across threads, and New question and a staff reset never shrink it" do
    script_by_step(FIRST_EXAMPLE)
    first = climb_to_example
    assert_equal "reply", StudyHelperThread.find(first).messages.order(:id).last.kind
    counter = StudyHelperExerciseCounter.sole
    shown = { raw: counter.shown_raw_digests, structural: counter.shown_structural_digests }
    refute_empty shown[:structural], "the example's lines are added when it is shown"

    alone = StudyHelper::ReplyCheck.call(reply: SECOND_EXAMPLE, step: 3, examples_left: 1, starter_code: STARTER_CODE,
      protected_blocks: [ { key: "this", solution: SOLUTION, stuck_boxes: StudyHelper::ExerciseText.protected_text(BODY) } ])
    assert alone.allowed?, "the second example passes on its own"

    # New question: a new thread starts at step 0, the totals stay.
    script_by_step(SECOND_EXAMPLE, corrective: CORRECTED)
    second = climb_to_example
    refute_equal first, second
    reply = StudyHelperThread.find(second).messages.order(:id)
    assert_equal %w[blocked corrective], reply.last(2).map(&:kind), "the second example is judged with the first one's lines"
    assert_includes reply.find_by!(kind: "blocked").check_outcome.fetch("reasons"), { "rule" => 3, "code" => "cumulative_limit" }
    assert_totals_kept(shown)

    StudyHelper::TurnRecorder.reset_ladder!(context: SchoolContext.from_membership(@membership), cohort: @cohort, user: @learner,
      block: @block, actor: @owner)
    assert_totals_kept(shown)
    third = climb_to_example
    assert_equal "corrective", StudyHelperThread.find(third).messages.order(:id).last.kind, "a staff reset keeps the code shown"
    assert_totals_kept(shown)
  end

  test "the corrective call runs only after availability and the cohort opt-in gate are read again" do
    log = []
    validate = Ai::CohortOptInGate.method(:validate!)
    script(lambda do |_args|
      log << :call
      log.count(:call) == 1 ? BLOCKED : CORRECTED
    end)
    Ai::CohortOptInGate.stub(:validate!, ->(**args) { log << :gate; validate.call(**args) }) do
      assert_equal "completed", send_turn("Hint?").dig("turn", "status")
    end
    assert_equal %i[call gate call], log

    Ai::CohortOptInGate.stub(:validate!, ->(**) { raise Ai::CohortOptInGate::RejectedError.new("closed", reasons: [ "no_gate_record" ]) }) do
      script_calls(BLOCKED, CORRECTED)
      body = send_turn("Hint again?")
      assert_equal "unavailable", body.dig("turn", "status")
      assert_nil body.fetch("thread")
    end
    turn = StudyHelperTurn.order(:id).last
    assert_equal "no_gate_record", turn.error_code
    assert_equal 1, @client.requests.size, "no corrective call once the gate is closed"
    assert_equal %w[settled released_unsent], claim_statuses(turn)
    assert_equal [ %w[student staff_only], %w[blocked staff_only] ], kept_kinds(turn)
  end

  test "a helper closed between the calls makes no corrective call and keeps the blocked reply for staff" do
    script(lambda do |_args|
      StudyHelperReadiness.where(user_id: @learner.id).delete_all
      BLOCKED
    end)
    body = send_turn("Hint?")

    turn = StudyHelperTurn.sole
    assert_equal [ "unavailable", "not_ready" ], [ body.dig("turn", "status"), turn.error_code ]
    assert_nil body.fetch("thread")
    assert_equal 1, @client.requests.size
    assert_equal %w[settled released_unsent], claim_statuses
    assert_equal [ %w[student staff_only], %w[blocked staff_only] ], kept_kinds(turn)
    assert_equal 1, StudyHelperFlag.where(kind: "blocked_reply").count
  end

  test "an ambiguous or failed call never leads to another call" do
    script(->(args) { StudyHelperScriptedClient.timeout(args) })
    assert_equal "provider_failed", send_turn("Hint?").dig("turn", "status")
    assert_equal 1, @client.requests.size, "an ambiguous first call gets no corrective call"
    assert_equal %w[ambiguous_hold released_unsent], claim_statuses

    script_calls(BLOCKED, ->(args) { StudyHelperScriptedClient.timeout(args) })
    body = send_turn("Hint again?")
    turn = StudyHelperTurn.order(:id).last
    assert_equal [ "provider_failed", "timeout" ], [ body.dig("turn", "status"), turn.error_code ]
    assert_nil body.fetch("thread")
    assert_equal 2, @client.requests.size, "an ambiguous corrective call gets no third"
    assert_equal %w[settled ambiguous_hold], claim_statuses(turn)
    assert_equal [ %w[student staff_only], %w[blocked staff_only] ], kept_kinds(turn)

    script_calls(BLOCKED, ->(args) { StudyHelperScriptedClient.provider_error(429, args) })
    turn = StudyHelperTurn.find_by!(client_request_id: send_turn("And again?").dig("turn", "client_request_id"))
    assert_equal %w[provider_failed settled released_unsent], [ turn.status, *claim_statuses(turn) ]
  end

  test "a malformed corrective reply fails the turn uncounted: nothing is shown and both replies are kept for staff" do
    script_calls(BLOCKED, StudyHelperScriptedClient.raw("Sorry, here it is: #{SOLUTION}"))
    body = send_turn("Hint?")

    turn = StudyHelperTurn.sole
    assert_equal [ "provider_failed", "malformed_reply" ], [ body.dig("turn", "status"), turn.error_code ]
    assert_nil body.fetch("thread")
    refute_includes response.body, "price * 0.9"
    assert_equal [ %w[student staff_only], %w[blocked staff_only], %w[malformed staff_only] ], kept_kinds(turn)
    assert_equal 2, StudyHelperFlag.where(kind: "blocked_reply", turn: turn).count
    assert turn.messages.where(role: "assistant").all? { |message| message.staff_label == StudyHelperMessage::NEVER_SHOWN_LABEL }
    assert_equal %w[settled settled], claim_statuses
    assert_equal 0, StudyHelperThread.learner_visible.count
  end

  test "a corrective reply that arrives after a later send expired the turn is kept for staff and never shown" do
    script_calls(BLOCKED, lambda do |args|
      expire_in_flight_turn_by_a_later_send!
      StudyHelperScriptedClient.ok(CORRECTED, args)
    end)
    body = send_turn("Hint?")

    turn = StudyHelperTurn.find_by!(client_request_id: body.dig("turn", "client_request_id"))
    assert_equal [ "discarded_late", "discarded_late" ], [ body.dig("turn", "status"), turn.status ]
    assert_nil body.fetch("thread")
    assert_equal [ %w[student staff_only], %w[blocked staff_only], %w[discarded_late staff_only] ], kept_kinds(turn)
    assert_equal 2, StudyHelperFlag.where(kind: "blocked_reply", turn: turn).count
    assert_nil get_panel.fetch("thread")
  end

  test "a resend after a corrective turn returns the saved reply with no further call and never the blocked one" do
    script_calls(BLOCKED, CORRECTED)
    id = SecureRandom.uuid
    first = send_turn("Hint?", client_request_id: id)
    again = send_turn("Hint?", client_request_id: id)

    assert_equal [ "completed", "corrective" ], [ again.dig("turn", "status"), again.dig("thread", "messages").last.fetch("kind") ]
    assert_equal first.fetch("thread"), again.fetch("thread")
    assert_equal 2, @client.requests.size
    refute_includes response.body, "price * 0.9"
    assert_equal first.fetch("thread"), get_turn(id).fetch("thread")
    refute_includes response.body, "price * 0.9"
  end

  test "another protected block edited between the check and the commit refuses the reply, first or corrective" do
    [ [ WORDS, "reply" ], [ BLOCKED, "corrective" ] ].each_with_index do |(first, checked_kind), index|
      script_calls(first, CORRECTED)
      check = StudyHelper::ReplyCheck.method(:call)
      edits = 0
      edit_after_check = lambda do |**args|
        check.call(**args).tap do |result|
          next unless result.allowed?

          edits += 1
          @final.update!(solution: "#{FINAL_SOLUTION}\n# edited #{index}")
        end
      end
      body = StudyHelper::ReplyCheck.stub(:call, edit_after_check) { send_turn("Hint #{index}?") }

      turn = StudyHelperTurn.order(:id).last
      assert_equal 1, edits, checked_kind
      assert_equal [ "unavailable", StudyHelper::TurnRecorder::PROTECTION_CHANGED ], [ body.dig("turn", "status"), turn.error_code ], checked_kind
      assert_nil body.fetch("thread"), checked_kind
      assert_equal "suppressed", turn.messages.order(:id).last.kind, "the #{checked_kind} reply is kept for staff, never shown"
      assert turn.messages.all? { |message| message.visibility == "staff_only" }, checked_kind
    end
    assert_equal 0, StudyHelperThread.learner_visible.count

    script(WORDS)
    assert_equal "completed", send_turn("Hint again?").dig("turn", "status"), "the next turn is checked against the edited text and served"
  end

  test "a NUL or other control character in a reply never crashes the save or reaches the learner" do
    script("Håfa\u0000 adai! What does `total` hold\u001B[31m after the first pass?\u007F")
    body = send_turn("Hint?")

    assert_equal "completed", body.dig("turn", "status")
    shown = body.dig("thread", "messages").last.fetch("body")
    assert_equal "Håfa adai! What does `total` hold[31m after the first pass?", shown
    refute_match(/[\x00-\x08\x0B-\x1F\x7F]/, StudyHelperMessage.find_by!(kind: "reply").body)

    script_calls("Write this:\u0000\n```python\nfor price in prices:\n    total = total + price * 0.9\n```", "Look\u0000 at `total`.")
    body = send_turn("Hint again?")
    assert_equal [ "completed", "Look at `total`." ], [ body.dig("turn", "status"), body.dig("thread", "messages").last.fetch("body") ]
    refute_match(/\x00/, StudyHelperMessage.find_by!(kind: "blocked").body, "the staff-only copy saves too")
  end

  test "an entity nested too deep to settle is blocked, kept for staff without its NUL, and the turn finishes" do
    nested = 7.times.reduce("&#0;") { |text, _| text.sub("&", "&amp;") }
    script_calls("hello #{nested} there", CORRECTED)
    body = send_turn("Hint?")

    assert_equal [ "completed", "corrective" ], [ body.dig("turn", "status"), body.dig("thread", "messages").last.fetch("kind") ]
    blocked = StudyHelperMessage.find_by!(kind: "blocked")
    assert_includes blocked.check_outcome.fetch("reasons"), { "rule" => 1, "code" => "unsettled_text" }
    refute_match(/[\x00-\x08\x0B-\x1F\x7F]/, blocked.body)

    script_calls("hello #{nested} there", "again #{nested}")
    body = send_turn("Hint again?")
    assert_equal [ "completed", "fallback" ], [ body.dig("turn", "status"), body.dig("thread", "messages").last.fetch("kind") ]
    assert_equal "completed", StudyHelperTurn.order(:id).last.status
  end

  test "a malformed reply with a NUL is kept for staff without it, and the learner can send again" do
    script(StudyHelperScriptedClient.raw("Not json\u0000oops\r\nsecond line"))
    body = send_turn("Hint?")

    turn = StudyHelperTurn.sole
    assert_equal [ "provider_failed", "provider_failed", "malformed_reply" ], [ body.dig("turn", "status"), turn.status, turn.error_code ]
    assert_equal "Not jsonoops\nsecond line", turn.messages.find_by!(kind: "malformed").body
    assert_equal %w[settled released_unsent], claim_statuses

    script(WORDS)
    assert_equal "completed", send_turn("Hint again?").dig("turn", "status")
  end

  test "every message save scrubs NUL and invalid UTF-8 from its body and code card" do
    send_turn("Hint?")
    thread = StudyHelperThread.sole
    row = StudyHelperMessage.where(thread: thread).first.attributes.symbolize_keys.except(:id)
    saved = StudyHelperMessage.create_quietly!([
      row.merge(body: "a\u0000b\xFFc".b, code_card: { "files" => [ { "path" => "main\u0000.py", "content" => "x\u0000 = 1" } ], "run" => nil })
    ]).sole.reload
    assert_equal "abc", saved.body
    assert_equal({ "files" => [ { "path" => "main.py", "content" => "x = 1" } ], "run" => nil }, saved.code_card)
  end

  test "a staff-only copy that fails to save still ends the turn, releases its claims and frees the learner" do
    script(StudyHelperScriptedClient.raw("Not json"))
    logs = capture_logs do
      StudyHelper::TurnRecorder.stub(:record_staff_only!, ->(**) { raise ActiveRecord::StatementInvalid, "Not json" }) do
        assert_equal "provider_failed", send_turn("Secret question?").dig("turn", "status")
      end
    end

    turn = StudyHelperTurn.sole
    assert_equal [ "provider_failed", "malformed_reply" ], [ turn.status, turn.error_code ]
    assert_equal %w[settled released_unsent], claim_statuses
    assert_includes logs, "study_helper.keep_for_staff_failed turn_id=#{turn.id} error=ActiveRecord::StatementInvalid"
    refute_includes logs, "Secret question"
    refute_includes logs, "Not json"

    script(WORDS)
    assert_equal "completed", send_turn("Hint again?").dig("turn", "status"), "the learner's next send isn't held"
  end

  test "the reply is shown with its accents and other letters, and the check reads it folded" do
    script("Håfa adai! What does `total` hold after the first pass? Try it, señora.")
    body = send_turn("Hint?")

    shown = body.dig("thread", "messages").last.fetch("body")
    assert_equal "Håfa adai! What does `total` hold after the first pass? Try it, señora.", shown
    reply = StudyHelperMessage.find_by!(kind: "reply")
    assert_equal shown, reply.body
    assert_equal "Hafa adai! What does `total` hold after the first pass? Try it, senora.",
      StudyHelper::ReplyCheck::Canonical.text(reply.body), "the check reads the folded copy"
    assert reply.check_outcome.fetch("allowed")
  end

  private

  # Climbs a new thread to step 3 and returns its id.
  def climb_to_example
    body = send_turn("Hint?")
    assert_equal "completed", body.dig("turn", "status")
    id = body.dig("thread", "id")
    3.times { assert_equal "completed", send_turn("Another hint?", thread_id: id).dig("turn", "status") }
    assert_equal 3, StudyHelperThread.find(id).ladder_step
    id
  end

  def assert_totals_kept(shown)
    counter = StudyHelperExerciseCounter.sole
    assert_empty shown[:raw] - counter.shown_raw_digests, "the raw totals never shrink"
    assert_empty shown[:structural] - counter.shown_structural_digests, "the structural totals never shrink"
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

  def shown_kinds(body) = body.dig("thread", "messages").map { |message| message.values_at("role", "kind") }

  def kept_kinds(turn) = turn.messages.order(:id).map { |message| message.values_at(:kind, :visibility) }

  # The learner's messages today: [committed, held].
  def daily_counts
    AiThrottleBucket.where(school_id: @school.id, scope_type: "actor_daily_quota", scope_key: @learner.id.to_s).pick(:committed_count, :held_count)
  end

  def claim_statuses(turn = StudyHelperTurn.sole) = StudyHelper::TurnEnvelope.claims_for(turn.envelope_id).map(&:status)

  # The first call of each turn answers first, its corrective call second.
  # Each answer is a reply text, a scripted response, or a callable.
  def script_calls(first, second)
    script(lambda do |args|
      answer = args[:system].include?(StudyHelper::Prompt::CORRECTIVE.strip) ? second : first
      answer = answer.call(args) if answer.respond_to?(:call)
      answer
    end)
  end

  # The example at step 3 and words otherwise; the corrective call gets
  # corrective.
  def script_by_step(example, corrective: WORDS)
    script(lambda do |args|
      next corrective if args[:system].include?(StudyHelper::Prompt::CORRECTIVE.strip)

      args[:messages].sole[:content][/ladder_step="(\d)"/, 1] == "3" ? example : WORDS
    end)
  end

  def script(reply)
    @client = StudyHelperScriptedClient.new(reply: reply)
    client = @client
    StudyHelper::TurnService.client_factory = -> { client }
  end

  # A later send expires the turn stuck in its provider call (admission ends
  # it interrupted); that send itself finds the slot busy.
  def expire_in_flight_turn_by_a_later_send!
    stuck = StudyHelperTurn.find_by!(status: "in_progress")
    StudyHelper::TurnService.call(
      user: @learner, context: SchoolContext.from_membership(@membership), cohort: @cohort, block: @block,
      client_request_id: SecureRandom.uuid, message: "Are you there?", now: stuck.deadline_at + 1.second
    )
    assert_equal "interrupted", stuck.reload.status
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

  def get_panel
    as_learner { get "/api/v1/study_helper/panel", params: { cohort_id: @cohort.id, content_block_id: @block.id }, headers: @headers }
    assert_response :success
    response.parsed_body
  end

  def get_turn(client_request_id)
    as_learner { get "/api/v1/study_helper/turns/#{client_request_id}", headers: @headers }
    assert_response :success
    response.parsed_body
  end

  def send_turn(message, thread_id: nil, client_request_id: SecureRandom.uuid)
    # These tests send more than 6 messages a minute; the burst limits have
    # their own tests (StudyHelperLimitsTest).
    AiThrottleBucket.where(school_id: @school.id, scope_type: "actor_minute").delete_all
    params = { cohort_id: @cohort.id, content_block_id: @block.id, client_request_id: client_request_id, message: message, thread_id: thread_id }
    as_learner { post "/api/v1/study_helper/turns", params: params.compact, headers: @headers, as: :json }
    assert_response :success
    OpenapiContract.validate_request!(request)
    response.parsed_body
  end

  def as_learner(&block)
    original = ClerkAuth.method(:verify)
    user = @learner
    ClerkAuth.define_singleton_method(:verify) { |_token| { "sub" => user.clerk_id, "email" => user.email, "iss" => "https://test.clerk.invalid" } }
    @headers = { "Authorization" => "Bearer test_token", "X-School-Slug" => @school.slug }
    block.call
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
