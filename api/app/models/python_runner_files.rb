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
# - A blank block file name is filled from the sent `entry_path` or
#   `files[0].path`; when both are sent they must agree. With neither (or
#   only the stored main.py fallback echoed), the file is main.py, as #882
#   reads a blank name, and the block file name stays blank.
# - A save that changes `entry_path` or `files[0].path` to something other
#   than the block file name is refused ("The file name and entry_path
#   disagree: receipt.py vs main.py").
# - A save that renames the block and sends the stored `entry_path` and
#   `files` unchanged (phone lesson editors echo every stored runner key) is
#   a rename: both paths follow the new name.
# - `files[0].content` wins over `starter_code` when both are sent, even when
#   it is empty. A file sent without `content`, or a save without `files` (an
#   older web tab), takes its text from `starter_code`. Both are stored, equal,
#   also when empty.
#
# Ruby and JavaScript settings never reach this module.
module PythonRunnerFiles
  FALLBACK_PATH = "main.py".freeze
  FILE_KEYS = %w[path content].freeze
  DISAGREE_MESSAGE = "The file name and entry_path disagree: %s vs %s".freeze
  # Rails' blank: whitespace includes non-breaking and other Unicode spaces.
  BLANK = /\A[[:space:]]*\z/
  PADDING = /\A[[:space:]]+|[[:space:]]+\z/

  Result = Struct.new(:filename, :runner, :errors, keyword_init: true) do
    def ok?
      errors.empty?
    end
  end

  module_function

  # The file's text limit is the starter code's: the two hold the same text.
  def file_content_max = ContentBlock::RUNNER_STARTER_CODE_MAX

  def blank?(value) = value.nil? || (value.is_a?(String) && value.match?(BLANK))

  def trim(value) = value.gsub(PADDING, "")

  # The runner's one file as the grading and submission code should read it.
  # Exercises saved before this format (no `files`) read as the block file
  # name, or main.py, holding `starter_code`.
  def read(filename:, runner:)
    runner = runner.is_a?(Hash) ? runner.stringify_keys : {}
    file = runner["files"].is_a?(Array) && runner["files"].length == 1 && runner["files"].first.is_a?(Hash) ? runner["files"].first.stringify_keys : nil
    path = [ file&.dig("path"), runner["entry_path"], filename ].filter_map { |value| trim(value) if value.is_a?(String) }
      .find { |value| plain_name?(value) } || FALLBACK_PATH
    content = file && file["content"].is_a?(String) ? file["content"] : runner["starter_code"].to_s
    { "entry_path" => path, "files" => [ { "path" => path, "content" => content } ] }
  end

  # Shape errors for `entry_path` and `files`. The mapping only runs on a
  # runner without any.
  def shape_errors(runner)
    errors = []
    if runner.key?("entry_path")
      value = runner["entry_path"]
      if !value.is_a?(String) || blank?(value)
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

    if !file["path"].is_a?(String) || blank?(file["path"])
      errors << "runner file 1 needs a path"
    else
      errors.concat(name_errors(file["path"]))
    end
    content = file["content"]
    if file.key?("content") && !content.is_a?(String)
      errors << "runner file 1 content must be text"
    elsif content.is_a?(String) && content.length > file_content_max
      errors << "runner file 1 must be #{file_content_max.to_fs(:delimited)} characters or fewer"
    end
    errors
  end

  # Maps a Python runner save. `runner` has passed normalization and
  # `shape_errors`; `previous_runner` is the stored one when it was Python.
  def map(filename:, runner:, previous_runner:)
    name = filename.is_a?(String) && !blank?(filename) ? trim(filename) : nil
    previous = previous_runner.is_a?(Hash) ? previous_runner : {}
    stored_entry = previous["entry_path"]
    stored_file_path = previous["files"].is_a?(Array) && previous["files"].first.is_a?(Hash) ? previous["files"].first["path"] : nil
    sent_entry = runner["entry_path"]
    sent_file = runner["files"]&.first
    sent_path = sent_file&.dig("path")

    errors = []
    if name
      errors.concat(name_errors(name))
      # Only a value the save changes claims a name. A value equal to the
      # stored one is an echo, and follows the block's file name (a rename).
      changed = []
      changed << sent_entry if sent_entry && sent_entry != stored_entry
      changed << sent_path if sent_path && sent_path != stored_file_path
      changed.uniq.each { |value| errors << format(DISAGREE_MESSAGE, name, value) if value != name }
      path = name
    elsif sent_entry && sent_path && sent_entry != sent_path
      # With no name to follow, every sent path names the file: both must agree.
      errors << format(DISAGREE_MESSAGE, sent_path, sent_entry)
    else
      path = sent_entry || sent_path
      stored = sent_entry ? stored_entry : stored_file_path
      # An echo of the stored main.py fallback leaves the name blank.
      path = nil if path == FALLBACK_PATH && stored == FALLBACK_PATH
      name = path
    end
    return Result.new(filename: filename, runner: runner, errors: errors) if errors.any?

    content = sent_file&.key?("content") ? sent_file["content"] : runner["starter_code"].to_s
    path ||= FALLBACK_PATH
    mapped = runner.except("starter_code", "entry_path", "files")
    mapped.merge!("starter_code" => content, "entry_path" => path, "files" => [ { "path" => path, "content" => content } ])
    Result.new(filename: name || (filename.to_s.empty? ? filename : ""), runner: mapped, errors: [])
  end

  # A plain file name, as #882's pythonFilename accepts one: no folders, no
  # quotes or line breaks, not "." or "..".
  def plain_name?(value)
    value.is_a?(String) && !blank?(value) && name_errors(value).empty?
  end

  def name_errors(value)
    value = trim(value.to_s)
    return [ "The file name must be a plain name, with no / or \\: #{value}" ] if value.match?(%r{[/\\]})
    return [ "The file name can't contain quotes or line breaks: #{value.inspect}" ] if value.match?(/["\r\n\0]/)
    return [ "The file name can't be #{value}" ] if %w[. ..].include?(value)

    []
  end
end
