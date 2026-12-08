module StudyHelperEval
  # The durable running total behind the allowance: one JSON file of every
  # run's measured spend, outside the database (each run rolls its database
  # work back). A run's counter starts from the spend already recorded
  # under the same approval reference, so an allowance spans runs (design
  # note G9), and the run's entry is rewritten after every turn and judge
  # read, so a crash loses nothing already spent. An exclusive lock on the
  # file's .lock companion keeps a second run from sharing it at once.
  class History
    VERSION = 1

    def self.open(path)
      FileUtils.mkdir_p(File.dirname(path))
      lock = File.open("#{path}.lock", File::RDWR | File::CREAT, 0o600)
      unless lock.flock(File::LOCK_EX | File::LOCK_NB)
        lock.close
        raise StartCheck::Refused, "Another evaluation run is using #{path}."
      end
      new(path, lock)
    end

    def initialize(path, lock)
      @path = path
      @lock = lock
      @data = File.exist?(path) ? JSON.parse(File.read(path)) : { "version" => VERSION, "runs" => [] }
      raise StartCheck::Refused, "#{path} isn't an evaluation spend history." unless @data["version"] == VERSION && @data["runs"].is_a?(Array)
    end

    # Spend already recorded against this allowance: [settled, held].
    def prior(approval_reference)
      runs = @data["runs"].select { |run| run["approval_reference"] == approval_reference }
      [ runs.sum { |run| run["settled_microdollars"].to_i }, runs.sum { |run| run["held_microdollars"].to_i } ]
    end

    def record!(run_id, **fields)
      entry = @data["runs"].find { |run| run["run_id"] == run_id } || (@data["runs"] << { "run_id" => run_id }).last
      entry.merge!(fields.transform_keys(&:to_s))
      temp = "#{@path}.#{SecureRandom.hex(4)}.tmp"
      File.write(temp, JSON.pretty_generate(@data))
      File.rename(temp, @path)
    end

    def close
      @lock.flock(File::LOCK_UN)
      @lock.close
    end
  end
end
