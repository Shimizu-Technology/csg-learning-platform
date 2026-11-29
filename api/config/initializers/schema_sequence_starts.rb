# db/schema.rb does not record a sequence's START value. School ID 1 is
# reserved for CSG (assigned explicitly), so the schools sequence starts at 2.
# Write that into every schema dump so `db:schema:load` (test, CI and fresh
# databases) reproduces it instead of letting a generated school take ID 1.
module SchemaSequenceStarts
  SCHOOLS_SEQUENCE = <<~SQL.freeze
    SELECT start_value FROM pg_sequences
    WHERE schemaname = ANY (current_schemas(false)) AND sequencename = 'schools_id_seq'
  SQL

  private

  def tables(stream)
    super
    start = @connection.select_value(SCHOOLS_SEQUENCE)
    return if start.nil? || start.to_i == 1

    stream.puts
    stream.puts "  # Schools ID 1 is reserved for CSG and assigned explicitly (schools_csg_is_id_1)."
    stream.puts "  execute \"ALTER SEQUENCE schools_id_seq START WITH #{start.to_i} RESTART WITH #{start.to_i}\""
  end
end

ActiveSupport.on_load(:active_record_postgresqladapter) do
  ActiveRecord::ConnectionAdapters::PostgreSQL::SchemaDumper.prepend(SchemaSequenceStarts)
end
