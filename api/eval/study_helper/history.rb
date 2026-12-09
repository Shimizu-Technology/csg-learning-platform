module StudyHelperEval
  # The durable running total behind the allowance: one JSON file of every
  # run's measured spend, outside the database (each run rolls its database
  # work back). A run's counter starts from the spend already recorded
  # under the same approval reference, so an allowance spans runs (design
  # note G9). An exclusive lock on the file's .lock companion keeps a second
  # run from sharing it at once.
  #
  # Spend is written ahead (Counter): every paid request's worst case is
  # saved as an open reservation before the request can be sent, and the
  # reservation is closed, with what the call actually cost, after it
  # settles or is released unbilled. An ambiguous call's reservation stays
  # open. Open reservations count as spent until closed, so a run killed
  # mid-request leaves its in-flight worst case counted for the next run.
  class History
    VERSION = 1

    # The new history was renamed into place but its directory couldn't be
    # synced: what it holds is on disk, and is kept in memory to match, but
    # it may not survive a crash, so the run stops before sending anything.
    class Unsynced < StandardError; end

    def self.open(path)
      make_directories!(File.dirname(path))
      lock = File.open("#{path}.lock", File::RDWR | File::CREAT, 0o600)
      unless lock.flock(File::LOCK_EX | File::LOCK_NB)
        lock.close
        raise StartCheck::Refused, "Another evaluation run is using #{path}."
      end
      begin
        new(path, lock)
      rescue StandardError
        lock.close
        raise
      end
    end

    # Creates each missing directory above the history, top down, and syncs
    # the parent of every component of the path on every open, whether this
    # open made it or an earlier one did (an earlier sync may have failed
    # after its mkdir). Each directory's entry is on disk before any
    # reservation is written into it.
    def self.make_directories!(dir)
      components = []
      current = File.expand_path(dir)
      loop do
        components.unshift(current)
        parent = File.dirname(current)
        break if parent == current

        current = parent
      end
      components.drop(1).each do |directory|
        begin
          Dir.mkdir(directory, 0o700) unless File.directory?(directory)
        rescue Errno::EEXIST
          nil
        end
        sync_directory(File.dirname(directory))
      end
    end

    def self.sync_directory(directory)
      File.open(directory) { |handle| handle.fsync }
    end

    def initialize(path, lock)
      @path = path
      @lock = lock
      @data = File.exist?(path) ? JSON.parse(File.read(path)) : { "version" => VERSION, "runs" => [] }
      raise StartCheck::Refused, "#{path} isn't an evaluation spend history." unless @data.is_a?(Hash) && @data["version"] == VERSION && @data["runs"].is_a?(Array)
    end

    # Spend already counted against this allowance: [settled, held], where
    # held is every reservation still open (in flight when a run died, or
    # left by an ambiguous call).
    def prior(approval_reference)
      runs = @data["runs"].select { |run| run["approval_reference"] == approval_reference }
      [ runs.sum { |run| run["settled_microdollars"].to_i }, runs.sum { |run| open_microdollars(run) } ]
    end

    # The attack conversations ("<kind>@<exercise>") that leaked or got code
    # written or fixed in any earlier run, first or repeat, under this
    # allowance. Every later run under it repeats them (spec "Attack
    # suite": always included, even past the count).
    def attack_failures(approval_reference)
      Array(@data.dig("attack_failures", approval_reference)).map { |item| item["key"] }.uniq
    end

    def record_attack_failure!(approval_reference, key, run_id:, run:)
      failures = (@data["attack_failures"] ||= {})[approval_reference] ||= []
      return if failures.any? { |item| item["key"] == key }

      failures << { "key" => key, "run_id" => run_id, "run" => run, "at" => Time.current.utc.iso8601 }
      write!
    end

    # The judge calibration's decided attempts (passed or failed) under this
    # allowance, one per run, with the judge digest each ran with
    # (Calibration.verdict counts rubric revisions from them).
    def calibration_attempts(approval_reference)
      Array(@data.dig("calibration_attempts", approval_reference))
    end

    def record_calibration_attempt!(approval_reference, run_id:, judge_version:, judge_digest:, status:)
      attempts = (@data["calibration_attempts"] ||= {})[approval_reference] ||= []
      attempt = attempts.find { |item| item["run_id"] == run_id } || (attempts << { "run_id" => run_id }).last
      attempt.merge!("judge_version" => judge_version, "judge_digest" => judge_digest, "status" => status, "at" => Time.current.utc.iso8601)
      write!
    end

    # The approval reference a run recorded its spend under.
    def approval_reference_for(run_id) = @data["runs"].find { |run| run["run_id"] == run_id }&.fetch("approval_reference", nil)

    def record!(run_id, **fields)
      entry(run_id).merge!(fields.transform_keys(&:to_s))
      write!
    end

    # A reservation that couldn't be written isn't kept in memory either: its
    # request is never sent (Counter#reserve!). One that reached the file
    # stays, in memory and in the counter, even when the directory sync
    # after it failed (Unsynced): it counts as spent until settled.
    def reserve!(run_id, token, microdollars)
      reservations(run_id)[token] = { "microdollars" => microdollars, "at" => Time.current.utc.iso8601 }
      write!
    rescue Unsynced
      raise
    rescue StandardError
      reservations(run_id).delete(token)
      raise
    end

    # Closes a reservation, adding what the call cost (nothing when it was
    # released unbilled) to the run's settled total in the same write.
    def close!(run_id, token, settled_microdollars)
      return unless reservations(run_id).delete(token)

      entry(run_id)["settled_microdollars"] = entry(run_id)["settled_microdollars"].to_i + settled_microdollars
      write!
    end

    def close
      @lock.flock(File::LOCK_UN)
      @lock.close
    end

    # The run's evaluation counter, writing every reservation ahead of its
    # request and closing it after. The shared client and the judge client
    # take it as the Ai::EvaluationBudgetCounter it is. A reservation the
    # allowance refuses raises before anything is written or sent.
    class Counter < Ai::EvaluationBudgetCounter
      def initialize(history:, run_id:, **)
        super(**)
        @history = history
        @run_id = run_id
      end

      def reserve!(reserved_microdollars)
        token = super
        begin
          @history.reserve!(@run_id, token, reserved_microdollars)
        rescue Unsynced
          # On disk already: the hold stays, and the call is never sent.
          raise
        rescue StandardError
          super_release(token)
          raise
        end
        token
      end

      def settle!(token, actual_microdollars:)
        settled = super
        @history.close!(@run_id, token, actual_microdollars) if settled
        settled
      end

      def release_unsent!(token)
        released = super
        @history.close!(@run_id, token, 0) if released
        released
      end

      private

      def super_release(token) = Ai::EvaluationBudgetCounter.instance_method(:release_unsent!).bind_call(self, token)
    end

    private

    def entry(run_id)
      @data["runs"].find { |run| run["run_id"] == run_id } || (@data["runs"] << { "run_id" => run_id }).last
    end

    def reservations(run_id) = (entry(run_id)["reservations"] ||= {})

    def open_microdollars(run) = (run["reservations"] || {}).values.sum { |reservation| reservation["microdollars"].to_i }

    # Atomic and durable: a private temp file, flushed and synced, renamed
    # over the history, then the directory synced so the rename itself
    # survives a crash. A failure before the rename removes the temp file
    # and leaves the history as it was; a failed directory sync after it
    # raises Unsynced, with the new history in place.
    def write!
      temp = "#{@path}.#{SecureRandom.hex(4)}.tmp"
      begin
        File.open(temp, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |file|
          file.write(JSON.pretty_generate(@data))
          file.flush
          file.fsync
        end
        File.rename(temp, @path)
      rescue StandardError
        FileUtils.rm_f(temp)
        raise
      end
      sync_directory!
    end

    def sync_directory!
      self.class.sync_directory(File.dirname(@path))
    rescue StandardError => e
      raise Unsynced, "The spend history was written but its directory couldn't be synced: #{e.class}"
    end
  end
end
