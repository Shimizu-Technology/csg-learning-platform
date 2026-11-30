require "test_helper"

class SchoolGradingAndSupportLegacyParityTest < ActionDispatch::IntegrationTest
  setup do
    @activation = ENV["ACTIVE_SCHOOL_SLUGS"]
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      user = User.find_by!(clerk_id: token)
      { "sub" => token, "email" => user.email, "iss" => "https://test.clerk.invalid" }
    end

    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    @other = School.create!(slug: "actualize", name: "Actualize", time_zone: "America/Chicago")

    # Seed school-owned parent records while flag is on, then turn flag OFF to simulate rollback!
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"

    @unaffiliated_admin = User.create!(email: "w2p4-legacy-admin@example.test", clerk_id: "w2p4-legacy-admin", role: :admin, first_name: "Legacy", last_name: "Admin")
    @student = User.create!(email: "w2p4-legacy-stu@example.test", clerk_id: "w2p4-legacy-stu", role: :student, first_name: "Legacy", last_name: "Student")
    @csg.school_memberships.create!(user: @student, role: :student, state: :active)

    @curriculum = Curriculum.create!(name: "Legacy Cur", status: :active, school_id: @csg.id)
    @module = @curriculum.modules.create!(name: "Week 1", position: 0, day_offset: 0, schedule_days: "daily")
    @lesson = @module.all_lessons.create!(title: "Lesson 1", lesson_type: :exercise, position: 0, release_day: 0, published: true)
    @rubric = @curriculum.rubrics.create!(
      title: "Legacy Rubric",
      rubric_criteria_attributes: [ { title: "Clarity", description: "Clear", position: 0 } ]
    )
    @criterion = @rubric.rubric_criteria.first
    @block = @lesson.content_blocks.create!(
      block_type: :exercise, position: 0, title: "Ex 1",
      body: "Body", filename: "ex1.rb", submission_type: :text_submission
    )
    @cohort = Cohort.create!(name: "Legacy Cohort", curriculum: @curriculum, school_id: @csg.id, start_date: Date.current - 5, status: :active)
    @enrollment = @cohort.enrollments.create!(user: @student, status: :active)
    @enrollment.module_assignments.create!(curriculum_module: @module, unlocked: true)

    # Now disable school activation (flag-off / rollback)
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""

    # Submission created while flag is off on a school-owned enrollment/block stays untagged
    @submission = Submission.create!(user: @student, enrollment: @enrollment, content_block: @block, text: "puts 1")
    assert_nil @submission.school_id
    assert_nil @submission.curriculum_id
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    ClerkAuth.define_singleton_method(:verify, @verify)
  end

  test "flag-off rollback allows global admin without membership to read/write on school-owned rows without stamping ownership or injecting no-store" do
    # Listings work without X-School-Slug and do NOT inject Cache-Control: no-store
    get "/api/v1/submissions", headers: auth(@unaffiliated_admin)
    assert_response :ok
    refute_includes response.headers["Cache-Control"].to_s, "no-store"

    get "/api/v1/grading_queue", headers: auth(@unaffiliated_admin)
    assert_response :ok
    refute_includes response.headers["Cache-Control"].to_s, "no-store"

    # Stale/foreign filter IDs that base ignores must NOT become 404/422
    get "/api/v1/help_requests", params: { cohort_id: 999_999 }, headers: auth(@unaffiliated_admin)
    assert_response :ok
    assert_equal [], response.parsed_body.fetch("help_requests")
    refute_includes response.headers["Cache-Control"].to_s, "no-store"

    get "/api/v1/interventions", params: { enrollment_id: 999_999, owner_id: 999_999 }, headers: auth(@unaffiliated_admin)
    assert_response :ok
    assert_equal [], response.parsed_body.fetch("interventions")

    get "/api/v1/recovery_plans", params: { enrollment_id: 999_999 }, headers: auth(@unaffiliated_admin)
    assert_response :ok
    assert_equal [], response.parsed_body.fetch("recovery_plans")

    get "/api/v1/support_queue", params: { lesson_id: 999_999, student_id: 999_999 }, headers: auth(@unaffiliated_admin)
    assert_response :ok
    get "/api/v1/support_queue", params: { cohort_id: 999_999 }, headers: auth(@unaffiliated_admin)
    assert_response :forbidden

    get "/api/v1/staff/private_meetings", params: { cohort_id: 999_999, student_id: 999_999 }, headers: auth(@unaffiliated_admin)
    assert_response :ok

    # Batch grade with nonexistent ID preserves legacy skip behavior (200 with skipped entry, NOT 404)
    post "/api/v1/submissions/batch_grade",
      params: {
        grade: "B",
        feedback: "Legacy batch",
        items: [
          { submission_id: @submission.id, expected_content_block_id: @block.id, base_submission_updated_at: @submission.updated_at.iso8601(6) },
          { submission_id: 999_999_999, expected_content_block_id: @block.id, base_submission_updated_at: Time.current.iso8601(6) }
        ]
      },
      headers: auth(@unaffiliated_admin), as: :json
    assert_response :ok
    assert_equal "B", @submission.reload.grade

    # Global admin with NO school membership can create child rows on school-owned parents,
    # and flag-off does NOT stamp school_id on the new rows.
    post "/api/v1/feedback_snippets",
      params: { feedback_snippet: { title: "Legacy Snippet", body: "Hello" } },
      headers: auth(@unaffiliated_admin), as: :json
    assert_response :created
    snippet = FeedbackSnippet.find(response.parsed_body.dig("feedback_snippet", "id"))
    assert_nil snippet.school_id

    oh_start = 2.days.from_now.change(sec: 0)
    post "/api/v1/cohorts/#{@cohort.id}/office_hours",
      params: { title: "Legacy OH", starts_at: oh_start.iso8601, ends_at: (oh_start + 1.hour).iso8601, meeting_url: "https://example.com/oh" },
      headers: auth(@unaffiliated_admin), as: :json
    assert_response :created
    oh = OfficeHour.find(response.parsed_body.dig("office_hour", "id"))
    assert_nil oh.school_id
    assert_equal "Pacific/Guam", oh.timezone

    post "/api/v1/staff/private_meeting_configs",
      params: { cohort_id: @cohort.id, instructor_id: @unaffiliated_admin.id, enabled: true, duration_minutes: 30 },
      headers: auth(@unaffiliated_admin), as: :json
    assert_response :created
    cfg = PrivateMeetingConfig.find_by!(cohort_id: @cohort.id)
    assert_nil cfg.school_id
    assert_equal "Pacific/Guam", cfg.timezone

    slot_start = 3.days.from_now.change(min: 0, sec: 0)
    post "/api/v1/staff/private_meeting_slots",
      params: { cohort_id: @cohort.id, starts_at: slot_start.iso8601 },
      headers: auth(@unaffiliated_admin), as: :json
    assert_response :created
    slot = PrivateMeetingSlot.find(response.parsed_body.dig("slots", 0, "id"))
    assert_nil slot.school_id
    assert_nil slot.cohort_id

    post "/api/v1/interventions",
      params: { intervention: { enrollment_id: @enrollment.id, trigger_type: "manual", owner_id: @unaffiliated_admin.id } },
      headers: auth(@unaffiliated_admin), as: :json
    assert_response :created
    intervention = Intervention.find(response.parsed_body.dig("intervention", "id"))
    assert_nil intervention.school_id

    post "/api/v1/recovery_plans",
      params: { recovery_plan: { enrollment_id: @enrollment.id, intervention_id: intervention.id, source: "manual", owner_id: @unaffiliated_admin.id, target_pace: "1w", required_scope: "All" } },
      headers: auth(@unaffiliated_admin), as: :json
    assert_response :created
    plan = RecoveryPlan.find(response.parsed_body.dig("recovery_plan", "id"))
    assert_nil plan.school_id

    post "/api/v1/help_requests",
      params: { help_request: { cohort_id: @cohort.id, context_type: "lesson", context_id: @lesson.id, category: "concept", message: "Legacy help" } },
      headers: auth(@student), as: :json
    assert_response :created
    hr = HelpRequest.find(response.parsed_body.dig("help_request", "id"))
    assert_nil hr.school_id

    post "/api/v1/help_requests/#{hr.id}/replies",
      params: { reply: { body: "Legacy reply" } },
      headers: auth(@unaffiliated_admin), as: :json
    assert_response :created
    assert_nil hr.replies.last.school_id
  end

  private

  def auth(user)
    { "Authorization" => "Bearer #{user.clerk_id}" }
  end
end
