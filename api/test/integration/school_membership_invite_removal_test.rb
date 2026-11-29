require "test_helper"

# Wave 1 adds memberships without changing invite removal. A pending invite
# with no membership is still deleted; one with a membership now falls back to
# the existing archive path. The invite slice must later cancel at the
# membership level (docs/SCHOOLS.md).
class SchoolMembershipInviteRemovalTest < ActionDispatch::IntegrationTest
  setup do
    CsgSchoolBootstrap.new(apply: true).run
    @admin = User.create!(clerk_id: "clerk_membership_removal_admin", email: "membership-removal-admin@example.com", role: :admin)
  end

  test "a pending invite without a membership is deleted" do
    invite = pending_invite("membership-removal-plain@example.com")

    as_user(@admin) { delete "/api/v1/users/#{invite.id}", headers: auth_headers }

    assert_response :success
    assert_equal "deleted", response.parsed_body.fetch("action")
    assert_nil User.find_by(id: invite.id)
  end

  test "a pending invite with a membership is archived, not refused" do
    invite = pending_invite("membership-removal-member@example.com")
    membership = School.csg.school_memberships.create!(user: invite, role: "instructor")

    as_user(@admin) { delete "/api/v1/users/#{invite.id}", headers: auth_headers }

    assert_response :success
    assert_equal "archived", response.parsed_body.fetch("action")
    assert invite.reload.archived?
    assert SchoolMembership.exists?(membership.id), "the membership is kept with the archived person"
  end

  private

  def pending_invite(email)
    User.create!(clerk_id: "pending_#{SecureRandom.uuid}", email: email, role: :instructor)
  end

  def auth_headers
    { "Authorization" => "Bearer test-token" }
  end

  def as_user(user)
    payload = { "sub" => user.clerk_id, "email" => user.email }
    original_verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| payload }
    yield
  ensure
    ClerkAuth.define_singleton_method(:verify, original_verify)
  end
end
