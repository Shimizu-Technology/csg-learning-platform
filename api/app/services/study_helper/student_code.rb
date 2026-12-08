require "digest"
require "json"

module StudyHelper
  # The code a learner sends with a message: pasted into the panel, or
  # attached from Hafa Code with its last run's output (design note 5.1, 6.2).
  # Either way it is the student's own code, with the same bounds and the same
  # screen. Lengths are counted in code points, which can only be fewer than
  # the browser's UTF-16 units, so anything the panel or Hafa Code let through
  # fits here.
  StudentCode = Data.define(:source, :files, :run) do
    def self.parse(raw)
      StudentCode::Parser.new(raw).parse
    end

    def paste? = source == "paste"

    # What the screen reads: each file's text and path, and the run output.
    # A paste is one segment, "paste" (foundation F1).
    def segments
      return [ { id: "paste", label: "Pasted code", text: files.first.fetch("content") } ] if paste?

      named = files.each_with_index.flat_map do |file, index|
        [
          { id: "path:#{index}", label: "File name", text: file.fetch("path") },
          { id: "file:#{file.fetch('path')}", label: "Attached code", text: file.fetch("content") }
        ]
      end
      run ? named + [ { id: "output", label: "Run output", text: run.fetch("output") } ] : named
    end

    # The screened copy kept on the student's message (code_card) and sent to
    # the model: the redacted text in place of each segment, and the
    # redactions with the segment they came from.
    def card(redacted, redactions)
      screened_files = if paste?
        [ { "path" => files.first.fetch("path"), "content" => redacted.fetch("paste") } ]
      else
        files.each_with_index.map do |file, index|
          { "path" => redacted.fetch("path:#{index}"), "content" => redacted.fetch("file:#{file.fetch('path')}") }
        end
      end
      {
        "source" => source, "files" => screened_files,
        "run" => run && run.merge("output" => redacted.fetch("output")),
        "digest" => StudentCode.files_digest(screened_files),
        "redactions" => redactions
      }
    end

    # Covers everything the request sent, for the turn's request digest.
    def request_digest
      Digest::SHA256.hexdigest(JSON.generate([ source, files.map { |file| file.values_at("path", "content") }, run&.values_at("at", "status", "output") ]))
    end

    # Whether two cards hold the same code: their files, not their run output.
    def self.files_digest(files)
      Digest::SHA256.hexdigest(JSON.generate(files.map { |file| file.values_at("path", "content") }))
    end
  end

  StudentCode::SOURCES = %w[handoff paste].freeze
  StudentCode::RUN_STATUSES = %w[ok error].freeze
  StudentCode::PASTE_PATH = "pasted".freeze
  StudentCode::CODE_MAX = 8_000
  StudentCode::FILES_MAX = 8
  StudentCode::PATH_MAX = 100
  StudentCode::OUTPUT_MAX = 3_000
  StudentCode::RUN_AT_MAX = 40
  # A run's time: an ISO 8601 date and time with its offset, such as
  # JavaScript's toISOString writes. Kept as the UTC time it names, so
  # nothing else the field carried reaches the card or the payload.
  StudentCode::RUN_AT = /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,9})?(?:Z|[+-]\d{2}:\d{2})\z/
  StudentCode::CONTROL = /[\u0000-\u001F\u007F]/

  # Reads the request's code field. Returns [code, nil] (code is nil when the
  # request sent none) or [nil, refusal], where the refusal is
  # "invalid_request" for a malformed field and "code_too_long" for one over
  # the bounds.
  class StudentCode::Parser
    def initialize(raw)
      @raw = raw.is_a?(Hash) ? raw.deep_stringify_keys : raw
    end

    def parse
      return [ nil, nil ] if @raw.nil?
      return invalid unless @raw.is_a?(Hash) && (@raw.keys - %w[source files run]).empty?

      source, files, run = @raw.values_at("source", "files", "run")
      return invalid unless StudentCode::SOURCES.include?(source) && files.is_a?(Array) && files.any?

      files = files.map { |file| read_file(file) }
      return invalid if files.any?(&:nil?)
      run = read_run(run)
      return invalid if run == :invalid
      return invalid if source == "paste" && (files.size != 1 || files.first["path"] != StudentCode::PASTE_PATH || run || files.first["content"].strip.empty?)
      return invalid if files.map { |file| file["path"] }.uniq.size != files.size
      return too_long if over_bounds?(files, run)

      [ StudentCode.new(source: source, files: files, run: run), nil ]
    end

    private

    def invalid = [ nil, "invalid_request" ]
    def too_long = [ nil, "code_too_long" ]

    def read_file(file)
      return nil unless file.is_a?(Hash) && file.keys.sort == %w[content path]

      path, content = file.values_at("path", "content")
      return nil unless path.is_a?(String) && content.is_a?(String)
      return nil if path.strip.empty? || path.match?(StudentCode::CONTROL)

      { "path" => path, "content" => content }
    end

    # nil for no run, the run, or :invalid.
    def read_run(run)
      return nil if run.nil?
      return :invalid unless run.is_a?(Hash) && run.keys.sort == %w[at output status]

      at, status, output = run.values_at("at", "status", "output")
      at = read_run_at(at)
      return :invalid unless at != :invalid && StudentCode::RUN_STATUSES.include?(status) && output.is_a?(String)

      { "at" => at, "status" => status, "output" => output }
    end

    # nil, the time in UTC (ISO 8601, whole seconds), or :invalid.
    def read_run_at(at)
      return nil if at.nil?
      return :invalid unless at.is_a?(String) && at.length <= StudentCode::RUN_AT_MAX && at.match?(StudentCode::RUN_AT)

      Time.iso8601(at).utc.iso8601
    rescue ArgumentError
      :invalid
    end

    def over_bounds?(files, run)
      files.size > StudentCode::FILES_MAX ||
        files.any? { |file| file["path"].length > StudentCode::PATH_MAX } ||
        files.sum { |file| file["content"].length } > StudentCode::CODE_MAX ||
        (run && run["output"].length > StudentCode::OUTPUT_MAX)
    end
  end
end
