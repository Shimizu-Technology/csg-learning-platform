# The one-file exercise format for Python runner settings (the course
# manifest shape): submission_config.runner gains `entry_path` and
# `files: [{ path, content }]` next to `starter_code` and `checks`.
#
# In this release an exercise has exactly one file, with a plain name, and
# four values describe it: the block's file name, `entry_path`,
# `files[0].path` and, for its text, `files[0].content` and `starter_code`.
# `map` keeps them equal on every save, and refuses a save that would make
# them disagree instead of renaming anything silently:
#
# - A blank block file name is filled from a newly sent `entry_path`, or
#   from `files[0].path`. With neither, the file is main.py, as #882 reads a
#   blank name, and the block file name stays blank.
# - A save that changes `entry_path` or `files[0].path` to something other
#   than the block file name is refused ("The file name and entry_path
#   disagree: receipt.py vs main.py").
# - A save that renames the block and sends the stored `entry_path` and
#   `files` unchanged (phone lesson editors echo every stored runner key) is
#   a rename: both paths follow the new name.
# - `files[0].content` wins over `starter_code` when both are sent, and a
#   save without `files` (an older web tab) re-derives it from `starter_code`.
#
# Ruby and JavaScript settings never reach this module.
module PythonRunnerFiles
  FALLBACK_PATH = "main.py".freeze
  FILE_KEYS = %w[path content].freeze
  FILE_CONTENT_MAX = 20_000
  PATH_MAX = 180
  DISAGREE_MESSAGE = "The file name and entry_path disagree: %s vs %s".freeze

  Result = Struct.new(:filename, :runner, :errors, keyword_init: true) do
    def ok?
      errors.empty?
    end
  end

  module_function

  # The runner's one file as the grading and submission code should read it.
  # Exercises saved before this format (no `files`) read as the block file
  # name, or main.py, holding `starter_code`.
  def read(filename:, runner:)
    runner = runner.is_a?(Hash) ? runner.stringify_keys : {}
    file = runner["files"].is_a?(Array) && runner["files"].length == 1 && runner["files"].first.is_a?(Hash) ? runner["files"].first.stringify_keys : nil
    path = [ file&.dig("path"), runner["entry_path"], filename ].find { |value| plain_name?(value) } || FALLBACK_PATH
    content = file && file["content"].is_a?(String) ? file["content"] : runner["starter_code"].to_s
    { "entry_path" => path, "files" => [ { "path" => path, "content" => content } ] }
  end

  # Shape errors for `entry_path` and `files`. The mapping only runs on a
  # runner without any.
  def shape_errors(runner)
    errors = []
    if runner.key?("entry_path")
      value = runner["entry_path"]
      if !value.is_a?(String) || value.strip.empty?
        errors << "runner entry_path must be a file name"
      else
        errors.concat(name_errors(value))
      end
    end
    return errors unless runner.key?("files")

    files = runner["files"]
    return errors << "runner files must be a list" unless files.is_a?(Array)
    return errors << "runner files must hold exactly one file" unless files.length == 1

    file = files.first
    return errors << "runner file 1 must have only a path and content" unless file.is_a?(Hash) && (file.keys - FILE_KEYS).empty?

    if !file["path"].is_a?(String) || file["path"].strip.empty?
      errors << "runner file 1 needs a path"
    else
      errors.concat(name_errors(file["path"]))
    end
    content = file["content"]
    if file.key?("content") && !content.is_a?(String)
      errors << "runner file 1 content must be text"
    elsif content.is_a?(String) && content.length > FILE_CONTENT_MAX
      errors << "runner file 1 must be #{FILE_CONTENT_MAX.to_fs(:delimited)} characters or fewer"
    end
    errors
  end

  # Maps a Python runner save. `runner` has passed normalization and
  # `shape_errors`; `previous_runner` is the stored one when it was Python.
  def map(filename:, runner:, previous_runner:)
    name = filename.is_a?(String) ? filename.strip.presence : nil
    previous = previous_runner.is_a?(Hash) ? previous_runner : {}
    stored_path = previous["entry_path"]
    stored_file_path = previous["files"].is_a?(Array) && previous["files"].first.is_a?(Hash) ? previous["files"].first["path"] : nil
    sent_file = runner["files"]&.first
    # Only a value the save changes claims a name. A value equal to the stored
    # one is an echo, and follows the block's file name.
    changed = []
    changed << runner["entry_path"] if runner.key?("entry_path") && runner["entry_path"] != stored_path
    changed << sent_file["path"] if sent_file && sent_file["path"] != stored_file_path

    errors = []
    if name
      errors.concat(name_errors(name))
      changed.uniq.each { |value| errors << format(DISAGREE_MESSAGE, name, value) if value != name }
      path = name
    elsif changed.uniq.length > 1
      errors << format(DISAGREE_MESSAGE, changed.first, changed.last)
    else
      path = changed.first
      name = path
    end
    return Result.new(filename: filename, runner: runner, errors: errors) if errors.any?

    content = sent_file&.key?("content") ? sent_file["content"] : sent_file ? "" : runner["starter_code"].to_s
    mapped = runner.except("starter_code", "entry_path", "files")
    mapped["starter_code"] = content unless content.empty?
    path ||= FALLBACK_PATH
    mapped["entry_path"] = path
    mapped["files"] = [ { "path" => path, "content" => content } ]
    Result.new(filename: name || filename, runner: mapped, errors: [])
  end

  # A plain file name, as #882's pythonFilename accepts one: no folders, no
  # quotes or line breaks, not "." or "..".
  def plain_name?(value)
    value.is_a?(String) && !value.strip.empty? && name_errors(value).empty?
  end

  def name_errors(value)
    value = value.to_s
    return [ "The file name must be #{PATH_MAX} characters or fewer" ] if value.length > PATH_MAX
    return [ "The file name must be a plain name, with no / or \\: #{value}" ] if value.match?(%r{[/\\]})
    return [ "The file name can't contain quotes or line breaks: #{value.inspect}" ] if value.match?(/["\r\n\0]/)
    return [ "The file name can't be #{value}" ] if %w[. ..].include?(value.strip)

    []
  end
end
