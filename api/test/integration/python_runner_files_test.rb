require "test_helper"

# Request fixtures for the Python runner's one-file format (PythonRunnerFiles).
# Web saves go through PUT /lessons/:id/block_editor, phone saves through
# PATCH /lessons/:id/editor, with the payloads in fixtures/python-runner-saves.json:
# the mobile tests build the phone ones with the phone's submissionConfigWithRunner
# and the web tests build web_save with the editor's draftPayload.
# Every refusal also changes the lesson title and another block, checks the
# exact message, and compares the reloaded rows, timestamps included.
class PythonRunnerFilesRequestTest < ActionDispatch::IntegrationTest
  SAVES = JSON.parse(File.read(Rails.root.join("../fixtures/python-runner-saves.json"))).freeze
  DISAGREE = "The file name and entry_path disagree: receipt.py vs main.py".freeze
  RESERVED = "files_editable and stdin arrive in a later release".freeze

  def setup
    curriculum = Curriculum.create!(name: "QA Python Format")
    mod = CurriculumModule.create!(curriculum: curriculum, name: "Python basics", position: 0, day_offset: 0, schedule_days: "weekdays")
    @lesson = Lesson.create!(curriculum_module: mod, title: "Receipts", position: 0, release_day: 0)
    @reading = @lesson.content_blocks.create!(block_type: :text, position: 0, title: "About receipts", body: "Receipts add prices.")
    @exercise = @lesson.content_blocks.create!(block_type: :exercise, position: 1, title: "Add the receipt", body: "Add up `prices`.",
      submission_type: :text_submission, filename: SAVES.dig("stored", "filename"), submission_config: SAVES.dig("stored", "submission_config"))
    @author = User.create!(clerk_id: "clerk_qa_python_format_author", email: "author+qa-python-format@example.invalid",
      first_name: "QA", last_name: "Author", role: :admin)
  end

  test "the stored fixture is already in the mapped shape" do
    assert_equal SAVES.dig("stored", "submission_config"), @exercise.reload.submission_config
    assert_equal "receipt.py", @exercise.filename
  end

  test "pasting a manifest entry with a blank name takes the name from entry_path" do
    @exercise.update_columns(filename: nil, submission_config: {})
    save_web(filename: nil, runner: SAVES["paste_manifest_entry"])
    assert_response :success
    @exercise.reload
    assert_equal "receipt.py", @exercise.filename
    assert_equal "prices = [3, 4]\ntotal = 0\n", @exercise.runner_config["starter_code"]
    assert_equal SAVES.dig("paste_manifest_entry", "files"), @exercise.runner_config["files"]
    assert_equal "receipt.py", @exercise.runner_config["entry_path"]

    # Only files[0].path sent: the name comes from it.
    @exercise.update_columns(filename: "", submission_config: {})
    save_web(filename: "", runner: SAVES["paste_manifest_entry"].except("entry_path"))
    assert_response :success
    assert_equal [ "receipt.py", "receipt.py" ], [ @exercise.reload.filename, @exercise.runner_config["entry_path"] ]
  end

  test "pasting a manifest entry under a conflicting name is refused" do
    @exercise.update_columns(filename: "main.py", submission_config: {})
    refused_web("The file name and entry_path disagree: main.py vs receipt.py", filename: "main.py", runner: SAVES["paste_manifest_entry"])
  end

  test "a blank name with no path is main.py" do
    @exercise.update_columns(filename: nil, submission_config: {})
    save_web(filename: nil, runner: { enabled: true, language: "python", starter_code: "print(1)" })
    assert_response :success
    @exercise.reload
    assert_nil @exercise.filename
    assert_equal [ "main.py", [ { "path" => "main.py", "content" => "print(1)" } ] ], @exercise.runner_config.values_at("entry_path", "files")
  end

  test "clearing the name without sending the runner falls back to main.py and keeps the code and checks" do
    # A filename-only PATCH.
    as_user(@author) { patch "/api/v1/content_blocks/#{@exercise.id}", params: { filename: nil }, headers: auth_headers, as: :json }
    assert_response :success
    assert_cleared_to_main_py

    # A lesson PUT that clears the name and leaves submission_config out.
    reset_exercise
    save_web(filename: "", runner: nil)
    assert_response :success
    assert_cleared_to_main_py(filename: "")
  end

  test "clearing the name while echoing the stored paths keeps the stored name" do
    save_web(filename: "", runner: stored_runner)
    assert_response :success
    @exercise.reload
    assert_equal [ "receipt.py", "receipt.py", [ { "path" => "receipt.py", "content" => "total = 0\n" } ], "total = 0\n" ],
      [ @exercise.filename, *@exercise.runner_config.values_at("entry_path", "files", "starter_code") ]
    assert_equal stored_runner["checks"], @exercise.runner_config["checks"]
  end

  test "a save that changes only files[0].path or only entry_path to disagree is refused" do
    refused_web(DISAGREE, filename: "receipt.py", runner: stored_runner.merge("files" => [ { "path" => "main.py", "content" => "total = 0\n" } ]))
    refused_web(DISAGREE, filename: "receipt.py", runner: stored_runner.merge("entry_path" => "main.py"))
  end

  test "a blank name with the stored paths can't hide a conflict between them" do
    refused_web("The file name and entry_path disagree: main.py vs receipt.py", filename: "",
      runner: stored_runner.merge("files" => [ { "path" => "main.py", "content" => "total = 0\n" } ]))
    refused_web(DISAGREE, filename: nil, runner: stored_runner.merge("entry_path" => "main.py"))
  end

  test "a / in a name, a file over 20,000 characters, or more than one file is refused" do
    refused_web("The file name must be a plain name, with no / or \\: src/receipt.py", filename: "src/receipt.py", runner: stored_runner)
    refused_web("Submission config runner file 1 must be 20,000 characters or fewer",
      filename: "receipt.py", runner: stored_runner.merge("files" => [ { "path" => "receipt.py", "content" => "x" * 20_001 } ]))
    refused_web("Submission config runner files must hold exactly one file",
      filename: "receipt.py", runner: stored_runner.merge("files" => stored_runner["files"] * 2))
  end

  test "a 20,000-character file saves" do
    code = "x" * 20_000
    save_web(filename: "receipt.py", runner: stored_runner.merge("files" => [ { "path" => "receipt.py", "content" => code } ]))
    assert_response :success
    assert_equal [ code, code ], [ @exercise.reload.runner_config["starter_code"], @exercise.runner_config.dig("files", 0, "content") ]
  end

  test "pasted limits are checked at the runner and check levels, and reserved keys get the later-release message" do
    paste = SAVES["paste_manifest_entry"]
    check = paste["checks"].first
    refused_web("Submission config runner can have at most 20 checks",
      filename: "receipt.py", runner: paste.merge("checks" => Array.new(21) { |index| check.merge("id" => "c#{index}") }))
    refused_web("Submission config runner check 1 id must be 64 characters or fewer",
      filename: "receipt.py", runner: paste.merge("checks" => [ check.merge("id" => "x" * 65) ]))
    refused_web("Submission config runner check 1 code must be 10,000 characters or fewer",
      filename: "receipt.py", runner: paste.merge("checks" => [ check.merge("code" => "x" * 10_001) ]))
    refused_web("Submission config runner check 1 name must be 120 characters or fewer",
      filename: "receipt.py", runner: paste.merge("checks" => [ check.merge("name" => "x" * 121) ]))
    refused_web(RESERVED, filename: "receipt.py", runner: paste.merge("files_editable" => false))
    refused_web(RESERVED, filename: "receipt.py", runner: paste.merge("stdin" => "3\n"))
    refused_web(RESERVED, filename: "receipt.py", runner: paste.merge("checks" => [ check.merge("stdin" => "3\n") ]))
    refused_web(RESERVED, filename: "receipt.py", runner: paste.merge("checks" => [ check.merge("files_editable" => true) ]))
    # The reserved message wins over the count error.
    refused_web(RESERVED, filename: "receipt.py",
      runner: paste.merge("checks" => Array.new(21) { |index| check.merge("id" => "c#{index}", "stdin" => "3\n") }))
    assert_equal RESERVED, ContentBlock::RUNNER_RESERVED_MESSAGE
  end

  test "an old web tab's save without the new fields keeps them, and its edits re-derive both" do
    old_tab = stored_runner.except("entry_path", "files")
    save_web(filename: "receipt.py", runner: old_tab)
    assert_response :success
    assert_equal SAVES.dig("stored", "submission_config"), @exercise.reload.submission_config

    save_web(filename: "receipt.py", runner: old_tab.merge("starter_code" => "total = 7\n"))
    assert_response :success
    assert_equal [ "total = 7\n", "receipt.py", [ { "path" => "receipt.py", "content" => "total = 7\n" } ] ],
      @exercise.reload.runner_config.values_at("starter_code", "entry_path", "files")

    save_web(filename: "budget.py", runner: old_tab.merge("starter_code" => "total = 7\n"))
    assert_response :success
    assert_equal [ "budget.py", "budget.py", [ { "path" => "budget.py", "content" => "total = 7\n" } ] ],
      [ @exercise.reload.filename, *@exercise.runner_config.values_at("entry_path", "files") ]
  end

  test "the web editor's payload renames, then saves an unrelated change, then saves a renamed duplicate" do
    web_runner = SAVES.dig("web_save", "submission_config", "runner")
    save_web(filename: "budget.py", runner: web_runner)
    assert_response :success
    assert_equal [ "budget.py", "budget.py", "budget.py" ],
      [ @exercise.reload.filename, @exercise.runner_config["entry_path"], @exercise.runner_config.dig("files", 0, "path") ]

    save_web(filename: "budget.py", runner: web_runner, title: "Receipts, part 2")
    assert_response :success
    assert_equal "Receipts, part 2", @lesson.reload.title
    assert_equal [ "budget.py", "total = 0\n" ], [ @exercise.reload.runner_config["entry_path"], @exercise.runner_config.dig("files", 0, "content") ]

    copy = { client_id: "copy", block_type: "exercise", title: "Copy", body: "Add again.", filename: "copy.py",
             submission_type: "text_submission", submission_config: { runner: web_runner } }
    save_web(filename: "budget.py", runner: web_runner, extra_blocks: [ copy ])
    assert_response :success
    duplicate = @lesson.content_blocks.reload.find_by!(title: "Copy")
    assert_equal [ "copy.py", "copy.py", [ { "path" => "copy.py", "content" => "total = 0\n" } ] ],
      [ duplicate.filename, *duplicate.runner_config.values_at("entry_path", "files") ]
  end

  test "files wins over starter_code when a save sends both, and a file without content keeps the starter" do
    save_web(filename: "receipt.py", runner: stored_runner.merge("starter_code" => "old = 1\n",
      "files" => [ { "path" => "receipt.py", "content" => "new = 2\n" } ]))
    assert_response :success
    assert_equal [ "new = 2\n", "new = 2\n" ], [ @exercise.reload.runner_config["starter_code"], @exercise.runner_config.dig("files", 0, "content") ]

    save_web(filename: "receipt.py", runner: stored_runner.except("entry_path").merge("starter_code" => "print(7)", "files" => [ { "path" => "receipt.py" } ]))
    assert_response :success
    assert_equal [ "print(7)", "print(7)" ], [ @exercise.reload.runner_config["starter_code"], @exercise.runner_config.dig("files", 0, "content") ]

    # Explicit empty content wins, and both hold the same empty text.
    save_web(filename: "receipt.py", runner: stored_runner.merge("starter_code" => "print(7)", "files" => [ { "path" => "receipt.py", "content" => "" } ]))
    assert_response :success
    assert_equal [ "", "" ], [ @exercise.reload.runner_config["starter_code"], @exercise.runner_config.dig("files", 0, "content") ]
  end

  test "a phone name-only rename updates entry_path and files[0].path" do
    save_phone(SAVES["phone_rename"])
    assert_response :success
    @exercise.reload
    assert_equal "budget.py", @exercise.filename
    assert_equal [ "budget.py", [ { "path" => "budget.py", "content" => "total = 0\n" } ], "total = 0\n" ],
      @exercise.runner_config.values_at("entry_path", "files", "starter_code")
    assert_equal SAVES.dig("stored", "submission_config", "runner", "checks"), @exercise.runner_config["checks"]
  end

  test "a phone Python-to-Ruby conversion is refused with the settings unchanged" do
    before = snapshot
    save_phone(SAVES["phone_python_to_ruby"], title: "Receipts, phone", body: "Changed on the phone.")
    assert_response :unprocessable_entity
    assert_equal [ "Submission config uses Python. Change the runner language in the web lesson editor." ], response.parsed_body["errors"]
    assert_equal before, snapshot
  end

  test "the content block API maps a pasted entry and refuses a conflicting one" do
    as_user(@author) do
      post "/api/v1/lessons/#{@lesson.id}/content_blocks", params: { block_type: "exercise", position: 2, title: "Paste", submission_type: "text_submission",
        submission_config: { runner: SAVES["paste_manifest_entry"] } }, headers: auth_headers, as: :json
    end
    assert_response :success
    block = ContentBlock.find(response.parsed_body.dig("content_block", "id"))
    assert_equal [ "receipt.py", "receipt.py" ], [ block.filename, block.runner_config["entry_path"] ]

    before = snapshot
    as_user(@author) do
      patch "/api/v1/content_blocks/#{block.id}", params: { title: "Paste, renamed", body: "Changed.", filename: "receipt.py",
        submission_config: { runner: SAVES["paste_manifest_entry"].merge("entry_path" => "main.py", "files" => [ { "path" => "main.py", "content" => "" } ]) } },
        headers: auth_headers, as: :json
    end
    assert_response :unprocessable_entity
    assert_equal [ DISAGREE ], response.parsed_body["errors"]
    assert_equal before, snapshot
  end

  test "an exercise saved before the format reads unchanged, then as one file after any save" do
    legacy = { "runner" => { "enabled" => true, "language" => "python", "starter_code" => "print(1)" } }
    @exercise.update_columns(filename: "receipt.py", submission_config: legacy)
    before = snapshot
    as_user(@author) { get "/api/v1/lessons/#{@lesson.id}/block_editor", headers: auth_headers }
    assert_response :success
    served = response.parsed_body.dig("lesson", "content_blocks").find { |block| block["id"] == @exercise.id }
    assert_equal [ "receipt.py", legacy ], served.values_at("filename", "submission_config")
    assert_equal before, snapshot

    # An unrelated save (the lesson title) from the web editor writes the one file.
    save_web(filename: "receipt.py", runner: legacy["runner"], title: "Receipts, part 2")
    assert_response :success
    assert_equal({ "entry_path" => "receipt.py", "files" => [ { "path" => "receipt.py", "content" => "print(1)" } ] },
      @exercise.reload.runner_config.slice("entry_path", "files"))
    assert_equal "print(1)", @exercise.runner_config["starter_code"]
  end

  test "Ruby and JavaScript settings are untouched and still refuse the file keys, null and blank included" do
    { "tickets.rb" => "ruby", "tickets.js" => "javascript" }.each do |filename, language|
      runner = { "enabled" => true, "language" => language, "starter_code" => "x = 1",
                 "checks" => [ { "id" => "c1", "name" => "Runs", "code" => "assert true" } ] }
      @exercise.update_columns(filename: filename, submission_config: { runner: runner })
      save_web(filename: filename, runner: runner)
      assert_response :success
      assert_equal({ "runner" => runner }, @exercise.reload.submission_config)
      assert_equal filename, @exercise.filename
      assert_nil @exercise.python_runner_files
      [
        { "entry_path" => filename, "files" => [ { "path" => filename, "content" => "x = 1" } ] },
        { "entry_path" => nil, "files" => nil },
        { "entry_path" => "", "files" => [] }
      ].each do |keys|
        refused_web("Submission config runner has unsupported settings: entry_path, files", filename: filename, runner: runner.merge(keys))
      end
      refused_web("Submission config runner has unsupported settings: entry_path", filename: filename, runner: runner.merge("entry_path" => " "))
    end
  end

  private

  def stored_runner = SAVES.dig("stored", "submission_config", "runner").deep_dup

  def reset_exercise
    @exercise.update_columns(filename: SAVES.dig("stored", "filename"), submission_config: SAVES.dig("stored", "submission_config"))
  end

  def assert_cleared_to_main_py(filename: nil)
    @exercise.reload
    filename.nil? ? assert_nil(@exercise.filename) : assert_equal(filename, @exercise.filename)
    assert_equal [ "main.py", [ { "path" => "main.py", "content" => "total = 0\n" } ], "total = 0\n" ],
      @exercise.runner_config.values_at("entry_path", "files", "starter_code")
    assert_equal stored_runner["checks"], @exercise.runner_config["checks"]
    assert_equal({ "entry_path" => "main.py", "files" => [ { "path" => "main.py", "content" => "total = 0\n" } ] }, @exercise.python_runner_files)
  end

  # The lesson and every block row, reloaded, timestamps included.
  def snapshot
    [ @lesson.reload.attributes, @lesson.content_blocks.reload.order(:id).map(&:attributes) ]
  end

  def save_web(filename:, runner:, title: nil, reading_body: nil, extra_blocks: [])
    blocks = @lesson.content_blocks.reload.map do |block|
      { id: block.id, block_type: block.block_type, title: block.title, body: block.body, filename: block.filename,
        submission_type: block.submission_type, submission_config: block.submission_config }
    end
    exercise = blocks.find { |block| block[:id] == @exercise.id }
    exercise[:filename] = filename
    # runner: nil leaves the exercise's submission_config out of the request.
    runner.nil? ? exercise.delete(:submission_config) : exercise[:submission_config] = { runner: runner }
    blocks.find { |block| block[:id] == @reading.id }[:body] = reading_body if reading_body
    body = { base_updated_at: @lesson.reload.updated_at.iso8601(6), title: title || @lesson.title, required: true, blocks: blocks + extra_blocks }
    as_user(@author) { put "/api/v1/lessons/#{@lesson.id}/block_editor", params: { lesson: body }, headers: auth_headers, as: :json }
  end

  # Refused saves also change the lesson title and the reading block; none of it is kept.
  def refused_web(message, **save)
    before = snapshot
    save_web(**save, title: "Receipts, refused", reading_body: "Changed in the refused save.")
    assert_response :unprocessable_entity
    assert_equal message, response.parsed_body.fetch("error"), save.inspect.first(120)
    assert_equal before, snapshot
  end

  def save_phone(save, title: nil, body: nil)
    as_user(@author) do
      patch "/api/v1/lessons/#{@lesson.id}/editor", params: {
        editor: { base_updated_at: @lesson.reload.updated_at.iso8601(6), title: title || @lesson.title,
                  exercise: { id: @exercise.id, body: body || @exercise.body, filename: save["filename"], submission_type: "text_submission",
                              submission_config: save["submission_config"] } }
      }, headers: auth_headers, as: :json
    end
  end

  def auth_headers = { "Authorization" => "Bearer test_token" }

  def as_user(person)
    payload = { "sub" => person.clerk_id, "email" => person.email, "first_name" => person.first_name, "last_name" => person.last_name }
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| payload }
    yield
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
