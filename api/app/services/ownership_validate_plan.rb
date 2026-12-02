# The ordered VALIDATE CONSTRAINT plan for the NOT VALID constraints Wave 2
# added, with a read-only pre-check query per constraint. Each pre-check
# counts exactly the rows VALIDATE would reject: a CHECK whose expression is
# false, or a MATCH SIMPLE foreign key whose columns are all non-NULL and
# have no parent row. Run the pre-checks; VALIDATE only constraints at 0.
class OwnershipValidatePlan
  STATEMENT_TIMEOUT = "30s".freeze

  def self.foreign_keys(connection, table = nil)
    filter = table ? "AND con.conrelid = to_regclass(#{connection.quote(table)})" : ""
    connection.select_all(<<~SQL.squish).map { |row| decode(row) }
      SELECT con.conname AS name, con.conrelid::regclass::text AS table_name, con.confrelid::regclass::text AS parent,
        con.convalidated AS validated, con.confmatchtype AS match_type,
        ARRAY(SELECT att.attname::text FROM unnest(con.conkey) WITH ORDINALITY AS k(attnum, position)
          JOIN pg_attribute att ON att.attrelid = con.conrelid AND att.attnum = k.attnum ORDER BY k.position) AS columns,
        ARRAY(SELECT att.attname::text FROM unnest(con.confkey) WITH ORDINALITY AS k(attnum, position)
          JOIN pg_attribute att ON att.attrelid = con.confrelid AND att.attnum = k.attnum ORDER BY k.position) AS parent_columns
      FROM pg_constraint con
      WHERE con.contype = 'f' AND con.connamespace = 'public'::regnamespace #{filter}
      ORDER BY con.conname
    SQL
  end

  def self.checks(connection, table = nil)
    filter = table ? "AND con.conrelid = to_regclass(#{connection.quote(table)})" : ""
    connection.select_all(<<~SQL.squish).map { |row| row.symbolize_keys.merge(kind: "check") }
      SELECT con.conname AS name, con.conrelid::regclass::text AS table_name, con.convalidated AS validated,
        pg_get_expr(con.conbin, con.conrelid) AS expression
      FROM pg_constraint con
      WHERE con.contype = 'c' AND con.connamespace = 'public'::regnamespace #{filter}
      ORDER BY con.conname
    SQL
  end

  def self.decode(row)
    decoder = PG::TextDecoder::Array.new
    row.symbolize_keys.merge(kind: "foreign_key").tap do |fk|
      %i[columns parent_columns].each { |key| fk[key] = decoder.decode(fk[key]) unless fk[key].is_a?(Array) }
      fk[:validated] = ActiveModel::Type::Boolean.new.cast(fk[:validated])
    end
  end

  def initialize(connection: ActiveRecord::Base.connection)
    @connection = connection
  end

  # NOT VALID constraints, parents before children (the stamp order), then
  # any other table alphabetically. Within a table, CHECKs come first: they
  # take no lock on another table.
  def constraints
    order = LegacyOwnershipStamp::TABLES.each_with_index.to_h { |spec, index| [ spec.table, index ] }
    pending = (self.class.checks(@connection) + self.class.foreign_keys(@connection)).reject { |c| truthy?(c[:validated]) }
    pending.sort_by { |c| [ order.fetch(c[:table_name], order.size), c[:table_name], c[:kind] == "check" ? 0 : 1, c[:name] ] }
  end

  def plan
    constraints.map do |constraint|
      {
        table: constraint[:table_name],
        constraint: constraint[:name],
        kind: constraint[:kind],
        precheck: precheck_sql(constraint),
        validate: "ALTER TABLE #{@connection.quote_table_name(constraint[:table_name])} " \
          "VALIDATE CONSTRAINT #{@connection.quote_column_name(constraint[:name])};"
      }
    end
  end

  # {table => {constraint => violating rows}} for constraints with violations.
  def blocker_counts
    plan.each_with_object({}) do |step, counts|
      count = read_only { @connection.select_value(step[:precheck]).to_i }
      (counts[step[:table]] ||= {})[step[:constraint]] = count if count.positive?
    end
  end

  def precheck_sql(constraint)
    table = @connection.quote_table_name(constraint[:table_name])
    if constraint[:kind] == "check"
      return "SELECT count(*) FROM #{table} WHERE NOT (#{constraint[:expression]})"
    end

    pairs = constraint[:columns].zip(constraint[:parent_columns])
    present = pairs.map { |child, _| "child.#{@connection.quote_column_name(child)} IS NOT NULL" }
    # MATCH FULL rejects partly-NULL keys too; Wave 2 uses MATCH SIMPLE only.
    if constraint[:match_type] == "f"
      present = [ "(#{present.join(' OR ')})" ]
    end
    match = pairs.map do |child, parent|
      "parent.#{@connection.quote_column_name(parent)} = child.#{@connection.quote_column_name(child)}"
    end
    "SELECT count(*) FROM #{table} child WHERE #{present.join(' AND ')} AND NOT EXISTS " \
      "(SELECT 1 FROM #{@connection.quote_table_name(constraint[:parent])} parent WHERE #{match.join(' AND ')})"
  end

  def to_text(counts: nil)
    plan.map do |step|
      count = counts&.dig(step[:table], step[:constraint])
      status = counts ? " -- violations: #{count || 0}" : ""
      "-- #{step[:table]} #{step[:kind]}#{status}\n-- precheck: #{step[:precheck]};\n#{step[:validate]}"
    end.join("\n\n")
  end

  private

  def truthy?(value) = ActiveModel::Type::Boolean.new.cast(value)

  # Rolled back, not committed: inside a caller's transaction that undoes the
  # SET LOCAL timeout instead of leaving it on the caller's later statements.
  def read_only(&block)
    result = nil
    ActiveRecord::Base.transaction(requires_new: true) do
      @connection.execute("SET TRANSACTION READ ONLY") if @connection.open_transactions == 1
      @connection.execute("SET LOCAL statement_timeout = '#{STATEMENT_TIMEOUT}'")
      result = block.call
      raise ActiveRecord::Rollback
    end
    result
  end
end
