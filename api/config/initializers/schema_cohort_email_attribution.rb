# The Rails schema dumper omits the target columns of PostgreSQL's
# ON DELETE SET NULL (column), so preserve this constraint's definition.
module SchemaCohortEmailAttribution
  CONSTRAINT = "fk_cohort_email_template_versions_created_by_membership".freeze

  private

  def foreign_keys(table, stream)
    return super unless table == "cohort_email_template_versions"

    constraints = StringIO.new
    super(table, constraints)
    constraints.string.each_line do |line|
      if line.include?("name: #{CONSTRAINT.inspect}")
        definition = @connection.select_value(<<~SQL)
          SELECT pg_get_constraintdef(oid) FROM pg_constraint
          WHERE conrelid = 'cohort_email_template_versions'::regclass AND conname = '#{CONSTRAINT}'
        SQL
        sql = "ALTER TABLE #{@connection.quote_table_name(relation_name(table))} ADD CONSTRAINT #{CONSTRAINT} #{definition}"
        stream.puts "  execute #{sql.inspect}"
      else
        stream.write(line)
      end
    end
  end
end

ActiveSupport.on_load(:active_record_postgresqladapter) do
  ActiveRecord::ConnectionAdapters::PostgreSQL::SchemaDumper.prepend(SchemaCohortEmailAttribution)
end
