require "test_helper"

# Schema-changing cases (partial schema, bypassed guard constraint) live in
# test/migrations/csg_school_bootstrap_schema_test.rb, which the pooler suite
# runs on a direct connection.
class CsgSchoolBootstrapTest < ActiveSupport::TestCase
  setup do
    @student = User.create!(clerk_id: "bootstrap_student", email: "bootstrap-student@example.com", role: :student)
    @instructor = User.create!(clerk_id: "bootstrap_instructor", email: "bootstrap-instructor@example.com", role: :instructor)
    @admin = User.create!(clerk_id: "bootstrap_admin", email: "bootstrap-admin@example.com", role: :admin)
  end

  test "a dry run on a clean database reports the plan and writes nothing" do
    result = CsgSchoolBootstrap.new.run

    assert_equal "would_create", result[:status]
    assert_not result[:applied]
    assert_nil result[:school]
    assert_equal 0, result[:schools_count]
    assert_equal 0, School.count
    assert_not result.key?(:school_memberships_count), "the report never reads memberships"
  end

  test "applying on a clean database creates only CSG as school 1 without touching the sequence" do
    users_before = user_snapshot
    sequence_before = next_generated_id

    result = CsgSchoolBootstrap.new(apply: true).run

    assert_equal "created", result[:status]
    assert_equal({ "id" => 1, "name" => "Code School of Guam", "slug" => "csg", "time_zone" => "Pacific/Guam" }, result[:school])
    assert_equal sequence_before, result[:next_generated_id]
    assert_equal sequence_before, next_generated_id, "the explicit ID 1 insert never draws from or moves the sequence"
    assert_operator result[:next_generated_id], :>=, 2
    assert_equal 1, result[:schools_count]
    assert_equal 0, SchoolMembership.count, "no people or roles are copied"
    assert_equal users_before, user_snapshot
  end

  test "a school created before the bootstrap gets a generated ID and CSG still claims 1" do
    early = School.create!(name: "Synthetic early", slug: "synthetic-early", time_zone: "America/Chicago")
    assert_operator early.id, :>=, 2
    sequence_before = next_generated_id

    assert_equal "created", CsgSchoolBootstrap.new(apply: true).run[:status]

    assert_equal [ 1, early.id ], School.order(:id).pluck(:id)
    assert_equal sequence_before, next_generated_id, "never rewound"
    assert_operator School.create!(name: "Synthetic later", slug: "synthetic-later", time_zone: "UTC").id, :>, early.id
  end

  test "reruns are no-ops and leave the existing CSG row untouched" do
    CsgSchoolBootstrap.new(apply: true).run
    before = School.csg.attributes

    assert_equal "already_present", CsgSchoolBootstrap.new(apply: true).run[:status]
    assert_equal "already_present", CsgSchoolBootstrap.new.run[:status]
    assert_equal before, School.csg.reload.attributes
    assert_equal 1, School.count
  end

  test "an already existing matching CSG row is accepted" do
    now = Time.current
    School.insert!({ id: 1, name: "Code School of Guam", slug: "csg", time_zone: "Pacific/Guam", created_at: now, updated_at: now })

    assert_equal "already_present", CsgSchoolBootstrap.new(apply: true).run[:status]
  end

  test "a CSG row whose name or time zone drifted is refused, not overwritten" do
    now = Time.current
    School.insert!({ id: 1, name: "CSG", slug: "csg", time_zone: "America/Chicago", created_at: now, updated_at: now })

    error = assert_raises(CsgSchoolBootstrap::Refused) { CsgSchoolBootstrap.new(apply: true).run }

    assert_equal "attribute_drift", error.reason
    assert_includes error.message, "America/Chicago"
    assert_equal [ "CSG", "America/Chicago" ], School.csg.values_at(:name, :time_zone)
  end

  test "SCHOOL_NAME does not change the CSG record" do
    previous = ENV["SCHOOL_NAME"]
    ENV["SCHOOL_NAME"] = "Actualize"

    assert_equal "Actualize", SchoolBrand.configure(ENV)[:name]
    assert_equal "Code School of Guam", School::CSG_NAME
    CsgSchoolBootstrap.new(apply: true).run
    assert_equal "Code School of Guam", School.csg.name
  ensure
    ENV["SCHOOL_NAME"] = previous
  end

  private

  def next_generated_id
    School.connection.select_value("SELECT CASE WHEN is_called THEN last_value + 1 ELSE last_value END FROM schools_id_seq")
  end

  def user_snapshot
    User.order(:id).pluck(:id, :role, :email, :clerk_id, :updated_at)
  end
end
