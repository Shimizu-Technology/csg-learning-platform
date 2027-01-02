require "test_helper"

class PythonSubmissionSnapshotTest < ActiveSupport::TestCase
  CHECKS = [
    { "id" => "total", "name" => "Adds the total", "code" => "assert total(2, 3) == 5" },
    { "id" => "tax", "name" => "Adds tax", "code" => "assert tax(100) == 104" }
  ].freeze

  def config(runner = {})
    { "runner" => { "enabled" => true, "language" => "python", "starter_code" => "total = 0", "checks" => CHECKS.map(&:dup) }.merge(runner) }
  end

  def revision(runner = {}, filename: "receipt.py")
    PythonSubmissionSnapshot.revision(filename: filename, submission_config: config(runner))
  end

  test "the revision is stable whether the future fields are absent or empty" do
    base = revision
    assert_match PythonSubmissionSnapshot::REVISION, base
    [ nil, false, "", [], {} ].each do |empty|
      assert_equal base, revision({ "files_editable" => empty }), "files_editable #{empty.inspect}"
      assert_equal base, revision({ "stdin" => empty }), "stdin #{empty.inspect}"
      checks = CHECKS.map { |check| check.merge("stdin" => empty, "files_editable" => empty) }
      assert_equal base, revision({ "checks" => checks }), "check-level #{empty.inspect}"
    end
    # Symbol keys (an unsaved block) and a missing checks list read the same as their stored forms.
    assert_equal base, PythonSubmissionSnapshot.revision(filename: "receipt.py", submission_config: config.deep_symbolize_keys)
    assert_equal revision({ "checks" => [] }), revision({ "checks" => nil })
    assert_equal revision({ "checks" => [] }), PythonSubmissionSnapshot.revision(filename: "receipt.py", submission_config: { "runner" => { "enabled" => true, "language" => "python" } })
  end

  test "the revision changes with any check edit, a language change or the entry name, and not with the starter code" do
    base = revision
    edited = ->(index, key, value) { CHECKS.each_with_index.map { |check, i| i == index ? check.merge(key => value) : check } }
    changes = {
      "check code" => revision({ "checks" => edited.(1, "code", "assert tax(100) == 105") }),
      "check name" => revision({ "checks" => edited.(0, "name", "Adds up") }),
      "check id" => revision({ "checks" => edited.(0, "id", "sum") }),
      "check added" => revision({ "checks" => CHECKS + [ { "id" => "c3", "name" => "Rounds", "code" => "assert True" } ] }),
      "check removed" => revision({ "checks" => CHECKS.first(1) }),
      "no checks" => revision({ "checks" => [] }),
      "checks reordered" => revision({ "checks" => CHECKS.reverse }),
      "language" => revision({ "language" => "ruby" }),
      "entry name" => revision(filename: "bill.py"),
      "a future field set" => revision({ "stdin" => "5\n" })
    }
    changes.each { |label, value| refute_equal base, value, label }
    assert_equal changes.size, changes.values.uniq.size
    assert_equal base, revision({ "starter_code" => "print('changed')" })
    assert_equal base, revision({ "enabled" => false }), "the runner switch is not a check"
  end

  test "a snapshot holds the file, checks, revision, engine and loaded-checks state" do
    current = revision
    snapshot = PythonSubmissionSnapshot.build(filename: "receipt.py", submission_config: config, text: "def total(a, b):\n    return a + b\n", loaded_checks_revision: current)
    assert_equal({
      "format" => 1,
      "language" => "python",
      "engine" => { "id" => "pyodide-314.0.3" },
      "entry_path" => "receipt.py",
      "files" => [ { "path" => "receipt.py", "content" => "def total(a, b):\n    return a + b\n" } ],
      "checks" => CHECKS,
      "checks_revision" => current,
      "loaded_checks" => "same"
    }, snapshot)

    states = {
      current => "same",
      "sha256:#{'0' * 64}" => "different",
      nil => "not_known",
      "" => "not_known",
      "stale" => "not_known",
      { "checks" => CHECKS } => "not_known"
    }
    states.each do |sent, state|
      built = PythonSubmissionSnapshot.build(filename: "receipt.py", submission_config: config, text: "x", loaded_checks_revision: sent)
      assert_equal state, built["loaded_checks"], sent.inspect
      # The state never implies that the learner ran the checks.
      assert_empty built.keys.grep(/ran|run|pass|result/)
    end
  end

  test "zero checks, a blank file name and an older exercise read as one main.py file" do
    snapshot = PythonSubmissionSnapshot.build(filename: nil, submission_config: { "runner" => { "enabled" => true, "language" => "python" } }, text: nil, loaded_checks_revision: nil)
    assert_equal [ "main.py", [ { "path" => "main.py", "content" => "" } ], [] ], snapshot.values_at("entry_path", "files", "checks")
  end

  test "the effective language follows the lesson page: explicit first, then the file name, then the hint, else Ruby" do
    language = ->(runner, filename = nil, hint = nil) do
      PythonSubmissionSnapshot.effective_language(submission_config: { "runner" => runner }, filename: filename, metadata: hint && { "language" => hint })
    end
    assert_equal "python", language.({ "enabled" => true }, "receipt.py")
    assert_equal "python", language.({ "enabled" => true }, "RECEIPT.PY")
    assert_equal "python", language.({ "enabled" => true }, nil, "Python")
    assert_equal "python", language.({ "enabled" => true, "language" => "cobol" }, "receipt.py")
    assert_equal "ruby", language.({ "enabled" => true, "language" => "ruby" }, "receipt.py")
    assert_equal "javascript", language.({ "enabled" => true, "language" => "javascript" }, "receipt.py")
    assert_equal "javascript", language.({ "enabled" => true }, "app.ts")
    assert_equal "ruby", language.({ "enabled" => true }, "notes.md", "python"), "a named non-runner language wins over the hint, as on the web"
    assert_equal "ruby", language.({ "enabled" => true }, "script.rb.py"), "the web checks .rb first"
    assert_equal "python", language.({ "enabled" => true }, "python.md"), "the web checks Markdown last"
    assert_equal "ruby", language.({ "enabled" => true })
    assert_equal "python", language.({ "enabled" => true }, "data", "python")

    assert PythonSubmissionSnapshot.applies?({ "runner" => { "enabled" => true } }, filename: "receipt.py")
    refute PythonSubmissionSnapshot.applies?({ "runner" => { "enabled" => true, "language" => "ruby" } }, filename: "receipt.py")
    assert_equal revision, PythonSubmissionSnapshot.revision(filename: "receipt.py", submission_config: { "runner" => config["runner"].except("language") }),
      "an inferred Python runner has the explicit one's revision"
  end

  test "only an enabled Python runner is a Python exercise, and observers lose the check code" do
    assert PythonSubmissionSnapshot.applies?(config)
    refute PythonSubmissionSnapshot.applies?(config("enabled" => false))
    refute PythonSubmissionSnapshot.applies?(config("language" => "ruby"))
    refute PythonSubmissionSnapshot.applies?(nil)
    refute PythonSubmissionSnapshot.applies?({ "runner" => "python" })

    snapshot = PythonSubmissionSnapshot.build(filename: "receipt.py", submission_config: config, text: "x", loaded_checks_revision: nil)
    assert_equal snapshot.keys - [ "checks" ], PythonSubmissionSnapshot.without_checks(snapshot).keys
    assert_nil PythonSubmissionSnapshot.without_checks(nil)
  end
end
