require_relative "../support/model_coverage"

class HomeBaseTokenTest < ModelCoverageTestCase
  test "issue stores only a digest and authentication checks revocation role archive and pending invitation" do
    token, plaintext = HomeBaseToken.issue!(user: staff)
    assert plaintext.start_with?(HomeBaseToken::PREFIX)
    assert_not_equal plaintext, token.token_digest
    assert_equal token, HomeBaseToken.authenticate(plaintext)
    assert_nil HomeBaseToken.authenticate("invalid")
    staff.update_column(:role, :student)
    assert_nil HomeBaseToken.authenticate(plaintext)
    staff.update_column(:role, :admin)
    staff.update_column(:archived_at, Time.current)
    assert_nil HomeBaseToken.authenticate(plaintext)
    staff.update_columns(archived_at: nil, clerk_id: "pending_synthetic")
    assert_nil HomeBaseToken.authenticate(plaintext)
    staff.update_column(:clerk_id, "accepted_synthetic")
    token.revoke!
    assert_equal Time.current, token.reload.revoked_at
    assert_nil HomeBaseToken.authenticate(plaintext)
    assert_invalid HomeBaseToken.new(token_digest: "a" * 64), :user, student
    other, = HomeBaseToken.issue!(user: staff)
    assert_database_rejects other, { token_digest: token.token_digest }, ActiveRecord::RecordNotUnique, constraint: "index_home_base_tokens_on_token_digest"
  end

  test "under school activation issuance and authentication require an active admin membership in an activated school" do
    previous = ENV["ACTIVE_SCHOOL_SLUGS"]
    csg = School.csg || School.create!(id: School::CSG_ID, slug: School::CSG_SLUG, name: School::CSG_NAME, time_zone: School::CSG_TIME_ZONE)
    school_b = School.create!(name: "School B", slug: "token-school-b", time_zone: "UTC")
    dormant = School.create!(name: "Dormant", slug: "token-dormant", time_zone: "UTC")
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,token-school-b"

    # Global admin with no active admin membership cannot issue or authenticate under activation.
    assert_raises(ActiveRecord::RecordInvalid) { HomeBaseToken.issue!(user: staff) }

    # User with global student role but active admin membership in School B can issue and authenticate.
    membership = school_b.school_memberships.create!(user: student, role: :admin, state: :active)
    token, plaintext = HomeBaseToken.issue!(user: student)
    assert_equal token, HomeBaseToken.authenticate(plaintext)

    # Demoting, pausing, or revoking immediately invalidates authentication.
    membership.update!(role: :instructor)
    assert_nil HomeBaseToken.authenticate(plaintext)
    membership.update!(role: :admin, state: :paused)
    assert_nil HomeBaseToken.authenticate(plaintext)
    membership.update!(state: :revoked)
    assert_nil HomeBaseToken.authenticate(plaintext)

    # Admin membership in an inactive school does not authorize.
    dormant.school_memberships.create!(user: student, role: :admin, state: :active)
    assert_nil HomeBaseToken.authenticate(plaintext)

    # Active CSG admin membership restores authentication.
    csg.school_memberships.create!(user: student, role: :admin, state: :active)
    assert_equal token, HomeBaseToken.authenticate(plaintext)
  ensure
    ENV["ACTIVE_SCHOOL_SLUGS"] = previous
  end
end
