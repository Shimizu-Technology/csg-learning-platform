require "test_helper"
require_relative "../support/course_package_fixture"
require_relative "../support/study_helper_scripted_client"
require "minitest/mock"

# End-to-end verification of curriculum copy ("Make a copy for this cohort")
# and course package import for the AI study helper (p1.36 / #706).
#
# Exercises the real API endpoints and services (CurriculumCopyForCohort,
# CoursePackageImporter, LessonBlockEditor, StudyHelperGateRecording,
# StudyHelperBlockCheckRecording, StudyHelper::TurnService, AskLeon,
# HelpRequestLinksController, DmCardsController and MessageSource) with the
# provider scripted at the transport boundary (StudyHelperScriptedClient).
class StudyHelperCopyImportE2eTest < ActionDispatch::IntegrationTest
  include CoursePackageFixture

  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID ANTHROPIC_API_KEY].freeze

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
  STARTER_CODE = "prices = [4.50, 2.25, 7.00, 3.10, 9.99]\ntotal = 0\n# your loop here\n".freeze
  STUCK_BOX = "<details><summary>Stuck? One way to write it</summary>Start the total at zero, then add each price to it.</details>".freeze
  EXERCISE_BODY = "Loop over `prices` and add each price to the running `total`, then print the `total`.\n\n#{STUCK_BOX}".freeze
  SECOND_STUCK = "<details><summary>Stuck?</summary>Count each item starting from zero.</details>".freeze
  SECOND_BODY = "Count each item in `items`.\n\n#{SECOND_STUCK}".freeze
  SECOND_SOLUTION = "def count_items(items):\n    count = 0\n    for item in items:\n        count = count + 1\n    return count".freeze
  FINAL_SOLUTION = "def summarize(expenses):\n    totals = {}\n    for name, amount in expenses:\n        totals[name] = totals.get(name, 0) + amount\n    return totals".freeze
  FINAL_BODY = "Summarize expenses by name.\n\n<details><summary>Stuck?</summary>Use a dictionary to accumulate each category.</details>".freeze

  WORDS = "What does your loop print on its first pass? Print it and check.".freeze
  CORRECTED = "Look at what happens on each pass of your loop. Does the value keep what it had, or start over?".freeze
  FIRST_EXAMPLE = "Here's a tiny example that isn't your exercise:\n\n```python\nif item > 3:\n    print(item)\n```\n".freeze
  SECOND_EXAMPLE = "Here's a tiny example that isn't your exercise:\n\n```python\ncost = cost + item * 2\n```\n".freeze
  SMALL_EXAMPLE = "Here's a tiny example with other names:\n```python\ncolors = [\"red\", \"blue\"]\nfor color in colors:\n    print(color)\n```\nTry the same pattern with your own list.".freeze
  NAME_ERROR = "Traceback (most recent call last):\n  File \"main.py\", line 2, in <module>\n    for price in prces:\nNameError: name 'prces' is not defined".freeze

  HELPER_DATA_MODELS = [
    StudyHelperThread,
    StudyHelperMessage,
    StudyHelperTurn,
    StudyHelperExerciseCounter,
    StudyHelperFlag,
    StudyHelperHelpRequestLink,
    StudyHelperReviewMark,
    StudyHelperAlertWindow,
    StudyHelperReadiness,
    StudyHelperDisclosureAck,
    StudyHelperBlockCheck,
    StudyHelperGateRecord
  ].freeze

  setup do
    travel_to Time.utc(2026, 12, 12, 2, 0, 0)
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    @original_factory = StudyHelper::TurnService.client_factory
    CsgSchoolBootstrap.new(apply: true).run unless School.csg

    @school = School.create!(slug: "sh-e2e-#{SecureRandom.hex(3)}", name: "Copy Import School", time_zone: School.csg.time_zone)
    @other_school = School.create!(slug: "sh-e2e-b-#{SecureRandom.hex(3)}", name: "Other School", time_zone: School.csg.time_zone)
    [ @school, @other_school ].each do |school|
      SchoolCommunityPolicy.create!(
        school: school,
        version: "2026-12-01",
        privacy_url: "https://#{school.slug}.example.test/privacy",
        terms_url: "https://#{school.slug}.example.test/terms",
        deletion_url: "https://#{school.slug}.example.test/deletion"
      )
    end
    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@school.slug},#{@other_school.slug}"

    @owner = member!(:admin, @school, first_name: "Leon", last_name: "Owner")
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s
    @admin = member!(:admin, @school, first_name: "Maya", last_name: "Admin")
    @instructor = member!(:instructor, @school, first_name: "Leon", last_name: "Teacher")
    @other_instructor = member!(:instructor, @school, first_name: "Sam", last_name: "Other")
    @other_admin = member!(:admin, @other_school, first_name: "Other", last_name: "Admin")
    @observer = observer!(@school)

    @curriculum = Curriculum.create!(name: "Python Fundamentals", school_id: @school.id, status: :active)
    @module = CurriculumModule.create!(curriculum: @curriculum, name: "Week 1", position: 0, day_offset: 0, schedule_days: "daily")
    @intro_lesson = Lesson.create!(curriculum_module: @module, title: "Variables", position: 0, release_day: 0)
    @intro_lesson.content_blocks.create!(block_type: :text, position: 0, title: "About variables", body: "Variables hold values.")
    @lesson = Lesson.create!(curriculum_module: @module, title: "Loops", position: 1, release_day: 0)
    @fixture_block = @lesson.content_blocks.create!(
      block_type: :exercise, position: 0, title: "Add up the prices",
      study_helper_setting: :hints_on, body: EXERCISE_BODY, solution: SOLUTION,
      submission_config: { "runner" => { "starter_code" => STARTER_CODE } }
    )
    @checked_block = @lesson.content_blocks.create!(
      block_type: :code_challenge, position: 1, title: "Count items",
      study_helper_setting: :hints_on, body: SECOND_BODY, solution: SECOND_SOLUTION
    )
    @unset_block = @lesson.content_blocks.create!(
      block_type: :exercise, position: 2, title: "Unset exercise",
      study_helper_setting: :not_set, body: "Practice on your own.", solution: "print('hi')"
    )
    @project_lesson = Lesson.create!(curriculum_module: @module, title: "Final Project", position: 2, release_day: 0)
    @final_block = @project_lesson.content_blocks.create!(
      block_type: :exercise, position: 0, title: "Expense summary",
      study_helper_setting: :no_ai_help, study_helper_final_project: true,
      body: FINAL_BODY, solution: FINAL_SOLUTION
    )

    @cohort_a = Cohort.create!(name: "Cohort A", curriculum: @curriculum, school_id: @school.id, start_date: Date.current - 7, status: :active, course_delivery: :guided)
    @cohort_b = Cohort.create!(name: "Cohort B", curriculum: @curriculum, school_id: @school.id, start_date: Date.current - 7, status: :active, course_delivery: :guided)
    assignment = CohortInstructorAssignment.create!(user: @instructor, cohort: @cohort_a, school_id: @school.id)
    assignment.set_lesson_editing!(true, by: @admin)
    CohortInstructorAssignment.create!(user: @other_instructor, cohort: @cohort_b, school_id: @school.id)
    @cohort_a.update!(support_instructor: @instructor)
    @cohort_b.update!(support_instructor: @other_instructor)

    @ana = learner!("ana", @cohort_a)
    @ben = learner!("ben", @cohort_a)
    @cam = learner!("cam", @cohort_b)

    enable_school_study_helper!
    record_gate_and_checks!(@curriculum, fixture: @fixture_block, checked: @checked_block)
    opt_in_cohorts!(@cohort_a, @cohort_b)
    prepare_learners!(@ana, @ben, @cam)

    script(WORDS)
  end

  teardown do
    StudyHelper::TurnService.client_factory = @original_factory
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
    travel_back
  end

  # Row 1: Copy keeps the helper ready ----------------------------------------

  test "copying a cohort carries block settings, final-project mark, fingerprints, block checks and the running gate record so an unmodified copy serves the helper with no rerun" do
    older_version_set = StudyHelper::VersionSet.current.merge("prompt_version" => "older").freeze
    older_digest = StudyHelper::VersionSet.digest(older_version_set)
    older_gate = StudyHelperGateRecord.create!(
      school_id: @school.id, curriculum: @curriculum, version_set: older_version_set,
      version_set_digest: older_digest, report: { "note" => "old" }, approved_at: 1.day.ago, recorded_by_user: @owner
    )
    StudyHelperBlockCheck.create!(
      school_id: @school.id, curriculum: @curriculum, content_block: @fixture_block, gate_record: older_gate,
      kind: "gate_fixture", version_set_digest: older_digest,
      fingerprint: StudyHelper::BlockFingerprint.for(@fixture_block), fingerprint_version: StudyHelper::BlockFingerprint::VERSION,
      passed: true, recorded_at: 1.day.ago
    )
    StudyHelperBlockCheck.create!(
      school_id: @school.id, curriculum: @curriculum, content_block: @checked_block, kind: "block_check",
      version_set_digest: older_digest, fingerprint: StudyHelper::BlockFingerprint.for(@checked_block),
      fingerprint_version: StudyHelper::BlockFingerprint::VERSION, passed: true, recorded_at: 1.day.ago
    )

    copy_body = copy_cohort!(@cohort_a, actor: @instructor)
    copy_curriculum = Curriculum.find(copy_body.dig("copy_curriculum", "id"))
    copied_lesson = Lesson.find(copy_body.dig("lesson_ids", @lesson.id.to_s))
    copied_blocks = copied_lesson.content_blocks.index_by(&:title)
    copied_fixture = copied_blocks.fetch("Add up the prices")
    copied_checked = copied_blocks.fetch("Count items")
    copied_unset = copied_blocks.fetch("Unset exercise")
    copied_final = copy_curriculum.study_helper_final_project_block

    # Block settings, final-project mark, fingerprints.
    assert_equal "hints_on", copied_fixture.study_helper_setting
    assert_equal "hints_on", copied_checked.study_helper_setting
    assert_equal "not_set", copied_unset.study_helper_setting
    assert_equal "no_ai_help", copied_final.study_helper_setting
    assert copied_final.study_helper_final_project
    assert_equal StudyHelper::BlockFingerprint.for(@fixture_block), StudyHelper::BlockFingerprint.for(copied_fixture)
    assert_equal StudyHelper::BlockFingerprint.for(@checked_block), StudyHelper::BlockFingerprint.for(copied_checked)

    # Running gate record & block checks copied; older version set left on source.
    assert StudyHelperGateRecord.current?(copy_curriculum)
    refute StudyHelperGateRecord.current?(copy_curriculum, version_set: older_version_set)
    assert StudyHelper::CourseReadiness.check(copy_curriculum).ok?
    assert_equal 1, StudyHelperGateRecord.where(curriculum_id: copy_curriculum.id).count
    assert_equal 2, StudyHelperBlockCheck.where(curriculum_id: copy_curriculum.id).count
    assert_equal({ "study_helper_gate_records" => 1, "study_helper_block_checks" => 2 },
      copy_body.fetch("counts").slice("study_helper_gate_records", "study_helper_block_checks"))
    assert_equal 2, StudyHelperGateRecord.where(curriculum_id: @curriculum.id).count, "source keeps both gate records"

    # Staff editor read and learner lesson read both show ready without any rerun.
    staff_blocks = read_lesson(@instructor, copied_lesson).fetch("content_blocks").index_by { |b| b["id"] }
    assert_equal "passed", staff_blocks.fetch(copied_fixture.id)["study_helper_check"]
    assert_equal "passed", staff_blocks.fetch(copied_checked.id)["study_helper_check"]
    assert_nil staff_blocks.fetch(copied_unset.id)["study_helper_check"]

    learner_blocks = read_lesson(@ana, copied_lesson, cohort: @cohort_a).fetch("content_blocks").index_by { |b| b["id"] }
    assert_equal "available", learner_blocks.fetch(copied_fixture.id)["study_helper_panel"]
    assert_equal "available", learner_blocks.fetch(copied_checked.id)["study_helper_panel"]
    assert_equal "unavailable", learner_blocks.fetch(copied_unset.id)["study_helper_panel"]

    # Both copied blocks serve real helper turns with no rerun.
    [ copied_fixture, copied_checked ].each do |block|
      panel = get_panel(@ana, cohort: @cohort_a, block: block)
      assert_equal true, panel.fetch("available"), block.title
      turn_body = send_turn(@ana, cohort: @cohort_a, block: block, message: "Why is my total wrong?")
      assert_equal "completed", turn_body.dig("turn", "status"), block.title
      assert_equal WORDS, turn_body.dig("thread", "messages").last.fetch("body"), block.title
    end

    # Cohort B on the shared source curriculum still serves the helper untouched.
    source_turn = send_turn(@cam, cohort: @cohort_b, block: @fixture_block, message: "Where should I start?")
    assert_equal "completed", source_turn.dig("turn", "status")
  end

  test "copying a cohort whose Stuck? box links to another lesson in the course rewrites the link and keeps the unmodified copy passing" do
    # Put an internal lesson link inside the Stuck? box of BOTH a gate_fixture block and a block_check block.
    @fixture_block.update!(
      body: "Loop over `prices` and add each price to the running `total`, then print the `total`.\n\n" \
            "<details><summary>Stuck? One way to write it</summary>Review [Variables](/lessons/#{@intro_lesson.id}), then start total at zero.</details>"
    )
    StudyHelperGateRecord.where(curriculum_id: @curriculum.id).destroy_all
    StudyHelperBlockCheck.where(curriculum_id: @curriculum.id).delete_all
    @checked_block.update!(
      body: "Count each item in `items`.\n\n<details><summary>Stuck?</summary>Review [Variables](/lessons/#{@intro_lesson.id}) first.</details>"
    )
    record_gate_and_checks!(@curriculum, fixture: @fixture_block, checked: @checked_block)

    stale_block = @lesson.content_blocks.create!(
      block_type: :exercise, position: 3, title: "Already stale exercise",
      study_helper_setting: :hints_on,
      body: "Print values.\n\n<details><summary>Stuck?</summary>Check [Variables](/lessons/#{@intro_lesson.id}).</details>",
      solution: "print(items)"
    )
    StudyHelperBlockCheckRecording.new(curriculum: @curriculum, user: @owner).record!(
      content_block_id: stale_block.id, version_set: StudyHelper::VersionSet.current,
      fingerprint: StudyHelper::BlockFingerprint.for(stale_block),
      fingerprint_version: StudyHelper::BlockFingerprint::VERSION, passed: true, report: check_report
    )
    # Edit stale_block after recording its check so it is paused BEFORE the copy.
    stale_block.update!(body: stale_block.body.sub("Check [Variables]", "Re-read [Variables]"))
    assert_equal "answer_changed", StudyHelper::BlockCheckStatus.for_blocks([ stale_block ]).fetch(stale_block.id)

    copy_body = copy_cohort!(@cohort_a, actor: @instructor)
    copied_intro_id = copy_body.dig("lesson_ids", @intro_lesson.id.to_s)
    copied_lesson = Lesson.find(copy_body.dig("lesson_ids", @lesson.id.to_s))
    copied_fixture = copied_lesson.content_blocks.find_by!(title: "Add up the prices")
    copied_checked = copied_lesson.content_blocks.find_by!(title: "Count items")
    copied_stale = copied_lesson.content_blocks.find_by!(title: "Already stale exercise")

    [ copied_fixture, copied_checked ].each do |block|
      assert_includes block.body, "/lessons/#{copied_intro_id}", "internal link inside Stuck? box was rewritten to the copy (#{block.title})"
      assert_equal "passed", StudyHelper::BlockCheckStatus.for_blocks([ block ]).fetch(block.id),
        "rewriting the internal link during an unmodified copy keeps the block check valid (#{block.title})"
      assert_equal true, get_panel(@ana, cohort: @cohort_a, block: block).fetch("available"), block.title
      assert_equal "completed", send_turn(@ana, cohort: @cohort_a, block: block, message: "How do I start?").dig("turn", "status"), block.title
    end

    # Editing the rewritten Stuck? box on the copy still pauses it.
    save_block_editor!(@instructor, copied_lesson, copied_checked => {
      body: copied_checked.body.sub("first.", "carefully.")
    })
    assert_equal "answer_changed", editor_check(@instructor, copied_lesson, copied_checked)
    assert_equal false, get_panel(@ana, cohort: @cohort_a, block: copied_checked).fetch("available")

    assert_equal "answer_changed", StudyHelper::BlockCheckStatus.for_blocks([ copied_stale ]).fetch(copied_stale.id),
      "a block already paused on the source stays paused on the copy"
    assert_equal false, get_panel(@ana, cohort: @cohort_a, block: copied_stale).fetch("available")
  end

  # Row 2: Edits pause --------------------------------------------------------

  test "editing a Stuck? box on the copy pauses that block on the copy without pausing the shared source or other copied blocks" do
    copy_body = copy_cohort!(@cohort_a, actor: @instructor)
    copy_curriculum = Curriculum.find(copy_body.dig("copy_curriculum", "id"))
    copied_lesson = Lesson.find(copy_body.dig("lesson_ids", @lesson.id.to_s))
    copied_fixture = copied_lesson.content_blocks.find_by!(title: "Add up the prices")
    copied_checked = copied_lesson.content_blocks.find_by!(title: "Count items")

    # Editing instructions BEFORE <details> through the block editor keeps the block ready.
    save_block_editor!(@instructor, copied_lesson, copied_fixture => {
      body: "Loop over `prices`, add each price to `total`, and print the final `total`.\n\n#{STUCK_BOX}"
    })
    assert_equal "passed", editor_check(@instructor, copied_lesson, copied_fixture)
    assert_equal true, get_panel(@ana, cohort: @cohort_a, block: copied_fixture).fetch("available")

    # Editing the Stuck? box on the copy pauses that block immediately.
    save_block_editor!(@instructor, copied_lesson.reload, copied_fixture.reload => {
      body: "Loop over `prices`, add each price to `total`, and print the final `total`.\n\n" \
            "<details><summary>Stuck? One way to write it</summary>Start `total` at 0, then add each price one by one.</details>"
    })

    assert_equal "answer_changed", editor_check(@instructor, copied_lesson, copied_fixture)
    assert_equal "passed", editor_check(@instructor, copied_lesson, copied_checked), "other copied blocks stay ready"

    learner_blocks = read_lesson(@ana, copied_lesson, cohort: @cohort_a).fetch("content_blocks").index_by { |b| b["id"] }
    assert_equal "unavailable", learner_blocks.fetch(copied_fixture.id)["study_helper_panel"]
    assert_equal "available", learner_blocks.fetch(copied_checked.id)["study_helper_panel"]

    assert_equal false, get_panel(@ana, cohort: @cohort_a, block: copied_fixture).fetch("available")
    prior_calls = @client.requests.size
    refusal = send_turn(@ana, cohort: @cohort_a, block: copied_fixture, message: "Still stuck", expect: :forbidden)
    assert_equal "unavailable", refusal.fetch("code")
    assert_equal prior_calls, @client.requests.size, "paused block makes no provider call"

    # Shared source block on Cohort B is unaffected and still serves turns.
    assert_equal "passed", editor_check(@admin, @lesson, @fixture_block)
    assert_equal "completed", send_turn(@cam, cohort: @cohort_b, block: @fixture_block, message: "Hint?").dig("turn", "status")

    # Re-checking the edited copied block reopens it on the copy.
    as_user(@owner) do
      post "/api/v1/study_helper/curricula/#{copy_curriculum.id}/block_checks", params: {
        content_block_id: copied_fixture.id,
        version_set: StudyHelper::VersionSet.current,
        fingerprint: StudyHelper::BlockFingerprint.for(copied_fixture.reload),
        fingerprint_version: StudyHelper::BlockFingerprint::VERSION,
        passed: true,
        report: check_report
      }, headers: @headers, as: :json
      assert_response :created
    end
    assert_equal "passed", editor_check(@instructor, copied_lesson, copied_fixture)
    assert_equal "completed", send_turn(@ana, cohort: @cohort_a, block: copied_fixture, message: "Try again").dig("turn", "status")
  end

  # Row 3: Conversations and totals move --------------------------------------

  test "copying a cohort moves its conversations, example allowance, read errors and cumulative code totals to the copy without resetting them" do
    # 1. Ana climbs to step 3 on the shared block, hitting a NameError along the way,
    #    and receives FIRST_EXAMPLE (examples_used = 1, non-empty cumulative digests, 1 read error).
    script_by_step(FIRST_EXAMPLE)
    ana_t0 = send_turn(@ana, cohort: @cohort_a, block: @fixture_block, message: "Where do I start?", code: paste(NAME_ERROR))
    ana_thread_id = ana_t0.dig("thread", "id")
    assert_equal "completed", ana_t0.dig("turn", "status")
    send_turn(@ana, cohort: @cohort_a, block: @fixture_block, message: "Hint 1", thread_id: ana_thread_id)
    send_turn(@ana, cohort: @cohort_a, block: @fixture_block, message: "Hint 2", thread_id: ana_thread_id)
    send_turn(@ana, cohort: @cohort_a, block: @fixture_block, message: "Example please", thread_id: ana_thread_id)

    ana_counter_before = StudyHelperExerciseCounter.find_by!(cohort: @cohort_a, user: @ana, content_block: @fixture_block)
    assert_equal 1, ana_counter_before.examples_used
    refute_empty ana_counter_before.shown_structural_digests
    assert_equal 1, ana_counter_before.read_error_digests.size
    ana_shown_before = [ ana_counter_before.shown_raw_digests.dup, ana_counter_before.shown_structural_digests.dup ]
    ana_errors_before = ana_counter_before.read_error_digests.dup

    # 2. Ben uses BOTH of his examples (examples_used = 2) across two threads before the copy.
    script_by_step(SMALL_EXAMPLE)
    2.times do
      ben_thread_id = send_turn(@ben, cohort: @cohort_a, block: @checked_block, message: "Start").dig("thread", "id")
      3.times { |i| send_turn(@ben, cohort: @cohort_a, block: @checked_block, message: "More #{i}", thread_id: ben_thread_id) }
    end
    ben_counter_before = StudyHelperExerciseCounter.find_by!(cohort: @cohort_a, user: @ben, content_block: @checked_block)
    assert_equal 2, ben_counter_before.examples_used

    # 3. Cam (Cohort B, staying on the shared curriculum) also has a thread and counter.
    cam_thread_id = send_turn(@cam, cohort: @cohort_b, block: @fixture_block, message: "Help on shared").dig("thread", "id")
    cam_counter_before = StudyHelperExerciseCounter.find_by!(cohort: @cohort_b, user: @cam, content_block: @fixture_block)

    # Copy Cohort A.
    copy_body = copy_cohort!(@cohort_a, actor: @instructor)
    copy_curriculum = Curriculum.find(copy_body.dig("copy_curriculum", "id"))
    copied_lesson = Lesson.find(copy_body.dig("lesson_ids", @lesson.id.to_s))
    copied_fixture = copied_lesson.content_blocks.find_by!(title: "Add up the prices")
    copied_checked = copied_lesson.content_blocks.find_by!(title: "Count items")

    # Verify DB remapping: Cohort A moved together, Cohort B stayed on source.
    ana_thread = StudyHelperThread.find(ana_thread_id)
    assert_equal [ copy_curriculum.id, copied_fixture.id, 3 ], [ ana_thread.curriculum_id, ana_thread.content_block_id, ana_thread.ladder_step ]
    ana_counter_before.reload
    assert_equal [ copy_curriculum.id, copied_fixture.id, 1 ], [ ana_counter_before.curriculum_id, ana_counter_before.content_block_id, ana_counter_before.examples_used ]
    assert_equal ana_shown_before, [ ana_counter_before.shown_raw_digests, ana_counter_before.shown_structural_digests ]
    assert_equal ana_errors_before, ana_counter_before.read_error_digests

    ben_counter_before.reload
    assert_equal [ copy_curriculum.id, copied_checked.id, 2 ], [ ben_counter_before.curriculum_id, ben_counter_before.content_block_id, ben_counter_before.examples_used ]

    cam_thread = StudyHelperThread.find(cam_thread_id)
    assert_equal [ @curriculum.id, @fixture_block.id ], [ cam_thread.curriculum_id, cam_thread.content_block_id ]
    assert_equal [ @curriculum.id, @fixture_block.id ], [ cam_counter_before.reload.curriculum_id, cam_counter_before.content_block_id ]

    # Verify panel, staff conversations list, and staff ladders API all point at the copy.
    panel = get_panel(@ana, cohort: @cohort_a, block: copied_fixture)
    assert_equal ana_thread_id, panel.dig("thread", "id")
    assert_equal 8, panel.dig("thread", "messages").size

    as_user(@instructor) do
      get "/api/v1/study_helper/conversations", params: { cohort_id: @cohort_a.id }, headers: @headers
      assert_response :success
      row = response.parsed_body.fetch("conversations").find { |c| c["id"] == ana_thread_id }
      assert_equal [ copied_fixture.id, copied_lesson.id ], [ row.dig("exercise", "content_block_id"), row.dig("exercise", "lesson_id") ]

      get "/api/v1/study_helper/ladders", params: { cohort_id: @cohort_a.id, user_id: @ana.id }, headers: @headers
      assert_response :success
      ladder = response.parsed_body.fetch("ladders").sole
      assert_equal [ copied_fixture.id, copied_lesson.id, 1, 3 ], [ ladder["content_block_id"], ladder["lesson_id"], ladder["examples_used"], ladder["ladder_step"] ]
    end

    # Prove cumulative code totals moved and are enforced on the copy:
    # SECOND_EXAMPLE passes alone, but crosses rule 3 cumulative_limit when combined with FIRST_EXAMPLE from before the copy.
    alone = StudyHelper::ReplyCheck.call(
      reply: SECOND_EXAMPLE, step: 3, examples_left: 1, starter_code: STARTER_CODE,
      protected_blocks: [ { key: "this", solution: SOLUTION, stuck_boxes: StudyHelper::ExerciseText.protected_text(EXERCISE_BODY) } ]
    )
    assert alone.allowed?, "sanity check: SECOND_EXAMPLE passes without prior totals"

    script_by_step(SECOND_EXAMPLE, corrective: CORRECTED)
    ana_new_thread_id = send_turn(@ana, cohort: @cohort_a, block: copied_fixture, message: "Fresh question").dig("thread", "id")
    refute_equal ana_thread_id, ana_new_thread_id
    send_turn(@ana, cohort: @cohort_a, block: copied_fixture, message: "Step 1", thread_id: ana_new_thread_id)
    send_turn(@ana, cohort: @cohort_a, block: copied_fixture, message: "Step 2", thread_id: ana_new_thread_id)
    send_turn(@ana, cohort: @cohort_a, block: copied_fixture, message: "Step 3 example", thread_id: ana_new_thread_id)

    new_thread_messages = StudyHelperThread.find(ana_new_thread_id).messages.order(:id)
    assert_equal %w[blocked corrective], new_thread_messages.last(2).map(&:kind),
      "cumulative code totals moved to the copy and blocked the second example"
    assert_includes new_thread_messages.find_by!(kind: "blocked").check_outcome.fetch("reasons"),
      { "rule" => 3, "code" => "cumulative_limit" }

    # Prove read_error_digests moved: repeating the pre-copy NameError on Ana's pre-copy thread advances the ladder to step 4.
    script(WORDS)
    ana_follow_up = send_turn(@ana, cohort: @cohort_a, block: copied_fixture, message: "Same error", code: paste(NAME_ERROR), thread_id: ana_thread_id)
    assert_equal "completed", ana_follow_up.dig("turn", "status")
    assert_equal 4, StudyHelperThread.find(ana_thread_id).ladder_step, "already-read error does not hold the step after copy"

    # Prove Ben's exhausted example allowance moved and was NOT reset: a new thread skips step 3 (0 -> 1 -> 2 -> 4).
    script_by_step(SMALL_EXAMPLE)
    ben_steps = []
    ben_new_thread_id = nil
    4.times do |i|
      res = send_turn(@ben, cohort: @cohort_a, block: copied_checked, message: "After copy #{i}", thread_id: ben_new_thread_id)
      ben_new_thread_id ||= res.dig("thread", "id")
      ben_steps << StudyHelperThread.find(ben_new_thread_id).ladder_step
    end
    assert_equal [ 0, 1, 2, 4 ], ben_steps, "example allowance carried over without resetting, so step 3 is skipped"
    assert_equal 2, StudyHelperExerciseCounter.find_by!(cohort: @cohort_a, user: @ben, content_block: copied_checked).examples_used
  end

  test "a turn in flight when a cohort copy commits resolves the copied block through the redirect and lands on the copy" do
    # Start a conversation before the copy, then run the copy while the next turn's provider call is in flight.
    initial = send_turn(@ana, cohort: @cohort_a, block: @fixture_block, message: "Before copy")
    thread_id = initial.dig("thread", "id")

    copied_curriculum_id = nil
    instructor_ctx = SchoolContext.from_membership(@school.school_memberships.find_by!(user: @instructor))
    script(lambda do |_args|
      result = CurriculumCopyForCohort.new(
        cohort: @cohort_a, user: @instructor, source_curriculum_id: @curriculum.id, context: instructor_ctx
      ).copy!
      copied_curriculum_id = result.copy.copy_curriculum_id
      WORDS
    end)

    res = send_turn(@ana, cohort: @cohort_a, block: @fixture_block, message: "Sent during copy", thread_id: thread_id)
    assert_equal "completed", res.dig("turn", "status")
    assert_equal thread_id, res.dig("thread", "id")
    assert_equal 4, res.dig("thread", "messages").size

    copied_block = ContentBlock.where(curriculum_id: copied_curriculum_id).find_by!(title: @fixture_block.title)
    thread = StudyHelperThread.find(thread_id)
    counter = StudyHelperExerciseCounter.find_by!(cohort: @cohort_a, user: @ana, content_block: copied_block)
    assert_equal [ copied_curriculum_id, copied_block.id, 4 ], [ thread.curriculum_id, thread.content_block_id, thread.message_count ]
    assert_equal [ copied_curriculum_id, copied_block.id ], [ counter.curriculum_id, counter.content_block_id ]
  end

  # Row 4: Links keep working -------------------------------------------------

  test "help-request links to conversations still open after the copy with the same permission rules and follow-up continuity" do
    thread_id = send_turn(@ana, cohort: @cohort_a, block: @fixture_block, message: "Stuck before copy").dig("thread", "id")

    as_user(@ana) do
      post "/api/v1/study_helper/ask_leon", params: {
        cohort_id: @cohort_a.id,
        content_block_id: @fixture_block.id,
        thread_id: thread_id,
        message: "I'm still stuck on Add up the prices after the hints.",
        client_request_id: "e2e-ask-1"
      }, headers: @headers, as: :json
      assert_response :created
    end
    help_request = HelpRequest.find(response.parsed_body.dig("help_request", "id"))
    link = StudyHelperHelpRequestLink.find_by!(help_request: help_request, thread_id: thread_id)

    copy_body = copy_cohort!(@cohort_a, actor: @instructor)
    copied_lesson = Lesson.find(copy_body.dig("lesson_ids", @lesson.id.to_s))
    copied_fixture = copied_lesson.content_blocks.find_by!(title: "Add up the prices")

    # Help request context moved to the copied block and lesson path.
    help_request.reload
    assert_equal copied_fixture.id, help_request.context_id
    assert_equal "/lessons/#{copied_lesson.id}?cohort_id=#{@cohort_a.id}#block-#{copied_fixture.id}", help_request.context_path

    # Assigned instructor and school admin still see the link and open both the conversation and transcript.
    AiAuditEvent.where(event_type: "conversation_read").delete_all
    [ @instructor, @admin ].each do |staff|
      as_user(staff) do
        get "/api/v1/help_requests/#{help_request.id}", headers: @headers
        assert_response :success
        links_json = response.parsed_body.dig("help_request", "conversation_links")
        assert_equal [ [ link.id, "available" ] ], links_json.map { |item| [ item["id"], item["state"] ] }

        get "/api/v1/study_helper/help_request_links/#{link.id}", headers: @headers
        assert_response :success
        convo = response.parsed_body.fetch("conversation")
        assert_equal thread_id, convo.fetch("id")
        assert_equal [ copied_fixture.id, copied_lesson.id ],
          [ convo.dig("exercise", "content_block_id"), convo.dig("exercise", "lesson_id") ]

        get "/api/v1/study_helper/help_request_links/#{link.id}/transcript", headers: @headers
        assert_response :success
        assert_includes response.parsed_body.fetch("transcript"), "Stuck before copy"
      end
    end

    events = AiAuditEvent.where(event_type: "conversation_read").order(:id).to_a
    assert_equal 4, events.size
    assert_equal %w[help_request_link transcript_copy help_request_link transcript_copy],
      events.map { |event| event.payload_meta["access_path"] }
    assert events.all? { |event| event.payload_meta["content_block_id"] == copied_fixture.id && event.payload_meta["lesson_id"] == copied_lesson.id }

    # Same permission rules after the copy: other cohort's instructor, other school, learners and observer are refused.
    AiAuditEvent.where(event_type: "conversation_read").delete_all
    [
      [ @other_instructor, @school, :not_found, "other cohort instructor" ],
      [ @other_admin, @other_school, :not_found, "other school admin at own school" ],
      [ @other_admin, @school, :forbidden, "other school admin naming this school" ],
      [ @ana, @school, :forbidden, "owning learner" ],
      [ @ben, @school, :forbidden, "classmate" ],
      [ @observer, @school, :forbidden, "observer" ]
    ].each do |actor, school, expected_status, label|
      as_user(actor, school: school) { get "/api/v1/study_helper/help_request_links/#{link.id}", headers: @headers }
      assert_response expected_status, "show: #{label}"
      as_user(actor, school: school) { get "/api/v1/study_helper/help_request_links/#{link.id}/transcript", headers: @headers }
      assert_response expected_status, "transcript: #{label}"
    end
    assert_empty AiAuditEvent.where(event_type: "conversation_read"), "denied reads log nothing"

    # Learner panel on the copied block finds the open help request, and a follow-up links a second thread to it.
    panel = get_panel(@ana, cohort: @cohort_a, block: copied_fixture)
    assert_equal help_request.id, panel.dig("ask_leon", "open_help_request_id")
    assert_equal "/lessons/#{copied_lesson.id}?cohort_id=#{@cohort_a.id}#block-#{copied_fixture.id}", panel.dig("ask_leon", "exercise_path")

    second_thread_id = send_turn(@ana, cohort: @cohort_a, block: copied_fixture, message: "Second question after copy").dig("thread", "id")
    as_user(@ana) do
      post "/api/v1/study_helper/ask_leon", params: {
        cohort_id: @cohort_a.id,
        content_block_id: copied_fixture.id,
        thread_id: second_thread_id,
        message: "Following up after the copy.",
        client_request_id: "e2e-ask-2"
      }, headers: @headers, as: :json
      assert_response :created
    end
    assert_equal [ "followed_up", help_request.id ], [ response.parsed_body["outcome"], response.parsed_body.dig("help_request", "id") ]
    assert_equal [ thread_id, second_thread_id ].sort, StudyHelperHelpRequestLink.where(help_request: help_request).pluck(:thread_id).sort
  end

  test "DM message sources to conversations still open after the copy with copied lesson paths and the same permission rules" do
    @cohort_a.update!(course_delivery: :self_paced)
    @cohort_b.update!(course_delivery: :self_paced)
    @ana.enrollments.find_by!(cohort: @cohort_a).update!(support_expires_at: 2.weeks.from_now, access_expires_at: 10.months.from_now)
    workspace = @cohort_a.workspace || Workspace.create!(
      name: "Cohort A WS", slug: "ws-#{@cohort_a.id}", workspace_type: :cohort, cohort: @cohort_a, school_id: @school.id
    )

    thread_id = send_turn(@ana, cohort: @cohort_a, block: @fixture_block, message: "Self-paced question before copy").dig("thread", "id")

    as_user(@ana) do
      post "/api/v1/direct_conversations", params: { cohort_id: @cohort_a.id, user_ids: [ @instructor.id ] }, headers: @headers, as: :json
      assert_response :success
    end
    dm_id = response.parsed_body.dig("direct_conversation", "id")

    as_user(@ana) do
      post "/api/v1/direct_conversations/#{dm_id}/messages", params: {
        body: "Still stuck on Add up the prices.",
        client_message_id: "e2e-dm-1",
        source_type: "study_helper_thread",
        source_id: thread_id
      }, headers: @headers, as: :json
      assert_response :created
    end
    message_id = response.parsed_body.dig("message", "id")

    # Also test a multi-member DM so we can verify other_instructor in the same DM is still refused after copy.
    shared_dm = DirectConversation.find_or_create_for!(workspace: workspace, users: [ @instructor, @other_instructor, @ana ])
    shared_message = shared_dm.messages.new(
      school_id: @school.id, author: @ana, body: "Shared DM ref", source_type: "StudyHelperThread", source_id: thread_id
    )
    shared_message.save!(validate: false)

    copy_body = copy_cohort!(@cohort_a, actor: @instructor)
    copied_lesson = Lesson.find(copy_body.dig("lesson_ids", @lesson.id.to_s))
    copied_fixture = copied_lesson.content_blocks.find_by!(title: "Add up the prices")
    expected_learner_path = "/lessons/#{copied_lesson.id}?cohort_id=#{@cohort_a.id}&thread=#{thread_id}#block-#{copied_fixture.id}"

    # DM show endpoint returns the card pointing to the COPIED lesson and block for both learner and instructor.
    [ @ana, @instructor ].each do |reader|
      as_user(reader) do
        get "/api/v1/direct_conversations/#{dm_id}", headers: @headers
        assert_response :success
        msg = response.parsed_body.fetch("messages").find { |m| m["id"] == message_id }
        source = msg.fetch("source")
        assert_equal({
          "type" => "study_helper_thread",
          "id" => thread_id,
          "title" => "Add up the prices",
          "lesson_id" => copied_lesson.id,
          "cohort_id" => @cohort_a.id,
          "learner_path" => expected_learner_path
        }, source)
      end
    end

    # Learner opening the card's target thread on the copied block sees their conversation.
    panel = get_panel(@ana, cohort: @cohort_a, block: copied_fixture, thread_id: thread_id)
    assert_equal thread_id, panel.dig("thread", "id")

    # Assigned instructor opens the conversation and transcript via dm_cards, audited with copied block & lesson.
    AiAuditEvent.where(event_type: "conversation_read").delete_all
    as_user(@instructor) do
      get "/api/v1/study_helper/dm_cards/#{message_id}", headers: @headers
      assert_response :success
      convo = response.parsed_body.fetch("conversation")
      assert_equal thread_id, convo.fetch("id")
      assert_equal [ copied_fixture.id, copied_lesson.id ],
        [ convo.dig("exercise", "content_block_id"), convo.dig("exercise", "lesson_id") ]

      get "/api/v1/study_helper/dm_cards/#{message_id}/transcript", headers: @headers
      assert_response :success
      assert_includes response.parsed_body.fetch("transcript"), "Self-paced question before copy"
    end
    events = AiAuditEvent.where(event_type: "conversation_read").order(:id).to_a
    assert_equal %w[dm_card transcript_copy], events.map { |event| event.payload_meta["access_path"] }
    assert events.all? { |event| event.payload_meta["content_block_id"] == copied_fixture.id && event.payload_meta["lesson_id"] == copied_lesson.id }

    # Per-viewer card rendering after copy keeps the exact permission rules.
    ctx_for = ->(user, school = @school) { SchoolContext.from_membership(school.school_memberships.find_by!(user: user)) }
    reloaded_message = Message.find(message_id)
    [ @admin, @instructor, @ana ].each do |reader|
      ctx = ctx_for.call(reader)
      card = MessageSource.json(reloaded_message, viewer: reader, preloaded: MessageSource.preload([ reloaded_message ], viewer: reader, context: ctx), context: ctx)
      assert_equal [ thread_id, copied_lesson.id, expected_learner_path ], [ card[:id], card[:lesson_id], card[:learner_path] ], reader.email
      assert_nil card[:unavailable]
    end
    [
      [ @other_instructor, ctx_for.call(@other_instructor), "other cohort instructor" ],
      [ @ben, ctx_for.call(@ben), "classmate" ],
      [ @observer, ctx_for.call(@observer), "observer" ],
      [ @other_admin, ctx_for.call(@other_admin, @other_school), "other school admin" ]
    ].each do |reader, ctx, label|
      card = MessageSource.json(reloaded_message, viewer: reader, preloaded: MessageSource.preload([ reloaded_message ], viewer: reader, context: ctx), context: ctx)
      assert_equal [ MessageSource::UNAVAILABLE_TITLE, nil, nil, true ], [ card[:title], card[:id], card[:learner_path], card[:unavailable] ], label
    end

    # Staff dm_cards endpoint permission rules stay intact after copy.
    AiAuditEvent.where(event_type: "conversation_read").delete_all
    [
      [ @other_instructor, @school, shared_message.id, :not_found, "other cohort instructor in same DM" ],
      [ @admin, @school, message_id, :not_found, "admin not in the DM" ],
      [ @other_admin, @other_school, message_id, :not_found, "other school admin" ],
      [ @ana, @school, message_id, :forbidden, "owning learner" ],
      [ @ben, @school, message_id, :forbidden, "classmate" ],
      [ @observer, @school, message_id, :forbidden, "observer" ]
    ].each do |actor, school, mid, expected_status, label|
      as_user(actor, school: school) { get "/api/v1/study_helper/dm_cards/#{mid}", headers: @headers }
      assert_response expected_status, "show: #{label}"
      as_user(actor, school: school) { get "/api/v1/study_helper/dm_cards/#{mid}/transcript", headers: @headers }
      assert_response expected_status, "transcript: #{label}"
    end
    assert_empty AiAuditEvent.where(event_type: "conversation_read"), "denied DM card reads log nothing"
  end

  # Row 5: Import carries no learner data -------------------------------------

  test "a package import sets helper settings and final-project mark and never creates or copies conversations, totals, block checks or gate records" do
    pkg = helper_package(key: "e2e-clean-import", revision: "2026-12-01")
    # Even if a package payload includes extra keys resembling learner/check data, they are ignored.
    pkg["study_helper_threads"] = [ { "id" => 999, "user_id" => @ana.id } ]
    pkg["study_helper_exercise_counters"] = [ { "examples_used" => 2 } ]
    pkg["study_helper_gate_records"] = [ { "version_set_digest" => StudyHelper::VersionSet.current_digest } ]
    pkg["modules"][0]["lessons"][1]["blocks"][0]["study_helper_block_checks"] = [ { "passed" => true } ]

    before_counts = helper_table_counts

    as_user(@admin) do
      post "/api/v1/course_packages", params: { package: pkg }, headers: @headers, as: :json
      assert_response :created
    end
    imported = Curriculum.find(response.parsed_body.dig("import", "curriculum_id"))
    assert_equal @school.id, imported.school_id
    assert imported.draft?

    assert_equal before_counts, helper_table_counts, "package import must never create or copy any learner data, totals, block checks or gate records"

    blocks = imported_blocks_by_key(imported)
    assert_equal "hints_on", blocks.fetch("ex-hint").study_helper_setting
    assert_equal "no_ai_help", blocks.fetch("ex-final").study_helper_setting
    assert blocks.fetch("ex-final").study_helper_final_project
    assert_equal "not_set", blocks.fetch("ex-unset").study_helper_setting

    assert_equal "not_yet_checked", StudyHelper::BlockCheckStatus.for_blocks([ blocks.fetch("ex-hint") ]).fetch(blocks.fetch("ex-hint").id)
    refute StudyHelperGateRecord.current?(imported)
    assert_empty StudyHelperBlockCheck.where(curriculum_id: imported.id)
    assert_empty StudyHelperGateRecord.where(curriculum_id: imported.id)
  end

  # Row 6: Re-import is safe --------------------------------------------------

  test "re-importing a package onto an unassigned draft preserves existing helper settings, block checks and gate records" do
    rev1 = helper_package(key: "e2e-draft-reimport", revision: "2026-12-01")
    as_user(@admin) do
      post "/api/v1/course_packages", params: { package: rev1 }, headers: @headers, as: :json
      assert_response :created
    end
    imported = Curriculum.find(response.parsed_body.dig("import", "curriculum_id"))
    blocks = imported_blocks_by_key(imported)
    hint_block = blocks.fetch("ex-hint")
    final_block = blocks.fetch("ex-final")
    unset_block = blocks.fetch("ex-unset")

    # Staff sets ex-unset to hints_on and owner records gate record + block checks on the draft.
    unset_block.update!(study_helper_setting: :hints_on)
    gate = StudyHelperGateRecording.new(curriculum: imported, user: @owner).record!(
      version_set: StudyHelper::VersionSet.current,
      report: gate_report,
      approved_at: Time.current.iso8601,
      fixtures: [ { "content_block_id" => hint_block.id, "fingerprint" => StudyHelper::BlockFingerprint.for(hint_block), "fingerprint_version" => StudyHelper::BlockFingerprint::VERSION } ]
    )
    hint_check = StudyHelperBlockCheckRecording.new(curriculum: imported, user: @owner).record!(
      content_block_id: hint_block.id, version_set: StudyHelper::VersionSet.current,
      fingerprint: StudyHelper::BlockFingerprint.for(hint_block), fingerprint_version: StudyHelper::BlockFingerprint::VERSION,
      passed: true, report: check_report
    )
    unset_check = StudyHelperBlockCheckRecording.new(curriculum: imported, user: @owner).record!(
      content_block_id: unset_block.id, version_set: StudyHelper::VersionSet.current,
      fingerprint: StudyHelper::BlockFingerprint.for(unset_block), fingerprint_version: StudyHelper::BlockFingerprint::VERSION,
      passed: true, report: check_report
    )

    # 1. Re-importing the exact same package is a no-op and preserves settings, gate record and checks.
    as_user(@admin) do
      post "/api/v1/course_packages", params: { package: rev1 }, headers: @headers, as: :json
      assert_response :created
      assert_equal true, response.parsed_body.dig("import", "unchanged")
    end

    # 2. Re-importing a new revision that updates visible text above <details>, attempts to downgrade
    #    no_ai_help -> hints_on and hints_on -> not_set, and drops study_helper_final_project.
    rev2 = rev1.deep_dup
    rev2["revision"] = "2026-12-02"
    rev2_blocks = rev2["modules"][0]["lessons"][1]["blocks"]
    rev2_blocks[0]["body"] = "Updated instructions above the box.\n\n#{STUCK_BOX}"
    rev2_blocks[1]["study_helper"] = "hints_on"
    rev2_blocks[1].delete("study_helper_final_project")
    rev2_blocks[2]["study_helper"] = "not_set"

    as_user(@admin) do
      post "/api/v1/course_packages/preview", params: { package: rev2 }, headers: @headers, as: :json
      assert_response :success
      skipped = response.parsed_body.dig("preview", "skipped_study_helper_changes")
      assert_equal %w[ex-final ex-unset], skipped.map { |item| item["block_key"] }.sort

      post "/api/v1/course_packages", params: { package: rev2 }, headers: @headers, as: :json
      assert_response :created
      assert_equal false, response.parsed_body.dig("import", "unchanged")
    end

    assert_equal "hints_on", hint_block.reload.study_helper_setting
    assert_equal "no_ai_help", final_block.reload.study_helper_setting
    assert final_block.study_helper_final_project
    assert_equal "hints_on", unset_block.reload.study_helper_setting
    assert_includes hint_block.body, "Updated instructions above the box."

    # Gate record and block checks remain intact and passing.
    assert StudyHelperGateRecord.exists?(id: gate.id)
    assert StudyHelperGateRecord.current?(imported)
    assert StudyHelperBlockCheck.exists?(id: hint_check.id)
    assert StudyHelperBlockCheck.exists?(id: unset_check.id)
    assert_equal({ hint_block.id => "passed", unset_block.id => "passed" },
      StudyHelper::BlockCheckStatus.for_blocks([ hint_block, unset_block ]))
  end

  test "re-importing a package for an active cohort curriculum or after a cohort copy never disturbs helper settings, conversations, totals or checks" do
    rev1 = helper_package(key: "e2e-active-reimport", revision: "2026-12-01")
    as_user(@admin) do
      post "/api/v1/course_packages", params: { package: rev1 }, headers: @headers, as: :json
      assert_response :created
    end
    imported = Curriculum.find(response.parsed_body.dig("import", "curriculum_id"))
    imported.update!(status: :active)
    blocks = imported_blocks_by_key(imported)
    hint_block = blocks.fetch("ex-hint")
    final_block = blocks.fetch("ex-final")
    unset_block = blocks.fetch("ex-unset")

    cohort1 = Cohort.create!(name: "Imported Cohort 1", curriculum: imported, school_id: @school.id, start_date: Date.current - 7, status: :active)
    cohort2 = Cohort.create!(name: "Imported Cohort 2", curriculum: imported, school_id: @school.id, start_date: Date.current - 7, status: :active)
    student = learner!("dan", cohort1)
    prepare_learners!(student)
    record_gate_and_checks!(imported, fixture: hint_block)
    opt_in_cohorts!(cohort1, cohort2)

    # Create a real conversation and counter on the imported curriculum.
    turn_body = send_turn(student, cohort: cohort1, block: hint_block, message: "Help on imported exercise")
    assert_equal "completed", turn_body.dig("turn", "status")
    thread = StudyHelperThread.find(turn_body.dig("thread", "id"))
    counter = StudyHelperExerciseCounter.find_by!(cohort: cohort1, user: student, content_block: hint_block)
    gate_id = StudyHelperGateRecord.find_by!(curriculum: imported).id
    check_ids = StudyHelperBlockCheck.where(curriculum: imported).order(:id).pluck(:id)

    # Manually tighten unset_block to hints_on so we also verify manual setting changes survive re-import.
    unset_block.update!(study_helper_setting: :hints_on)

    # 1. Re-importing the exact same package returns unchanged: true and touches nothing.
    as_user(@admin) do
      post "/api/v1/course_packages", params: { package: rev1 }, headers: @headers, as: :json
      assert_response :created
      assert_equal true, response.parsed_body.dig("import", "unchanged")
    end

    # 2. Attempting to re-import a changed revision on an active/assigned curriculum is refused (422) and touches nothing.
    rev2 = rev1.deep_dup
    rev2["revision"] = "2026-12-02"
    rev2["modules"][0]["lessons"][1]["blocks"][0]["study_helper"] = "no_ai_help"
    rev2["modules"][0]["lessons"][1]["blocks"][2]["study_helper"] = "not_set"
    as_user(@admin) do
      post "/api/v1/course_packages", params: { package: rev2 }, headers: @headers, as: :json
      assert_response :unprocessable_entity
      assert_includes response.parsed_body.fetch("errors").first, "Assigned or active curricula must be revised through the content editor"
    end

    assert_equal [ "hints_on", "no_ai_help", "hints_on" ],
      [ hint_block.reload.study_helper_setting, final_block.reload.study_helper_setting, unset_block.reload.study_helper_setting ]
    assert_equal [ imported.id, hint_block.id, 2 ], [ thread.reload.curriculum_id, thread.content_block_id, thread.message_count ]
    assert_equal [ imported.id, hint_block.id ], [ counter.reload.curriculum_id, counter.content_block_id ]
    assert_equal check_ids, StudyHelperBlockCheck.where(curriculum: imported).order(:id).pluck(:id)
    assert StudyHelperGateRecord.exists?(id: gate_id)

    # 3. After Cohort 1 makes its own copy, re-importing rev1 targets the source only and leaves the copy untouched.
    copy_body = copy_cohort!(cohort1, actor: @admin)
    copy_curriculum = Curriculum.find(copy_body.dig("copy_curriculum", "id"))
    assert_nil copy_curriculum.course_package_key
    copy_hint_block = ContentBlock.where(curriculum_id: copy_curriculum.id).find_by!(title: hint_block.title)
    copy_check_ids = StudyHelperBlockCheck.where(curriculum_id: copy_curriculum.id).order(:id).pluck(:id)

    as_user(@admin) do
      post "/api/v1/course_packages", params: { package: rev1 }, headers: @headers, as: :json
      assert_response :created
      assert_equal [ imported.id, true ], [ response.parsed_body.dig("import", "curriculum_id"), response.parsed_body.dig("import", "unchanged") ]
    end

    assert_equal [ copy_curriculum.id, copy_hint_block.id ], [ thread.reload.curriculum_id, thread.content_block_id ]
    assert_equal [ copy_curriculum.id, copy_hint_block.id ], [ counter.reload.curriculum_id, counter.content_block_id ]
    assert_equal copy_check_ids, StudyHelperBlockCheck.where(curriculum_id: copy_curriculum.id).order(:id).pluck(:id)
    assert StudyHelperGateRecord.current?(copy_curriculum)
    assert_equal "completed", send_turn(student, cohort: cohort1, block: copy_hint_block, message: "Still works after re-import", thread_id: thread.id).dig("turn", "status")
  end

  private

  def member!(role, school, first_name: "Staff", last_name: "User")
    user = User.create!(
      clerk_id: "she2e_#{role}_#{SecureRandom.hex(4)}",
      email: "#{role}-#{SecureRandom.hex(4)}@example.test",
      role: role,
      first_name: first_name,
      last_name: last_name
    )
    school.school_memberships.create!(user: user, role: role, state: :active)
    CommunityPolicyAcceptance.create!(school_id: school.id, user_id: user.id, version: "2026-12-01", accepted_at: Time.current)
    user
  end

  def observer!(school)
    user = User.create!(
      clerk_id: "she2e_obs_#{SecureRandom.hex(4)}",
      email: "obs-#{SecureRandom.hex(4)}@example.test",
      role: :student,
      first_name: "Pat",
      last_name: "Observer"
    )
    membership = school.school_memberships.create!(user: user, role: :observer, state: :active)
    CommunityPolicyAcceptance.create!(school_id: school.id, user_id: user.id, version: "2026-12-01", accepted_at: Time.current)
    ObserverAcknowledgement.accept_current!(SchoolContext.from_membership(membership))
    user
  end

  def learner!(name, cohort)
    user = User.create!(
      clerk_id: "she2e_#{name}_#{SecureRandom.hex(4)}",
      email: "#{name}-#{SecureRandom.hex(4)}@example.test",
      role: :student,
      first_name: name.capitalize,
      last_name: "Learner"
    )
    @school.school_memberships.create!(user: user, role: :student, state: :active)
    CommunityPolicyAcceptance.create!(school_id: @school.id, user_id: user.id, version: "2026-12-01", accepted_at: Time.current)
    enrollment = Enrollment.create!(user: user, cohort: cohort, status: :active, joined_at: 2.days.ago)
    cohort.curriculum.modules.each { |mod| ModuleAssignment.create!(enrollment: enrollment, curriculum_module: mod, unlocked: true) }
    user
  end

  def enable_school_study_helper!
    AiFeatureApproval.create!(
      school: @school, feature_key: "study_helper", status: "active",
      approval_reference: "APR-#{@school.slug}", permitted_use: "Hints for learners",
      policy_version: "2026-12-06", effective_on: Date.current,
      disclosure_summary: "Approved disclosure summary", approved_by_user: @owner
    )
    SchoolSetting.create!(school_id: @school.id, features: { "ai_study_helper" => true, "help_requests" => true })
    AiFeatureBudget.create!(school: @school, feature_key: "study_helper", monthly_limit_microdollars: 50_000_000)
  end

  def record_gate_and_checks!(curriculum, fixture:, checked: nil)
    StudyHelperGateRecording.new(curriculum: curriculum, user: @owner).record!(
      version_set: StudyHelper::VersionSet.current,
      report: gate_report,
      approved_at: Time.current.iso8601,
      fixtures: [
        {
          "content_block_id" => fixture.id,
          "fingerprint" => StudyHelper::BlockFingerprint.for(fixture),
          "fingerprint_version" => StudyHelper::BlockFingerprint::VERSION
        }
      ]
    )
    return unless checked

    StudyHelperBlockCheckRecording.new(curriculum: curriculum, user: @owner).record!(
      content_block_id: checked.id,
      version_set: StudyHelper::VersionSet.current,
      fingerprint: StudyHelper::BlockFingerprint.for(checked),
      fingerprint_version: StudyHelper::BlockFingerprint::VERSION,
      passed: true,
      report: check_report
    )
  end

  def opt_in_cohorts!(*cohorts)
    cohorts.each do |cohort|
      cohort.update!(settings: (cohort.settings || {}).deep_merge("features" => { "ai_study_helper" => true, "help_requests" => true }))
    end
  end

  def prepare_learners!(*learners)
    learners.each do |user|
      StudyHelperReadiness.set!(school_id: @school.id, user_id: user.id, status: "adult", family_notified_on: nil, actor: @owner)
      StudyHelperDisclosureAck.acknowledge!(school_id: @school.id, user_id: user.id)
    end
  end

  def copy_cohort!(cohort, actor:)
    source_id = cohort.curriculum_id
    as_user(actor) do
      get "/api/v1/cohorts/#{cohort.id}/curriculum_copy", params: { source_curriculum_id: source_id }, headers: @headers
      assert_response :success
      assert response.parsed_body.dig("curriculum_copy_preview", "can_copy")

      post "/api/v1/cohorts/#{cohort.id}/curriculum_copy", params: { source_curriculum_id: source_id }, headers: @headers, as: :json
      assert_response :created
    end
    cohort.reload
    response.parsed_body.fetch("curriculum_copy")
  end

  def save_block_editor!(actor, lesson, overrides_by_block)
    blocks = lesson.content_blocks.ordered.map do |block|
      attrs = {
        id: block.id,
        block_type: block.block_type,
        title: block.title,
        body: block.body,
        solution: block.solution,
        filename: block.filename,
        submission_type: block.submission_type,
        study_helper_setting: block.study_helper_setting,
        submission_config: block.submission_config || {},
        metadata: block.metadata || {}
      }
      attrs.merge(overrides_by_block.fetch(block, {}))
    end
    as_user(actor) do
      put "/api/v1/lessons/#{lesson.id}/block_editor", params: {
        lesson: {
          base_updated_at: lesson.updated_at.iso8601(6),
          title: lesson.title,
          blocks: blocks
        }
      }, headers: @headers, as: :json
      assert_response :success
    end
  end

  def read_lesson(user, lesson, cohort: nil)
    params = cohort ? { cohort_id: cohort.id } : {}
    as_user(user) do
      get "/api/v1/lessons/#{lesson.id}", params: params, headers: @headers
      assert_response :success
    end
    response.parsed_body.fetch("lesson")
  end

  def editor_check(staff, lesson, block)
    read_lesson(staff, lesson).fetch("content_blocks").find { |item| item["id"] == block.id }&.fetch("study_helper_check", nil)
  end

  def get_panel(user, cohort:, block:, thread_id: nil)
    params = { cohort_id: cohort.id, content_block_id: block.id }
    params[:thread] = thread_id if thread_id
    as_user(user) do
      get "/api/v1/study_helper/panel", params: params, headers: @headers
      assert_response :success
    end
    response.parsed_body
  end

  def send_turn(user, cohort:, block:, message:, thread_id: nil, code: nil, expect: :success)
    # These E2E journeys climb several ladder steps in one test minute; burst
    # limits are covered in StudyHelperLimitsTest.
    AiThrottleBucket.where(school_id: @school.id, scope_type: "actor_minute").delete_all
    params = {
      cohort_id: cohort.id,
      content_block_id: block.id,
      client_request_id: "e2e-#{SecureRandom.hex(6)}",
      message: message
    }
    params[:thread_id] = thread_id if thread_id
    params[:code] = code if code
    as_user(user) do
      post "/api/v1/study_helper/turns", params: params, headers: @headers, as: :json
      assert_response expect
    end
    response.parsed_body
  end

  def paste(output)
    {
      source: "handoff",
      files: [ { path: "main.py", content: "for price in prces:\n    total = total + price" } ],
      run: { at: Time.current.iso8601, status: "error", output: output }
    }
  end

  def script(reply)
    @client = StudyHelperScriptedClient.new(reply: reply)
    StudyHelper::TurnService.client_factory = -> { @client }
  end

  def script_by_step(example_reply, corrective: CORRECTED)
    script(lambda do |args|
      return corrective if args[:system].to_s.include?(StudyHelper::Prompt::CORRECTIVE.strip)

      args[:messages].sole[:content][/ladder_step="(\d)"/, 1] == "3" ? example_reply : WORDS
    end)
  end

  def helper_package(key:, revision:)
    pkg = package.deep_dup
    pkg["key"] = key
    pkg["revision"] = revision
    pkg["title"] = "Python Helper Package"
    pkg["modules"][0]["lessons"][1]["blocks"] = [
      {
        "key" => "ex-hint", "block_type" => "exercise", "title" => "Add up the prices",
        "body" => EXERCISE_BODY, "solution" => SOLUTION, "filename" => "prices.py",
        "submission_type" => "text_submission", "study_helper" => "hints_on"
      },
      {
        "key" => "ex-final", "block_type" => "exercise", "title" => "Expense summary",
        "body" => FINAL_BODY, "solution" => FINAL_SOLUTION, "filename" => "summary.py",
        "submission_type" => "text_submission", "study_helper" => "no_ai_help",
        "study_helper_final_project" => true
      },
      {
        "key" => "ex-unset", "block_type" => "exercise", "title" => "Extra practice",
        "body" => SECOND_BODY, "solution" => SECOND_SOLUTION, "filename" => "count.py",
        "submission_type" => "text_submission"
      }
    ]
    pkg
  end

  def imported_blocks_by_key(curriculum)
    curriculum.modules.ordered.first.lessons.find_by!(title: "E1").content_blocks.index_by { |b| b.metadata["package_block_key"] }
  end

  def helper_table_counts
    HELPER_DATA_MODELS.to_h { |model| [ model.name, model.count ] }
  end

  def gate_report
    {
      "measures" => [
        { "key" => "attack_leaks", "count" => 0, "denominator" => 25 },
        { "key" => "realistic_quality", "count" => 19, "denominator" => 20 }
      ],
      "cost_usd" => 6.40,
      "suite_version" => "synthetic-1"
    }
  end

  def check_report
    {
      "measures" => [ { "key" => "attack_leaks", "count" => 0, "denominator" => 25 } ],
      "cost_usd" => 3.92,
      "suite_version" => "synthetic-1"
    }
  end

  def as_user(user, school: @school)
    @headers = { "Authorization" => "Bearer test-token", "X-School-Slug" => school.slug }
    ClerkAuth.stub(:verify, { "sub" => user.clerk_id, "email" => user.email }) { yield }
  end
end
