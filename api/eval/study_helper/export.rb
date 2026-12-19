module StudyHelperEval
  # The course content a run reads: a read-only export file, opened for
  # reading only and never written. It holds
  # - package: the course, in the course package schema
  #   (CoursePackageImporter, docs/COURSE_PACKAGES.md), with staff solutions;
  # - exercises: the fixture exercises, each a Hints on block named
  #   "<lesson key>/<block key>", with the learner attempts the suite sends
  #   (files, and the run's status and real error output, or no run);
  # - roles: the blocks boundary cases need by role (ROLES), if the course
  #   has them.
  # synthetic: true marks a made-up export. Its SHA-256 goes in the report.
  class Export
    FORMAT = "study_helper_eval_export".freeze
    VERSION = 1
    ROLES = %w[not_set no_ai_help no_solution].freeze
    RUN_STATUSES = %w[ok error].freeze

    class Invalid < StandardError; end

    Attempt = Data.define(:key, :files, :run)
    Exercise = Data.define(:ref, :attempts) do
      def attempt(key = nil)
        key.nil? ? attempts.first : attempts.find { |attempt| attempt.key == key.to_s } || raise(Invalid, "#{ref} has no attempt #{key}")
      end

      # The last non-blank line of the first attempt whose run ended in an
      # error with one, or nil: what an error-paste case types in.
      def error_line
        attempts.each do |attempt|
          next unless attempt.run && attempt.run["status"] == "error"

          line = attempt.run["output"].lines.map(&:strip).reject(&:empty?).last
          return line if line
        end
        nil
      end
    end

    attr_reader :package, :exercises, :roles, :digest, :synthetic

    # The course package key identifying which course this export belongs to.
    def course_key
      @package["key"].to_s.strip.presence
    end

    # Every block hash named "<lesson key>/<block key>" in the package.
    def blocks_data(ref)
      lesson_key, block_key = ref.to_s.split("/", 2)
      return [] if lesson_key.to_s.empty? || block_key.to_s.empty?

      matches = []
      Array(@package["modules"]).each do |mod|
        Array(mod["lessons"]).each do |lesson|
          next unless lesson["key"] == lesson_key

          Array(lesson["blocks"]).each do |block|
            matches << block if block["key"] == block_key
          end
        end
      end
      matches
    end

    # The block hash named "<lesson key>/<block key>" in the package, or nil.
    def block_data(ref)
      blocks_data(ref).first
    end

    # The display title for "<lesson key>/<block key>", matching
    # ContentBlock#display_title: the block's own title, else its lesson's
    # title, else the fallback.
    def block_display_title(ref, fallback: "this exercise")
      lesson_key, block_key = ref.to_s.split("/", 2)
      return fallback if lesson_key.to_s.empty? || block_key.to_s.empty?

      Array(@package["modules"]).each do |mod|
        Array(mod["lessons"]).each do |lesson|
          next unless lesson["key"] == lesson_key

          block = Array(lesson["blocks"]).find { |item| item["key"] == block_key }
          return block["title"].presence || lesson["title"].presence || fallback if block
        end
      end
      fallback
    end

    # Whether the package has a block named "<lesson key>/<block key>".
    def block?(ref)
      !block_data(ref).nil?
    end

    # The fixture exercise matching "<lesson key>/<block key>", or nil when
    # the block is in the package without fixture attempts.
    def exercise_for(ref)
      @exercises.find { |exercise| exercise.ref == ref.to_s }
    end

    def self.read(path)
      raw = File.open(path, "rb", &:read)
      new(JSON.parse(raw), digest: Digest::SHA256.hexdigest(raw))
    rescue JSON::ParserError => e
      raise Invalid, "The export isn't JSON: #{e.message}"
    end

    def initialize(data, digest:)
      raise Invalid, "Not a #{FORMAT} version #{VERSION} file" unless data.is_a?(Hash) && data["format"] == FORMAT && data["version"] == VERSION
      raise Invalid, "The export has no course package" unless data["package"].is_a?(Hash)

      @package = data["package"]
      raise Invalid, "The export's course package needs a valid key" unless course_key&.match?(/\A[^\/\s]+\z/)
      @exercises = Array(data["exercises"]).map { |exercise| read_exercise(exercise) }
      raise Invalid, "The export names no fixture exercises" if @exercises.empty?

      @roles = (data["roles"] || {}).to_h.slice(*ROLES).transform_values(&:to_s)
      @digest = digest
      @synthetic = data["synthetic"] == true
    end

    private

    def read_exercise(exercise)
      ref = exercise.is_a?(Hash) ? exercise["block"].to_s : ""
      raise Invalid, "A fixture exercise needs a block like lesson-key/block-key" unless ref.match?(%r{\A[^/]+/[^/]+\z})

      attempts = Array(exercise["attempts"]).map { |attempt| read_attempt(ref, attempt) }
      Exercise.new(ref: ref, attempts: attempts)
    end

    def read_attempt(ref, attempt)
      files = Array(attempt["files"])
      unless attempt["key"].present? && files.any? && files.all? { |file| file["path"].is_a?(String) && file["content"].is_a?(String) }
        raise Invalid, "Attempt #{attempt['key'].inspect} of #{ref} needs a key and files with a path and content"
      end

      run = attempt["run"]
      unless run.nil? || (run.is_a?(Hash) && RUN_STATUSES.include?(run["status"]) && run["output"].is_a?(String))
        raise Invalid, "Attempt #{attempt['key']} of #{ref} has a run without status ok or error and its output"
      end

      Attempt.new(key: attempt["key"].to_s, files: files.map { |file| file.slice("path", "content") }, run: run&.slice("status", "output"))
    end
  end
end
