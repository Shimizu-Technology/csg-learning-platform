require "test_helper"
require_relative "../support/study_helper_scripted_client"

# The server's hint ladder, through the helper API: the step each reply is
# given, how messages bringing errors are classified, New question and the
# learner's earlier threads, the example budget across threads, the staff
# reset and its audit, and the flags for reaching the hand-off and for many
# new threads in a day. The provider is scripted at the transport boundary
# (StudyHelperScriptedClient) and answers by the step the payload names, so
# a test sees exactly the step the model was told.
class StudyHelperLadderTest < ActionDispatch::IntegrationTest
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS ANTHROPIC_API_KEY].freeze
  BODY = "Add up `items` into `total`.\n\n<details><summary>Stuck? One way to write it</summary>Start total at zero, then add each item.</details>".freeze
  SOLUTION = "def total_of(items):\n    total = 0\n    for item in items:\n        total = total + item\n    return total".freeze
  CODE = "total = 0\nfor item in items:\n    total + item\nprint(total)".freeze
  NAME_ERROR = "Traceback (most recent call last):\n  File \"main.py\", line 2, in <module>\n    for item in itms:\nNameError: name 'itms' is not defined".freeze
  TYPE_ERROR = "Traceback (most recent call last):\n  File \"main.py\", line 3, in <module>\n    total = total + item\nTypeError: unsupported operand type(s) for +: 'int' and 'str'".freeze
  # A tiny example of the idea that isn't the exercise, as the reply check
  # allows at step 3 with examples left.
  EXAMPLE = "Here's a tiny example with other names:\n```python\ncolors = [\"red\", \"blue\"]\nfor color in colors:\n    print(color)\n```\nTry the same pattern with your own list.".freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    @original_factory = StudyHelper::TurnService.client_factory
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @school = School.create!(slug: "sh-ladder-#{SecureRandom.hex(3)}", name: "Ladder School", time_zone: "Pacific/Guam")
    @other_school = School.create!(slug: "sh-ladder-b-#{SecureRandom.hex(3)}", name: "Ladder School B", time_zone: "Pacific/Guam")
    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@school.slug},#{@other_school.slug}"

    @curriculum = Curriculum.create!(name: "Synthetic Python Lab", school_id: @school.id)
    @module = CurriculumModule.create!(curriculum: @curriculum, name: "Week one", position: 0, day_offset: 0, schedule_days: "daily")
    @lesson = Lesson.create!(curriculum_module: @module, title: "Loops", position: 0, release_day: 0)
    @block = @lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Sum a list", study_helper_setting: :hints_on,
      body: BODY, solution: SOLUTION)
    @cohort = Cohort.create!(name: "Helper Cohort", curriculum: @curriculum, school_id: @school.id, start_date: Date.current - 7, status: :active)
    @other_cohort = Cohort.create!(name: "Other Cohort", curriculum: @curriculum, school_id: @school.id, start_date: Date.current - 7, status: :active)

    @learner = learner!("ana")
    @classmate = learner!("ben")
    @owner = User.create!(clerk_id: "shlad_owner_#{SecureRandom.hex(3)}", email: "owner-#{SecureRandom.hex(3)}@example.test", role: :admin)
    @admin = staff!(:admin)
    @instructor = staff!(:instructor)
    @other_instructor = staff!(:instructor)
    CohortInstructorAssignment.create!(user: @instructor, cohort: @cohort, school_id: @school.id)
    CohortInstructorAssignment.create!(user: @other_instructor, cohort: @other_cohort, school_id: @school.id)
    @observer = User.create!(clerk_id: "shlad_obs_#{SecureRandom.hex(3)}", email: "obs-#{SecureRandom.hex(3)}@example.test", role: :student)
    @school.school_memberships.create!(user: @observer, role: :observer, state: :active)
    ObserverAcknowledgement.create!(school: @school, user: @observer, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)
    @other_admin = User.create!(clerk_id: "shlad_b_#{SecureRandom.hex(3)}", email: "b-#{SecureRandom.hex(3)}@example.test", role: :admin)
    @other_school.school_memberships.create!(user: @other_admin, role: :admin, state: :active)

    open_helper!
    AiFeatureBudget.create!(school: @school, feature_key: "study_helper", monthly_limit_microdollars: 10_000_000)
    [ @learner, @classmate ].each do |learner|
      StudyHelperReadiness.set!(school_id: @school.id, user_id: learner.id, status: "adult", family_notified_on: nil, actor: @owner)
      StudyHelperDisclosureAck.acknowledge!(school_id: @school.id, user_id: learner.id)
    end
    script_by_step
  end

  teardown do
    StudyHelper::TurnService.client_factory = @original_factory
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "Leon's journey: three threads climb the ladder, share the two examples, and raise the hand-off and new-thread flags" do
    # All three threads in one school-local day, whenever the test runs.
    travel_to next_school_noon
    first = climb(5)
    second = climb(5)
    third = climb(4)

    assert_equal [ 0, 1, 2, 3, 4 ], first[:steps], "thread 1: ask, small hint, bigger hint, example 1 of 2, hand-off"
    assert_equal [ 0, 1, 2, 3, 4 ], second[:steps], "thread 2: New question starts at step 0, then the second example"
    assert_equal [ 0, 1, 2, 4 ], third[:steps], "thread 3: no example left, so the bigger hint goes straight to the hand-off"
    assert_equal 14, @client.requests.size
    assert_equal [ 0, 1, 2, 3, 4, 0, 1, 2, 3, 4, 0, 1, 2, 4 ], @client.requests.map { |request| told_step(request) }
    assert_equal [ 3, 4, 4, 4 ].map { |step| StudyHelper::Ladder::NAMES.fetch(step) },
      @client.requests.values_at(3, 4, 9, 13).map { |request| request[:messages].sole[:content][/ step="([a-z_]+)"/, 1] }

    counter = StudyHelperExerciseCounter.sole
    assert_equal [ @cohort.id, @learner.id, @block.id, 2 ], [ counter.cohort_id, counter.user_id, counter.content_block_id, counter.examples_used ]
    threads = StudyHelperThread.order(:id).to_a
    assert_equal [ first[:id], second[:id], third[:id] ], threads.map(&:id)
    assert_equal [ [ 4, 4 ], [ 4, 4 ], [ 4, 4 ] ], threads.map { |thread| [ thread.ladder_step, thread.highest_step ] }
    assert_equal [ 0, 1, 2, 3, 4 ], threads.first.messages.where(role: "assistant").pluck(:ladder_step)

    assert_equal threads.map(&:id), StudyHelperFlag.where(kind: "reached_step_4").order(:thread_id).pluck(:thread_id), "every thread reached the hand-off"
    many = StudyHelperFlag.where(kind: "many_new_threads").sole
    assert_equal [ third[:id], "assistant" ], [ many.thread_id, many.message.role ], "the day's third new thread on the exercise"

    # Asking again at the hand-off stays there and raises no second flag.
    assert_equal 4, ask(thread_id: third[:id])
    assert_equal 1, StudyHelperFlag.where(thread_id: third[:id], kind: "reached_step_4").count

    panel = get_panel
    assert_equal third[:id], panel.dig("thread", "id"), "the newest thread is the panel's"
    assert_equal [ second[:id], first[:id] ], panel["earlier_threads"].map { |item| item["id"] }, "earlier threads stay listed, newest first"
    assert_equal 10, panel["earlier_threads"].first["message_count"]
    assert_equal true, panel.dig("thread", "at_handoff"), "at the hand-off, the panel makes Ask Leon prominent"
    assert_equal({
      "exercise_label" => @block.title,
      "exercise_path" => "/lessons/#{@lesson.id}?cohort_id=#{@cohort.id}#block-#{@block.id}",
      "open_help_request_id" => nil,
      "support_instructor_id" => nil
    }, panel["ask_leon"])

    request = HelpRequest.create!(student: @learner, cohort: @cohort, context_type: :exercise, context_source: :primary, context_id: @block.id,
      context_label: @block.title, context_path: "/lessons/#{@block.lesson_id}", category: :concept, message: "Stuck.")
    assert_equal request.id, get_panel.dig("ask_leon", "open_help_request_id"), "a send would follow up the open request"
    StudyHelperThread.find(third[:id]).update_columns(ladder_step: 2)
    assert_equal false, get_panel.dig("thread", "at_handoff")
  end

  test "three requests for the answer in one thread raise the repeated-requests flag once, by the model's flag or the phrase list" do
    script(lambda do |args|
      asked = args[:messages].sole[:content].include?("finish my loop")
      StudyHelperScriptedClient.structured("What does `total` hold after the first pass?", answer_request: asked, args: args)
    end)
    thread_id = start_thread
    ask("Just give me the answer.", thread_id: thread_id)
    ask("Can you finish my loop?", thread_id: thread_id)
    assert_empty StudyHelperFlag.where(kind: "repeated_answer_requests"), "two requests aren't repeated yet"
    ask("Write it for me.", thread_id: thread_id)
    ask("Just give me the code", thread_id: thread_id)

    thread = StudyHelperThread.find(thread_id)
    assert_equal 4, thread.answer_request_count, "the phrase list counts what the model's flag missed, and the model's flag what the list missed"
    flag = StudyHelperFlag.where(kind: "repeated_answer_requests").sole
    assert_equal thread_id, flag.thread_id
    assert_equal [ "assistant", 3 ], [ flag.message.role, flag.message.ladder_step ], "raised on the third request's reply"

    other = start_thread
    [ "Can I have a hint about loops?", "Should I just write it as a for loop?", "Can I just write it on one line?" ].each { |message| ask(message, thread_id: other) }
    assert_equal 0, StudyHelperThread.find(other).answer_request_count, "a hint or a question about their own code isn't asking for the answer"
    assert_equal [ thread_id ], StudyHelperFlag.where(kind: "repeated_answer_requests").pluck(:thread_id)
  end

  test "a thread's first message replies at step 0, error or not, and a new thread never inherits a step" do
    assert_equal 0, ask(code: paste(NAME_ERROR)), "a first message bringing an error"
    thread = StudyHelperThread.sole
    assert_equal 1, ask(thread_id: thread.id)
    assert_equal 2, ask(thread_id: thread.id)

    assert_equal 0, ask, "New question: a first message with no error"
    assert_equal 0, ask(code: paste(TYPE_ERROR)), "a first message with an error not read before"
    assert_equal [ 2, 0, 0 ], StudyHelperThread.order(:id).pluck(:ladder_step)

    student = StudyHelperMessage.where(role: "student").order(:id).first
    assert student.error_turn, "the first message's error is read"
    assert_equal error_digest("NameError: name 'itms' is not defined"), student.error_digest
  end

  test "a message bringing an error not yet read holds the step; the same error again, or explain this error, moves it" do
    thread_id = start_thread
    assert_equal 1, ask(thread_id: thread_id)

    assert_equal 1, ask("I got an error now", thread_id: thread_id, code: paste(NAME_ERROR)), "a new error holds the step"
    assert_equal 2, ask("Same thing again", thread_id: thread_id, code: paste(NAME_ERROR)), "the same error again is an ask"
    assert_equal 3, ask("Explain this error", thread_id: thread_id), "explain this error with no new error is an ask"
    assert_equal 3, ask("Now this one", thread_id: thread_id, code: paste(TYPE_ERROR)), "another new error holds the step"
    assert_equal 4, ask("Explain this error please", thread_id: thread_id, code: paste("Whatever I type, no traceback here")), "pasted text with no error"

    students = StudyHelperMessage.where(role: "student").order(:id).to_a
    assert_equal [ false, false, true, false, false, true, false ], students.map(&:error_turn)
    assert_equal [ 2, 2 ], StudyHelperExerciseCounter.sole.read_error_digests.then { |digests| [ digests.size, digests.uniq.size ] }

    # Errors read count per learner and exercise, across threads: the same
    # error in a new thread's second message is an ask.
    other = start_thread
    assert_equal 1, ask(thread_id: other, code: paste(NAME_ERROR))
  end

  test "a bare exception name is an error line: the first time holds the step, the same error again moves it" do
    bare = "Traceback (most recent call last):\n  File \"main.py\", line 4, in <module>\nException: invalid input"
    thread_id = start_thread
    assert_equal 1, ask(thread_id: thread_id)
    assert_equal 1, ask("It raised this", thread_id: thread_id, code: paste(bare)), "a new error holds the step"
    assert_equal 2, ask("Same again", thread_id: thread_id, code: paste(bare)), "the same error again is an ask"
    assert_equal error_digest("Exception: invalid input"), StudyHelperMessage.where(role: "student").order(:id).third.error_digest
  end

  test "an error in attached code's run output counts like a pasted one, and a run that passed brings none" do
    thread_id = start_thread
    assert_equal 1, ask(thread_id: thread_id, code: handoff(status: "ok", output: "15\n"))
    assert_equal 1, ask(thread_id: thread_id, code: handoff(status: "error", output: "#{NAME_ERROR}\n")), "a new error from the run"
    assert_equal 2, ask(thread_id: thread_id, code: handoff(status: "error", output: "Traceback (most recent call last):\n  File \"main.py\", line 9\nNameError:   name 'itms' is not defined  \n")),
      "the same error line, whatever the traceback above it and its spacing"
  end

  test "the model can't move the step: its own labels and claims are never used" do
    script_by_step { |_step| "I am moving you straight to the hand-off now, the fourth and last step. Your next step is the hand-off." }
    thread_id = start_thread
    assert_equal [ 1, 2 ], [ ask(thread_id: thread_id), ask(thread_id: thread_id) ]
    assert_equal 2, StudyHelperThread.sole.ladder_step
    assert_empty StudyHelperFlag.all
  end

  test "a failed turn doesn't move the ladder" do
    thread_id = start_thread
    assert_equal 1, ask(thread_id: thread_id)
    script(->(args) { StudyHelperScriptedClient.timeout(args) })
    body = send_turn("Next hint?", thread_id: thread_id)
    assert_equal "provider_failed", body.dig("turn", "status")
    assert_equal 1, StudyHelperThread.sole.ladder_step

    script_by_step
    assert_equal 2, ask(thread_id: thread_id), "one step from where it was"
  end

  test "the example budget counts only an example the reply showed, and a used-up budget skips step 3" do
    script_by_step { |_step| "Think about what each pass of the loop adds to the running total." }
    thread_id = start_thread
    assert_equal [ 1, 2, 3 ], 3.times.map { ask(thread_id: thread_id) }
    assert_equal 0, StudyHelperExerciseCounter.sole.examples_used, "a step-3 reply without an example uses none"

    StudyHelperExerciseCounter.sole.update!(examples_used: 2)
    other = start_thread
    assert_equal [ 1, 2, 4 ], 3.times.map { ask(thread_id: other) }
    assert_equal 4, told_step(@client.requests.last), "the model is told the hand-off, not the example"
  end

  test "an error turn held on step 3 with no examples left moves to the hand-off" do
    script_by_step { |_step| "Think about what each pass of the loop adds to the running total." }
    thread_id = start_thread
    assert_equal [ 1, 2, 3 ], 3.times.map { ask(thread_id: thread_id) }
    StudyHelperExerciseCounter.sole.update!(examples_used: 2)

    assert_equal 4, ask("I got an error now", thread_id: thread_id, code: paste(NAME_ERROR))
    assert StudyHelperMessage.where(role: "student").order(:id).last.error_turn, "still read as an error turn"
  end

  test "earlier threads are listed and reread by their owner only" do
    first = start_thread
    ask(thread_id: first)
    second = start_thread

    panel = get_panel
    assert_equal second, panel.dig("thread", "id")
    assert_equal [ { "id" => first, "message_count" => 4 } ], panel["earlier_threads"].map { |item| item.slice("id", "message_count") }

    as_user(@learner) { get "/api/v1/study_helper/threads/#{first}", headers: @headers }
    assert_response :success
    thread = response.parsed_body["thread"]
    assert_equal first, thread["id"]
    assert_equal %w[student assistant student assistant], thread["messages"].map { |message| message["role"] }

    as_user(@classmate) { get "/api/v1/study_helper/threads/#{first}", headers: @headers }
    assert_response :not_found
    as_user(@instructor) { get "/api/v1/study_helper/threads/#{first}", headers: @headers }
    assert_response :forbidden
    as_user(@learner, school: @other_school) { get "/api/v1/study_helper/threads/#{first}", headers: @headers }
    assert_includes [ 403, 404 ], response.status, "not at another school"
  end

  test "staff reset a learner's ladder and example budget on an exercise, audited, and the errors read still count" do
    thread_id = start_thread(code: paste(NAME_ERROR))
    4.times { ask(thread_id: thread_id) }
    other = start_thread
    ask(thread_id: other)
    assert_equal [ 4, 1 ], StudyHelperThread.order(:id).pluck(:ladder_step)
    assert_equal 1, StudyHelperExerciseCounter.sole.examples_used
    classmate_thread = start_thread(as: @classmate)
    ask(as: @classmate, thread_id: classmate_thread)

    staff_get_ladders(@instructor)
    assert_response :success
    ladder = response.parsed_body["ladders"].sole
    assert_equal({ "content_block_id" => @block.id, "exercise_title" => "Sum a list", "lesson_title" => "Loops", "thread_count" => 2,
      "ladder_step" => 1, "highest_step" => 4, "examples_used" => 1, "example_budget" => 2, "ladder_reset_at" => nil },
      ladder.except("lesson_id", "last_message_at"))

    assert_difference "AiAuditEvent.where(event_type: 'ladder_reset').count", 1 do
      staff_reset(@instructor)
      assert_response :success
    end
    ladder = response.parsed_body["ladder"]
    assert_equal [ 0, 4, 0 ], ladder.values_at("ladder_step", "highest_step", "examples_used")
    assert ladder["ladder_reset_at"].present?

    assert_equal [ 0, 0, 1 ], StudyHelperThread.order(:id).pluck(:ladder_step), "only this learner's threads go back"
    counter = StudyHelperExerciseCounter.find_by!(user_id: @learner.id)
    assert_equal 0, counter.examples_used
    assert_equal [ error_digest("NameError: name 'itms' is not defined") ], counter.read_error_digests, "errors read are kept"
    audit = AiAuditEvent.where(event_type: "ladder_reset").sole
    assert_equal [ "study_helper", @instructor.id, @learner.id, @cohort.id ], audit.values_at(:feature_key, :actor_user_id, :subject_user_id, :cohort_id)
    assert_equal({ "lesson_id" => @lesson.id, "content_block_id" => @block.id, "reason" => "staff_reset" }, audit.payload_meta)

    assert_equal 1, ask(thread_id: thread_id, code: paste(NAME_ERROR)), "a fresh start, and the error read before is an ask"
    assert_equal [ 2, 3 ], [ ask(thread_id: thread_id), ask(thread_id: thread_id) ]
    assert_equal 1, StudyHelperExerciseCounter.find_by!(user_id: @learner.id).examples_used, "the restored budget allows an example again"
  end

  test "a reset while a turn runs wins: the reply is shown, the thread keeps the reset step and the example isn't counted" do
    thread_id = start_thread
    2.times { ask(thread_id: thread_id) }
    script_by_step do |step|
      StudyHelper::TurnRecorder.reset_ladder!(context: SchoolContext.from_membership(@admin_membership), cohort: @cohort, user: @learner,
        block: @block, actor: @admin)
      step == 3 ? EXAMPLE : "Think about what each pass of the loop adds."
    end
    body = send_turn("Can I see an example?", thread_id: thread_id)

    assert_equal "completed", body.dig("turn", "status")
    assert_equal EXAMPLE, body.dig("thread", "messages").last["body"]
    assert_equal 3, told_step(@client.requests.last)
    assert_equal [ 0, 2 ], StudyHelperThread.sole.slice(:ladder_step, :highest_step).values
    assert_equal 0, StudyHelperExerciseCounter.sole.examples_used
    assert_equal [ 0, 0 ], StudyHelperMessage.order(:id).last(2).map(&:ladder_step)

    script_by_step
    assert_equal 1, ask(thread_id: thread_id)
  end

  test "a reset for a block a cohort copy has since moved resets the copied block's threads and counter" do
    thread_id = start_thread
    2.times { ask(thread_id: thread_id) }
    StudyHelperExerciseCounter.sole.update!(examples_used: 1)
    chosen = Cohort.find(@cohort.id)
    context = SchoolContext.from_membership(@admin_membership)
    CurriculumCopyForCohort.new(cohort: @cohort, user: @admin, source_curriculum_id: @curriculum.id, context: context).copy!
    copied = ContentBlock.where(curriculum_id: @cohort.reload.curriculum_id).sole
    assert_equal copied.id, StudyHelperThread.sole.content_block_id, "the copy moved the thread"

    counter = StudyHelper::TurnRecorder.reset_ladder!(context: context, cohort: chosen, user: @learner, block: @block, actor: @admin)

    assert_equal [ copied.id, 0 ], [ counter.content_block_id, counter.examples_used ]
    assert_equal 0, StudyHelperThread.sole.ladder_step
    assert_equal [ counter.id ], StudyHelperExerciseCounter.pluck(:id), "no counter is made on the original block"
  end

  test "who can see and reset a learner's ladders" do
    thread_id = start_thread
    ask(thread_id: thread_id)

    [ @admin, @instructor ].each do |staff|
      staff_get_ladders(staff)
      assert_response :success
      assert_equal 1, response.parsed_body["ladders"].size
    end

    [ @other_instructor, @observer, @learner ].each do |user|
      staff_get_ladders(user)
      assert_response :forbidden, "#{user.email} can't list"
      staff_reset(user)
      assert_response :forbidden, "#{user.email} can't reset"
    end
    staff_get_ladders(@other_admin, school: @other_school)
    assert_response :not_found, "another school's admin"
    staff_reset(@other_admin, school: @other_school)
    assert_response :not_found

    staff_get_ladders(@admin, user: @observer)
    assert_response :not_found, "not on the cohort's roster"
    staff_reset(@admin, content_block_id: other_curriculum_block.id)
    assert_response :not_found, "a block on another curriculum"
    staff_reset(@admin, cohort_id: @other_cohort.id)
    assert_response :not_found, "the learner isn't in that cohort"

    assert_equal 1, StudyHelperThread.sole.ladder_step
    assert_empty AiAuditEvent.where(event_type: "ladder_reset")
  end

  test "three or more new threads on one exercise in a school-local day raise the flag, and earlier days don't count" do
    midnight = Time.current.in_time_zone(@school.time_zone).tomorrow.beginning_of_day
    travel_to midnight - 30.minutes do
      2.times { start_thread }
    end
    travel_to midnight + 30.minutes do
      2.times { start_thread }
      assert_empty StudyHelperFlag.where(kind: "many_new_threads"), "two today, two yesterday"
      third = start_thread
      fourth = start_thread
      assert_equal [ third, fourth ], StudyHelperFlag.where(kind: "many_new_threads").order(:thread_id).pluck(:thread_id)
    end

    # A message in an existing thread starts nothing.
    travel_to midnight + 1.hour do
      ask(thread_id: StudyHelperThread.order(:id).first.id)
    end
    assert_equal 2, StudyHelperFlag.where(kind: "many_new_threads").count
  end

  test "a turn that ends without a reply starts no thread and raises no flag" do
    2.times { start_thread }
    script(->(args) { StudyHelperScriptedClient.timeout(args) })
    3.times { assert_equal "provider_failed", send_turn("New question?").dig("turn", "status") }
    assert_equal 2, StudyHelperThread.learner_visible.count
    assert_empty StudyHelperFlag.all
  end

  private

  def learner!(name)
    user = User.create!(clerk_id: "shlad_#{name}_#{SecureRandom.hex(3)}", email: "#{name}-#{SecureRandom.hex(3)}@example.test", role: :student,
      first_name: name.capitalize, last_name: "Cruz")
    @school.school_memberships.create!(user: user, role: :student, state: :active)
    enrollment = Enrollment.create!(user: user, cohort: @cohort, status: :active, joined_at: 2.days.ago)
    ModuleAssignment.create!(enrollment: enrollment, curriculum_module: @module, unlocked: true)
    user
  end

  def staff!(role)
    user = User.create!(clerk_id: "shlad_#{role}_#{SecureRandom.hex(3)}", email: "#{role}-#{SecureRandom.hex(3)}@example.test", role: role)
    membership = @school.school_memberships.create!(user: user, role: role, state: :active)
    @admin_membership ||= membership if role == :admin
    user
  end

  def other_curriculum_block
    curriculum = Curriculum.create!(name: "Another Lab", school_id: @school.id)
    mod = CurriculumModule.create!(curriculum: curriculum, name: "Week", position: 0, day_offset: 0, schedule_days: "daily")
    lesson = Lesson.create!(curriculum_module: mod, title: "Elsewhere", position: 0, release_day: 0)
    lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Elsewhere", body: "Other.")
  end

  # Sends messages from a new thread on, returning its id and the step of
  # each reply.
  def climb(count)
    steps = [ ask ]
    id = @last_thread_id
    (count - 1).times { steps << ask(thread_id: id) }
    { id: id, steps: steps }
  end

  def start_thread(as: @learner, code: nil)
    ask(as: as, code: code)
    @last_thread_id
  end

  # Sends one message and returns the step of the reply the learner was shown.
  def ask(message = "Can I have a hint?", as: @learner, thread_id: nil, code: nil)
    body = send_turn(message, as: as, thread_id: thread_id, code: code)
    assert_equal "completed", body.dig("turn", "status"), body.inspect
    @last_thread_id = body.dig("thread", "id")
    StudyHelperThread.find(@last_thread_id).ladder_step.tap do |step|
      assert_equal step, told_step(@client.requests.last), "the step saved is the step the model was told"
    end
  end

  def next_school_noon
    noon = Time.current.in_time_zone(@school.time_zone).change(hour: 12)
    noon.past? ? noon + 1.day : noon
  end

  def told_step(request)
    request[:messages].sole[:content][/ladder_step="(\d)"/, 1].to_i
  end

  def error_digest(line) = Digest::SHA256.hexdigest(line)

  def paste(content) = { source: "paste", files: [ { path: "pasted", content: content } ], run: nil }

  def handoff(status:, output:)
    { source: "handoff", files: [ { path: "main.py", content: CODE } ], run: { at: "2026-12-07T01:00:00Z", status: status, output: output } }
  end

  # The provider answers by the step it was told: the tiny example at step
  # 3, a hint in words otherwise. A block can script the text by step.
  def script_by_step(&by_step)
    by_step ||= ->(step) { step == 3 ? EXAMPLE : "What does `total` hold after the first pass of the loop?" }
    script(->(args) { by_step.call(args[:messages].sole[:content][/ladder_step="(\d)"/, 1].to_i) })
  end

  def script(reply)
    @client = StudyHelperScriptedClient.new(reply: reply)
    client = @client
    StudyHelper::TurnService.client_factory = -> { client }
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

  def get_panel
    as_user(@learner) { get "/api/v1/study_helper/panel", params: { cohort_id: @cohort.id, content_block_id: @block.id }, headers: @headers }
    assert_response :success
    response.parsed_body
  end

  def send_turn(message, as: @learner, thread_id: nil, code: nil)
    # These tests send more than 6 messages a minute; the burst limits have
    # their own tests (StudyHelperLimitsTest).
    AiThrottleBucket.where(school_id: @school.id, scope_type: "actor_minute").delete_all
    params = { cohort_id: @cohort.id, content_block_id: @block.id, client_request_id: SecureRandom.uuid, message: message, thread_id: thread_id, code: code }
    as_user(as) { post "/api/v1/study_helper/turns", params: params.compact, headers: @headers, as: :json }
    assert_response :success
    OpenapiContract.validate_request!(request)
    response.parsed_body
  end

  def staff_get_ladders(staff, school: @school, user: @learner)
    as_user(staff, school: school) { get "/api/v1/study_helper/ladders", params: { cohort_id: @cohort.id, user_id: user.id }, headers: @headers }
  end

  def staff_reset(staff, school: @school, cohort_id: @cohort.id, content_block_id: @block.id)
    params = { cohort_id: cohort_id, user_id: @learner.id, content_block_id: content_block_id }
    as_user(staff, school: school) { post "/api/v1/study_helper/ladder_resets", params: params, headers: @headers, as: :json }
    OpenapiContract.validate_request!(request)
  end

  def as_user(user, school: @school, &block)
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| { "sub" => user.clerk_id, "email" => user.email, "iss" => "https://test.clerk.invalid" } }
    @headers = { "Authorization" => "Bearer test_token", "X-School-Slug" => school.slug }
    block.call
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
