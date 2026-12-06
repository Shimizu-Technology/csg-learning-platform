require "test_helper"

class StudyHelperTestCohortsApiTest < ActionDispatch::IntegrationTest
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID].freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @csg = School.csg
    @school_b = School.create!(slug: "sh-test-cohorts-b", name: "Study Helper School B", time_zone: "America/Chicago")

    @owner = User.create!(clerk_id: "shtc_owner", email: "shtc-owner@example.test", role: :admin)
    @csg_admin = User.create!(clerk_id: "shtc_admin", email: "shtc-admin@example.test", role: :admin)
    @instructor = User.create!(clerk_id: "shtc_inst", email: "shtc-inst@example.test", role: :instructor)
    @observer = User.create!(clerk_id: "shtc_observer", email: "shtc-observer@example.test", role: :student)
    @student = User.create!(clerk_id: "shtc_student", email: "shtc-student@example.test", role: :student)

    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@csg.slug},#{@school_b.slug}"
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s

    @csg.school_memberships.create!(user: @owner, role: :admin, state: :active)
    @school_b.school_memberships.create!(user: @owner, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @csg_admin, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @instructor, role: :instructor, state: :active)
    @csg.school_memberships.create!(user: @observer, role: :observer, state: :active)
    ObserverAcknowledgement.create!(school: @csg, user: @observer, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)
    @csg.school_memberships.create!(user: @student, role: :student, state: :active)

    curriculum = Curriculum.create!(name: "Study Helper Test Cohort Curriculum", school_id: @csg.id)
    @cohort = Cohort.create!(name: "Study Helper Test Cohort", curriculum: curriculum, school_id: @csg.id, start_date: Date.current, status: :active)
    CohortInstructorAssignment.create!(user: @instructor, cohort: @cohort, school_id: @csg.id)
    Enrollment.create!(user: @student, cohort: @cohort, school_id: @csg.id, curriculum_id: curriculum.id)

    curriculum_b = Curriculum.create!(name: "School B Curriculum", school_id: @school_b.id)
    @cohort_b = Cohort.create!(name: "School B Cohort", curriculum: curriculum_b, school_id: @school_b.id, start_date: Date.current, status: :active)
  end

  teardown do
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "only the platform owner can read or set a test cohort" do
    [ @csg_admin, @instructor, @observer, @student ].each do |user|
      as_user(user, school: @csg) do
        get "/api/v1/study_helper/test_cohorts", headers: @headers
        assert_response :forbidden, "#{user.email} should not list test cohorts"

        put "/api/v1/study_helper/test_cohorts/#{@cohort.id}", headers: @headers,
          params: { enabled: true, daily_limit_override: 6 }, as: :json
        assert_response :forbidden, "#{user.email} should not set a test cohort"
      end
    end

    assert_equal 0, StudyHelperTestCohort.count
    assert_equal 0, AiAuditEvent.where(event_type: "test_cohort_set").count
  end

  test "the owner sets, changes and clears a test cohort's override, audited once per real change" do
    assert_difference [ "StudyHelperTestCohort.count", "AiAuditEvent.count" ], 1 do
      as_user(@owner, school: @csg) do
        put "/api/v1/study_helper/test_cohorts/#{@cohort.id}", headers: @headers,
          params: { enabled: true, daily_limit_override: 6 }, as: :json
        assert_response :success
        body = response.parsed_body.fetch("test_cohort")
        assert_equal true, body["enabled"]
        assert_equal 6, body["daily_limit_override"]
        assert_equal 6, body["daily_limit"]
      end
    end
    assert_equal 6, StudyHelper::Limits.daily_limit_for(@cohort)

    audit = AiAuditEvent.order(:id).last
    assert_equal "test_cohort_set", audit.event_type
    assert_equal "study_helper", audit.feature_key
    assert_equal @owner.id, audit.actor_user_id
    assert_equal @cohort.id, audit.cohort_id
    assert_nil audit.subject_user_id
    assert_equal(
      { "enabled" => true, "previous_enabled" => false, "daily_limit_override" => 6, "previous_daily_limit_override" => nil },
      audit.payload_meta
    )

    # The same setting again changes nothing and writes no audit.
    assert_no_difference "AiAuditEvent.count" do
      as_user(@owner, school: @csg) do
        put "/api/v1/study_helper/test_cohorts/#{@cohort.id}", headers: @headers,
          params: { enabled: true, daily_limit_override: 6 }, as: :json
        assert_response :success
      end
    end

    # Removing the override keeps the test cohort at the default limit.
    as_user(@owner, school: @csg) do
      put "/api/v1/study_helper/test_cohorts/#{@cohort.id}", headers: @headers,
        params: { enabled: true, daily_limit_override: nil }, as: :json
      assert_response :success
      assert_equal 30, response.parsed_body.dig("test_cohort", "daily_limit")
    end
    assert_equal(
      { "enabled" => true, "previous_enabled" => true, "daily_limit_override" => nil, "previous_daily_limit_override" => 6 },
      AiAuditEvent.order(:id).last.payload_meta
    )

    as_user(@owner, school: @csg) do
      get "/api/v1/study_helper/test_cohorts", headers: @headers
      assert_response :success
      assert_equal [ @cohort.id ], response.parsed_body["test_cohorts"].map { |row| row["cohort_id"] }
    end

    # Turning it off deletes the row.
    assert_difference "StudyHelperTestCohort.count", -1 do
      as_user(@owner, school: @csg) do
        put "/api/v1/study_helper/test_cohorts/#{@cohort.id}", headers: @headers,
          params: { enabled: false }, as: :json
        assert_response :success
        assert_equal false, response.parsed_body.dig("test_cohort", "enabled")
      end
    end
    assert_equal(
      { "enabled" => false, "previous_enabled" => true, "daily_limit_override" => nil, "previous_daily_limit_override" => nil },
      AiAuditEvent.order(:id).last.payload_meta
    )

    # Turning off a cohort that isn't a test cohort is a no-op.
    assert_no_difference "AiAuditEvent.count" do
      as_user(@owner, school: @csg) do
        put "/api/v1/study_helper/test_cohorts/#{@cohort.id}", headers: @headers,
          params: { enabled: false }, as: :json
        assert_response :success
      end
    end
  end

  test "an override is refused on a cohort that isn't a test cohort and outside 1 to 30" do
    as_user(@owner, school: @csg) do
      put "/api/v1/study_helper/test_cohorts/#{@cohort.id}", headers: @headers,
        params: { enabled: false, daily_limit_override: 6 }, as: :json
      assert_response :unprocessable_entity
      assert_equal "not_test_cohort", response.parsed_body["code"]

      [ 0, 31, -1, "six", 6.5 ].each do |value|
        put "/api/v1/study_helper/test_cohorts/#{@cohort.id}", headers: @headers,
          params: { enabled: true, daily_limit_override: value }, as: :json
        assert_response :unprocessable_entity, "#{value.inspect} should be refused"
      end

      put "/api/v1/study_helper/test_cohorts/#{@cohort.id}", headers: @headers,
        params: { daily_limit_override: 6 }, as: :json
      assert_response :unprocessable_entity
    end

    assert_equal 0, StudyHelperTestCohort.count
    assert_equal 0, AiAuditEvent.where(event_type: "test_cohort_set").count
    assert_equal 30, StudyHelper::Limits.daily_limit_for(@cohort)
  end

  test "another school's cohort is not found and school B lists none of CSG's" do
    StudyHelperTestCohort.create!(school: @csg, cohort: @cohort, daily_limit_override: 6)

    as_user(@owner, school: @csg) do
      put "/api/v1/study_helper/test_cohorts/#{@cohort_b.id}", headers: @headers,
        params: { enabled: true, daily_limit_override: 6 }, as: :json
      assert_response :not_found
    end
    as_user(@owner, school: @school_b) do
      get "/api/v1/study_helper/test_cohorts", headers: @headers
      assert_response :success
      assert_empty response.parsed_body["test_cohorts"]

      put "/api/v1/study_helper/test_cohorts/#{@cohort.id}", headers: @headers,
        params: { enabled: false }, as: :json
      assert_response :not_found
    end
    assert StudyHelperTestCohort.exists?(cohort_id: @cohort.id)
  end

  test "deleting the cohort deletes its test-cohort row and deleting the setter keeps it" do
    setter = User.create!(clerk_id: "shtc_setter", email: "shtc-setter@example.test", role: :admin)
    row = StudyHelperTestCohort.create!(school: @csg, cohort: @cohort, daily_limit_override: 6, set_by_user: setter)

    setter.destroy!
    assert_nil row.reload.set_by_user_id

    cohort = Cohort.create!(name: "Disposable", curriculum: @cohort.curriculum, school_id: @csg.id, start_date: Date.current)
    disposable = StudyHelperTestCohort.create!(school: @csg, cohort: cohort)
    cohort.destroy!
    refute StudyHelperTestCohort.exists?(disposable.id)
  end

  private

  def as_user(user, school:, &block)
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| { "sub" => user.clerk_id, "email" => user.email, "iss" => "https://test.clerk.invalid" } }
    @headers = { "Authorization" => "Bearer test_token", "X-School-Slug" => school.slug }
    block.call
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
