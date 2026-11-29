require "test_helper"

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
    assert_equal 0, School.count
  end

  test "applying on a clean database creates only CSG as school 1 and moves generated IDs past it" do
    users_before = user_snapshot

    result = CsgSchoolBootstrap.new(apply: true).run

    assert_equal "created", result[:status]
    assert_equal({ "id" => 1, "name" => "Code School of Guam", "slug" => "csg", "time_zone" => "Pacific/Guam" }, result[:school])
    assert_operator result[:next_generated_id], :>=, 2
    assert_equal [ 1 ], School.pluck(:id)
    assert_equal 0, SchoolMembership.count, "no people or roles are copied"
    assert_equal users_before, user_snapshot
    assert_operator School.create!(name: "Synthetic", slug: "synthetic", time_zone: "UTC").id, :>, 1
  end

  test "reruns are no-ops and leave the existing CSG row untouched" do
    CsgSchoolBootstrap.new(apply: true).run
    before = School.csg.attributes

    assert_equal "already_present", CsgSchoolBootstrap.new(apply: true).run[:status]
    assert_equal "already_present", CsgSchoolBootstrap.new.run[:status]
    assert_equal before, School.csg.reload.attributes
    assert_equal 1, School.count
  end

  test "an already existing matching CSG row is accepted and the sequence still advances" do
    now = Time.current
    School.insert!({ id: 1, name: "Code School of Guam", slug: "csg", time_zone: "Pacific/Guam", created_at: now, updated_at: now })

    result = CsgSchoolBootstrap.new(apply: true).run

    assert_equal "already_present", result[:status]
    assert_operator result[:next_generated_id], :>=, 2
  end

  test "a CSG row whose name or time zone drifted is refused, not overwritten" do
    now = Time.current
    School.insert!({ id: 1, name: "CSG", slug: "csg", time_zone: "America/Chicago", created_at: now, updated_at: now })

    error = assert_raises(CsgSchoolBootstrap::Refused) { CsgSchoolBootstrap.new(apply: true).run }

    assert_equal "attribute_drift", error.reason
    assert_includes error.message, "America/Chicago"
    assert_equal [ "CSG", "America/Chicago" ], School.csg.values_at(:name, :time_zone)
  end

  test "another school holding ID 1 or the csg slug is refused when the guard constraint is bypassed" do
    without_csg_constraint do
      now = Time.current
      School.insert!({ id: 1, name: "Lookalike", slug: "csg-lookalike", time_zone: "Pacific/Guam", created_at: now, updated_at: now })
      error = assert_raises(CsgSchoolBootstrap::Refused) { without_schema_check.new(apply: true).run }
      assert_equal "id_taken", error.reason

      School.where(id: 1).delete_all
      School.insert!({ id: 9, name: "Lookalike", slug: "csg", time_zone: "Pacific/Guam", created_at: now, updated_at: now })
      error = assert_raises(CsgSchoolBootstrap::Refused) { without_schema_check.new(apply: true).run }
      assert_equal "slug_taken", error.reason
      assert_equal [ 9 ], School.pluck(:id)
    end
  end

  test "it refuses to run before the reviewed migration and guard constraint exist" do
    without_csg_constraint do
      error = assert_raises(CsgSchoolBootstrap::Refused) { CsgSchoolBootstrap.new(apply: true).run }
      assert_equal "schema_not_ready", error.reason
      assert_equal 0, School.count
    end
  end

  private

  def user_snapshot
    User.order(:id).pluck(:id, :role, :email, :clerk_id, :updated_at)
  end

  # Reaches the defensive collision checks that the constraint normally makes unreachable.
  def without_schema_check
    Class.new(CsgSchoolBootstrap) { define_method(:check_schema!) { } }
  end

  # DDL is transactional in PostgreSQL, so the test transaction restores it.
  def without_csg_constraint
    School.connection.remove_check_constraint(:schools, name: CsgSchoolBootstrap::REQUIRED_CONSTRAINT)
    School.reset_column_information
    yield
  end
end
