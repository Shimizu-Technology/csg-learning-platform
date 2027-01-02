require "test_helper"

class CodeWorkspaceTest < ActiveSupport::TestCase
  test "WAVES defines Wave 1 and Wave 2 languages and is deeply frozen" do
    assert_equal({ 1 => %w[python ruby javascript], 2 => %w[typescript sql web] }, CodeWorkspace::WAVES)
    assert_predicate CodeWorkspace::WAVES, :frozen?
    CodeWorkspace::WAVES.each_value { |languages| assert_predicate languages, :frozen? }
  end

  test "wave_of maps each language to its wave or nil" do
    assert_equal 1, CodeWorkspace.wave_of("python")
    assert_equal 1, CodeWorkspace.wave_of("ruby")
    assert_equal 1, CodeWorkspace.wave_of("javascript")

    assert_equal 2, CodeWorkspace.wave_of("typescript")
    assert_equal 2, CodeWorkspace.wave_of("sql")
    assert_equal 2, CodeWorkspace.wave_of("web")

    assert_nil CodeWorkspace.wave_of("go")
    assert_nil CodeWorkspace.wave_of("Python")
    assert_nil CodeWorkspace.wave_of("")
    assert_nil CodeWorkspace.wave_of(nil)
  end

  test "Release::ORIGINATING_WAVES defaults to empty frozen array and originates? is false for all languages" do
    assert_equal [], CodeWorkspace::Release::ORIGINATING_WAVES
    assert_predicate CodeWorkspace::Release::ORIGINATING_WAVES, :frozen?

    %w[python ruby javascript typescript sql web go].each do |language|
      assert_equal false, CodeWorkspace::Release.originates?(language)
    end
    assert_equal false, CodeWorkspace::Release.originates?(nil)
  end

  test "Release.originates? checks whether language wave is in ORIGINATING_WAVES" do
    with_originating_waves([ 1 ]) do
      assert_equal true, CodeWorkspace::Release.originates?("python")
      assert_equal true, CodeWorkspace::Release.originates?("ruby")
      assert_equal true, CodeWorkspace::Release.originates?("javascript")
      assert_equal false, CodeWorkspace::Release.originates?("typescript")
      assert_equal false, CodeWorkspace::Release.originates?("sql")
      assert_equal false, CodeWorkspace::Release.originates?("web")
      assert_equal false, CodeWorkspace::Release.originates?("unknown")
      assert_equal false, CodeWorkspace::Release.originates?(nil)
    end

    with_originating_waves([ 1, 2 ]) do
      assert_equal true, CodeWorkspace::Release.originates?("python")
      assert_equal true, CodeWorkspace::Release.originates?("typescript")
      assert_equal false, CodeWorkspace::Release.originates?("go")
    end
  end

  test "Refusal and Refused expose pinned fields, defaults, and defensive copies" do
    minimal = CodeWorkspace::Refusal.new(
      code: :workspace_not_released,
      message: "The new workspace for python isn't available to switch on yet."
    )
    assert_equal "workspace_not_released", minimal.code
    assert_equal "The new workspace for python isn't available to switch on yet.", minimal.message
    assert_equal [], minimal.exercises
    assert_equal [], minimal.cohorts
    assert_equal 0, minimal.hidden_cohort_count

    exercises_input = [ { id: 10, title: "Receipt", lesson_title: "Variables" } ]
    cohorts_input = [ { id: 20, name: "Fall 2027" } ]
    positional = CodeWorkspace::Refusal.new(
      "workspace_course_rule",
      "Exercises require the new workspace.",
      exercises_input,
      cohorts_input,
      2
    )

    refute_predicate exercises_input, :frozen?
    refute_predicate cohorts_input, :frozen?
    assert_predicate positional.exercises, :frozen?
    assert_predicate positional.cohorts, :frozen?

    exercises_input << { id: 11, title: "Mutated", lesson_title: "Other" }
    cohorts_input << { id: 21, name: "Mutated" }
    assert_equal [ { id: 10, title: "Receipt", lesson_title: "Variables" } ], positional.exercises
    assert_equal [ { id: 20, name: "Fall 2027" } ], positional.cohorts

    error = CodeWorkspace::Refused.new(positional)
    assert_kind_of StandardError, error
    assert_equal positional, error.refusal
    assert_equal "Exercises require the new workspace.", error.message
    assert_equal(
      {
        error: "workspace_course_rule",
        message: "Exercises require the new workspace.",
        exercises: [ { id: 10, title: "Receipt", lesson_title: "Variables" } ],
        cohorts: [ { id: 20, name: "Fall 2027" } ],
        hidden_cohort_count: 2
      },
      positional.to_response_body
    )
  end

  test "Refusal validates code against CODES and requires Hash entries for exercises and cohorts" do
    assert_raises(ArgumentError) do
      CodeWorkspace::Refusal.new(code: "workspace_unknown", message: "Nope")
    end

    assert_raises(ArgumentError) do
      CodeWorkspace::Refusal.new(code: "", message: "Nope")
    end

    assert_raises(ArgumentError) do
      CodeWorkspace::Refusal.new(code: nil, message: "Nope")
    end

    assert_raises(ArgumentError) do
      CodeWorkspace::Refusal.new(
        code: "workspace_course_rule",
        message: "Nope",
        exercises: [ "Receipt" ]
      )
    end

    assert_raises(ArgumentError) do
      CodeWorkspace::Refusal.new(
        code: "workspace_course_rule",
        message: "Nope",
        exercises: { id: 10, title: "Receipt", lesson_title: "Variables" }
      )
    end

    assert_raises(ArgumentError) do
      CodeWorkspace::Refusal.new(
        code: "workspace_course_rule",
        message: "Nope",
        cohorts: [ "Fall 2027" ]
      )
    end
  end

  test "Refusal::CODES includes every pinned refusal code" do
    expected = %w[
      workspace_not_released
      workspace_pre_release
      workspace_started
      workspace_school_off_blocked
      workspace_course_rule
      workspace_make_new_exercise
      workspace_open_on_web
      workspace_pending_staff
      workspace_save_from_old_tab
      workspace_files_mismatch
    ]
    assert_equal expected, CodeWorkspace::Refusal::CODES
  end

  test "stub modules expose all pinned signatures" do
    assert_nil CodeWorkspace::Guard.switch_change!(cohort: nil, language: "python", to: true, actor: nil, confirmed: true)
    assert_nil CodeWorkspace::Guard.school_switch_change!(school: nil, language: "python", to: false, actor: nil, confirmed: true)
    assert_nil CodeWorkspace::Guard.cohort_placement!(cohort: nil, curriculum: nil, languages_on: [], action: :create, actor: nil)
    assert_nil CodeWorkspace::Guard.exercise_save!(block: nil, before: {}, after: {}, actor: nil)
    assert_nil CodeWorkspace::Guard.exercise_save!(
      block: nil, before: {}, after: {}, actor: nil, confirm_language_change_to: "ruby", confirm_python_change_to: "ruby"
    )
    assert_nil CodeWorkspace::Guard.submission_files!(block: nil, learner: nil, cohort: nil, files: [], entry_path: "main.py")
    assert_nil CodeWorkspace::Guard.submission_files!(
      block: nil, learner: nil, cohort: nil, files: [], entry_path: "main.py", replacing: nil
    )
    assert_nil CodeWorkspace::Guard.text_only_submission!(block: nil, replaced_submission: nil)
    assert_equal [], CodeWorkspace::Guard.course_rule_gaps(curriculum: nil)

    assert_equal false, CodeWorkspace::PreRelease.designated_test_course?(nil)
    assert_nil CodeWorkspace::PreRelease.validate_copy_move!(locked_source: nil, copy: nil, cohort: nil, phase: :move)
    assert_equal false, CodeWorkspace::PreRelease.accepted?(nil, 1)

    assert_equal false, CodeWorkspace::CohortStart.started?(nil)
    assert_nil CodeWorkspace::CohortStart.latch!(nil)

    assert_equal false, CodeWorkspace::ExerciseShape.workspace_only?({}, "python")
    assert_equal [ [ :req, :settings ], [ :req, :language ] ], CodeWorkspace::ExerciseShape.method(:workspace_only?).parameters
    assert_raises(ArgumentError) { CodeWorkspace::ExerciseShape.workspace_only?({}) }

    assert_nil CodeWorkspace::EffectiveLanguage.of(nil)
    assert_equal "", CodeWorkspace::EffectiveStdin.for_check(runner: {}, check: {})

    assert_equal({ entry_path: nil, files: [] }, CodeWorkspace::RunnerFiles.read(nil))
    assert_equal [ [ :req, :block ] ], CodeWorkspace::RunnerFiles.method(:read).parameters
    assert_raises(ArgumentError) { CodeWorkspace::RunnerFiles.read }
    assert_raises(ArgumentError) { CodeWorkspace::RunnerFiles.read(nil, nil) }
  end

  private

  def with_originating_waves(waves)
    original = CodeWorkspace::Release::ORIGINATING_WAVES
    CodeWorkspace::Release.send(:remove_const, :ORIGINATING_WAVES)
    CodeWorkspace::Release.const_set(:ORIGINATING_WAVES, waves.freeze)
    yield
  ensure
    CodeWorkspace::Release.send(:remove_const, :ORIGINATING_WAVES)
    CodeWorkspace::Release.const_set(:ORIGINATING_WAVES, original)
  end
end
