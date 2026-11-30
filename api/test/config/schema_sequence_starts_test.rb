require "test_helper"

# CI and fresh databases load db/schema.rb, which cannot record a sequence
# start on its own. Schools and school settings both reserve ID 1.
class SchemaSequenceStartsTest < ActiveSupport::TestCase
  test "the loaded schema reserves school ID 1" do
    assert_operator School.create!(name: "Synthetic", slug: "synthetic", time_zone: "UTC").id, :>=, 2
  end

  test "schema dumps keep the reservation" do
    stream = StringIO.new
    ActiveRecord::SchemaDumper.dump(ActiveRecord::Base.connection_pool, stream)

    %w[schools_id_seq school_settings_id_seq].each do |sequence|
      statement = %(execute "ALTER SEQUENCE #{sequence} START WITH 2 RESTART WITH 2")
      assert_includes stream.string, statement
      assert_includes Rails.root.join("db/schema.rb").read, statement
    end
  end
end
