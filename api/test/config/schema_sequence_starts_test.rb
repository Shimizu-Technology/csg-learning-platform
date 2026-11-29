require "test_helper"

# CI and fresh databases load db/schema.rb, which cannot record a sequence
# start on its own. These fail if schema load lets a generated school take ID 1.
class SchemaSequenceStartsTest < ActiveSupport::TestCase
  test "the loaded schema reserves school ID 1" do
    start = ActiveRecord::Base.connection.select_value(SchemaSequenceStarts::SCHOOLS_SEQUENCE)

    assert_equal 2, start
    assert_operator School.create!(name: "Synthetic", slug: "synthetic", time_zone: "UTC").id, :>=, 2
  end

  test "schema dumps keep the reservation" do
    stream = StringIO.new
    ActiveRecord::SchemaDumper.dump(ActiveRecord::Base.connection_pool, stream)

    assert_includes stream.string, %(execute "ALTER SEQUENCE schools_id_seq START WITH 2 RESTART WITH 2")
    assert_includes Rails.root.join("db/schema.rb").read, %(execute "ALTER SEQUENCE schools_id_seq START WITH 2 RESTART WITH 2")
  end
end
