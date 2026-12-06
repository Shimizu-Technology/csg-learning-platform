require "fileutils"
require "json"
require "set"

module Ai
  module Grading
    # Durable, append-only JSONL spend ledger for non-production Phase 1 offline
    # AI grading evaluations. Keyed by `approval_reference` so synthetic, tuning,
    # and confirmation runs share a single cumulative Phase 1 allowance cap
    # without ever touching production database tables.
    #
    # Fails closed on unreadable or corrupted ledger files, writes with mode
    # 0600, and fsyncs every reserve/settle/release/ambiguous_hold event
    # immediately so a mid-run crash never loses recorded spend.
    class OfflineEvaluationSpendLedger
      class LedgerError < StandardError; end

      VALID_EVENTS = %w[reserve settle release ambiguous_hold].freeze
      DIR_MODE = 0o700
      FILE_MODE = 0o600

      attr_reader :path, :approval_reference, :allowance_microdollars, :last_summary

      def initialize(path:, approval_reference:, allowance_microdollars: nil)
        enforce_non_production!

        @path = normalize_path!(path)
        @approval_reference = normalize_approval_reference!(approval_reference)
        @allowance_microdollars = normalize_allowance_microdollars!(allowance_microdollars)
        @expected_dev = nil
        @expected_ino = nil
        @last_summary = nil
        ensure_ledger_file!
        # Validate existing file fail-closed before any evaluation call starts.
        read_state!
      end

      def summary
        enforce_non_production!
        state = read_state!
        summary_from_state(state)
      end

      def record_reserve!(hold_token:, reserved_microdollars:, case_id: nil, at: nil, allowance_microdollars: nil)
        validate_hold_token!(hold_token)
        validate_non_negative_integer!(reserved_microdollars, field: "reserved_microdollars")
        effective_allowance = if allowance_microdollars.nil?
          @allowance_microdollars
        else
          normalize_allowance_microdollars!(allowance_microdollars)
        end

        append_event!(
          {
            "ts" => format_timestamp(at),
            "approval_reference" => @approval_reference,
            "event" => "reserve",
            "hold_token" => hold_token,
            "case_id" => case_id&.to_s,
            "reserved_microdollars" => reserved_microdollars
          },
          allowance_microdollars: effective_allowance
        )
      end

      def record_settle!(hold_token:, actual_microdollars:, case_id: nil, at: nil)
        validate_hold_token!(hold_token)
        validate_non_negative_integer!(actual_microdollars, field: "actual_microdollars")

        append_event!(
          {
            "ts" => format_timestamp(at),
            "approval_reference" => @approval_reference,
            "event" => "settle",
            "hold_token" => hold_token,
            "case_id" => case_id&.to_s,
            "actual_microdollars" => actual_microdollars
          }
        )
      end

      def record_release!(hold_token:, case_id: nil, at: nil)
        validate_hold_token!(hold_token)

        append_event!(
          {
            "ts" => format_timestamp(at),
            "approval_reference" => @approval_reference,
            "event" => "release",
            "hold_token" => hold_token,
            "case_id" => case_id&.to_s
          }
        )
      end

      def record_ambiguous_hold!(hold_token:, held_microdollars:, case_id: nil, at: nil)
        validate_hold_token!(hold_token)
        validate_non_negative_integer!(held_microdollars, field: "held_microdollars")

        append_event!(
          {
            "ts" => format_timestamp(at),
            "approval_reference" => @approval_reference,
            "event" => "ambiguous_hold",
            "hold_token" => hold_token,
            "case_id" => case_id&.to_s,
            "held_microdollars" => held_microdollars
          }
        )
      end

      private

      def enforce_non_production!
        return unless Ai::AnthropicClient.production_environment?

        raise Ai::EvaluationInProductionError,
          "Offline AI grading spend ledger operations are strictly forbidden in production"
      end

      def normalize_path!(raw_path)
        unless raw_path.is_a?(String) || raw_path.is_a?(Pathname)
          raise ArgumentError, "spend_ledger_path must be a file path"
        end

        trimmed = raw_path.to_s.strip
        raise ArgumentError, "spend_ledger_path must be a non-empty file path" if trimmed.empty?

        expanded = File.expand_path(trimmed)
        if File.symlink?(expanded)
          raise LedgerError, "Refusing to use symlinked spend ledger file: #{expanded}"
        end
        if File.directory?(expanded)
          raise LedgerError, "spend_ledger_path points to a directory, not a file: #{expanded}"
        end

        expanded.freeze
      end

      def normalize_approval_reference!(value)
        unless value.is_a?(String) && !value.strip.empty?
          raise ArgumentError, "approval_reference must be a non-empty string"
        end

        value.strip.freeze
      end

      def normalize_allowance_microdollars!(value)
        return nil if value.nil?
        unless value.is_a?(Integer) && value.positive?
          raise ArgumentError, "allowance_microdollars must be a positive Integer"
        end

        value
      end

      def ensure_ledger_file!
        parent_dir = File.dirname(@path)
        unless File.directory?(parent_dir)
          FileUtils.mkdir_p(parent_dir, mode: DIR_MODE)
          File.chmod(DIR_MODE, parent_dir)
        end

        begin
          File.open(@path, File::RDWR | File::CREAT | File::EXCL | File::NOFOLLOW, FILE_MODE) do |file|
            file.chmod(FILE_MODE)
            file.fsync
            stat = verify_open_ledger_fd!(file)
            @expected_dev = stat.dev
            @expected_ino = stat.ino
          end
        rescue Errno::EEXIST
          inspect_existing_ledger_file!
        end
      rescue LedgerError
        raise
      rescue Errno::ELOOP
        raise LedgerError, "Refusing to use symlinked spend ledger file: #{@path}"
      rescue SystemCallError => e
        raise LedgerError, "Unable to initialize spend ledger at #{@path}: #{e.message}"
      end

      def inspect_existing_ledger_file!
        File.open(@path, File::RDONLY | File::NOFOLLOW) do |file|
          stat = verify_open_ledger_fd!(file)
          @expected_dev = stat.dev
          @expected_ino = stat.ino
        end

        begin
          File.open(@path, File::RDWR | File::NOFOLLOW) do |file|
            verify_open_ledger_fd!(file)
          end
        rescue Errno::EACCES
          raise LedgerError, "Spend ledger file is not readable and writable: #{@path}"
        end
      rescue Errno::ELOOP
        raise LedgerError, "Refusing to use symlinked spend ledger file: #{@path}"
      end

      def verify_open_ledger_fd!(file)
        stat = file.stat
        unless stat.file?
          raise LedgerError, "Spend ledger path must be a regular non-symlink file: #{@path}"
        end
        unless (stat.mode & 0o077).zero?
          raise LedgerError,
            format(
              "Spend ledger file %<path>s has overly permissive mode %<mode>04o; " \
              "refusing to replay untrusted records. Restore from a trusted 0600 copy.",
              path: @path,
              mode: stat.mode & 0o777
            )
        end
        if @expected_dev && @expected_ino && (stat.dev != @expected_dev || stat.ino != @expected_ino)
          raise LedgerError,
            "Spend ledger file identity changed during active run at #{@path}; refusing to use replacement file"
        end

        stat
      end

      def read_state!
        state = nil

        File.open(@path, File::RDONLY | File::NOFOLLOW, encoding: Encoding::UTF_8) do |file|
          file.flock(File::LOCK_SH)
          verify_open_ledger_fd!(file)
          state, = replay_io!(file)
        end

        @last_summary = summary_from_state(state)
        state
      rescue LedgerError
        raise
      rescue Errno::ELOOP
        raise LedgerError, "Refusing to use symlinked spend ledger file: #{@path}"
      rescue Errno::ENOENT
        raise LedgerError, "Spend ledger file disappeared at #{@path}; refusing to recreate"
      rescue SystemCallError, Encoding::InvalidByteSequenceError, Encoding::UndefinedConversionError => e
        raise LedgerError, "Unable to read spend ledger at #{@path}: #{e.message}"
      end

      def replay_io!(file)
        state = {}
        line_count = 0

        file.each_line.with_index(1) do |raw_line, line_number|
          line_count = line_number
          line = raw_line.strip
          next if line.empty?

          entry = parse_entry!(line, line_number: line_number)
          apply_entry!(state, entry, context: "Corrupted spend ledger line #{line_number}")
        end

        [ state, line_count ]
      end

      def summary_from_state(state)
        ref_state = state.fetch(@approval_reference, empty_ref_state)
        settled = ref_state[:settled_microdollars]
        held = ref_state[:ambiguous_held_microdollars] + ref_state[:active_holds].values.sum

        {
          approval_reference: @approval_reference,
          settled_microdollars: settled,
          held_microdollars: held,
          total_microdollars: settled + held
        }.freeze
      end

      def parse_entry!(line, line_number:)
        parsed = JSON.parse(line)
        unless parsed.is_a?(Hash)
          raise LedgerError, "Corrupted spend ledger line #{line_number}: expected JSON object"
        end

        event = parsed["event"]
        unless event.is_a?(String) && VALID_EVENTS.include?(event)
          raise LedgerError, "Corrupted spend ledger line #{line_number}: unknown event #{event.inspect}"
        end

        ref = parsed["approval_reference"]
        unless ref.is_a?(String) && !ref.strip.empty?
          raise LedgerError, "Corrupted spend ledger line #{line_number}: missing approval_reference"
        end

        token = parsed["hold_token"]
        unless token.is_a?(String) && !token.strip.empty?
          raise LedgerError, "Corrupted spend ledger line #{line_number}: missing hold_token"
        end

        parsed
      rescue JSON::ParserError => e
        raise LedgerError, "Corrupted spend ledger JSON at line #{line_number}: #{e.message}"
      end

      def apply_entry!(state, entry, context:)
        ref = entry["approval_reference"].strip
        token = entry["hold_token"].strip
        ref_state = (state[ref] ||= empty_ref_state)

        case entry["event"]
        when "reserve"
          reserved = entry["reserved_microdollars"]
          unless reserved.is_a?(Integer) && reserved >= 0
            raise LedgerError, "#{context}: invalid reserved_microdollars"
          end
          if ref_state[:seen_tokens].include?(token)
            raise LedgerError, "#{context}: duplicate hold_token #{token.inspect}"
          end

          ref_state[:seen_tokens] << token
          ref_state[:active_holds][token] = reserved
        when "settle"
          actual = entry["actual_microdollars"]
          unless actual.is_a?(Integer) && actual >= 0
            raise LedgerError, "#{context}: invalid actual_microdollars"
          end
          unless ref_state[:active_holds].key?(token)
            raise LedgerError, "#{context}: settle for unknown or closed hold_token #{token.inspect}"
          end

          ref_state[:active_holds].delete(token)
          ref_state[:settled_microdollars] += actual
        when "release"
          unless ref_state[:active_holds].key?(token)
            raise LedgerError, "#{context}: release for unknown or closed hold_token #{token.inspect}"
          end

          ref_state[:active_holds].delete(token)
        when "ambiguous_hold"
          held = entry["held_microdollars"]
          unless held.is_a?(Integer) && held >= 0
            raise LedgerError, "#{context}: invalid held_microdollars"
          end
          unless ref_state[:active_holds].key?(token)
            raise LedgerError, "#{context}: ambiguous_hold for unknown or closed hold_token #{token.inspect}"
          end

          ref_state[:active_holds].delete(token)
          ref_state[:ambiguous_held_microdollars] += held
        end
      end

      def empty_ref_state
        {
          settled_microdollars: 0,
          ambiguous_held_microdollars: 0,
          active_holds: {},
          seen_tokens: Set.new
        }
      end

      def append_event!(event, allowance_microdollars: nil)
        enforce_non_production!

        line = JSON.generate(event) + "\n"
        File.open(@path, File::RDWR | File::APPEND | File::NOFOLLOW, encoding: Encoding::UTF_8) do |file|
          file.flock(File::LOCK_EX)
          verify_open_ledger_fd!(file)

          file.rewind
          state, = replay_io!(file)
          current_summary = summary_from_state(state)

          apply_entry!(state, event, context: "Invalid spend ledger transition")

          if event["event"] == "reserve" && allowance_microdollars
            projected = current_summary[:total_microdollars] + event["reserved_microdollars"]
            if projected > allowance_microdollars
              @last_summary = current_summary
              raise Ai::EvaluationBudgetExceededError,
                "Evaluation allowance exceeded in spend ledger " \
                "(committed=#{current_summary[:total_microdollars]}, " \
                "requested=#{event['reserved_microdollars']}, " \
                "allowance=#{allowance_microdollars})"
            end
          end

          file.seek(0, IO::SEEK_END)
          file.write(line)
          file.flush
          file.fsync

          @last_summary = summary_from_state(state)
        end

        event
      rescue LedgerError, Ai::EvaluationBudgetExceededError
        raise
      rescue Errno::ELOOP
        raise LedgerError, "Refusing to use symlinked spend ledger file: #{@path}"
      rescue Errno::ENOENT
        raise LedgerError, "Spend ledger file disappeared during active run at #{@path}; refusing to recreate"
      rescue SystemCallError, Encoding::InvalidByteSequenceError, Encoding::UndefinedConversionError => e
        raise LedgerError, "Failed to persist spend ledger event at #{@path}: #{e.message}"
      end

      def validate_hold_token!(token)
        unless token.is_a?(String) && !token.strip.empty?
          raise ArgumentError, "hold_token must be a non-empty string"
        end
      end

      def validate_non_negative_integer!(value, field:)
        unless value.is_a?(Integer) && value >= 0
          raise ArgumentError, "#{field} must be a non-negative Integer"
        end
      end

      def format_timestamp(at)
        (at || Time.current).utc.iso8601
      end
    end
  end
end
