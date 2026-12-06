require "test_helper"

class AiGradingLearnerNoticeTest < ActionDispatch::IntegrationTest
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS CSG_PUBLIC_HOSTS NEUTRAL_HOSTS].freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @csg = School.csg
    @actualize = School.create!(slug: "actualize-ai-notice", name: "Actualize AI Notice", time_zone: "America/Chicago")

    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@csg.slug},#{@actualize.slug}"
    ENV.delete("CSG_PUBLIC_HOSTS")
    ENV.delete("NEUTRAL_HOSTS")

    @csg_curriculum = Curriculum.create!(name: "CSG Notice Curriculum", school_id: @csg.id)
    @csg_module = CurriculumModule.create!(
      curriculum: @csg_curriculum,
      school_id: @csg.id,
      name: "Week 1",
      position: 0,
      day_offset: 0,
      schedule_days: "daily"
    )
    @csg_lesson = Lesson.create!(
      curriculum_module: @csg_module,
      school_id: @csg.id,
      curriculum_id: @csg_curriculum.id,
      title: "Functions exercise",
      lesson_type: :exercise,
      position: 0,
      release_day: 0,
      published: true,
      requires_submission: true
    )
    @csg_lesson.content_blocks.create!(
      school_id: @csg.id,
      curriculum_id: @csg_curriculum.id,
      block_type: :exercise,
      position: 0,
      title: "Build a function",
      body: "Write a Ruby method.",
      submission_type: :text_submission
    )

    @csg_opted_in_cohort = Cohort.create!(
      name: "CSG Opted-In Cohort",
      curriculum: @csg_curriculum,
      school_id: @csg.id,
      start_date: Date.current - 1,
      status: :active
    )
    @csg_non_opted_cohort = Cohort.create!(
      name: "CSG Standard Cohort",
      curriculum: @csg_curriculum,
      school_id: @csg.id,
      start_date: Date.current - 1,
      status: :active
    )

    @csg_opted_student = User.create!(clerk_id: "ai_notice_csg_opted", email: "ai-notice-opted@example.test", role: :student)
    @csg_plain_student = User.create!(clerk_id: "ai_notice_csg_plain", email: "ai-notice-plain@example.test", role: :student)
    @csg.school_memberships.create!(user: @csg_opted_student, role: :student, state: :active)
    @csg.school_memberships.create!(user: @csg_plain_student, role: :student, state: :active)

    opted_enrollment = Enrollment.create!(
      user: @csg_opted_student,
      cohort: @csg_opted_in_cohort,
      school_id: @csg.id,
      curriculum_id: @csg_curriculum.id,
      status: :active
    )
    plain_enrollment = Enrollment.create!(
      user: @csg_plain_student,
      cohort: @csg_non_opted_cohort,
      school_id: @csg.id,
      curriculum_id: @csg_curriculum.id,
      status: :active
    )
    ModuleAssignment.create!(enrollment: opted_enrollment, curriculum_module: @csg_module, school_id: @csg.id, curriculum_id: @csg_curriculum.id, unlocked: true)
    ModuleAssignment.create!(enrollment: plain_enrollment, curriculum_module: @csg_module, school_id: @csg.id, curriculum_id: @csg_curriculum.id, unlocked: true)

    @actualize_curriculum = Curriculum.create!(name: "Actualize Notice Curriculum", school_id: @actualize.id)
    @actualize_module = CurriculumModule.create!(
      curriculum: @actualize_curriculum,
      school_id: @actualize.id,
      name: "Week 1",
      position: 0,
      day_offset: 0,
      schedule_days: "daily"
    )
    @actualize_lesson = Lesson.create!(
      curriculum_module: @actualize_module,
      school_id: @actualize.id,
      curriculum_id: @actualize_curriculum.id,
      title: "Actualize exercise",
      lesson_type: :exercise,
      position: 0,
      release_day: 0,
      published: true,
      requires_submission: true
    )
    @actualize_lesson.content_blocks.create!(
      school_id: @actualize.id,
      curriculum_id: @actualize_curriculum.id,
      block_type: :exercise,
      position: 0,
      title: "Actualize block",
      body: "Complete exercise.",
      submission_type: :text_submission
    )
    @actualize_cohort = Cohort.create!(
      name: "Actualize Cohort",
      curriculum: @actualize_curriculum,
      school_id: @actualize.id,
      start_date: Date.current - 1,
      status: :active
    )
    @actualize_student = User.create!(clerk_id: "ai_notice_actualize", email: "ai-notice-actualize@example.test", role: :student)
    @actualize.school_memberships.create!(user: @actualize_student, role: :student, state: :active)
    actualize_enrollment = Enrollment.create!(
      user: @actualize_student,
      cohort: @actualize_cohort,
      school_id: @actualize.id,
      curriculum_id: @actualize_curriculum.id,
      status: :active
    )
    ModuleAssignment.create!(
      enrollment: actualize_enrollment,
      curriculum_module: @actualize_module,
      school_id: @actualize.id,
      curriculum_id: @actualize_curriculum.id,
      unlocked: true
    )

    Ai::RetentionPurger.reset_content_purgers!
  end

  teardown do
    Ai::RetentionPurger.reset_content_purgers!
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "while unapproved, public disclosures stay empty and learner lesson payload reports ai_grading_notice_active false" do
    get "/api/v1/public/ai_disclosures", headers: { "Origin" => "https://learn.codeschoolofguam.com" }
    assert_response :success
    assert_equal({ "disclosures" => [] }, response.parsed_body)

    as_user(@csg_opted_student, school: @csg) do
      get "/api/v1/public/ai_disclosures", headers: @headers
      assert_response :success
      assert_equal({ "disclosures" => [] }, response.parsed_body)

      get "/api/v1/lessons/#{@csg_lesson.id}", params: { cohort_id: @csg_opted_in_cohort.id }, headers: @headers
      assert_response :success
      lesson = response.parsed_body.fetch("lesson")
      assert_equal false, lesson.fetch("ai_grading_notice_active")
      assert_no_raw_ai_switches_leaked!(lesson, response.body)
    end
  end

  test "approved CSG disclosure scopes correctly across CSG host, neutral host, signed-in CSG, and Actualize" do
    create_grading_approval(school: @csg, summary: "CSG approved AI grading disclosure with retention and manual review guidance.")

    # Signed-in CSG session on learn.codeschoolofguam.com and class.shimizu-technology.com sees CSG's disclosure.
    [ "https://learn.codeschoolofguam.com", "https://class.shimizu-technology.com" ].each do |origin|
      as_user(@csg_opted_student, school: @csg) do
        get "/api/v1/public/ai_disclosures", headers: @headers.merge("Origin" => origin)
        assert_response :success
        disclosures = response.parsed_body.fetch("disclosures")
        assert_equal 1, disclosures.size
        assert_equal "grading", disclosures.first["feature_key"]
        assert_equal @csg.slug, disclosures.first["school_slug"]
        assert_equal "active", disclosures.first["status"]
      end
    end

    # Signed-out visitor on learn.codeschoolofguam.com sees CSG's disclosure.
    get "/api/v1/public/ai_disclosures", headers: { "Origin" => "https://learn.codeschoolofguam.com" }
    assert_response :success
    assert_equal [ @csg.slug ], response.parsed_body.fetch("disclosures").map { |d| d["school_slug"] }

    # Signed-out visitor on class.shimizu-technology.com does NOT see CSG's disclosure.
    get "/api/v1/public/ai_disclosures",
      headers: { "Origin" => "https://class.shimizu-technology.com" },
      params: { host: "learn.codeschoolofguam.com", school_slug: @csg.slug, school_id: @csg.id }
    assert_response :success
    assert_equal [], response.parsed_body.fetch("disclosures")

    # Signed-in Actualize session on any host does NOT see CSG's disclosure.
    [ "https://learn.codeschoolofguam.com", "https://class.shimizu-technology.com" ].each do |origin|
      as_user(@actualize_student, school: @actualize) do
        get "/api/v1/public/ai_disclosures", headers: @headers.merge("Origin" => origin)
        assert_response :success
        assert_equal [], response.parsed_body.fetch("disclosures")
      end
    end
  end

  test "ai_grading_notice_active is true only for opted-in cohorts in an approved, enabled school and never leaks raw switches" do
    approval = create_grading_approval(school: @csg)
    set_school_grading_switch(@csg, true)
    @csg_opted_in_cohort.update!(settings: { "features" => { "ai_grading_assistant" => true } })
    @csg_non_opted_cohort.update!(settings: { "features" => {} })

    # 1. Opted-in CSG cohort learner -> true, and raw switches never appear anywhere in payload.
    as_user(@csg_opted_student, school: @csg) do
      get "/api/v1/lessons/#{@csg_lesson.id}", params: { cohort_id: @csg_opted_in_cohort.id }, headers: @headers
      assert_response :success
      lesson = response.parsed_body.fetch("lesson")
      assert_equal true, lesson.fetch("ai_grading_notice_active")
      assert_no_raw_ai_switches_leaked!(lesson, response.body)
    end

    # 2. Non-opted-in CSG cohort learner -> false.
    as_user(@csg_plain_student, school: @csg) do
      get "/api/v1/lessons/#{@csg_lesson.id}", params: { cohort_id: @csg_non_opted_cohort.id }, headers: @headers
      assert_response :success
      lesson = response.parsed_body.fetch("lesson")
      assert_equal false, lesson.fetch("ai_grading_notice_active")
      assert_no_raw_ai_switches_leaked!(lesson, response.body)
    end

    # 3. Non-CSG school (Actualize) learner -> false even when CSG is approved and enabled.
    as_user(@actualize_student, school: @actualize) do
      get "/api/v1/lessons/#{@actualize_lesson.id}", params: { cohort_id: @actualize_cohort.id }, headers: @headers
      assert_response :success
      lesson = response.parsed_body.fetch("lesson")
      assert_equal false, lesson.fetch("ai_grading_notice_active")
      assert_no_raw_ai_switches_leaked!(lesson, response.body)
    end

    # 4. School switch disabled -> false even though cohort opt-in and approval remain set.
    set_school_grading_switch(@csg, false)
    as_user(@csg_opted_student, school: @csg) do
      get "/api/v1/lessons/#{@csg_lesson.id}", params: { cohort_id: @csg_opted_in_cohort.id }, headers: @headers
      assert_response :success
      assert_equal false, response.parsed_body.dig("lesson", "ai_grading_notice_active")
    end

    # 5. Revoked approval -> false even if school switch & cohort opt-in were on and retained data keeps retired disclosure on /privacy.
    set_school_grading_switch(@csg, true)
    approval.update!(status: "revoked", revoked_at: Time.current)
    AiAuditEvent.create!(
      school: @csg,
      feature_key: "grading",
      event_type: "approval_revoked",
      payload_meta: {},
      expires_at: 30.days.from_now,
      created_at: Time.current
    )
    as_user(@csg_opted_student, school: @csg) do
      get "/api/v1/public/ai_disclosures", headers: @headers
      assert_response :success
      assert_equal [ "retired" ], response.parsed_body.fetch("disclosures").map { |d| d["status"] }

      get "/api/v1/lessons/#{@csg_lesson.id}", params: { cohort_id: @csg_opted_in_cohort.id }, headers: @headers
      assert_response :success
      assert_equal false, response.parsed_body.dig("lesson", "ai_grading_notice_active")
    end

    # 6. Unapproved school (no approval row) -> false even if switches are set directly in DB.
    AiFeatureApproval.where(school_id: @csg.id, feature_key: "grading").delete_all
    as_user(@csg_opted_student, school: @csg) do
      get "/api/v1/lessons/#{@csg_lesson.id}", params: { cohort_id: @csg_opted_in_cohort.id }, headers: @headers
      assert_response :success
      assert_equal false, response.parsed_body.dig("lesson", "ai_grading_notice_active")
    end
  end

  test "Ai::LearnerNotices fails closed on cross-school mismatch, unpersisted records, blank disclosure, or inactive school" do
    approval = create_grading_approval(school: @csg)
    set_school_grading_switch(@csg, true)
    @csg_opted_in_cohort.update!(settings: { "features" => { "ai_grading_assistant" => true } })

    assert_equal true, Ai::LearnerNotices.grading_notice_active?(school: @csg, cohort: @csg_opted_in_cohort)
    assert_equal false, Ai::LearnerNotices.grading_notice_active?(school: @csg, cohort: @actualize_cohort)
    assert_equal false, Ai::LearnerNotices.grading_notice_active?(school: @actualize, cohort: @csg_opted_in_cohort)
    assert_equal false, Ai::LearnerNotices.grading_notice_active?(school: nil, cohort: @csg_opted_in_cohort)
    assert_equal false, Ai::LearnerNotices.grading_notice_active?(school: @csg, cohort: nil)
    assert_equal false, Ai::LearnerNotices.grading_notice_active?(school: School.new(slug: "unsaved"), cohort: @csg_opted_in_cohort)
    assert_equal false, Ai::LearnerNotices.grading_notice_active?(school: @csg, cohort: Cohort.new(school_id: @csg.id))

    approval.update_columns(disclosure_summary: "   ")
    assert_equal false, Ai::LearnerNotices.grading_notice_active?(school: @csg, cohort: @csg_opted_in_cohort)
    approval.update_columns(disclosure_summary: "Approved disclosure.")
    assert_equal true, Ai::LearnerNotices.grading_notice_active?(school: @csg, cohort: @csg_opted_in_cohort)

    ENV["ACTIVE_SCHOOL_SLUGS"] = @actualize.slug
    assert_equal false, Ai::LearnerNotices.grading_notice_active?(school: @csg, cohort: @csg_opted_in_cohort)
  end

  private

  def create_grading_approval(school:, summary: "Approved CSG grading disclosure.")
    AiFeatureApproval.create!(
      school: school,
      feature_key: "grading",
      status: "active",
      approval_reference: "APR-#{school.slug}-GRADING",
      permitted_use: "Instructor-reviewed draft grading assistance",
      policy_version: "2026-12-v1",
      effective_on: Date.new(2026, 12, 6),
      disclosure_summary: summary
    )
  end

  def set_school_grading_switch(school, enabled)
    attrs = { school_id: school.id, features: {} }
    attrs[:id] = 1 if school.id == School::CSG_ID
    setting = SchoolSetting.for_school_id(school.id) || SchoolSetting.create!(attrs)
    setting.update!(features: setting.features.to_h.merge("ai_grading_assistant" => enabled))
  end

  def assert_no_raw_ai_switches_leaked!(lesson, raw_body)
    features = lesson.dig("capabilities", "features") || {}
    assert_not features.key?("ai_grading_assistant"), "raw ai_grading_assistant leaked in capabilities.features"
    assert_not features.key?("ai_study_helper"), "raw ai_study_helper leaked in capabilities.features"
    assert_not_includes raw_body, "ai_grading_assistant"
    assert_not_includes raw_body, "ai_study_helper"
  end

  def as_user(user, school:, &block)
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| { "sub" => user.clerk_id, "email" => user.email, "iss" => "https://test.clerk.invalid" } }
    @headers = { "Authorization" => "Bearer test_token", "X-School-Slug" => school.slug }
    block.call
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
