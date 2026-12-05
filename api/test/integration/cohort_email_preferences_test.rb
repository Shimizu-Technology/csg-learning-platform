require "test_helper"
require "minitest/mock"

class CohortEmailPreferencesTest < ActionDispatch::IntegrationTest
  PATH = "/api/v1/cohort_email_preference"

  setup do
    @original_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    CsgSchoolBootstrap.new(apply: true).run
    @north = School.create!(name: "North School", slug: "north-school", time_zone: "UTC")
    @west = School.create!(name: "West School", slug: "west-school", time_zone: "UTC")
    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@north.slug},#{@west.slug}"
    [ @north, @west ].each { |school| SchoolSetting.create!(school_id: school.id, features: { "cohort_emails" => true }) }
    @learner = User.create!(email: "learner-preference@example.test", clerk_id: "learner-preference",
      role: :student, learner_nudges_enabled: false)
    @north_membership = @north.school_memberships.create!(user: @learner, role: :student, state: :active)
    @west_membership = @west.school_memberships.create!(user: @learner, role: :instructor, state: :active)
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @original_slugs
  end

  test "learner inherits the account setting and staff defaults on in another school" do
    as_learner(@north) { |headers| get PATH, headers: }
    assert_response :ok
    assert_equal "private, no-store", response.headers["Cache-Control"]
    assert_preference nil, false, true, @north

    as_learner(@west) { |headers| get PATH, headers: }
    assert_response :ok
    assert_preference nil, true, false, @west

    as_learner(@north) { |headers| patch PATH, headers:, params: { optional_cohort_email_enabled: true }, as: :json }
    assert_response :ok
    OpenapiContract.validate_request!(request)
    assert_preference true, true, false, @north

    as_learner(@west) { |headers| patch PATH, headers:, params: { optional_cohort_email_enabled: false }, as: :json }
    assert_response :ok
    assert_preference false, false, false, @west

    as_learner(@north) { |headers| get PATH, headers: }
    assert_preference true, true, false, @north
    assert_equal true, @north_membership.reload.optional_cohort_email_enabled
    assert_equal false, @west_membership.reload.optional_cohort_email_enabled
    assert_equal false, @learner.reload.learner_nudges_enabled
  end

  test "changing the global reminder only changes the effective value of an inheriting learner" do
    @west_membership.update!(role: :student, optional_cohort_email_enabled: false)
    as_learner(@north) do |headers|
      patch "/api/v1/nudge_preferences", headers:, params: { learner_nudges_enabled: true }, as: :json
      assert_response :ok
      get PATH, headers: headers
      assert_preference nil, true, true, @north
    end
    as_learner(@west) { |headers| get PATH, headers: }
    assert_preference false, false, false, @west
  end

  test "only an explicit boolean in the body can write a preference" do
    as_learner(@north) do |headers|
      [ nil, "true", "false", 0, 1, [], { enabled: true } ].each do |invalid|
        patch PATH, headers:, params: { optional_cohort_email_enabled: invalid }, as: :json
        assert_response :unprocessable_entity
      end
      patch "#{PATH}?optional_cohort_email_enabled=true", headers:, params: {}, as: :json
      assert_response :unprocessable_entity
    end
    assert_nil @north_membership.reload.optional_cohort_email_enabled
  end

  test "both actions require sign-in and an explicitly resolved active non-observer membership" do
    get PATH
    assert_response :unauthorized
    patch PATH, params: { optional_cohort_email_enabled: false }, as: :json
    assert_response :unauthorized

    as_learner(nil) do |headers|
      get PATH, headers: headers
      assert_response :forbidden
      assert_equal "school_selection_required", response.parsed_body["code"]
    end

    [ :pending, :paused, :revoked ].each do |state|
      @west_membership.update!(state:)
      assert_denied @west
    end
    @west_membership.update!(role: :observer, state: :active)
    ObserverAcknowledgement.create!(school: @west, user: @learner, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)
    assert_denied @west, code: "observer_read_only"
    @west_membership.destroy!
    assert_denied @west
    assert_nil @north_membership.reload.optional_cohort_email_enabled
  end

  test "both actions refuse an inactive school or disabled feature" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @north.slug
    assert_denied @west
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    assert_denied @north
    ENV["ACTIVE_SCHOOL_SLUGS"] = @north.slug
    SchoolSetting.find_by!(school_id: @north.id).update!(features: {})
    assert_denied @north, code: "cohort_email_unavailable"
    assert_nil @north_membership.reload.optional_cohort_email_enabled
  end

  private

  def as_learner(school)
    ClerkAuth.stub(:verify, { "sub" => @learner.clerk_id, "email" => @learner.email }) do
      headers = { "Authorization" => "Bearer test_token" }
      headers["X-School-Slug"] = school.slug if school
      yield headers
    end
  end

  def assert_preference(explicit, effective, inherited, school)
    assert_equal({
      "optional_cohort_email_enabled" => explicit, "effective_enabled" => effective,
      "inherited_from_account" => inherited, "school_name" => school.name
    }, response.parsed_body)
  end

  def assert_denied(school, code: nil)
    as_learner(school) do |headers|
      get PATH, headers: headers
      assert_response :forbidden
      assert_equal code, response.parsed_body["code"] if code
      patch PATH, headers:, params: { optional_cohort_email_enabled: false }, as: :json
      assert_response :forbidden
      assert_equal code, response.parsed_body["code"] if code
    end
  end
end
