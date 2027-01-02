require "test_helper"

# p1.02 (#887): the server-built Python submission snapshot and the
# loaded-checks state, through the real submission endpoints.
class PythonSubmissionSnapshotRequestTest < ActionDispatch::IntegrationTest
  CHECKS = [
    { "id" => "total", "name" => "Adds the total", "code" => "assert total(2, 3) == 5" },
    { "id" => "tax", "name" => "Adds tax", "code" => "assert tax(100) == 104" }
  ].freeze
  EVIDENCE = %w[text notes runner_snapshot grade feedback num_submissions updated_at].freeze

  setup do
    @curriculum = Curriculum.create!(name: "+qa- Python")
    @mod = CurriculumModule.create!(curriculum: @curriculum, name: "Python", position: 0, day_offset: 0, schedule_days: "weekdays", module_type: :live_class)
    @lesson = Lesson.create!(curriculum_module: @mod, title: "Receipts", position: 0, release_day: 0, requires_submission: true)
    @block = ContentBlock.create!(lesson: @lesson, block_type: :exercise, position: 0, title: "Receipt", body: "Add it up",
      submission_type: :text_submission, filename: "receipt.py",
      submission_config: { runner: { enabled: true, language: "python", starter_code: "def total(a, b):\n    pass\n", checks: CHECKS } })
    @ruby_block = ContentBlock.create!(lesson: @lesson, block_type: :exercise, position: 1, title: "Ruby", body: "Add it up",
      submission_type: :text_submission, filename: "total.rb", submission_config: { runner: { enabled: true, language: "ruby", checks: CHECKS } })
    @student = User.create!(clerk_id: "qa_py_student", email: "student+qa-py@example.test", first_name: "Py", last_name: "Learner", role: :student)
    @instructor = User.create!(clerk_id: "qa_py_instructor", email: "instructor+qa-py@example.test", first_name: "Py", last_name: "Staff", role: :instructor)
    @cohort = Cohort.create!(curriculum: @curriculum, name: "+qa- Cohort", start_date: Date.current, status: :active)
    @cohort.cohort_instructor_assignments.create!(user: @instructor)
    @enrollment = Enrollment.create!(user: @student, cohort: @cohort, status: :active)
    ModuleAssignment.create!(enrollment: @enrollment, curriculum_module: @mod, unlocked: true)
  end

  test "a web create stores the server's snapshot, and the loaded-checks state is same, different or not known" do
    page_revision = lesson_block(@block.id).fetch("runner_checks_revision")
    assert_equal PythonSubmissionSnapshot.revision(filename: "receipt.py", submission_config: @block.reload.submission_config), page_revision
    refute lesson_block(@ruby_block.id).key?("runner_checks_revision")

    code = "def total(a, b):\n    return a + b\n"
    body = submit(text: code, notes: "I added them.", loaded_checks_revision: page_revision)
    assert_response :created
    assert_equal({
      "format" => 1, "language" => "python", "engine" => { "id" => "pyodide-314.0.3" },
      "entry_path" => "receipt.py", "files" => [ { "path" => "receipt.py", "content" => code } ],
      "checks" => CHECKS, "checks_revision" => page_revision, "loaded_checks" => "same"
    }, body.dig("submission", "runner_snapshot"))
    assert_equal body.dig("submission", "runner_snapshot"), Submission.find(body.dig("submission", "id")).runner_snapshot

    # A stale page (the checks changed after it loaded), then an old phone build that sends text only.
    assert_equal "different", submit(text: code, loaded_checks_revision: "sha256:#{'0' * 64}").dig("submission", "runner_snapshot", "loaded_checks")
    phone = submit(text: code)
    assert_equal [ "not_known", page_revision ], phone.dig("submission", "runner_snapshot").values_at("loaded_checks", "checks_revision")
    assert_equal 3, Submission.where(content_block: @block).count
  end

  test "browser-sent checks, files and snapshot are ignored, and other languages get no snapshot" do
    forged = [ { "id" => "x", "name" => "Always passes", "code" => "pass" } ]
    body = submit(text: "print(1)", checks: forged, files: [ { path: "other.py", content: "print(2)" } ], entry_path: "other.py",
      runner_snapshot: { "checks" => forged, "loaded_checks" => "same" }, loaded_checks_revision: { "checks" => forged })
    assert_response :created
    snapshot = Submission.find(body.dig("submission", "id")).runner_snapshot
    assert_equal [ CHECKS, [ { "path" => "receipt.py", "content" => "print(1)" } ], "not_known" ], snapshot.values_at("checks", "files", "loaded_checks")

    ruby = submit(block: @ruby_block, text: "puts 1", loaded_checks_revision: "sha256:#{'0' * 64}")
    assert_response :created
    refute ruby.fetch("submission").key?("runner_snapshot")
    assert_nil Submission.find(ruby.dig("submission", "id")).runner_snapshot
  end

  test "an ungraded learner edit replaces source, files, entry, language and checks together, on the same row" do
    created = submit(text: "print(1)", loaded_checks_revision: lesson_block(@block.id).fetch("runner_checks_revision"))
    id = created.dig("submission", "id")
    stale = lesson_block(@block.id).fetch("runner_checks_revision")

    # The author renames the file and edits a check after the learner's page loaded.
    new_checks = [ CHECKS.first, CHECKS.last.merge("code" => "assert tax(100) == 105") ]
    @block.update!(filename: "bill.py", submission_config: { runner: @block.runner_config.except("entry_path", "files").merge("checks" => new_checks) })
    fresh = lesson_block(@block.id).fetch("runner_checks_revision")
    refute_equal stale, fresh

    assert_no_difference -> { Submission.count } do
      edit(id, text: "print(2)", notes: "Fixed it.", loaded_checks_revision: stale)
    end
    assert_response :success
    snapshot = Submission.find(id).runner_snapshot
    assert_equal [ "bill.py", [ { "path" => "bill.py", "content" => "print(2)" } ], new_checks, fresh, "different" ],
      snapshot.values_at("entry_path", "files", "checks", "checks_revision", "loaded_checks")

    edit(id, text: "print(3)", loaded_checks_revision: fresh)
    assert_equal [ "print(3)", "same" ], Submission.find(id).runner_snapshot.then { |s| [ s.dig("files", 0, "content"), s["loaded_checks"] ] }
    edit(id, notes: "Phone edit.")
    assert_equal [ "print(3)", "not_known" ], Submission.find(id).runner_snapshot.then { |s| [ s.dig("files", 0, "content"), s["loaded_checks"] ] }

    # The exercise stops being Python: the next edit clears the snapshot with the language.
    @block.update!(submission_config: { runner: { enabled: true, language: "ruby", checks: CHECKS }, confirm_python_change_to: "ruby" })
    edit(id, text: "puts 4", loaded_checks_revision: fresh)
    assert_response :success
    assert_nil Submission.find(id).runner_snapshot
    assert_equal 1, Submission.where(content_block: @block).count
  end

  test "an edit of a pre-release Python attempt builds its snapshot; a pre-release attempt otherwise reads as before" do
    legacy = Submission.create!(user: @student, enrollment: @enrollment, content_block: @block, submission_type: :text_submission, text: "print(0)")
    as_user(@student) { get "/api/v1/submissions/#{legacy.id}", headers: auth_headers }
    assert_response :success
    refute response.parsed_body.fetch("submission").key?("runner_snapshot")

    edit(legacy.id, text: "print(1)")
    assert_equal [ "print(1)", "not_known" ], legacy.reload.runner_snapshot.then { |s| [ s.dig("files", 0, "content"), s["loaded_checks"] ] }
  end

  test "staff grades and feedback keep the snapshot; staff changes to code, files or notes are refused with the evidence unchanged" do
    id = submit(text: "print(1)", notes: "Mine.", loaded_checks_revision: lesson_block(@block.id).fetch("runner_checks_revision")).dig("submission", "id")
    submission = Submission.find(id)
    snapshot = submission.runner_snapshot
    refused = [ { text: "print('staff')" }, { notes: "Staff notes" }, { notes: nil }, { notes: "" },
      { files: [ { path: "other.py", content: "print(1)" } ] }, { files: [ { path: "receipt.py", content: "print(2)" } ] },
      { files: [] }, { files: "print(1)" }, { entry_path: "other.py" } ]

    assert_staff_refusals(submission, refused, "ungraded")

    as_user(@instructor) do
      patch "/api/v1/submissions/#{id}/grade", params: { grade: "A", feedback: "Nice.", base_submission_updated_at: submission.reload.updated_at.iso8601(6) }, headers: auth_headers, as: :json
    end
    assert_response :success
    assert_equal [ "A", "Nice.", snapshot ], submission.reload.then { |s| [ s.grade, s.feedback, s.runner_snapshot ] }
    as_user(@instructor) do
      patch "/api/v1/submissions/#{id}/grade", params: { grade: "B", feedback: "Nice, with one fix.", base_submission_updated_at: submission.updated_at.iso8601(6) }, headers: auth_headers, as: :json
    end
    assert_response :success
    assert_equal [ "B", "Nice, with one fix.", snapshot ], submission.reload.then { |s| [ s.grade, s.feedback, s.runner_snapshot ] }
    assert_staff_refusals(submission, refused, "graded")

    # The runner is turned off (and its checks deleted) after the attempt.
    @block.update!(submission_config: { runner: { enabled: false, language: "python" } })
    assert_staff_refusals(submission, refused, "runner off")
    Submission.where(id: id).update_all(grade: nil)
    assert_staff_refusals(submission.reload, refused, "runner off, ungraded")

    # A staff save that echoes the stored evidence exactly still succeeds.
    echo = { text: "print(1)", notes: "Mine.", files: [ { content: "print(1)", path: "receipt.py" } ], entry_path: "receipt.py", checks: [] }
    as_user(@instructor) { patch "/api/v1/submissions/#{id}", params: echo, headers: auth_headers, as: :json }
    assert_response :success
    assert_equal snapshot, submission.reload.runner_snapshot
  end

  test "staff notes between null and empty count as a change on a snapshotted attempt, both ways" do
    id = submit(text: "print(1)").dig("submission", "id")
    submission = Submission.find(id)
    assert_nil submission.notes
    assert_staff_refusals(submission, [ { notes: "" } ], "null to empty")
    as_user(@instructor) { patch "/api/v1/submissions/#{id}", params: { notes: nil }, headers: auth_headers, as: :json }
    assert_response :success

    edit(id, notes: "")
    assert_equal "", submission.reload.notes
    assert_staff_refusals(submission, [ { notes: nil } ], "empty to null")
    as_user(@instructor) { patch "/api/v1/submissions/#{id}", params: { notes: "" }, headers: auth_headers, as: :json }
    assert_response :success
  end

  test "staff keep today's edits on an attempt without a snapshot until a learner edit captures one" do
    legacy = Submission.create!(user: @student, enrollment: @enrollment, content_block: @block, submission_type: :text_submission, text: "print(0)")
    as_user(@instructor) { patch "/api/v1/submissions/#{legacy.id}", params: { text: "print('staff')", notes: "Staff note" }, headers: auth_headers, as: :json }
    assert_response :success
    assert_equal [ "print('staff')", "Staff note", nil ], legacy.reload.then { |s| [ s.text, s.notes, s.runner_snapshot ] }

    edit(legacy.id, text: "print(1)")
    assert_response :success
    assert_equal "print(1)", legacy.reload.runner_snapshot.dig("files", 0, "content")
    assert_staff_refusals(legacy, [ { text: "print('staff again')" }, { notes: "Another" } ], "captured")
    @block.update!(submission_config: { runner: { enabled: false, language: "python" } })
    assert_staff_refusals(legacy, [ { text: "print('staff again')" }, { notes: "Another" } ], "captured, runner off")
  end

  test "a learner edit after the runner is turned off rebuilds the snapshot with the authored checks, empty when deleted" do
    id = submit(text: "print(1)").dig("submission", "id")
    @block.update!(submission_config: { runner: @block.runner_config.merge("enabled" => false).except("entry_path", "files") })
    edit(id, notes: "Still here.")
    assert_response :success
    snapshot = Submission.find(id).runner_snapshot
    assert_equal [ "python", [ { "path" => "receipt.py", "content" => "print(1)" } ], CHECKS ], snapshot.values_at("language", "files", "checks")

    @block.update!(submission_config: { runner: { enabled: false, language: "python" } })
    edit(id, text: "print(2)")
    assert_response :success
    snapshot = Submission.find(id).runner_snapshot
    assert_equal [ [ { "path" => "receipt.py", "content" => "print(2)" } ], [] ], snapshot.values_at("files", "checks")
    assert_equal PythonSubmissionSnapshot.revision(filename: "receipt.py", submission_config: @block.reload.submission_config), snapshot["checks_revision"]
  end

  test "a runner with no language on a .py file is Python on GET, POST and PATCH; an explicit Ruby runner on a .py file is not" do
    inferred = ContentBlock.create!(lesson: @lesson, block_type: :exercise, position: 2, title: "Inferred", body: "Add it up",
      submission_type: :text_submission, filename: "receipt.py", submission_config: { runner: { enabled: true, checks: CHECKS } })
    assert_nil inferred.reload.runner_config["language"]
    revision = lesson_block(inferred.id).fetch("runner_checks_revision")
    assert_match PythonSubmissionSnapshot::REVISION, revision

    created = submit(block: inferred, text: "print(1)", loaded_checks_revision: revision)
    assert_response :created
    snapshot = created.dig("submission", "runner_snapshot")
    assert_equal [ "python", "receipt.py", CHECKS, revision, "same" ], snapshot.values_at("language", "entry_path", "checks", "checks_revision", "loaded_checks")
    edit(created.dig("submission", "id"), text: "print(2)", loaded_checks_revision: revision)
    assert_response :success
    assert_equal [ "print(2)", "same" ], Submission.find(created.dig("submission", "id")).runner_snapshot.then { |s| [ s.dig("files", 0, "content"), s["loaded_checks"] ] }

    # The block's language hint names Python when there is no file name.
    hinted = ContentBlock.create!(lesson: @lesson, block_type: :exercise, position: 3, title: "Hinted", body: "Add it up",
      submission_type: :text_submission, metadata: { language: "python" }, submission_config: { runner: { enabled: true } })
    assert_match PythonSubmissionSnapshot::REVISION, lesson_block(hinted.id).fetch("runner_checks_revision")
    assert_equal "main.py", submit(block: hinted, text: "print(1)").dig("submission", "runner_snapshot", "entry_path")

    ruby = ContentBlock.create!(lesson: @lesson, block_type: :exercise, position: 4, title: "Ruby on .py", body: "Add it up",
      submission_type: :text_submission, filename: "receipt.py", submission_config: { runner: { enabled: true, language: "ruby", checks: CHECKS } })
    refute lesson_block(ruby.id).key?("runner_checks_revision")
    body = submit(block: ruby, text: "puts 1")
    assert_response :created
    refute body.fetch("submission").key?("runner_snapshot")
    edit(body.dig("submission", "id"), text: "puts 2")
    assert_nil Submission.find(body.dig("submission", "id")).runner_snapshot
  end

  test "staff can still edit the text of work that isn't Python" do
    ruby = Submission.create!(user: @student, enrollment: @enrollment, content_block: @ruby_block, submission_type: :text_submission, text: "puts 1")
    as_user(@instructor) { patch "/api/v1/submissions/#{ruby.id}", params: { text: "puts 2" }, headers: auth_headers, as: :json }
    assert_response :success
    assert_equal [ "puts 2", nil ], ruby.reload.then { |s| [ s.text, s.runner_snapshot ] }
  end

  test "the model refuses a snapshot whose file isn't the submission text" do
    id = submit(text: "print(1)").dig("submission", "id")
    submission = Submission.find(id)
    refute submission.update(text: "print(2)")
    assert_equal [ "Runner snapshot must hold the submitted text" ], submission.errors.full_messages
  end

  private

  def assert_staff_refusals(submission, requests, label)
    before = evidence(submission.reload)
    requests.each do |params|
      as_user(@instructor) { patch "/api/v1/submissions/#{submission.id}", params: params, headers: auth_headers, as: :json }
      assert_response :unprocessable_entity, "#{label}: #{params.keys.join}"
      assert_equal [ Api::V1::SubmissionsController::PYTHON_EVIDENCE_LOCKED ], response.parsed_body["errors"]
      assert_equal before, evidence(submission.reload), "#{label}: #{params.keys.join}"
    end
  end

  def evidence(submission) = submission.attributes.slice(*EVIDENCE)

  def lesson_block(block_id)
    as_user(@student) { get "/api/v1/lessons/#{@lesson.id}", headers: auth_headers }
    assert_response :success
    response.parsed_body.dig("lesson", "content_blocks").find { |block| block["id"] == block_id }
  end

  def submit(block: @block, **params)
    as_user(@student) { post "/api/v1/submissions", params: { content_block_id: block.id, **params }, headers: auth_headers, as: :json }
    response.parsed_body
  end

  def edit(id, **params)
    as_user(@student) { patch "/api/v1/submissions/#{id}", params: params, headers: auth_headers, as: :json }
    response.parsed_body
  end

  def auth_headers
    { "Authorization" => "Bearer test_token" }
  end

  def as_user(user)
    payload = { "sub" => user.clerk_id, "email" => user.email, "first_name" => user.first_name, "last_name" => user.last_name }
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| payload }
    yield
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
