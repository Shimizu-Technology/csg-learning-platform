require "test_helper"

# Unit tests of the one-file mapping. Request fixtures for the same cases are
# in test/integration/python_runner_files_test.rb.
class PythonRunnerFilesTest < ActiveSupport::TestCase
  STORED = { "enabled" => true, "language" => "python", "starter_code" => "total = 0\n", "entry_path" => "receipt.py",
             "files" => [ { "path" => "receipt.py", "content" => "total = 0\n" } ] }.freeze

  def map(filename, runner, previous = nil)
    PythonRunnerFiles.map(filename: filename, runner: { "language" => "python" }.merge(runner), previous_runner: previous)
  end

  def file(path, content = "total = 0\n") = [ { "path" => path, "content" => content } ]

  test "a blank name is filled from entry_path, then from files[0].path" do
    result = map(nil, "entry_path" => "receipt.py")
    assert_equal [ "receipt.py", "receipt.py", [ { "path" => "receipt.py", "content" => "" } ] ],
      [ result.filename, result.runner["entry_path"], result.runner["files"] ]

    result = map("  ", "files" => file("receipt.py"))
    assert_equal [ "receipt.py", "receipt.py", file("receipt.py"), "total = 0\n" ],
      [ result.filename, result.runner["entry_path"], result.runner["files"], result.runner["starter_code"] ]
  end

  test "a blank name with no path falls back to main.py and keeps the name blank" do
    result = map("", "starter_code" => "print(1)")
    assert result.ok?
    assert_equal "", result.filename
    assert_equal [ "main.py", file("main.py", "print(1)") ], result.runner.values_at("entry_path", "files")

    # An echoed main.py (the stored fallback) doesn't name the block either.
    fallback = STORED.merge("entry_path" => "main.py", "files" => file("main.py"))
    assert_equal "", map("", fallback, fallback).filename
  end

  test "a save that changes only entry_path or only files[0].path to disagree is refused" do
    result = map("receipt.py", STORED.merge("entry_path" => "main.py"), STORED)
    assert_equal [ "The file name and entry_path disagree: receipt.py vs main.py" ], result.errors
    result = map("receipt.py", STORED.merge("files" => file("main.py")), STORED)
    assert_equal [ "The file name and entry_path disagree: receipt.py vs main.py" ], result.errors
    # A blank name can't take two different new names.
    result = map("", "entry_path" => "receipt.py", "files" => file("main.py"))
    assert_equal [ "The file name and entry_path disagree: receipt.py vs main.py" ], result.errors
    # On a refusal nothing is mapped.
    assert_equal "", result.filename
    assert_equal({ "language" => "python", "entry_path" => "receipt.py", "files" => file("main.py") }, result.runner)
  end

  test "a new name with the stored paths echoed is a rename" do
    result = map("budget.py", STORED, STORED)
    assert result.ok?
    assert_equal [ "budget.py", "budget.py", file("budget.py") ], [ result.filename, result.runner["entry_path"], result.runner["files"] ]
    # A new name with a new, different path is refused.
    assert_equal [ "The file name and entry_path disagree: budget.py vs main.py" ],
      map("budget.py", STORED.merge("entry_path" => "main.py"), STORED).errors
  end

  test "starter_code and files[0].content stay equal, and files wins when both are sent" do
    result = map("receipt.py", STORED.merge("starter_code" => "old = 1\n", "files" => file("receipt.py", "new = 2\n")), STORED)
    assert_equal [ "new = 2\n", "new = 2\n" ], [ result.runner["starter_code"], result.runner.dig("files", 0, "content") ]

    result = map("receipt.py", STORED.merge("files" => file("receipt.py", "")), STORED)
    assert_not result.runner.key?("starter_code")
    assert_equal "", result.runner.dig("files", 0, "content")
  end

  test "an old web tab's save without the new fields re-derives both from starter_code and the name" do
    old_tab = { "enabled" => true, "language" => "python", "starter_code" => "total = 1\n" }
    result = map("receipt.py", old_tab, STORED)
    assert_equal STORED.merge("starter_code" => "total = 1\n", "files" => file("receipt.py", "total = 1\n")), result.runner

    result = map("budget.py", old_tab.merge("starter_code" => "total = 0\n"), STORED)
    assert_equal [ "budget.py", file("budget.py") ], result.runner.values_at("entry_path", "files")
  end

  test "names must be plain, and files hold exactly one file of at most 20,000 characters" do
    assert_equal [ "The file name must be a plain name, with no / or \\: src/receipt.py" ], map("src/receipt.py", {}).errors
    assert_equal [ "The file name must be a plain name, with no / or \\: src/receipt.py" ],
      PythonRunnerFiles.shape_errors("entry_path" => "src/receipt.py")
    {
      { "files" => [] } => "runner files must hold exactly one file",
      { "files" => file("a.py") + file("b.py") } => "runner files must hold exactly one file",
      { "files" => "a.py" } => "runner files must be a list",
      { "files" => [ { "path" => "a.py", "content" => "", "editable" => true } ] } => "runner file 1 must have only a path and content",
      { "files" => [ { "content" => "" } ] } => "runner file 1 needs a path",
      { "files" => [ { "path" => "a.py", "content" => 1 } ] } => "runner file 1 content must be text",
      { "files" => file("a/b.py") } => "The file name must be a plain name, with no / or \\: a/b.py",
      { "files" => file("a.py", "x" * 20_001) } => "runner file 1 must be 20,000 characters or fewer",
      { "entry_path" => 5 } => "runner entry_path must be a file name",
      { "entry_path" => ".." } => "The file name can't be .."
    }.each { |runner, message| assert_equal [ message ], PythonRunnerFiles.shape_errors(runner), runner.inspect.first(80) }
    assert_empty PythonRunnerFiles.shape_errors("files" => file("a.py", "x" * 20_000))
  end

  test "exercises saved before the format read as one file" do
    assert_equal({ "entry_path" => "receipt.py", "files" => file("receipt.py", "print(1)") },
      PythonRunnerFiles.read(filename: "receipt.py", runner: { "language" => "python", "starter_code" => "print(1)" }))
    assert_equal({ "entry_path" => "main.py", "files" => file("main.py", "") },
      PythonRunnerFiles.read(filename: nil, runner: { "language" => "python" }))
    # A name #882 wouldn't use reads as main.py, as the lesson page shows it.
    assert_equal "main.py", PythonRunnerFiles.read(filename: "src/a.py", runner: {})["entry_path"]
    assert_equal({ "entry_path" => "receipt.py", "files" => file("receipt.py") }, PythonRunnerFiles.read(filename: "receipt.py", runner: STORED))
  end
end
