# Reverse one LegacyOwnershipStamp run: set school_id and the derived
# ownership keys back to NULL on exactly the rows that run stamped and that are
# still recorded as stamped, children before parents, and mark those ledger
# entries unstamped in the same transaction. Dry run by default.
#
# Rows whose school_id is no longer CSG are left alone and reported. A row a
# stamped child still references (a later stamp, or the app after activation)
# is reported as blocked instead of orphaning the child. Passes repeat until
# one reverses nothing, so a parent freed by its child later in the run is
# still reversed.
class LegacyOwnershipUnstamp
  class Refused < StandardError; end

  CONFIRMATION = "unstamp-legacy-ownership".freeze
  BATCH_SIZE = LegacyOwnershipStamp::BATCH_SIZE
  CSG_ID = School::CSG_ID

  # Sources of school-1 rows written outside a stamp run's ledger.
  OUT_OF_LEDGER_SOURCES = {
    "feature_switch_changes" => "FeatureSettingsController writes school 1 with the flag off",
    "modules" => "CurriculumOwnership stamps rows created under a stamped parent (flag off too)",
    "learning_objectives" => "CurriculumOwnership stamps rows created under a stamped parent (flag off too)",
    "rubrics" => "CurriculumOwnership stamps rows created under a stamped parent (flag off too)",
    "lessons" => "CurriculumOwnership stamps rows created under a stamped parent (flag off too)",
    "content_blocks" => "CurriculumOwnership stamps rows created under a stamped parent (flag off too)",
    "rubric_criteria" => "CurriculumOwnership stamps rows created under a stamped parent (flag off too)",
    "objective_alignments" => "CurriculumOwnership stamps rows created under a stamped parent (flag off too)",
    "knowledge_checks" => "CurriculumOwnership stamps rows created under a stamped parent (flag off too)",
    "exercise_check_policies" => "CurriculumOwnership stamps rows created under a stamped parent (flag off too)",
    "curriculum_copies" => "CurriculumOwnership stamps rows created under a stamped parent (flag off too)"
  }.freeze
  PREFLIGHT_SAMPLE = 1_000

  def initialize(run_id:, apply: false, confirm: nil, takeover: nil, allow_partial: false, output: $stdout,
    allow_open_transaction: false)
    @target = run_id.to_s
    @apply = apply
    @confirm = confirm
    @takeover = takeover
    @allow_partial = allow_partial
    @output = output
    @allow_open_transaction = allow_open_transaction
    @run_id = OwnershipStampLedger.new_run_id
    @coupled_unstamped = Hash.new(0)
  end

  def run
    refuse_unless_ready!
    order = LegacyOwnershipStamp::TABLES.map(&:table)
    tables = OwnershipStampEntry.live.where(run_id: @target).distinct.pluck(:table_name)
      .sort_by { |table| -order.index(table).to_i }
    unknown = tables - order
    raise Refused, "Run #{@target} names tables the stamp never writes: #{unknown.join(', ')}" if unknown.any?

    emit(event: "start", mode: mode, run_id: @run_id, target_run_id: @target, tables: tables)
    preflight = out_of_ledger_blockers(tables)
    preflight.each { |blocker| emit(event: "out_of_ledger_blocker", **blocker) }
    if @apply && preflight.any? && !@allow_partial
      raise Refused, "#{preflight.sum { |b| b[:rows] }} school-1 row(s) written outside run #{@target} still point at rows it stamped " \
        "(see out_of_ledger_blocker lines). Roll back newer runs first, or rerun with ALLOW_PARTIAL=1 to reverse the rest and keep those parents stamped"
    end
    OwnershipStampLedger.start!(connection, run_id: @run_id, kind: "unstamp", target_run_id: @target, takeover: @takeover) if @apply
    @started = true
    results = tables.to_h { |table| [ table, { table: table, unstamped: 0, not_csg: 0, missing: 0, blocked: {} } ] }
    # Terminates: another pass runs only after one reversed at least one row.
    loop do
      results.each_value { |result| result[:not_csg] = 0 }
      progress = tables.sum { |table| unstamp_table(table, results[table]) }
      break if !@apply || progress.zero?
    end

    results.each { |table, result| result[:unstamped] += @coupled_unstamped[table] }
    results = results.values.map do |result|
      blocked = result.delete(:blocked)
      result.merge(blocked_count: blocked.size, blocked: blocked.first(LegacyOwnershipStamp::SAMPLE_IDS).to_h)
    end
    total = results.sum { |r| r[:unstamped] }
    if @apply && OwnershipStampLedger.finish!(connection, run_id: @run_id, status: "finished", row_count: total) != 1
      raise Refused, "Run #{@run_id} lost its slot before finishing (taken over); its reversals stay recorded"
    end
    summary = { event: "summary", mode: mode, run_id: @run_id, target_run_id: @target,
                (@apply ? :unstamped : :would_unstamp) => total,
                not_csg_anymore: results.sum { |r| r[:not_csg] }, missing: results.sum { |r| r[:missing] },
                blocked: results.sum { |r| r[:blocked_count] } }
    results.each { |result| emit(event: "table", **result) }
    emit(summary)
    { summary: summary, tables: results }
  rescue ActiveRecord::LockWaitTimeout, ActiveRecord::QueryCanceled, ActiveRecord::Deadlocked => error
    close_interrupted
    raise Refused, "Batch transaction interrupted (#{error.class.name}). Committed batches stay unstamped; rerun to resume."
  rescue StandardError
    close_interrupted
    raise
  end

  private

  def mode = @apply ? "apply" : "dry_run"

  def connection = ActiveRecord::Base.connection

  def refuse_unless_ready!
    raise Refused, "APPLY requires CONFIRM=#{CONFIRMATION}" if @apply && @confirm != CONFIRMATION
    raise Refused, "RUN_ID must name a stamp run" if @target.blank?
    raise Refused, "ACTIVE_SCHOOL_SLUGS must be empty" if SchoolContext.enabled?
    raise Refused, "The ownership stamp ledger tables do not exist" unless OwnershipStampLedger.ready?(connection)
    if @apply && connection.transaction_open? && !@allow_open_transaction
      raise Refused, "Run APPLY outside any transaction so each batch commits on its own"
    end
    fixed = all_couplings.values.flatten.reject(&:deferrable)
    raise Refused, "Cannot unstamp parent and child together: #{fixed.map(&:name).join(', ')} is not DEFERRABLE" if fixed.any?
    kind = OwnershipStampRun.where(run_id: @target).pick(:kind)
    raise Refused, "RUN_ID #{@target} is not a stamp run in this database" unless kind == "stamp"
  end

  def close_interrupted
    return unless @apply && @started && !connection.transaction_open?

    OwnershipStampLedger.finish!(connection, run_id: @run_id, status: "interrupted",
      row_count: OwnershipStampEntry.where(unstamped_by_run_id: @run_id).count)
  rescue ActiveRecord::ActiveRecordError
    nil
  end

  # Newest rows first within a table, so replies clear before their parents.
  def unstamp_table(table, result)
    progress = 0
    before_id = nil
    single_until = nil
    loop do
      limit = single_until && (before_id.nil? || before_id > single_until) ? 1 : BATCH_SIZE
      batch = begin
        with_batch_transaction { unstamp_batch(table, before_id, limit, result) }
      rescue LegacyOwnershipStamp::BatchRejected => rejected
        single_until = rejected.last_id
        next
      end
      break if batch.nil?

      before_id = batch[:last_id]
      progress += batch[:done]
    end
    progress
  end

  def unstamp_batch(table, before_id, limit, result)
    # Lock order matches the ledger migration's down: runs, then entries.
    OwnershipStampLedger.assert_running!(@run_id) if @apply
    scope = OwnershipStampEntry.live.where(run_id: @target, table_name: table)
    scope = scope.where(row_id: ...before_id) if before_id
    entries = scope.order(row_id: :desc).limit(limit).pluck(:row_id, :key_columns)
    return nil if entries.empty?

    ids = entries.map { |row_id, _| row_id.to_i }
    last_id = ids.last
    # A coupled child (e.g. a channel under #466's key) reverses together with
    # its parent when the parent is in this run; leave it for that batch.
    ids -= coupled_with_parent(table, ids)
    keys = entries.flat_map { |_, columns| decode_array(columns) }.uniq.select { |column| connection.column_exists?(table, column) }
    lock = @apply ? " FOR UPDATE" : ""
    rows = ids.empty? ? {} : connection.select_rows(
      "SELECT id, school_id FROM #{quote_table(table)} WHERE id = ANY(#{int_array(ids)}) ORDER BY id DESC#{lock}"
    ).to_h { |id, school| [ id.to_i, school&.to_i ] }
    csg_ids = ids.select { |id| rows[id] == CSG_ID }
    missing = ids.count { |id| !rows.key?(id) }
    not_csg = ids.size - csg_ids.size - missing
    referenced = owner_references(table, csg_ids)
    csg_ids -= referenced.keys
    result[:blocked].merge!(referenced)
    children = coupled_children_for(table, csg_ids, result)

    if @apply
      begin
        if csg_ids.any?
          ActiveRecord::Base.transaction(requires_new: true) do
            set_constraints(children.keys, "DEFERRED")
            children.each { |coupling, child| update(coupling.child, child[:keys], child[:ids]) if child[:ids].any? }
            update(table, keys, csg_ids)
            set_constraints(children.keys, "IMMEDIATE")
          end
        end
      rescue *LegacyOwnershipStamp::ROW_REJECTIONS => error
        raise LegacyOwnershipStamp::BatchRejected, last_id if limit > 1

        result[:blocked][csg_ids.first] = "update_rejected:#{constraint_name(error) || error.class.name.demodulize}"
        return { last_id: last_id, done: 0 }
      end
      # Missing rows are settled too; rows no longer CSG stay recorded for review.
      settle(table, csg_ids + ids.reject { |id| rows.key?(id) })
      children.each do |coupling, child|
        settle(coupling.child, child[:ids])
        @coupled_unstamped[coupling.child] += child[:ids].size
      end
      csg_ids.each { |id| result[:blocked].delete(id) }
    else
      children.each_value { |child| @coupled_unstamped[child[:table]] += child[:ids].size }
    end
    result[:unstamped] += csg_ids.size
    result[:not_csg] += not_csg
    result[:missing] += missing
    { last_id: last_id, done: @apply ? csg_ids.size + children.values.sum { |child| child[:ids].size } : 0 }
  end

  # Children of this run's live parent rows under a generated-key coupling
  # (LegacyOwnershipStamp.coupled_children). A parent whose child cannot be
  # reversed stays stamped (coupled_child_blocked).
  def coupled_children_for(table, csg_ids, result)
    return {} if csg_ids.empty?

    all_couplings.fetch(table, []).to_h do |coupling|
      child_table = coupling.child
      fk = quote_column(coupling.fk_column)
      rows = connection.select_rows(<<~SQL.squish)
        SELECT child.id, child.#{fk}, stamp_e.key_columns FROM #{quote_table(child_table)} child
        JOIN ownership_stamp_entries stamp_e ON stamp_e.table_name = #{connection.quote(child_table)}
          AND stamp_e.row_id = child.id AND stamp_e.run_id = #{connection.quote(@target)} AND stamp_e.unstamped_at IS NULL
        WHERE child.#{fk} = ANY(#{int_array(csg_ids)}) AND child.school_id = #{CSG_ID}
        ORDER BY child.id#{' FOR UPDATE OF child' if @apply}
      SQL
      ids = rows.map { |id, _, _| id.to_i }
      blocked = owner_references(child_table, ids)
      blocked_parents = rows.select { |id, _, _| blocked.key?(id.to_i) }.map { |_, parent, _| parent.to_i }.uniq
      blocked_parents.each do |parent|
        csg_ids.delete(parent)
        result[:blocked][parent] = "coupled_child_blocked:#{child_table}"
      end
      kept = rows.reject { |_, parent, _| blocked_parents.include?(parent.to_i) }
      keys = kept.flat_map { |_, _, columns| decode_array(columns) }.uniq.select { |column| connection.column_exists?(child_table, column) }
      [ coupling, { table: child_table, ids: kept.map { |id, _, _| id.to_i }, keys: keys } ]
    end
  end

  def coupled_with_parent(table, ids)
    return [] if ids.empty?

    @parent_couplings ||= {}
    couplings = @parent_couplings[table] ||= all_couplings.flat_map do |parent_table, list|
      list.select { |c| c.child == table }.map { |c| [ parent_table, c ] }
    end
    couplings.flat_map do |parent_table, coupling|
      connection.select_values(<<~SQL.squish).map(&:to_i)
        SELECT child.id FROM #{quote_table(table)} child
        JOIN ownership_stamp_entries stamp_e ON stamp_e.table_name = #{connection.quote(parent_table)}
          AND stamp_e.row_id = child.#{quote_column(coupling.fk_column)} AND stamp_e.run_id = #{connection.quote(@target)}
          AND stamp_e.unstamped_at IS NULL
        WHERE child.id = ANY(#{int_array(ids)})
      SQL
    end.uniq
  end

  # Rows with school 1 that this run did not stamp (later runs, or the app:
  # CurriculumOwnership on new curriculum rows, FeatureSettingsController on
  # feature_switch_changes) but that point at rows it did. They keep those
  # parents stamped, so a rollback is partial. Named up front instead of
  # surfacing as referenced_by and update_rejected failures mid-run.
  def out_of_ledger_blockers(tables)
    read_only { find_out_of_ledger_blockers(tables) }
  end

  # Rolled back, not committed, so its SET LOCAL timeout never outlives it.
  def read_only
    result = nil
    ActiveRecord::Base.transaction(requires_new: true) do
      connection.execute("SET TRANSACTION READ ONLY") if connection.open_transactions == 1
      connection.execute("SET LOCAL statement_timeout = '#{LegacyOwnershipStamp::STATEMENT_TIMEOUT}'")
      result = yield
      raise ActiveRecord::Rollback
    end
    result
  end

  def find_out_of_ledger_blockers(tables)
    tables.flat_map do |table|
      edges = all_foreign_keys.filter_map do |fk|
        next unless fk[:parent] == table && fk[:columns].include?("school_id")

        column = fk[:columns].zip(fk[:parent_columns]).find { |_, parent| parent == "id" }&.first
        [ fk[:table_name], column, nil, nil, nil, fk[:name] ] if column
      end
      edges += incoming_edges(table).map { |child, column, type_column, type, via_table| [ child, column, type_column, type, via_table, "owner_edge" ] }
      edges.uniq.filter_map do |child, column, type_column, type, via_table, via|
        type_filter = type_column ? " AND child.#{quote_column(type_column)} = #{connection.quote(type)}" : ""
        rows = connection.select_rows(<<~SQL.squish)
          SELECT child.id, (SELECT other.run_id FROM ownership_stamp_entries other WHERE other.table_name = #{connection.quote(child)}
            AND other.row_id = child.id AND other.unstamped_at IS NULL ORDER BY other.id DESC LIMIT 1)
          FROM #{quote_table(child)} child
          JOIN ownership_stamp_entries parent_e ON parent_e.table_name = #{connection.quote(table)}
            AND parent_e.row_id = #{edge_parent_sql(column, via_table)} AND parent_e.run_id = #{connection.quote(@target)}
            AND parent_e.unstamped_at IS NULL
          WHERE child.school_id = #{CSG_ID}#{type_filter}
            AND NOT EXISTS (SELECT 1 FROM ownership_stamp_entries own WHERE own.table_name = #{connection.quote(child)}
              AND own.row_id = child.id AND own.run_id = #{connection.quote(@target)} AND own.unstamped_at IS NULL)
          ORDER BY child.id LIMIT #{PREFLIGHT_SAMPLE}
        SQL
        next if rows.empty?

        runs = rows.filter_map(&:last).uniq
        source = runs.any? ? "stamped by later run(s) #{runs.join(', ')}" : OUT_OF_LEDGER_SOURCES.fetch(child, "written with school 1 outside any stamp run")
        { parent_table: table, child_table: child, column: column, via: via_table ? "#{via}:#{via_table}.cohort_id" : via, rows: rows.size,
          capped: rows.size == PREFLIGHT_SAMPLE, sample_ids: rows.first(LegacyOwnershipStamp::SAMPLE_IDS).map { |id, _| id.to_i },
          source: source }
      end
    end
  end

  def all_couplings
    @all_couplings ||= LegacyOwnershipStamp.couplings(connection)
  end

  def all_foreign_keys
    @all_foreign_keys ||= OwnershipValidatePlan.foreign_keys(connection)
  end

  def set_constraints(couplings, mode)
    return if couplings.empty?
    raise ArgumentError, mode unless %w[DEFERRED IMMEDIATE].include?(mode)

    connection.execute("SET CONSTRAINTS #{couplings.map { |c| quote_column(c.name) }.join(', ')} #{mode}")
  end

  # Owner edges without a composite key (read cursors, booking slots,
  # polymorphic parents) would not stop the UPDATE, so check them here: a row
  # that a stamped child still points at stays stamped. In a dry run, children
  # this run will reverse first do not count.
  def owner_references(table, ids)
    return {} if ids.empty?

    incoming_edges(table).each_with_object({}) do |(child, column, type_column, type, via), blocked|
      parent = edge_parent_sql(column, via)
      scope = "SELECT DISTINCT #{parent} FROM #{quote_table(child)} child WHERE #{parent} = ANY(#{int_array(ids)}) " \
        "AND child.school_id IS NOT NULL"
      scope += " AND child.#{quote_column(type_column)} = #{connection.quote(type)}" if type_column
      unless @apply
        scope += " AND NOT EXISTS (SELECT 1 FROM ownership_stamp_entries stamp_e WHERE stamp_e.run_id = #{connection.quote(@target)} " \
          "AND stamp_e.table_name = #{connection.quote(child)} AND stamp_e.row_id = child.id AND stamp_e.unstamped_at IS NULL)"
      end
      label = via ? "referenced_by:#{child}.#{column}(#{via}.cohort_id)" : "referenced_by:#{child}.#{column}"
      connection.select_values(scope).each { |id| blocked[id.to_i] ||= label }
    end
  end

  # The parent row an edge points at. A cohort-owned polymorphic target (a
  # school-less model with a cohort_id, e.g. ActivityEvent) resolves through
  # its cohort, the same way the stamp judged it.
  def edge_parent_sql(column, via)
    return "child.#{quote_column(column)}" unless via

    "(SELECT stamp_via.cohort_id FROM #{quote_table(via)} stamp_via WHERE stamp_via.id = child.#{quote_column(column)})"
  end

  # [child table, id column, type column, type, via table]. Direct owner
  # edges and polymorphic edges to school-owned types point at `table`
  # itself; cohort-owned polymorphic types point at cohorts through `via`.
  def incoming_edges(table)
    @incoming_edges ||= {}
    @incoming_edges[table] ||= begin
      @present_specs ||= LegacyOwnershipStamp.present_specs(connection)
      @polymorphic_tables ||= LegacyOwnershipStamp.polymorphic_tables(connection)
      @cohort_owned_types ||= LegacyOwnershipStamp.cohort_owned_types(connection)
      types = @polymorphic_tables.select { |_, owner| owner == table }.map { |type, _| [ type, nil ] }
      types += @cohort_owned_types if table == "cohorts"
      @present_specs.flat_map do |spec|
        direct = spec.owners.select { |column, parent| parent == table && connection.column_exists?(spec.table, column) }
          .map { |column, _| [ spec.table, column, nil, nil, nil ] }
        polymorphic = spec.polymorphic.flat_map do |id_column, type_column|
          types.map { |type, via| [ spec.table, id_column, type_column, type, via ] }
        end
        direct + polymorphic
      end
    end
  end

  def quote_column(column) = connection.quote_column_name(column)

  # Dry-run batches are rolled back, not committed, so their SET LOCAL
  # timeouts never outlive them inside a caller's transaction. Apply batches
  # commit.
  def with_batch_transaction(&block)
    result = nil
    ActiveRecord::Base.transaction(requires_new: true) do
      connection.execute("SET TRANSACTION READ ONLY") if !@apply && connection.open_transactions == 1
      connection.execute("SET LOCAL lock_timeout = '#{LegacyOwnershipStamp::LOCK_TIMEOUT}'")
      connection.execute("SET LOCAL statement_timeout = '#{LegacyOwnershipStamp::STATEMENT_TIMEOUT}'")
      result = block.call
      raise ActiveRecord::Rollback unless @apply
    end
    result
  end

  def update(table, keys, ids)
    sets = ([ "school_id" ] + keys).map { |column| "#{connection.quote_column_name(column)} = NULL" }
    count = connection.update(<<~SQL.squish)
      UPDATE #{quote_table(table)} SET #{sets.join(', ')}
      WHERE id = ANY(#{int_array(ids)}) AND school_id = #{CSG_ID}
    SQL
    raise ActiveRecord::StatementInvalid, "#{table}: expected #{ids.size} rows, updated #{count}" unless count == ids.size
  end

  def settle(table, ids)
    return if ids.empty?

    OwnershipStampEntry.live.where(run_id: @target, table_name: table, row_id: ids)
      .update_all(unstamped_at: Time.current, unstamped_by_run_id: @run_id)
  end

  def emit(payload) = @output.puts(JSON.generate(payload))

  def quote_table(table) = connection.quote_table_name(table)

  def int_array(ids) = "ARRAY[#{ids.map { |id| Integer(id) }.join(',')}]::bigint[]"

  def decode_array(value) = value.is_a?(Array) ? value : PG::TextDecoder::Array.new.decode(value.to_s)

  def constraint_name(error)
    error.cause.respond_to?(:result) && error.cause.result&.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
  end
end
