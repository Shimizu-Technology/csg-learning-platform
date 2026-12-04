require "test_helper"
require Rails.root.join("db/migrate/20261205010300_create_cohort_email_role_assignments").to_s

class CreateCohortEmailRoleAssignmentsTest < ActiveSupport::TestCase
  test "up and down apply transactional timeouts and restore the table" do
    migration = CreateCohortEmailRoleAssignments.new
    connection = ActiveRecord::Base.connection
    assert connection.table_exists?(:cohort_email_role_assignments)

    { down: false, up: true }.each do |direction, exists|
      connection.execute("SET LOCAL lock_timeout = '8s'")
      connection.execute("SET LOCAL statement_timeout = '1min'")
      migration.migrate(direction)

      assert_equal "2s", connection.select_value("SHOW lock_timeout")
      assert_equal "30s", connection.select_value("SHOW statement_timeout")
      assert_equal exists, connection.table_exists?(:cohort_email_role_assignments)
    end
  end

  test "the database refuses duplicate, reserved, blank and cross-school mappings" do
    first, second = %w[first second].map { |slug| School.create!(name: slug.capitalize, slug: slug, time_zone: "UTC") }
    cohort = cohort_for(first)
    foreign = cohort_for(second)
    staff = staff_for(first)
    other = staff_for(second)
    fields = { school_id: first.id, cohort_id: cohort.id, staff_user_id: staff.id, role_key: "lead_instructor" }
    CohortEmailRoleAssignment.insert!(fields)

    assert_rejected ActiveRecord::RecordNotUnique, fields
    [ "school", "   " ].each do |key|
      assert_rejected ActiveRecord::StatementInvalid, fields.merge(role_key: key)
    end
    assert_rejected ActiveRecord::InvalidForeignKey, fields.merge(cohort_id: foreign.id)
    assert_rejected ActiveRecord::InvalidForeignKey, fields.merge(role_key: "program_lead", staff_user_id: other.id)
  end

  test "cohort, user and membership deletes each cascade to their mappings" do
    school = School.create!(name: "Cascade school", slug: "cascade-school", time_zone: "UTC")

    %i[cohort membership user].each do |target|
      cohort = cohort_for(school)
      staff = staff_for(school)
      membership = staff.school_memberships.find_by!(school: school)
      assignment = CohortEmailRoleAssignment.create!(school: school, cohort: cohort, staff_user: staff, role_key: "mentor")
      # Delete membership through its own FK. For user deletion remove membership in the
      # same SQL statement so the membership and user cascades both remain valid.
      case target
      when :user
        ActiveRecord::Base.connection.execute(<<~SQL)
          WITH removed AS (DELETE FROM school_memberships WHERE id = #{membership.id})
          DELETE FROM users WHERE id = #{staff.id}
        SQL
      when :cohort
        cohort.destroy!
      when :membership
        membership.delete
      end
      refute CohortEmailRoleAssignment.exists?(assignment.id)
    end
  end

  private

  def assert_rejected(error, fields)
    assert_raises(error) do
      CohortEmailRoleAssignment.transaction(requires_new: true) { CohortEmailRoleAssignment.insert!(fields) }
    end
  end

  def cohort_for(school)
    curriculum = Curriculum.create!(school_id: school.id, name: "Cascade curriculum #{SecureRandom.hex(4)}")
    Cohort.create!(name: "Test cohort", curriculum: curriculum, school_id: school.id, start_date: Date.current)
  end

  def staff_for(school)
    key = SecureRandom.hex(6)
    user = User.create!(clerk_id: "staff-#{key}", email: "staff-#{key}@example.test", role: :instructor)
    SchoolMembership.create!(school: school, user: user, role: :instructor, state: :active)
    user
  end
end
