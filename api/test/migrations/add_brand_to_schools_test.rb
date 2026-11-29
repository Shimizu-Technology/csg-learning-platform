require "test_helper"
require Rails.root.join("db/migrate/20261129140000_add_brand_to_schools").to_s

class AddBrandToSchoolsTest < ActiveSupport::TestCase
  COLUMNS = %w[short_name logo_url accent_color support_email email_sender_name].freeze
  CONSTRAINTS = %w[schools_short_name_length schools_logo_url_format schools_accent_color_format
                   schools_support_email_format schools_email_sender_name_safe].freeze

  test "removes and re-adds the brand columns without touching school rows" do
    CsgSchoolBootstrap.new(apply: true).run
    before = School.csg.slice(:name, :slug, :time_zone)
    migration = AddBrandToSchools.new.tap { |m| m.verbose = false }

    migration.migrate(:down)
    reset_cache
    COLUMNS.each { |column| assert_not connection.column_exists?(:schools, column), column }
    CONSTRAINTS.each { |name| assert_not connection.check_constraint_exists?(:schools, name: name), name }

    migration.migrate(:up)
    reset_cache
    COLUMNS.each { |column| assert connection.column_exists?(:schools, column, :string, null: true), column }
    CONSTRAINTS.each { |name| assert connection.check_constraint_exists?(:schools, name: name), name }
    assert_equal before, School.csg.slice(:name, :slug, :time_zone)
    assert_equal [ nil ] * COLUMNS.size, School.csg.slice(*COLUMNS).values, "CSG's brand stays on the deployment settings"
  ensure
    reset_cache
  end

  private

  def connection
    ActiveRecord::Base.connection
  end

  def reset_cache
    ActiveRecord::Base.connection_handler.connection_pool_list.each { |pool| pool.connections.each(&:clear_cache!) }
    School.reset_column_information
  end
end
