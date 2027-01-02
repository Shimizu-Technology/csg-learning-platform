require "digest"

# The Python submission snapshot (spec #883, p1.02). On every learner create,
# and every learner edit of an ungraded attempt, the server stores one JSONB
# document with the attempt (submissions.runner_snapshot):
#
#   {
#     "format" => 1,
#     "language" => "python",
#     "engine" => { "id" => "pyodide-314.0.3" },
#     "entry_path" => "receipt.py",
#     "files" => [ { "path" => "receipt.py", "content" => <the submission text> } ],
#     "checks" => [ { "id", "name", "code" }, ... ],   # the authored checks, possibly none
#     "checks_revision" => "sha256:...",               # `revision` of the runner at that moment
#     "loaded_checks" => "same" | "different" | "not_known"
#   }
#
# Everything comes from the stored exercise. The browser may only report the
# revision its page had loaded (`loaded_checks_revision`), and that value is
# only compared, never stored. "loaded_checks" says whether the page had the
# checks the server stored; it never says the learner ran them.
#
# Later releases add keys to the document (several files, an engine build or
# package versions under "engine") without a migration; "format" says which
# shape a reader has.
module PythonSubmissionSnapshot
  FORMAT = 1
  # The web runner's engine: web/package.json pins pyodide 314.0.3.
  ENGINE = "pyodide-314.0.3".freeze
  SAME = "same".freeze
  DIFFERENT = "different".freeze
  NOT_KNOWN = "not_known".freeze
  LOADED_STATES = [ SAME, DIFFERENT, NOT_KNOWN ].freeze
  REVISION = /\Asha256:[0-9a-f]{64}\z/
  CHECK_KEYS = ContentBlock::RUNNER_CHECK_KEYS
  # Keys the course manifest reserves for a later release (files_editable,
  # stdin), on the runner or a check. Saves refuse them today; the revision
  # leaves them out when absent or empty, so adding them later doesn't change
  # the revision of an exercise that doesn't use them.
  FUTURE_KEYS = ContentBlock::RUNNER_RESERVED_KEYS

  module_function

  # The editor languages a file name or the block's language hint names, in
  # the web's order (detectLanguageFromName, web/src/lib/codeLanguage.ts).
  NAMED_LANGUAGES = [
    [ "ruby", [ ".rb", "ruby", "rails" ] ],
    [ "python", [ ".py", "python" ] ],
    [ "typescript", [ ".tsx", ".ts", "typescript" ] ],
    [ "javascript", [ ".jsx" ] ],
    [ "json", [ ".json", "json" ] ],
    [ "javascript", [ ".js", "javascript" ] ],
    [ "html", [ ".html", "html" ] ],
    [ "css", [ ".css", "css" ] ],
    [ "sql", [ ".sql", "sql" ] ],
    [ "shell", [ ".sh", "bash", "shell" ] ]
  ].freeze

  # The runner's language as the lesson page resolves it
  # (normalizeCodeRunnerConfig with the editor's fallback): an explicit
  # ruby / javascript / python wins; otherwise the file name, then the block's
  # language hint, names it (TypeScript runs as JavaScript); otherwise Ruby.
  # Exercises saved without a runner language (valid today) resolve the same
  # way on every read, so existing rows need no backfill.
  def effective_language(submission_config:, filename: nil, metadata: nil)
    explicit = runner_of(submission_config)["language"]
    return explicit if ContentBlock::RUNNER_LANGUAGES.include?(explicit)

    hint = metadata.is_a?(Hash) ? metadata.stringify_keys["language"] : nil
    named = [ filename, hint ].lazy.filter_map { |value| named_language(value) }.first
    { "python" => "python", "javascript" => "javascript", "typescript" => "javascript" }.fetch(named, "ruby")
  end

  def named_language(value)
    return unless value.is_a?(String)

    name = value.downcase
    named = NAMED_LANGUAGES.find { |_, markers| markers.any? { |marker| name.include?(marker) } }&.first
    named || ("markdown" if name.end_with?(".md") || name.include?("markdown"))
  end

  # A Python exercise: the browser runner is on and resolves to Python (the
  # web client's `pythonRunner` test).
  def applies?(submission_config, filename: nil, metadata: nil)
    runner_of(submission_config)["enabled"] == true && python?(submission_config, filename: filename, metadata: metadata)
  end

  def python?(submission_config, filename: nil, metadata: nil)
    effective_language(submission_config: submission_config, filename: filename, metadata: metadata) == "python"
  end

  # The checks revision: a hash of what decides a check result, which is the
  # effective language, the entry file name (checks run against that path)
  # and every check. Starter code is not part of it.
  def revision(filename:, submission_config:, metadata: nil)
    document = canonical(filename: filename, submission_config: submission_config, metadata: metadata)
    "sha256:#{Digest::SHA256.hexdigest(JSON.generate(document))}"
  end

  # The revision a lesson page reports back, for a Python exercise only.
  def revision_for(block)
    return unless applies?(block.submission_config, filename: block.filename, metadata: block.metadata)

    revision(filename: block.filename, submission_config: block.submission_config, metadata: block.metadata)
  end

  def canonical(filename:, submission_config:, metadata: nil)
    runner = runner_of(submission_config)
    document = {
      "language" => effective_language(submission_config: submission_config, filename: filename, metadata: metadata),
      "entry_path" => PythonRunnerFiles.read(filename: filename, runner: runner)["entry_path"],
      "checks" => checks_of(runner).map { |check| canonical_check(check) }
    }
    FUTURE_KEYS.each { |key| document[key] = deep_sort(runner[key]) unless empty?(runner[key]) }
    document
  end

  def build(filename:, submission_config:, text:, loaded_checks_revision:, metadata: nil)
    runner = runner_of(submission_config)
    path = PythonRunnerFiles.read(filename: filename, runner: runner)["entry_path"]
    current = revision(filename: filename, submission_config: submission_config, metadata: metadata)
    {
      "format" => FORMAT,
      "language" => "python",
      "engine" => { "id" => ENGINE },
      "entry_path" => path,
      "files" => [ { "path" => path, "content" => text.to_s } ],
      "checks" => checks_of(runner).map { |check| check.deep_dup },
      "checks_revision" => current,
      "loaded_checks" => loaded_state(loaded_checks_revision, current)
    }
  end

  # What the page reported: nothing (old phone builds, other clients) or a
  # value that isn't a revision is "not known".
  def loaded_state(sent, current)
    return NOT_KNOWN unless sent.is_a?(String) && sent.match?(REVISION)

    sent == current ? SAME : DIFFERENT
  end

  # The snapshot an observer may read: no check code.
  def without_checks(snapshot)
    snapshot.is_a?(Hash) ? snapshot.except("checks") : snapshot
  end

  def runner_of(submission_config)
    runner = submission_config.is_a?(Hash) ? submission_config.stringify_keys["runner"] : nil
    runner.is_a?(Hash) ? runner.deep_stringify_keys : {}
  end

  def checks_of(runner)
    runner["checks"].is_a?(Array) ? runner["checks"].select { |check| check.is_a?(Hash) } : []
  end

  def canonical_check(check)
    canonical = CHECK_KEYS.to_h { |key| [ key, check[key] ] }
    FUTURE_KEYS.each { |key| canonical[key] = deep_sort(check[key]) unless empty?(check[key]) }
    canonical
  end

  # Absent, null, false, "" and empty lists or objects all read as not set.
  def empty?(value)
    value.nil? || value == false || ((value.is_a?(String) || value.is_a?(Array) || value.is_a?(Hash)) && value.empty?)
  end

  def deep_sort(value)
    case value
    when Hash then value.keys.sort.to_h { |key| [ key, deep_sort(value[key]) ] }
    when Array then value.map { |item| deep_sort(item) }
    else value
    end
  end
end
