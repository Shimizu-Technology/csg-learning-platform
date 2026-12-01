# Reverse one LegacyOwnershipStamp run from its ledger: set school_id and the
# derived ownership keys back to NULL on exactly the rows that run committed,
# children before parents. Dry run by default. Rows changed since (school_id
# no longer CSG) are left alone and reported; a row a newer stamped child still
# references is reported instead of breaking the batch.
class LegacyOwnershipUnstamp
  class Refused < StandardError; end

  CONFIRMATION = "unstamp-legacy-ownership".freeze
  BATCH_SIZE = LegacyOwnershipStamp::BATCH_SIZE
  CSG_ID = School::CSG_ID

  def initialize(ledger_path:, apply: false, confirm: nil, output: $stdout)
    @ledger_path = ledger_path.to_s
    @apply = apply
    @confirm = confirm
    @output = output
  end

  def run
    raise Refused, "APPLY requires CONFIRM=#{CONFIRMATION}" if @apply && @confirm != CONFIRMATION
    raise Refused, "LEDGER must name a stamp ledger file" if @ledger_path.blank? || !File.file?(@ledger_path)
    raise Refused, "ACTIVE_SCHOOL_SLUGS must be empty" if SchoolContext.enabled?

    ledger = read_ledger
    emit(event: "start", mode: @apply ? "apply" : "dry_run", run_id: ledger[:run_id], ledger: @ledger_path,
      committed_batches: ledger[:committed], unconfirmed_batches: ledger[:unconfirmed].size)
    ledger[:unconfirmed].each do |batch|
      emit(event: "unconfirmed_batch", seq: batch["seq"], table: batch["table"], count: batch["count"],
        detail: "No committed line: the batch rolled back or the run stopped right after commit. Not unstamped.")
    end

    order = LegacyOwnershipStamp::TABLES.map(&:table)
    tables = ledger[:tables].sort_by { |table, _| -order.index(table).to_i }
    results = tables.map { |table, entry| unstamp_table(table, entry) }
    summary = { event: "summary", mode: @apply ? "apply" : "dry_run", run_id: ledger[:run_id],
                (@apply ? :unstamped : :would_unstamp) => results.sum { |r| r[:unstamped] },
                not_csg_anymore: results.sum { |r| r[:not_csg] }, blocked: results.sum { |r| r[:blocked].size } }
    results.each { |result| emit(event: "table", **result) }
    emit(summary)
    { summary: summary, tables: results }
  rescue ActiveRecord::LockWaitTimeout, ActiveRecord::QueryCanceled, ActiveRecord::Deadlocked => error
    raise Refused, "Batch transaction interrupted (#{error.class.name}). Committed batches stay unstamped; rerun to resume."
  end

  private

  def connection = ActiveRecord::Base.connection

  def read_ledger
    lines = File.readlines(@ledger_path).map { |line| JSON.parse(line) }
    run = lines.find { |line| line["event"] == "run" } or raise Refused, "Ledger has no run header"
    raise Refused, "Ledger was written for school #{run['csg_school_id']}" unless run["csg_school_id"] == CSG_ID

    batches = lines.select { |line| line["event"] == "batch" }
    raise Refused, "Ledger mixes runs" if batches.any? { |line| line["run_id"] != run["run_id"] }

    known = LegacyOwnershipStamp::TABLES.map(&:table)
    unknown = batches.filter_map { |line| line["table"] }.uniq - known
    raise Refused, "Ledger names tables the stamp never writes: #{unknown.join(', ')}" if unknown.any?

    committed = batches.select { |line| line["status"] == "committed" }.map { |line| line["seq"] }.to_set
    pending = batches.select { |line| line["status"] == "pending" }
    tables = {}
    pending.select { |batch| committed.include?(batch["seq"]) }.each do |batch|
      entry = tables[batch["table"]] ||= { ids: [], keys: [] }
      entry[:keys] |= batch["keys"]
      batch["id_ranges"].each { |first, last| entry[:ids].concat((Integer(first)..Integer(last)).to_a) }
    end
    { run_id: run["run_id"], committed: committed.size, unconfirmed: pending.reject { |batch| committed.include?(batch["seq"]) },
      tables: tables }
  end

  def unstamp_table(table, entry)
    keys = entry[:keys].select { |column| connection.column_exists?(table, column) }
    return { table: table, ledger_rows: entry[:ids].size, unstamped: 0, not_csg: entry[:ids].size, blocked: [], note: "school_id column missing" } unless connection.column_exists?(table, :school_id)

    unstamped = 0
    not_csg = 0
    blocked = {}
    entry[:ids].uniq.sort.each_slice(BATCH_SIZE) do |ids|
      ActiveRecord::Base.transaction(requires_new: true) do
        connection.execute("SET TRANSACTION READ ONLY") if !@apply && connection.open_transactions == 1
        connection.execute("SET LOCAL lock_timeout = '#{LegacyOwnershipStamp::LOCK_TIMEOUT}'")
        connection.execute("SET LOCAL statement_timeout = '#{LegacyOwnershipStamp::STATEMENT_TIMEOUT}'")
        if @apply && !connection.select_value("SELECT pg_try_advisory_xact_lock(#{LegacyOwnershipStamp::ADVISORY_LOCK_KEY})")
          raise Refused, "Another ownership stamp or unstamp run holds the advisory lock"
        end

        lock = @apply ? " FOR UPDATE" : ""
        csg_ids = connection.select_values(
          "SELECT id FROM #{quote_table(table)} WHERE id = ANY(#{int_array(ids)}) AND school_id = #{CSG_ID} ORDER BY id#{lock}"
        ).map(&:to_i)
        not_csg += ids.size - csg_ids.size
        if @apply
          done, rejected = write(table, keys, csg_ids)
          unstamped += done
          blocked.merge!(rejected)
        else
          unstamped += csg_ids.size
        end
      end
    end
    { table: table, ledger_rows: entry[:ids].size, unstamped: unstamped, not_csg: not_csg, keys: keys,
      blocked: blocked.first(LegacyOwnershipStamp::SAMPLE_IDS).to_h, blocked_count: blocked.size }
  end

  def write(table, keys, ids)
    return [ 0, {} ] if ids.empty?

    ActiveRecord::Base.transaction(requires_new: true) { update(table, keys, ids) }
    [ ids.size, {} ]
  rescue ActiveRecord::LockWaitTimeout, ActiveRecord::QueryCanceled, ActiveRecord::Deadlocked
    raise
  rescue ActiveRecord::StatementInvalid
    done = 0
    rejected = {}
    ids.each do |id|
      ActiveRecord::Base.transaction(requires_new: true) { update(table, keys, [ id ]) }
      done += 1
    rescue ActiveRecord::LockWaitTimeout, ActiveRecord::QueryCanceled, ActiveRecord::Deadlocked
      raise
    rescue ActiveRecord::StatementInvalid => error
      name = error.cause.respond_to?(:result) && error.cause.result&.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
      rejected[id] = "update_rejected:#{name || error.class.name.demodulize}"
    end
    [ done, rejected ]
  end

  def update(table, keys, ids)
    sets = ([ "school_id" ] + keys).map { |column| "#{connection.quote_column_name(column)} = NULL" }
    count = connection.update(<<~SQL.squish)
      UPDATE #{quote_table(table)} SET #{sets.join(', ')}
      WHERE id = ANY(#{int_array(ids)}) AND school_id = #{CSG_ID}
    SQL
    raise ActiveRecord::StatementInvalid, "#{table}: expected #{ids.size} rows, updated #{count}" unless count == ids.size
  end

  def emit(payload) = @output.puts(JSON.generate(payload))

  def quote_table(table) = connection.quote_table_name(table)

  def int_array(ids) = "ARRAY[#{ids.map { |id| Integer(id) }.join(',')}]::bigint[]"
end
