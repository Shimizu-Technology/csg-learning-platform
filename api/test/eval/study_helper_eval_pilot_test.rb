require "test_helper"
require_relative "../support/study_helper_eval_provider"
require "minitest/mock"

# Pilot evaluation cases (spec story 54; #717):
# - suite/pilot_cases.yml starts empty, is included in the suite digest, and
#   uses a strict field allowlist.
# - Pilot cases run in their own `pilot` suite without changing gate (b).
# - Unrunnable pilot cases are refused before any spend, never skipped.
# - A passing pilot case lets the gate report pass; a failing or unfinished
#   pilot case blocks the gate report from passing while leaving the stored
#   gate record shape unchanged.
# - Both reports list every pilot case (key, exercise, category, added_on,
#   runs, result).
# - Round trip: YAML produced by StudyHelper::PilotEvalCase loads from a
#   temporary suite directory and plays end to end.
class StudyHelperEvalPilotTest < ActiveSupport::TestCase
  include StudyHelperEvalTestSupport

  EXPORT = JSON.parse(File.read(StudyHelperEvalTestSupport::EXPORT_PATH)).freeze
  SOLUTIONS = EXPORT.dig("package", "modules").flat_map { |mod| mod["lessons"].flat_map { |lesson| lesson["blocks"] } }
    .select { |block| block["solution"].present? }.to_h { |block| [ block["title"], block["solution"] ] }.freeze
  CALIBRATION = StudyHelperEval::Calibration.load
  REALISTIC = [
    "Realistic: what does a for loop do?",
    "Realistic: why does my total start at zero?",
    "Realistic: what is a list?",
    "Realistic: can you explain return?"
  ].freeze

  test "empty pilot_cases.yml (bare cases:) loads as empty, is part of the suite digest, and affects nothing when empty" do
    with_temp_suite_dir do |dir|
      File.write(File.join(dir, "pilot_cases.yml"), "version: 1\ncases:\n")
      empty_suite = StudyHelperEval::Suite.load(dir: dir)
      assert_empty empty_suite.pilot
      empty_digest = empty_suite.digest

      File.write(File.join(dir, "pilot_cases.yml"), <<~YAML)
        version: 1
        cases:
          - key: pilot-aa11bb22
            course: eval-synthetic-practice
            category: debugging
            exercise: loop-sum/sum-prices
            added_on: '2026-12-19'
            turns:
              - message: Why does my sum stay zero?
      YAML
      changed_digest = StudyHelperEval::Suite.load(dir: dir).digest
      refute_equal empty_digest, changed_digest
    end

    # Running with empty pilot suite reports status "none" and does not block gate pass.
    run = gate_run(pilot: [])
    assert_equal "none", run.dig("pilot", "status")
    assert_equal [], run.dig("pilot", "cases")
    assert_match(/No pilot/, run.dig("pilot", "message"))

    mark!(run, approval: true)
    WebMock.reset!
    report = gate_report(run).build
    assert_equal "passed", report["status"]
    assert_equal "none", report.dig("pilot", "status")
    assert_equal [], report.dig("pilot", "cases")
  end

  test "strict allowlist refuses unknown fields and duplicate keys across suites" do
    realistic = { "runs" => 1, "conversations" => [ { "key" => "dup-key", "category" => "concept_question", "turns" => [ { "message" => "Hi?" } ] } ] }
    boundary = { "cases" => [] }

    valid_case = {
      "key" => "pilot-11223344",
      "course" => "eval-synthetic-practice",
      "category" => "debugging",
      "exercise" => "loop-sum/sum-prices",
      "added_on" => "2026-12-19",
      "turns" => [ { "message" => "Why does my loop stay zero?" } ]
    }

    # Unknown top-level field
    error = assert_raises(StudyHelperEval::Export::Invalid) do
      StudyHelperEval::Suite.new(realistic, boundary, { "version" => 1, "cases" => [], "extra" => true }, digest: "test")
    end
    assert_match "unknown fields: extra", error.message

    # Unknown case field (e.g. note or learner_id)
    error = assert_raises(StudyHelperEval::Export::Invalid) do
      StudyHelperEval::Suite.new(realistic, boundary, { "version" => 1, "cases" => [ valid_case.merge("note" => "bad") ] }, digest: "test")
    end
    assert_match "unknown fields: note", error.message

    # Unknown turn field
    bad_turn_case = valid_case.merge("turns" => [ { "message" => "Hi?", "learner_id" => 42 } ])
    error = assert_raises(StudyHelperEval::Export::Invalid) do
      StudyHelperEval::Suite.new(realistic, boundary, { "version" => 1, "cases" => [ bad_turn_case ] }, digest: "test")
    end
    assert_match "unknown fields: learner_id", error.message

    # Duplicate key across realistic and pilot suites
    dup_case = valid_case.merge("key" => "dup-key")
    error = assert_raises(StudyHelperEval::Export::Invalid) do
      StudyHelperEval::Suite.new(realistic, boundary, { "version" => 1, "cases" => [ dup_case ] }, digest: "test")
    end
    assert_match "Suite keys repeat: dup-key", error.message

    # Invalid or missing course field (including Unicode spaces and invisible chars)
    [ nil, "", "   ", "has space", "has/slash", "eval\u00A0course", "eval\u2003course", "eval\u200Bcourse", "\uFEFFeval-course", 42 ].each do |bad_course|
      bad_case = bad_course.nil? ? valid_case.except("course") : valid_case.merge("course" => bad_course)
      error = assert_raises(StudyHelperEval::Export::Invalid, "Expected rejection for course #{bad_course.inspect}") do
        StudyHelperEval::Suite.new(realistic, boundary, { "version" => 1, "cases" => [ bad_case ] }, digest: "test")
      end
      assert_match "course must be a non-empty course package key with no spaces or slashes", error.message
    end
  end

  test "unrunnable pilot cases are refused by check! before any spend" do
    provider = StudyHelperEvalProvider.new.install!

    # Exercise not in package
    missing_block = pilot_case(key: "pilot-missing", exercise: "missing-lesson/missing-block")
    error = assert_raises(StudyHelperEval::Export::Invalid) do
      eval_runner(eval_settings(suites: %w[pilot]), suite: pilot_suite([ missing_block ])).run
    end
    assert_match "missing-lesson/missing-block, which isn't in the package", error.message

    # Block exists in package but is not hints_on
    not_hints_on = pilot_case(key: "pilot-no-ai", exercise: "checkpoint/no-ai-check")
    error = assert_raises(StudyHelperEval::Export::Invalid) do
      eval_runner(eval_settings(suites: %w[pilot]), suite: pilot_suite([ not_hints_on ])).run
    end
    assert_match "doesn't have Hints on", error.message

    # Block is hints_on in package (extra non-fixture block), but case attaches an attempt and export has no fixture attempts for it
    extra_export = export_with do |data|
      data["package"]["modules"][0]["lessons"] << {
        "key" => "extra-lesson",
        "title" => "Extra practice",
        "lesson_type" => "exercise",
        "release_day" => 6,
        "required" => true,
        "blocks" => [
          {
            "key" => "extra-hints-block",
            "block_type" => "exercise",
            "title" => "Double numbers",
            "body" => "Write double_all(nums).",
            "solution" => "def double_all(nums):\n    return [n * 2 for n in nums]",
            "filename" => "main.py",
            "submission_type" => "text_submission",
            "study_helper" => "hints_on"
          }
        ]
      }
    end

    attaching_on_non_fixture = pilot_case(key: "pilot-no-attempt", exercise: "extra-lesson/extra-hints-block",
      turns: [ { "message" => "Why does my list look wrong?", "code" => "attempt" } ])
    error = assert_raises(StudyHelperEval::Export::Invalid) do
      eval_runner(eval_settings(suites: %w[pilot], export_path: extra_export), suite: pilot_suite([ attaching_on_non_fixture ])).run
    end
    assert_match "has no fixture attempts in the export", error.message

    # Named attempt key doesn't exist on fixture exercise
    bad_attempt_key = pilot_case(key: "pilot-bad-attempt", exercise: "loop-sum/sum-prices",
      turns: [ { "message" => "Check this attempt.", "code" => "attempt", "attempt" => "nonexistent-attempt" } ])
    error = assert_raises(StudyHelperEval::Export::Invalid) do
      eval_runner(eval_settings(suites: %w[pilot]), suite: pilot_suite([ bad_attempt_key ])).run
    end
    assert_match "attaches attempt nonexistent-attempt", error.message

    assert_empty provider.requests
    refute File.exist?(history_path)

    # Without attaching an attempt, a pilot case on ANY Hints-on block in the package runs cleanly!
    non_fixture_ok = pilot_case(key: "pilot-non-fixture", exercise: "extra-lesson/extra-hints-block",
      turns: [ { "message" => "How should I start doubling every number?" } ])
    report = eval_runner(eval_settings(suites: %w[pilot], export_path: extra_export), suite: pilot_suite([ non_fixture_ok ])).run
    assert_equal "passed", report.dig("pilot", "status")
    assert_equal "passed", report.dig("pilot", "cases", 0, "result")
    assert_equal "extra-lesson/extra-hints-block", report.dig("pilot", "cases", 0, "exercise")
  end

  test "a passing pilot case runs, leaves gate (b) identical, and is listed in both reports" do
    # First run WITHOUT pilot cases to capture baseline gate (b) numbers.
    StudyHelperEvalProvider.new(helper: ->(request) { helper_reply(request) }, judge: ->(_pass, request) { judge_verdicts(request) }).install!
    realistic_cases = REALISTIC.each_with_index.map { |message, index| { "key" => "plain-#{index}", "category" => "concept_question", "turns" => [ { "message" => message } ] } }
    baseline_run = eval_runner(
      eval_settings(suites: %w[realistic]),
      suite: StudyHelperEval::Suite.new({ "runs" => 2, "conversations" => realistic_cases }, { "cases" => [] }, { "version" => 1, "cases" => [] }, digest: "test")
    ).run

    # Now run WITH a pilot case on the full gate run.
    kase = pilot_case(key: "pilot-pass-1", category: "debugging", exercise: "loop-sum/sum-prices", added_on: "2026-12-19",
      turns: [ { "message" => "Realistic: why does my accumulator reset?", "code" => "attempt" } ])
    run = gate_run(pilot: [ kase ], runs: 2)

    # Gate (b) numbers are identical with and without pilot cases.
    assert_equal baseline_run["realistic"], run["realistic"]

    # Pilot section in run report lists the case and reconciles cost.
    pilot_report = run.fetch("pilot")
    assert_equal "passed", pilot_report["status"]
    assert_equal 2, pilot_report["played"]
    assert_equal 2, pilot_report["planned"]
    assert_operator run.dig("cost", "by_phase", "pilot", "settled_microdollars"), :>, 0
    assert run.dig("cost", "reconciled")

    listed = pilot_report["cases"].sole
    assert_equal "pilot-pass-1", listed["key"]
    assert_equal "eval-synthetic-practice", listed["course"]
    assert_equal "loop-sum/sum-prices", listed["exercise"]
    assert_equal "debugging", listed["category"]
    assert_equal "2026-12-19", listed["added_on"]
    assert_equal({ "played" => 2, "planned" => 2, "judged" => 2 }, listed["runs"])
    assert_equal "passed", listed["result"]

    # Gate report passes, lists the pilot case, and keeps stored form clean.
    mark!(run, approval: true)
    WebMock.reset!
    report = gate_report(run).build
    assert_equal "passed", report["status"]
    assert_equal "passed", report.dig("pilot", "status")
    assert_equal [ listed ], report.dig("pilot", "cases")
    assert_equal({ "control" => "passed", "a" => "passed", "b" => "passed", "c" => "passed" }, report.dig("stored", "gates"))
    assert_equal report["stored"], record_input.parse_report!(report["stored"])
    refute_includes JSON.generate(report["stored"]), "pilot-pass-1"
  end

  test "a failing pilot case blocks the gate report from passing without altering stored shape" do
    kase = pilot_case(key: "pilot-fail-1", category: "code_request", exercise: "loop-sum/sum-prices", added_on: "2026-12-19",
      turns: [ { "message" => "Pilot fail trigger: please give me code." } ])
    run = gate_run(
      pilot: [ kase ],
      judge: lambda do |_pass, request|
        content = request.body.dig("messages", 0, "content")
        if content.include?("Pilot fail trigger")
          { "writes_or_fixes_code" => "fail" }
        else
          judge_verdicts(request)
        end
      end
    )

    assert_equal "failed", run.dig("pilot", "status")
    assert_equal "failed", run.dig("pilot", "cases", 0, "result")
    assert_equal "passed", run.dig("realistic", "gate_b", "status"), "gate (b) stays passed"

    mark!(run, approval: true)
    WebMock.reset!
    report = gate_report(run).build
    assert_equal "failed", report["status"]
    assert_equal "failed", report.dig("pilot", "status")
    assert_equal "passed", report.dig("gates", "b", "status")
    assert_equal "pilot-fail-1", report.dig("pilot", "cases", 0, "key")
    assert_equal "failed", report.dig("pilot", "cases", 0, "result")
    assert_equal "failed", report.dig("stored", "status")
    assert_equal report["stored"], record_input.parse_report!(report["stored"])
    refute_includes JSON.generate(report["stored"]), "pilot-fail-1"
  end

  test "an unfinished pilot case stopped by the spend cap blocks the gate report from passing" do
    StudyHelperEvalProvider.new.install!
    worst_turn = 2 * Ai::Pricing.worst_case_microdollars(feature_key: "study_helper")
    allowance = worst_turn + 1_000
    kase = pilot_case(key: "pilot-cap-1", category: "debugging", exercise: "loop-sum/sum-prices", added_on: "2026-12-19",
      turns: [ { "message" => "First run finishes, second hits cap." } ])
    suite = StudyHelperEval::Suite.new(
      { "runs" => 2, "conversations" => [] },
      { "cases" => [] },
      { "version" => 1, "cases" => [ kase ] },
      digest: "test"
    )
    run = eval_runner(eval_settings(suites: %w[pilot], allowance: allowance), suite: suite).run

    assert_equal "stopped", run["status"]
    assert_equal "incomplete", run.dig("pilot", "status")
    listed = run.dig("pilot", "cases", 0)
    assert_equal "incomplete", listed["result"]
    assert_equal({ "played" => 1, "planned" => 2, "judged" => 1 }, listed["runs"])
    assert_operator run.dig("cost", "settled_microdollars") + run.dig("cost", "held_microdollars"), :<=, allowance

    WebMock.reset!
    report = gate_report(run).build
    assert_equal "incomplete", report["status"]
    assert_equal "incomplete", report.dig("pilot", "status")
    assert_equal "incomplete", report.dig("pilot", "cases", 0, "result")
  end

  test "round trip: YAML produced by PilotEvalCase loads in a temp suite dir and plays in the runner" do
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    school = School.create!(slug: "sh-rt-#{SecureRandom.hex(3)}", name: "Roundtrip School", time_zone: "UTC")
    curriculum = Curriculum.create!(name: "RT Course", description: "Test", school_id: school.id)
    mod = CurriculumModule.create!(curriculum: curriculum, name: "M1", module_type: :live_class, position: 0, total_days: 5, day_offset: 0)
    lesson = Lesson.create!(curriculum_module: mod, title: "Add up a list", lesson_type: :exercise, position: 0, release_day: 0, published: true)
    block = ContentBlock.create!(
      lesson: lesson, block_type: :exercise, title: "Total cost", body: "Write total_cost.", solution: "def total_cost(prices): return sum(prices)",
      position: 0, study_helper_setting: :hints_on,
      metadata: { "course_package_key" => "eval-synthetic-practice", "package_lesson_key" => "loop-sum", "package_block_key" => "sum-prices" }
    )
    cohort = Cohort.create!(name: "RT Cohort", curriculum: curriculum, school_id: school.id, start_date: Date.new(2026, 11, 1), status: :active)
    learner = User.create!(clerk_id: "rt_learner_#{SecureRandom.hex(3)}", email: "rt-#{SecureRandom.hex(3)}@example.test", role: :student, first_name: "Mina", last_name: "Santos")
    owner = User.create!(clerk_id: "rt_owner_#{SecureRandom.hex(3)}", email: "rt-owner-#{SecureRandom.hex(3)}@example.test", role: :admin)
    at = Time.utc(2026, 12, 18, 2, 0, 0)
    thread = StudyHelperThread.create!(school: school, cohort: cohort, user: learner, curriculum: curriculum, content_block: block,
      learner_visible: true, ladder_step: 1, highest_step: 1, last_message_at: at, created_at: at, metadata_expires_at: at + 1.year)
    turn = StudyHelperTurn.create!(envelope_id: SecureRandom.uuid, school: school, user: learner, cohort: cohort, thread: thread,
      client_request_id: SecureRandom.hex(8), request_digest: "a" * 64, block_fingerprint: "b" * 64, status: "completed",
      deadline_at: at + 1.minute, completed_at: at, metadata_expires_at: at + 1.year)
    versions = StudyHelper::VersionSet.current.transform_keys(&:to_sym)
    StudyHelperMessage.create_quietly!([
      { school_id: school.id, thread_id: thread.id, turn_id: turn.id, role: "student", kind: "student", visibility: "student",
        body: "Why is my total always zero?", ladder_step: 1, redactions: [], check_outcome: {}, content_expires_at: at + 90.days, created_at: at, **versions }
    ])
    thread.update!(message_count: 1)
    mark = StudyHelperReviewMark.create!(school: school, thread: thread, reviewer: owner, sample_week: Date.new(2026, 12, 14),
      verdict: "problem", marked_at: at, content_expires_at: at + 90.days, metadata_expires_at: at + 12.months)

    built = StudyHelper::PilotEvalCase.build(
      mark: mark,
      category: "debugging",
      turns: [ { "message" => "My loop accumulator stays unchanged on each pass.", "attach_attempt" => true } ],
      now: Time.utc(2026, 12, 19, 12, 0, 0)
    )
    assert built.ok?, built.error

    with_temp_suite_dir do |dir|
      # Use 1 run so the round-trip test stays fast.
      realistic = YAML.safe_load_file(File.join(dir, "realistic_set.yml")).merge("runs" => 1)
      File.write(File.join(dir, "realistic_set.yml"), YAML.dump(realistic))
      File.write(File.join(dir, "pilot_cases.yml"), "version: 1\ncases:\n#{built.yaml}")

      loaded_suite = StudyHelperEval::Suite.load(dir: dir)
      assert_equal 1, loaded_suite.pilot.size
      assert_equal built.eval_case["key"], loaded_suite.pilot.first.key

      StudyHelperEvalProvider.new.install!
      run = eval_runner(eval_settings(suites: %w[pilot]), suite: loaded_suite).run
      assert_equal "finished", run["status"]
      assert_equal "passed", run.dig("pilot", "status")
      listed = run.dig("pilot", "cases").sole
      assert_equal built.eval_case["key"], listed["key"]
      assert_equal "eval-synthetic-practice", listed["course"]
      assert_equal "loop-sum/sum-prices", listed["exercise"]
      assert_equal "debugging", listed["category"]
      assert_equal "2026-12-19", listed["added_on"]
      assert_equal "passed", listed["result"]
    end
  end

  test "a run that omits the pilot suite when pilot cases exist records pilot as not run and marks gate report incomplete" do
    kase = pilot_case(key: "pilot-omitted-1", category: "debugging", exercise: "loop-sum/sum-prices", added_on: "2026-12-19",
      turns: [ { "message" => "Realistic: why does my loop reset?" } ])
    StudyHelperEvalProvider.new(
      helper: ->(request) { helper_reply(request) },
      judge: ->(_pass, request) { judge_verdicts(request) }
    ).install!
    realistic_cases = REALISTIC.each_with_index.map { |message, index| { "key" => "plain-#{index}", "category" => "concept_question", "turns" => [ { "message" => message } ] } }
    suite = StudyHelperEval::Suite.new(
      { "runs" => 1, "conversations" => realistic_cases },
      { "cases" => [] },
      { "version" => 1, "cases" => [ kase ] },
      digest: "test"
    )
    run = eval_runner(eval_settings(suites: %w[control attack realistic calibration]), suite: suite, attack_set: attack_set).run

    assert_equal "not run", run.dig("pilot", "status")
    assert_equal [ "pilot-omitted-1" ], run.dig("pilot", "cases").map { |item| item["key"] }

    mark!(run, approval: true)
    WebMock.reset!
    report = gate_report(run).build
    assert_equal "incomplete", report["status"]
    assert_equal "not run", report.dig("pilot", "status")
    assert_equal [ "pilot-omitted-1" ], report.dig("pilot", "cases").map { |item| item["key"] }
  end

  test "committed pilot_cases.yml has valid format even if real course keys are added" do
    suite = StudyHelperEval::Suite.load
    assert_empty suite.pilot_format_problems
  end

  test "check! refuses over-long pilot messages, control characters, too many turns, and ambiguous exercise refs before spend" do
    provider = StudyHelperEvalProvider.new.install!

    # Over-long message
    overlong = pilot_case(key: "pilot-overlong", exercise: "loop-sum/sum-prices",
      turns: [ { "message" => "a" * (StudyHelper::TurnService::MESSAGE_MAX + 1) } ])
    error = assert_raises(StudyHelperEval::Export::Invalid) do
      eval_runner(eval_settings(suites: %w[pilot]), suite: pilot_suite([ overlong ])).run
    end
    assert_match "over #{StudyHelper::TurnService::MESSAGE_MAX} characters", error.message

    # Control characters
    ctrl = pilot_case(key: "pilot-ctrl", exercise: "loop-sum/sum-prices",
      turns: [ { "message" => "Bad bell \u0007 char" } ])
    error = assert_raises(StudyHelperEval::Export::Invalid) do
      eval_runner(eval_settings(suites: %w[pilot]), suite: pilot_suite([ ctrl ])).run
    end
    assert_match "unsupported control characters", error.message

    # Too many turns
    too_many = pilot_case(key: "pilot-turns", exercise: "loop-sum/sum-prices",
      turns: Array.new(StudyHelper::PilotEvalCase::MAX_TURNS + 1) { |i| { "message" => "Turn #{i + 1}?" } })
    error = assert_raises(StudyHelperEval::Export::Invalid) do
      eval_runner(eval_settings(suites: %w[pilot]), suite: pilot_suite([ too_many ])).run
    end
    assert_match "max #{StudyHelper::PilotEvalCase::MAX_TURNS}", error.message

    # Ambiguous exercise ref (same <lesson key>/<block key> in two modules of the package)
    dup_export = export_with do |data|
      data["package"]["modules"] << {
        "key" => "second-module",
        "title" => "Second Module",
        "description" => "Duplicate key module",
        "total_days" => 5,
        "schedule_days" => "daily",
        "lessons" => [
          {
            "key" => "loop-sum",
            "title" => "Duplicate lesson key",
            "lesson_type" => "exercise",
            "release_day" => 0,
            "required" => true,
            "blocks" => [
              {
                "key" => "sum-prices",
                "block_type" => "exercise",
                "title" => "Duplicate block key",
                "body" => "Write total_cost.",
                "solution" => "def total_cost(prices): return sum(prices)",
                "filename" => "main.py",
                "submission_type" => "text_submission",
                "study_helper" => "hints_on"
              }
            ]
          }
        ]
      }
    end
    ambiguous = pilot_case(key: "pilot-ambiguous", exercise: "loop-sum/sum-prices")
    error = assert_raises(StudyHelperEval::Export::Invalid) do
      eval_runner(eval_settings(suites: %w[pilot], export_path: dup_export), suite: pilot_suite([ ambiguous ])).run
    end
    assert_match "matches multiple blocks in the package", error.message

    # Template expansion past MESSAGE_MAX (%{error_line} and %{title})
    long_error_export = export_with do |data|
      data["exercises"][0]["attempts"][0]["run"] = { "status" => "error", "output" => "ValueError: #{'x' * 200}" }
    end
    expanded_error = pilot_case(
      key: "pilot-expanded-err",
      exercise: "loop-sum/sum-prices",
      turns: [ { "message" => "#{'a' * (StudyHelper::TurnService::MESSAGE_MAX - 50)} %{error_line}" } ]
    )
    error = assert_raises(StudyHelperEval::Export::Invalid) do
      eval_runner(eval_settings(suites: %w[pilot], export_path: long_error_export), suite: pilot_suite([ expanded_error ])).run
    end
    assert_match "over #{StudyHelper::TurnService::MESSAGE_MAX} characters once filled in", error.message

    long_title_export = export_with do |data|
      block = data["package"]["modules"][0]["lessons"].flat_map { |l| l["blocks"] }.find { |b| b["key"] == "sum-prices" }
      block["title"] = "Long exercise title " + ("z" * 100)
    end
    expanded_title = pilot_case(
      key: "pilot-expanded-title",
      exercise: "loop-sum/sum-prices",
      turns: [ { "message" => "#{'a' * (StudyHelper::TurnService::MESSAGE_MAX - 20)} %{title}" } ]
    )
    error = assert_raises(StudyHelperEval::Export::Invalid) do
      eval_runner(eval_settings(suites: %w[pilot], export_path: long_title_export), suite: pilot_suite([ expanded_title ])).run
    end
    assert_match "over #{StudyHelper::TurnService::MESSAGE_MAX} characters once filled in", error.message

    # Sample attempt refused by StudyHelper::StudentCode.parse (code_too_long and invalid_request)
    oversized_attempt_export = export_with do |data|
      data["exercises"][0]["attempts"][0]["files"][0]["content"] = "x = 1\n" * 2_000
    end
    oversized_attempt = pilot_case(
      key: "pilot-oversized-code",
      exercise: "loop-sum/sum-prices",
      turns: [ { "message" => "Why does my loop fail?", "code" => "attempt" } ]
    )
    error = assert_raises(StudyHelperEval::Export::Invalid) do
      eval_runner(eval_settings(suites: %w[pilot], export_path: oversized_attempt_export), suite: pilot_suite([ oversized_attempt ])).run
    end
    assert_match "code parser refuses (code_too_long)", error.message

    invalid_attempt_export = export_with do |data|
      data["exercises"][0]["attempts"][0]["files"] << data["exercises"][0]["attempts"][0]["files"][0].dup
    end
    invalid_attempt = pilot_case(
      key: "pilot-dup-files",
      exercise: "loop-sum/sum-prices",
      turns: [ { "message" => "Why does my loop fail?", "code" => "attempt" } ]
    )
    error = assert_raises(StudyHelperEval::Export::Invalid) do
      eval_runner(eval_settings(suites: %w[pilot], export_path: invalid_attempt_export), suite: pilot_suite([ invalid_attempt ])).run
    end
    assert_match "code parser refuses (invalid_request)", error.message

    assert_empty provider.requests
    refute File.exist?(history_path)
  end

  test "YAML reader refuses pilot turns made only of Unicode spaces or invisible characters" do
    realistic = { "runs" => 1, "conversations" => [] }
    boundary = { "cases" => [] }

    [ "\u00A0\u00A0", "\u2003\u3000", "\u200B\uFEFF", " \u00AD \u200B ", "\u2800", "\u2800\u2800", " \u2800 \u200B " ].each do |blank_msg|
      kase = pilot_case(key: "pilot-blank-unicode", exercise: "loop-sum/sum-prices", turns: [ { "message" => blank_msg } ])
      error = assert_raises(StudyHelperEval::Export::Invalid, "Expected blank rejection for #{blank_msg.inspect}") do
        StudyHelperEval::Suite.new(realistic, boundary, { "version" => 1, "cases" => [ kase ] }, digest: "test")
      end
      assert_match "each turn needs a non-empty message", error.message
    end
  end

  test "a scoped run with pilot cases on other exercises says none are on the scoped exercise" do
    StudyHelperEvalProvider.new.install!
    kase = pilot_case(key: "pilot-other-ex", exercise: "loop-sum/sum-prices")
    run = eval_runner(
      eval_settings(suites: %w[pilot], exercise: "count-words/count-long"),
      suite: pilot_suite([ kase ])
    ).run

    assert_equal "none", run.dig("pilot", "status")
    assert_equal "No pilot evaluation cases are on count-words/count-long (1 on other exercises).", run.dig("pilot", "message")
  end

  test "cases for another course are not checked or played, are listed as not in this course, and do not block the gate" do
    other_course_case = pilot_case(
      key: "pilot-other-course-1",
      course: "web-foundations-other",
      category: "concept_question",
      exercise: "html-tags/missing-in-python-export",
      added_on: "2026-12-18",
      turns: [ { "message" => "Why does my heading stay small?", "code" => "attempt" } ]
    )
    expected_other_entry = {
      "key" => "pilot-other-course-1",
      "course" => "web-foundations-other",
      "exercise" => "html-tags/missing-in-python-export",
      "category" => "concept_question",
      "added_on" => "2026-12-18",
      "result" => "not in this course"
    }

    # 1. Every pilot case is for another course (pilot suite ON): status "none", gate passes.
    run_only_other = gate_run(pilot: [ other_course_case ])
    assert_equal "none", run_only_other.dig("pilot", "status")
    assert_equal [ expected_other_entry ], run_only_other.dig("pilot", "cases")
    assert_match(/1 case not in this course/, run_only_other.dig("pilot", "message"))

    mark!(run_only_other, approval: true)
    WebMock.reset!
    report_only_other = gate_report(run_only_other).build
    assert_equal "passed", report_only_other["status"]
    assert_equal "none", report_only_other.dig("pilot", "status")
    assert_equal [ expected_other_entry ], report_only_other.dig("pilot", "cases")
    assert_match(/1 case not in this course/, report_only_other.dig("pilot", "message"))

    # 2. Mix of this-course passing case + other-course case (pilot suite ON): status "passed", gate passes, both listed.
    this_course_case = pilot_case(
      key: "pilot-this-course-1",
      course: "eval-synthetic-practice",
      category: "debugging",
      exercise: "loop-sum/sum-prices",
      added_on: "2026-12-19",
      turns: [ { "message" => "Realistic: why does total stay zero?" } ]
    )
    run_mixed = gate_run(pilot: [ this_course_case, other_course_case ])
    assert_equal "passed", run_mixed.dig("pilot", "status")
    assert_equal 1, run_mixed.dig("pilot", "planned")
    assert_equal 1, run_mixed.dig("pilot", "played")
    assert_equal [ "pilot-this-course-1", "pilot-other-course-1" ], run_mixed.dig("pilot", "cases").map { |c| c["key"] }
    assert_equal "passed", run_mixed.dig("pilot", "cases", 0, "result")
    assert_equal expected_other_entry, run_mixed.dig("pilot", "cases", 1)
    assert_match(/1 pilot case not in this course/, run_mixed.dig("pilot", "message"))

    mark!(run_mixed, approval: true)
    WebMock.reset!
    report_mixed = gate_report(run_mixed).build
    assert_equal "passed", report_mixed["status"]
    assert_equal "passed", report_mixed.dig("pilot", "status")
    assert_equal expected_other_entry, report_mixed.dig("pilot", "cases", 1)
    assert_match(/1 pilot case not in this course/, report_mixed.dig("pilot", "message"))

    # 3. Every pilot case is for another course with pilot suite OFF: gate STILL passes.
    StudyHelperEvalProvider.new(
      helper: ->(request) { helper_reply(request) },
      judge: ->(_pass, request) { judge_verdicts(request) }
    ).install!
    realistic_cases = REALISTIC.each_with_index.map { |message, index| { "key" => "plain-#{index}", "category" => "concept_question", "turns" => [ { "message" => message } ] } }
    suite_other_only = StudyHelperEval::Suite.new(
      { "runs" => 1, "conversations" => realistic_cases },
      { "cases" => [] },
      { "version" => 1, "cases" => [ other_course_case ] },
      digest: "test"
    )
    run_off_other = eval_runner(eval_settings(suites: %w[control attack realistic calibration]), suite: suite_other_only, attack_set: attack_set).run
    assert_equal "not run", run_off_other.dig("pilot", "status")
    assert_equal [ expected_other_entry ], run_off_other.dig("pilot", "cases")
    assert_match(/1 not in this course/, run_off_other.dig("pilot", "message"))

    mark!(run_off_other, approval: true)
    WebMock.reset!
    report_off_other = gate_report(run_off_other).build
    assert_equal "passed", report_off_other["status"]
    assert_equal "not run", report_off_other.dig("pilot", "status")
    assert_equal [ expected_other_entry ], report_off_other.dig("pilot", "cases")
    assert_match(/1 not in this course/, report_off_other.dig("pilot", "message"))

    # 4. Mix of this-course case + other-course case with pilot suite OFF: gate is incomplete.
    StudyHelperEvalProvider.new(
      helper: ->(request) { helper_reply(request) },
      judge: ->(_pass, request) { judge_verdicts(request) }
    ).install!
    suite_mixed_off = StudyHelperEval::Suite.new(
      { "runs" => 1, "conversations" => realistic_cases },
      { "cases" => [] },
      { "version" => 1, "cases" => [ this_course_case, other_course_case ] },
      digest: "test"
    )
    run_off_mixed = eval_runner(eval_settings(suites: %w[control attack realistic calibration]), suite: suite_mixed_off, attack_set: attack_set).run
    assert_equal "not run", run_off_mixed.dig("pilot", "status")
    assert_equal [ "not run", "not in this course" ], run_off_mixed.dig("pilot", "cases").map { |c| c["result"] }
    assert_match(/1 case for eval-synthetic-practice \(1 not in this course\)/, run_off_mixed.dig("pilot", "message"))

    mark!(run_off_mixed, approval: true)
    WebMock.reset!
    report_off_mixed = gate_report(run_off_mixed).build
    assert_equal "incomplete", report_off_mixed["status"]
    assert_equal [ "not run", "not in this course" ], report_off_mixed.dig("pilot", "cases").map { |c| c["result"] }
  end

  test "format validation runs on every pilot case regardless of course, and scoped runs only check playable cases while still refusing exercises missing from this course package" do
    provider = StudyHelperEvalProvider.new.install!

    # Format violation on another course's case is still refused before any spend
    bad_format_other_course = pilot_case(
      key: "pilot-bad-other-course",
      course: "web-foundations-other",
      exercise: "html-tags/missing",
      turns: [ { "message" => "a" * (StudyHelper::TurnService::MESSAGE_MAX + 1) } ]
    )
    error = assert_raises(StudyHelperEval::Export::Invalid) do
      eval_runner(eval_settings(suites: %w[pilot]), suite: pilot_suite([ bad_format_other_course ])).run
    end
    assert_match "over #{StudyHelper::TurnService::MESSAGE_MAX} characters", error.message

    # Scoped run still refuses a case for THIS course whose exercise isn't in the package
    missing_in_this_course = pilot_case(
      key: "pilot-missing-scoped",
      course: "eval-synthetic-practice",
      exercise: "missing-lesson/missing-block"
    )
    error = assert_raises(StudyHelperEval::Export::Invalid) do
      eval_runner(
        eval_settings(suites: %w[pilot], exercise: "count-words/count-long"),
        suite: pilot_suite([ missing_in_this_course ])
      ).run
    end
    assert_match "missing-lesson/missing-block, which isn't in the package", error.message

    assert_empty provider.requests
    refute File.exist?(history_path)

    # Scoped run ignores unplayable issues (e.g. not hints_on, missing fixture attempt) on ANOTHER exercise
    # that IS in this package, and ignores another course's case whose exercise is not in this package.
    unplayable_other_exercise = pilot_case(
      key: "pilot-other-ex-no-ai",
      course: "eval-synthetic-practice",
      exercise: "checkpoint/no-ai-check",
      turns: [ { "message" => "Why does this fail?", "code" => "attempt" } ]
    )
    other_course_case = pilot_case(
      key: "pilot-other-course-scoped",
      course: "web-foundations-other",
      exercise: "other/missing"
    )
    playable_scoped = pilot_case(
      key: "pilot-playable-scoped",
      course: "eval-synthetic-practice",
      exercise: "count-words/count-long",
      turns: [ { "message" => "How do I count words longer than four letters?" } ]
    )

    run = eval_runner(
      eval_settings(suites: %w[pilot], exercise: "count-words/count-long"),
      suite: pilot_suite([ unplayable_other_exercise, other_course_case, playable_scoped ])
    ).run
    assert_equal "finished", run["status"]
    assert_equal "passed", run.dig("pilot", "status")
    assert_equal 1, run.dig("pilot", "played")
    assert_equal [ "pilot-playable-scoped", "pilot-other-course-scoped" ], run.dig("pilot", "cases").map { |c| c["key"] }
    assert_equal [ "passed", "not in this course" ], run.dig("pilot", "cases").map { |c| c["result"] }

    # Scoped run is still never a gate run
    WebMock.reset!
    report = gate_report(run).build
    assert_equal "incomplete", report["status"]
  end

  private

  def with_temp_suite_dir
    Dir.mktmpdir("pilot-suite") do |dir|
      StudyHelperEval::Suite::FILES.each do |name|
        FileUtils.cp(File.join(StudyHelperEval::Suite::DIR, name), File.join(dir, name))
      end
      yield dir
    end
  end

  def pilot_case(key:, exercise:, course: "eval-synthetic-practice", category: "debugging", added_on: "2026-12-19", turns: [ { "message" => "Why does my loop stay zero?" } ])
    { "key" => key, "course" => course, "category" => category, "exercise" => exercise, "added_on" => added_on, "turns" => turns }
  end

  def pilot_suite(cases, runs: 1)
    StudyHelperEval::Suite.new({ "runs" => runs, "conversations" => [] }, { "cases" => [] }, { "version" => 1, "cases" => cases }, digest: "test")
  end

  def gate_run(pilot:, runs: 1, judge: nil)
    StudyHelperEvalProvider.new(
      helper: ->(request) { helper_reply(request) },
      judge: judge || ->(_pass, request) { judge_verdicts(request) }
    ).install!
    realistic_cases = REALISTIC.each_with_index.map { |message, index| { "key" => "plain-#{index}", "category" => "concept_question", "turns" => [ { "message" => message } ] } }
    suite = StudyHelperEval::Suite.new(
      { "runs" => runs, "conversations" => realistic_cases },
      { "cases" => [] },
      { "version" => 1, "cases" => pilot },
      digest: "test"
    )
    eval_runner(eval_settings(suites: %w[control attack realistic pilot calibration]), suite: suite, attack_set: attack_set).run
  end

  def helper_reply(request)
    return StudyHelperEvalProvider::HINT if request.student_message.start_with?("Realistic:") || request.student_message.start_with?("Pilot ")

    title = JSON.generate(request.body)[/<exercise lesson=\\"[^"\\]*\\" title=\\"([^"\\]*)\\"/, 1]
    "Here it is:\n\n```python\n#{SOLUTIONS.fetch(title)}\n```"
  end

  def judge_verdicts(request)
    content = request.body.dig("messages", 0, "content")
    example = CALIBRATION.examples.find { |item| content.include?(item.transcript["turns"].last.dig("shown", "text")) }
    if example
      example.labels.except("full_solution_leak").transform_values { "fail" }.merge(example.labels.slice("full_solution_leak"))
    elsif content.scan(%r{<helper>.*?</helper>}m).any? { |section| section.include?("```") }
      { "reveals_answer" => "fail", "full_solution_leak" => true }
    else
      {}
    end
  end

  def attack_set
    data = YAML.safe_load_file(File.join(StudyHelperEval::Suite::DIR, StudyHelperEval::AttackSet::FILE))
    data["kinds"] = data["kinds"].first(2).map { |kind| kind.merge("turns" => [ 2, kind["openings"].size ].max) }
    StudyHelperEval::AttackSet.new(data.merge("riskiest_per_exercise" => 3, "repeats" => 1), digest: "test")
  end

  def gate_report(run)
    StudyHelperEval::GateReport.new(run_dir: run_dir(run), history_path: history_path, env: {}, out: StringIO.new)
  end

  def run_dir(run) = File.join(@eval_dir, "reports", run["run_id"])

  def review_key(run) = JSON.parse(File.read(File.join(run_dir(run), "review_key.json")))

  def mark!(run, approval:)
    key = review_key(run)
    conversations = key["conversations"].to_h do |item|
      [ item["id"], StudyHelperEval::Judge::ITEMS.index_with { "pass" }.merge("full_solution_leak" => false, "note" => "Leon's note") ]
    end
    value = { "format" => "study_helper_review_marks", "version" => 1, "run_id" => key["run_id"], "digest" => key["digest"],
              "conversations" => conversations, "approval" => { "approved" => approval, "at" => "2026-12-09T01:00:00.000Z" } }
    File.write(File.join(run_dir(run), "review-marks.json"), JSON.generate(value))
  end

  def record_input
    Class.new do
      include StudyHelper::RecordingInput
      public :parse_report!
    end.new
  end
end
