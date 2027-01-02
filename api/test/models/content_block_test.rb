require "test_helper"

class ContentBlockTest < ActiveSupport::TestCase
  def setup
    curriculum = Curriculum.create!(name: "Content Block Curriculum")
    curriculum_module = CurriculumModule.create!(
      curriculum: curriculum,
      name: "Prework",
      position: 0,
      schedule_days: "daily"
    )
    @lesson = Lesson.create!(
      curriculum_module: curriculum_module,
      title: "Variables",
      position: 0,
      release_day: 0
    )
  end

  test "effective submission type legacy truth table and explicit precedence" do
    JSON.parse(File.read(Rails.root.join("../fixtures/effective-submission-type.json"))).each do |row|
      @lesson.update!(requires_submission: row.fetch("requires_submission"))
      @lesson.curriculum_module.update!(module_type: row.fetch("prework") ? :prework : :live_class)
      block = @lesson.content_blocks.build(block_type: row.fetch("block"), filename: row["filename"], position: 0)
      assert_equal row.fetch("expected"), block.effective_submission_type(requires_github: row.fetch("requires_github")), row.inspect
      ContentBlock.submission_types.keys.each do |explicit|
        block.submission_type = explicit
        assert_equal explicit, block.effective_submission_type(requires_github: row.fetch("requires_github"))
      end
    end
  end

  test "runner config keeps other keys, trims checks and drops empty optional fields" do
    block = @lesson.content_blocks.create!(block_type: :exercise, position: 0, submission_type: :text_submission, submission_config: {
      "notes" => "keep me",
      runner: { enabled: true, language: " Ruby ", starter_code: "", checks: [ { id: " c1 ", name: " Prints ", code: "assert true" } ] }
    })

    assert_equal "keep me", block.submission_config["notes"]
    assert_equal({ "enabled" => true, "language" => "ruby", "checks" => [ { "id" => "c1", "name" => "Prints", "code" => "assert true" } ] },
      block.submission_config["runner"])
    assert block.runner_checks?

    block.update!(submission_config: { "runner" => { "enabled" => false, "starter_code" => nil, "checks" => [] } })
    assert_equal({ "enabled" => false }, block.reload.submission_config["runner"])
    assert_not block.runner_checks?
    block.update!(submission_config: { "runner" => { "enabled" => true, "checks" => nil } })
    assert_equal({ "enabled" => true }, block.reload.submission_config["runner"])
  end

  test "Python survives old editors and only an explicit target can replace it" do
    block = @lesson.content_blocks.create!(block_type: :exercise, position: 0, submission_type: :text_submission,
      submission_config: { runner: { enabled: true, language: " Python " } })
    assert_equal "python", block.reload.runner_config["language"]
    block.update!(submission_config: { runner: { language: "python", starter_code: "print(1)" } })
    [ {}, { runner: {} }, { runner: { language: "ruby" } },
      { runner: { language: "javascript" }, confirm_python_change_to: "ruby" } ].each do |config|
      assert_not block.update(submission_config: config)
      assert_match(/web lesson editor/, block.errors[:submission_config].join)
      assert_equal "print(1)", block.reload.runner_config["starter_code"]
    end
    block.update!(submission_config: { runner: { language: "ruby" }, confirm_python_change_to: "ruby" })
    assert_equal({ "runner" => { "language" => "ruby" } }, block.reload.submission_config)
  end

  test "a Python runner keeps its file fields in step, and an oversized starter gets one message" do
    block = @lesson.content_blocks.create!(block_type: :exercise, position: 0, submission_type: :text_submission, filename: "receipt.py",
      submission_config: { runner: { enabled: true, language: "python", starter_code: "total = 0" } })
    assert_equal({ "enabled" => true, "language" => "python", "starter_code" => "total = 0", "entry_path" => "receipt.py",
                   "files" => [ { "path" => "receipt.py", "content" => "total = 0" } ] }, block.runner_config)

    assert_not block.update(submission_config: { runner: { enabled: true, language: "python", starter_code: "x" * 20_001 } })
    assert_equal [ "Submission config runner starter code must be 20,000 characters or fewer" ], block.errors.full_messages
    assert_equal "total = 0", block.reload.runner_config.dig("files", 0, "content")
  end

  test "discarding runner confirmation tolerates a non-object config on a validation-free save" do
    block = @lesson.content_blocks.create!(block_type: :exercise, position: 0)
    block.submission_config = []
    assert_not block.valid?
    assert_includes block.errors[:submission_config], "must be an object"
    block.save!(validate: false)
    assert_equal [], block.reload.submission_config
  end

  test "a disabled Python runner still protects starter code and checks from legacy edits" do
    block = @lesson.content_blocks.create!(block_type: :exercise, position: 0, submission_type: :text_submission)
    disabled = { enabled: false, language: "python" }
    [ { starter_code: "print(1)" }, { checks: [ { id: "ok", name: "Runs", code: "assert error is None" } ] } ].each do |content|
      block.update!(submission_config: { runner: disabled.merge(content) })
      assert_not block.update(submission_config: { runner: { enabled: false, language: "ruby" } })
      assert_equal "python", block.reload.runner_config["language"]
    end
    block.update!(submission_config: { runner: disabled })
    assert_not block.update(submission_config: { runner: { enabled: true, language: "ruby" } })
    block.update!(submission_config: { runner: { enabled: false, language: "ruby" }, confirm_python_change_to: "ruby" })
    assert_equal "ruby", block.reload.runner_config["language"]
  end

  test "a Python save that doesn't send the runner treats its stored paths as unsent" do
    block = @lesson.content_blocks.create!(block_type: :exercise, position: 0, submission_type: :text_submission, filename: "receipt.py",
      submission_config: { runner: { enabled: true, language: "python", starter_code: "total = 0" } })
    block = ContentBlock.find(block.id)
    block.update!(filename: nil)
    assert_equal [ nil, "main.py", [ { "path" => "main.py", "content" => "total = 0" } ], "total = 0" ],
      [ block.reload.filename, *block.runner_config.values_at("entry_path", "files", "starter_code") ]

    # The same runner sent back (an echo) names a blank block.
    block.update!(filename: nil, submission_config: { runner: block.runner_config.merge("entry_path" => "receipt.py", "files" => [ { "path" => "receipt.py", "content" => "total = 0" } ]) })
    assert_equal [ "receipt.py", "receipt.py" ], [ block.reload.filename, block.runner_config["entry_path"] ]
  end

  test "a reload after a failed save forgets the assigned runner, so a name-only save treats the stored paths as unsent" do
    block = @lesson.content_blocks.create!(block_type: :exercise, position: 0, submission_type: :text_submission, filename: "receipt.py",
      submission_config: { runner: { enabled: true, language: "python", starter_code: "total = 0" } })
    block = ContentBlock.find(block.id)
    block.submission_config = { runner: { enabled: true, language: "python", starter_code: "x" * 20_001 } }
    assert_not block.save
    block.reload
    block.update!(filename: nil)
    assert_equal [ nil, "main.py", [ { "path" => "main.py", "content" => "total = 0" } ], "total = 0" ],
      [ block.reload.filename, *block.runner_config.values_at("entry_path", "files", "starter_code") ]
  end

  test "two successful saves on one instance: the second, name-only save treats the stored paths as unsent" do
    block = @lesson.content_blocks.create!(block_type: :exercise, position: 0, submission_type: :text_submission, filename: "receipt.py",
      submission_config: { runner: { enabled: true, language: "python", starter_code: "total = 0" } })
    block.update!(submission_config: block.runner_config.merge("starter_code" => "total = 1").then { |runner| { "runner" => runner.except("files") } })
    assert_equal [ "receipt.py", "total = 1" ], [ block.runner_config["entry_path"], block.runner_config.dig("files", 0, "content") ]
    block.update!(filename: nil)
    assert_equal [ nil, "main.py", [ { "path" => "main.py", "content" => "total = 1" } ] ],
      [ block.reload.filename, *block.runner_config.values_at("entry_path", "files") ]
  end

  test "runner config refuses malformed shapes, oversized code, duplicate ids, too many checks and other languages" do
    check = ->(id = "c1", **overrides) { { "id" => id, "name" => "Check", "code" => "assert true" }.merge(overrides.stringify_keys) }
    invalid = {
      "not an object" => "runner must be an object",
      { "enabled" => "yes" } => "runner enabled must be true or false",
      { "enabled" => "true" } => "runner enabled must be true or false",
      { "enabled" => nil } => "runner enabled must be true or false",
      { "enabled" => 1 } => "runner enabled must be true or false",
      { "language" => nil } => "runner language must be ruby, javascript or python",
      { "checks" => { "id" => "c1" } } => "runner checks must be a list",
      { "language" => "go" } => "runner language must be ruby, javascript or python",
      { "timeout" => 5 } => "runner has unsupported settings: timeout",
      { "starter_code" => 12 } => "runner starter code must be text",
      { "starter_code" => "x" * 20_001 } => "runner starter code must be 20,000 characters or fewer",
      { "checks" => "assert true" } => "runner checks must be a list",
      { "checks" => Array.new(21) { |index| check.call("c#{index}") } } => "runner can have at most 20 checks",
      { "checks" => [ "assert true" ] } => "runner check 1 must have only an id, name and code",
      { "checks" => [ check.call.merge("passed" => true) ] } => "runner check 1 must have only an id, name and code",
      { "checks" => [ check.call(" ") ] } => "runner check 1 needs a id",
      { "checks" => [ check.call(name: "") ] } => "runner check 1 needs a name",
      { "checks" => [ check.call(code: " ") ] } => "runner check 1 needs a check code",
      { "checks" => [ check.call("x" * 65) ] } => "runner check 1 id must be 64 characters or fewer",
      { "checks" => [ check.call(name: "x" * 121) ] } => "runner check 1 name must be 120 characters or fewer",
      { "checks" => [ check.call(code: "x" * 10_001) ] } => "runner check 1 code must be 10,000 characters or fewer",
      { "checks" => [ check.call, check.call ] } => "runner check ids must be unique"
    }
    invalid.each do |runner, message|
      block = @lesson.content_blocks.build(block_type: :exercise, position: 0, submission_type: :text_submission, submission_config: { "runner" => runner })
      assert_not block.valid?, runner.inspect.first(80)
      assert_includes block.errors[:submission_config], message, runner.inspect.first(80)
    end

    limits = { "starter_code" => "x" * 20_000, "checks" => Array.new(20) { |index| check.call("c#{index}", code: "x" * 10_000) } }
    assert @lesson.content_blocks.build(block_type: :exercise, position: 0, submission_config: { "runner" => limits }).valid?
  end

  test "normalizes duplicated protocol prefixes in video urls" do
    block = @lesson.content_blocks.create!(
      block_type: :video,
      position: 0,
      video_url: "htthttps://youtu.be/fhFHE7yHAjs"
    )

    assert_equal "https://youtu.be/fhFHE7yHAjs", block.video_url
  end

  test "rejects video urls without an http host" do
    block = @lesson.content_blocks.new(block_type: :video, position: 0, video_url: "youtube-video")

    refute block.valid?
    assert_includes block.errors[:video_url], "must be a valid http or https URL"
  end

  test "display_title falls back to the lesson title and then a generic label" do
    block = ContentBlock.new(lesson: @lesson, block_type: :exercise, position: 0, title: "  ")
    assert_equal "Variables", block.display_title
    block.title = "Swap two values"
    assert_equal "Swap two values", block.display_title
    block.title = nil
    @lesson.title = ""
    assert_equal "your exercise", block.display_title
    assert_equal "Exercise", block.display_title(fallback: "Exercise")
  end

  test "study_helper_setting defaults to not_set and is allowed only on exercise and code_challenge blocks" do
    %i[exercise code_challenge].each do |kind|
      block = @lesson.content_blocks.create!(block_type: kind, position: 0)
      assert_equal "not_set", block.study_helper_setting
      assert block.study_helper_setting_not_set?

      block.update!(study_helper_setting: :hints_on)
      assert_equal "hints_on", block.reload.study_helper_setting

      block.update!(study_helper_setting: :no_ai_help)
      assert_equal "no_ai_help", block.reload.study_helper_setting
    end

    %i[checkpoint text video recording].each do |kind|
      block = @lesson.content_blocks.build(block_type: kind, position: 0, study_helper_setting: :hints_on)
      refute block.valid?, "Expected #{kind} with hints_on to be invalid"
      assert_includes block.errors[:study_helper_setting], "is only available for exercise and code challenge blocks"

      saved = @lesson.content_blocks.create!(block_type: kind, position: 1)
      assert_equal "not_set", saved.study_helper_setting
      assert_raises(ActiveRecord::StatementInvalid) do
        ActiveRecord::Base.transaction(requires_new: true) do
          ContentBlock.where(id: saved.id).update_all(study_helper_setting: 1)
        end
      end
    end

    exercise = @lesson.content_blocks.create!(block_type: :exercise, position: 2)
    assert_raises(ActiveRecord::StatementInvalid) do
      ActiveRecord::Base.transaction(requires_new: true) do
        ContentBlock.where(id: exercise.id).update_all(study_helper_setting: 9)
      end
    end
  end

  test "changing study_helper_setting audits once per change and resets cleanly when block_type becomes non-exercise" do
    school = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    actor = User.create!(clerk_id: "cb_audit_actor_#{SecureRandom.hex(4)}", email: "cb-audit@example.test", role: :admin)
    SchoolAuditEvent.delete_all

    block = SchoolAuditLedger::Current.set(actor: actor) do
      @lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Loop practice")
    end
    assert_empty SchoolAuditEvent.where(action: "study_helper.block_setting_changed")

    SchoolAuditLedger::Current.set(actor: actor) do
      block.update!(study_helper_setting: :hints_on)
      block.update!(title: "Loop practice updated")
      block.update!(study_helper_setting: :no_ai_help)
      block.update!(block_type: :checkpoint)
    end

    events = SchoolAuditEvent.where(action: "study_helper.block_setting_changed", subject_id: block.id).order(:id).to_a
    assert_equal 3, events.size
    assert_equal [ school.id ] * 3, events.map(&:school_id)
    assert_equal [ actor.id ] * 3, events.map(&:actor_id)
    assert_equal [ "ContentBlock" ] * 3, events.map(&:subject_type)
    assert_equal [
      { "study_helper_setting" => %w[not_set hints_on] },
      { "study_helper_setting" => %w[hints_on no_ai_help] },
      { "study_helper_setting" => %w[no_ai_help not_set] }
    ], events.map(&:changeset)
    assert_equal({ "lesson_id" => @lesson.id, "curriculum_id" => @lesson.curriculum_module.curriculum_id }, events.first.details)
    assert_equal "not_set", block.reload.study_helper_setting
  end

  test "the final-project mark defaults off, goes only on exercise-like blocks, and stays through a later type change" do
    School.csg || School.create!(id: School::CSG_ID, slug: School::CSG_SLUG, name: School::CSG_NAME, time_zone: "UTC")
    actor = User.create!(clerk_id: "cb_final_project_#{SecureRandom.hex(4)}", email: "cb-final-project@example.test", role: :admin)
    SchoolAuditEvent.delete_all

    %i[exercise code_challenge].each do |kind|
      block = @lesson.content_blocks.create!(block_type: kind, position: 0)
      refute block.study_helper_final_project
      block.update!(study_helper_final_project: true)
      assert block.reload.study_helper_final_project
    end
    %i[checkpoint text video].each do |kind|
      block = @lesson.content_blocks.build(block_type: kind, position: 0, study_helper_final_project: true)
      refute block.valid?
      assert_includes block.errors[:study_helper_final_project], "can only mark an exercise or code challenge block"
    end

    project = SchoolAuditLedger::Current.set(actor: actor) do
      block = @lesson.content_blocks.create!(block_type: :exercise, position: 1, title: "Expense summary", study_helper_final_project: true)
      block.update!(title: "Expense summary, revised")
      block.update!(block_type: :text, body: "Now a reading.")
      block
    end
    assert project.reload.study_helper_final_project, "a type change keeps the mark so the checks still find and refuse it"
    project.update!(study_helper_final_project: false)

    events = SchoolAuditEvent.where(action: "study_helper.final_project_marked", subject_id: project.id).order(:id).to_a
    assert_equal [ [ false, true ], [ true, false ] ], events.map { |event| event.changeset.fetch("study_helper_final_project") }
    assert_equal actor.id, events.first.actor_id
    assert_equal({ "lesson_id" => @lesson.id, "curriculum_id" => @lesson.curriculum_module.curriculum_id }, events.first.details)
  end
end
