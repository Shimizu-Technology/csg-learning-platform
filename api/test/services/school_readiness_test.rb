require "test_helper"

class SchoolReadinessTest < ActiveSupport::TestCase
  setup do
    @previous_env = ENV.to_h
    ENV.delete("ACTIVE_SCHOOL_SLUGS")

    @school = School.create!(
      slug: "readiness-test",
      name: "Readiness Test",
      short_name: "RT",
      time_zone: "America/Chicago",
      support_email: "support@example.test",
      accent_color: "#0f766e",
      site_url: "https://example.test"
    )
    @policy = SchoolCommunityPolicy.create!(
      school: @school,
      version: "2026-12-01",
      privacy_url: "https://example.test/privacy",
      terms_url: "https://example.test/terms",
      deletion_url: "https://example.test/delete"
    )
    @setting = SchoolSetting.create!(school_id: @school.id)
    @admin = User.create!(clerk_id: "readiness_admin", email: "readiness-admin@example.test", role: :student)
    @membership = @school.school_memberships.create!(user: @admin, role: :admin, state: :pending)
  end

  teardown do
    ENV.replace(@previous_env)
  end

  test "reports INACTIVE when school is not listed in ACTIVE_SCHOOL_SLUGS" do
    [ nil, "", "   ", "csg" ].each do |value|
      value.nil? ? ENV.delete("ACTIVE_SCHOOL_SLUGS") : ENV["ACTIVE_SCHOOL_SLUGS"] = value
      readiness = evaluate_readiness

      assert_equal(
        { status: "INACTIVE", detail: "Inactive (expected before activation)" },
        readiness.fetch(:activation),
        "ACTIVE_SCHOOL_SLUGS=#{value.inspect}"
      )
      refute_includes %w[PASS FAIL], readiness.dig(:activation, :status)
    end
  end

  test "reports ACTIVE when school is listed in ACTIVE_SCHOOL_SLUGS" do
    [ "readiness-test", "csg, readiness-test" ].each do |value|
      ENV["ACTIVE_SCHOOL_SLUGS"] = value
      readiness = evaluate_readiness

      assert_equal(
        { status: "ACTIVE", detail: "Active (listed in ACTIVE_SCHOOL_SLUGS)" },
        readiness.fetch(:activation),
        "ACTIVE_SCHOOL_SLUGS=#{value.inspect}"
      )
    end
  end

  test "reports FAIL for genuine activation misconfigurations" do
    [
      [ ",", "malformed" ],
      [ ", ,", "malformed" ],
      [ "CSG", "invalid slug(s): CSG" ],
      [ "csg readiness-test", "invalid slug(s): csg readiness-test" ],
      [ "csg,admin", "invalid slug(s): admin" ],
      [ "csg,csg", "duplicate slug(s): csg" ]
    ].each do |value, expected_detail|
      ENV["ACTIVE_SCHOOL_SLUGS"] = value
      readiness = evaluate_readiness

      assert_equal "FAIL", readiness.dig(:activation, :status), "ACTIVE_SCHOOL_SLUGS=#{value.inspect}"
      assert_includes readiness.dig(:activation, :detail), expected_detail
    end
  end

  test "reports FAIL when the school slug itself is invalid" do
    invalid_school = School.new(
      slug: "INVALID SLUG",
      name: "Invalid",
      short_name: "Inv",
      time_zone: "America/Chicago",
      support_email: "support@example.test",
      accent_color: "#0f766e"
    )
    readiness = SchoolReadiness.call(
      school: invalid_school,
      policy: @policy,
      memberships: [ @membership ],
      setting: @setting
    )

    assert_equal({ status: "FAIL", detail: "School slug is invalid." }, readiness.fetch(:activation))
  end

  private

  def evaluate_readiness
    SchoolReadiness.call(
      school: @school,
      policy: @policy,
      memberships: [ @membership ],
      setting: @setting
    )
  end
end
