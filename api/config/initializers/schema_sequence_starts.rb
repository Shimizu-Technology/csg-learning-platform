# db/schema.rb does not record a sequence's START value. The school and
# school settings tables reserve ID 1 for CSG and assign it explicitly.
module SchemaSequenceStarts
  private

  def tables(stream)
    super
    %w[school_settings_id_seq schools_id_seq].each do |sequence|
      start = @connection.select_value(<<~SQL)
        SELECT start_value FROM pg_sequences
        WHERE schemaname = ANY (current_schemas(false)) AND sequencename = '#{sequence}'
      SQL
      next if start.nil? || start.to_i == 1

      stream.puts
      stream.puts "  # ID 1 is reserved for CSG and assigned explicitly."
      stream.puts "  execute \"ALTER SEQUENCE #{sequence} START WITH #{start.to_i} RESTART WITH #{start.to_i}\""
    end
  end
end

ActiveSupport.on_load(:active_record_postgresqladapter) do
  ActiveRecord::ConnectionAdapters::PostgreSQL::SchemaDumper.prepend(SchemaSequenceStarts)
end
