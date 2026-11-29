require "test_helper"

class SchoolMembershipTest < ActiveSupport::TestCase
  setup do
    CsgSchoolBootstrap.new(apply: true).run
    @csg = School.csg
    # Lookalike synthetic second school.
    @demo = School.create!(name: "Code School Demo", slug: "csg-demo", time_zone: "America/Chicago")
    @person = User.create!(clerk_id: "membership_person", email: "membership-person@example.com", role: :student)
  end

  test "one person holds different roles and states in two schools" do
    csg = @csg.school_memberships.create!(user: @person, role: "student", state: "active")
    demo = @demo.school_memberships.create!(user: @person, role: "admin")

    assert_equal "pending", demo.state, "new memberships start pending"
    assert_equal({ @csg.id => "student", @demo.id => "admin" }, @person.school_memberships.pluck(:school_id, :role).to_h)
    assert csg.student? && csg.active?
    assert demo.admin? && demo.pending?
    assert_equal [ @person ], @demo.members.to_a
  end

  test "a membership role never changes the person's legacy CSG role" do
    @csg.school_memberships.create!(user: @person, role: "admin", state: "active")
    @demo.school_memberships.create!(user: @person, role: "instructor", state: "active")

    assert @person.reload.student?
    assert_not @person.admin?
    assert_equal 0, User.connection.select_value("SELECT role FROM users WHERE id = #{@person.id}")
  end

  test "a person has at most one membership per school" do
    @csg.school_memberships.create!(user: @person, role: "student")
    duplicate = @csg.school_memberships.new(user: @person, role: "instructor")

    assert_not duplicate.valid?
    assert_includes duplicate.errors[:user_id], "has already been taken"
    assert_db_rejects(ActiveRecord::RecordNotUnique) { insert_membership(school_id: @csg.id, role: "instructor") }
  end

  test "roles and states are limited to the registry" do
    membership = SchoolMembership.new(school: @csg, user: @person, role: "owner", state: "deleted")

    assert_not membership.valid?
    assert_includes membership.errors[:role], "is not included in the list"
    assert_includes membership.errors[:state], "is not included in the list"
    assert_not SchoolMembership.new(user: @person, role: "student").valid?, "school is required"
    assert_not SchoolMembership.new(school: @csg, role: "student").valid?, "user is required"

    assert_db_rejects(ActiveRecord::CheckViolation) { insert_membership(role: "owner") }
    assert_db_rejects(ActiveRecord::CheckViolation) { insert_membership(state: "deleted") }
    assert_db_rejects(ActiveRecord::NotNullViolation) { insert_membership(role: nil) }
  end

  test "memberships need a real school and person" do
    missing = (User.maximum(:id) || 0) + 1_000
    assert_db_rejects(ActiveRecord::InvalidForeignKey) { insert_membership(school_id: 999_999) }
    assert_db_rejects(ActiveRecord::InvalidForeignKey) { insert_membership(user_id: missing) }
  end

  test "a membership keeps a pending invite from being hard deleted" do
    invite = User.create!(clerk_id: "pending_#{SecureRandom.uuid}", email: "membership-invite@example.com", role: :instructor)
    assert invite.safe_to_hard_delete?

    @csg.school_memberships.create!(user: invite, role: "instructor")

    assert_equal [ "school_memberships.user_id" ], invite.hard_delete_blockers
    assert_not invite.safe_to_hard_delete?
    assert_not invite.destroy
    assert User.exists?(invite.id)
  end

  test "committed role and state changes and destroy reset the member's cable connections" do
    membership = @demo.school_memberships.create!(user: @person, role: :student, state: :active)
    previous = ENV["ACTIVE_SCHOOL_SLUGS"]
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    calls = []
    original = CableConnectionReset.method(:call)
    CableConnectionReset.define_singleton_method(:call) { |user| calls << user.id }

    membership.update!(role: :admin)
    assert_equal [ @person.id ], calls

    SchoolMembership.transaction(requires_new: true) do
      membership.update!(state: :revoked)
      raise ActiveRecord::Rollback
    end
    membership.reload.touch
    assert_equal [ @person.id ], calls

    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,csg-demo"
    membership.update!(role: :instructor)
    assert_equal [ @person.id ] * 2, calls
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    SchoolMembership.transaction(requires_new: true) do
      membership.update!(state: :revoked)
      membership.update!(updated_at: 1.second.from_now)
      assert_equal [ @person.id ] * 2, calls
    end
    assert_equal [ @person.id ] * 3, calls
    membership.destroy!
    assert_equal [ @person.id ] * 4, calls
  ensure
    ENV["ACTIVE_SCHOOL_SLUGS"] = previous
    CableConnectionReset.define_singleton_method(:call, original) if original
  end

  private

  def insert_membership(attributes)
    now = Time.current
    SchoolMembership.insert!({ school_id: @demo.id, user_id: @person.id, role: "student", state: "active", created_at: now, updated_at: now }.merge(attributes))
  end

  def assert_db_rejects(error, &block)
    assert_raises(error) { SchoolMembership.transaction(requires_new: true, &block) }
  end
end
