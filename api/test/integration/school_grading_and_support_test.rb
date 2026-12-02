require "test_helper"

class SchoolGradingAndSupportTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    @activation = ENV["ACTIVE_SCHOOL_SLUGS"]
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      user = User.find_by!(clerk_id: token)
      { "sub" => token, "email" => user.email, "iss" => "https://test.clerk.invalid" }
    end

    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    @other = School.create!(slug: "actualize", name: "Actualize", time_zone: "America/Chicago")
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"

    @admin = User.create!(email: "w2p4-csg-admin@example.test", clerk_id: "w2p4-csg-admin", role: :admin, first_name: "CSG", last_name: "Admin")
    @instructor = User.create!(email: "w2p4-csg-inst@example.test", clerk_id: "w2p4-csg-inst", role: :instructor, first_name: "CSG", last_name: "Instructor")
    @unassigned_instructor = User.create!(email: "w2p4-csg-unassigned@example.test", clerk_id: "w2p4-csg-unassigned", role: :instructor, first_name: "Unassigned", last_name: "Inst")
    @student = User.create!(email: "w2p4-csg-stu@example.test", clerk_id: "w2p4-csg-stu", role: :student, first_name: "CSG", last_name: "Student")
    @other_csg_student = User.create!(email: "w2p4-csg-stu2@example.test", clerk_id: "w2p4-csg-stu2", role: :student, first_name: "Second", last_name: "Student")
    @paused_student = User.create!(email: "w2p4-csg-paused@example.test", clerk_id: "w2p4-csg-paused", role: :student, first_name: "Paused", last_name: "Student")
    @foreign_admin = User.create!(email: "w2p4-other-admin@example.test", clerk_id: "w2p4-other-admin", role: :admin, first_name: "Other", last_name: "Admin")
    @foreign_instructor = User.create!(email: "w2p4-other-inst@example.test", clerk_id: "w2p4-other-inst", role: :instructor, first_name: "Other", last_name: "Inst")
    @foreign_student = User.create!(email: "w2p4-other-stu@example.test", clerk_id: "w2p4-other-stu", role: :student, first_name: "Other", last_name: "Student")
    # Dual-role user: global admin, admin in Actualize, STUDENT in CSG
    @dual_role = User.create!(email: "w2p4-dual@example.test", clerk_id: "w2p4-dual", role: :admin, first_name: "Dual", last_name: "Role")

    @csg.school_memberships.create!(user: @admin, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @instructor, role: :instructor, state: :active)
    @csg.school_memberships.create!(user: @unassigned_instructor, role: :instructor, state: :active)
    @csg.school_memberships.create!(user: @student, role: :student, state: :active)
    @csg.school_memberships.create!(user: @other_csg_student, role: :student, state: :active)
    @csg.school_memberships.create!(user: @paused_student, role: :student, state: :active)
    @csg.school_memberships.create!(user: @dual_role, role: :student, state: :active)

    @other.school_memberships.create!(user: @foreign_admin, role: :admin, state: :active)
    @other.school_memberships.create!(user: @foreign_instructor, role: :instructor, state: :active)
    @other.school_memberships.create!(user: @foreign_student, role: :student, state: :active)
    @other.school_memberships.create!(user: @dual_role, role: :admin, state: :active)

    # CSG curriculum + cohort
    @curriculum = Curriculum.create!(name: "CSG Core", status: :active, school_id: @csg.id)
    @module = @curriculum.modules.create!(name: "Week 1", position: 0, day_offset: 0, schedule_days: "daily")
    @lesson = @module.all_lessons.create!(title: "Intro Exercise", lesson_type: :exercise, position: 0, release_day: 0, published: true)
    @rubric = @curriculum.rubrics.create!(
      title: "CSG Rubric",
      rubric_criteria_attributes: [ { title: "Clarity", description: "Clear code", position: 0 } ]
    )
    @criterion = @rubric.rubric_criteria.first
    @exercise_block = @lesson.content_blocks.create!(
      block_type: :exercise, position: 0, title: "Build FizzBuzz",
      body: "Write FizzBuzz", filename: "fizzbuzz.rb", submission_type: :text_submission, rubric: @rubric
    )
    @second_exercise_block = @lesson.content_blocks.create!(
      block_type: :exercise, position: 1, title: "Build Palindrome",
      body: "Write Palindrome", filename: "palindrome.rb", submission_type: :text_submission, rubric: @rubric
    )
    @checkpoint_block = @lesson.content_blocks.create!(block_type: :checkpoint, position: 2, title: "Quick Check")
    @check = @checkpoint_block.create_knowledge_check!(
      prompt: "Which keyword starts a method?", options: %w[def fn func],
      correct_option: 0, explanation: "Ruby methods start with def."
    )

    @reading_block = @lesson.content_blocks.create!(
      block_type: :text, position: 3, title: "Intro Reading", body: "Read this carefully"
    )
    @audit_block = @lesson.content_blocks.create!(
      block_type: :exercise, position: 4, title: "Audit Target",
      body: "Create a new repo and submit your GitHub link", submission_type: :manual_complete
    )

    @batch_block = @lesson.content_blocks.create!(
      block_type: :exercise, position: 5, title: "Batch Target",
      body: "Quick drill", filename: "drill.rb", submission_type: :text_submission
    )

    @cohort = Cohort.create!(name: "CSG Cohort 1", curriculum: @curriculum, school_id: @csg.id, start_date: Date.current - 5, status: :active)
    @cohort.cohort_instructor_assignments.create!(user: @instructor)
    @enrollment = @cohort.enrollments.create!(user: @student, status: :active)
    @enrollment.module_assignments.create!(curriculum_module: @module, unlocked: true)
    @other_csg_enrollment = @cohort.enrollments.create!(user: @other_csg_student, status: :active)
    @other_csg_enrollment.module_assignments.create!(curriculum_module: @module, unlocked: true)
    @paused_enrollment = @cohort.enrollments.create!(user: @paused_student, status: :active)
    @paused_enrollment.module_assignments.create!(curriculum_module: @module, unlocked: true)
    @dual_enrollment = @cohort.enrollments.create!(user: @dual_role, status: :active)
    @dual_enrollment.module_assignments.create!(curriculum_module: @module, unlocked: true)

    # Foreign school tree (Actualize)
    @foreign_curriculum = Curriculum.create!(name: "Actualize Core", status: :active, school_id: @other.id)
    @foreign_module = @foreign_curriculum.modules.create!(name: "Actualize Week 1", position: 0, day_offset: 0, schedule_days: "daily")
    @foreign_lesson = @foreign_module.all_lessons.create!(title: "Foreign Lesson", lesson_type: :exercise, position: 0, release_day: 0, published: true)
    @foreign_rubric = @foreign_curriculum.rubrics.create!(
      title: "Foreign Rubric",
      rubric_criteria_attributes: [ { title: "Foreign Clarity", description: "Foreign criteria", position: 0 } ]
    )
    @foreign_criterion = @foreign_rubric.rubric_criteria.first
    @foreign_block = @foreign_lesson.content_blocks.create!(
      block_type: :exercise, position: 0, title: "Foreign Ex",
      body: "Foreign prompt", filename: "foreign.rb", submission_type: :text_submission, rubric: @foreign_rubric
    )
    @foreign_checkpoint = @foreign_lesson.content_blocks.create!(block_type: :checkpoint, position: 1, title: "Foreign Check")
    @foreign_check = @foreign_checkpoint.create_knowledge_check!(
      prompt: "Foreign Q?", options: %w[a b], correct_option: 0, explanation: "A"
    )
    @foreign_cohort = Cohort.create!(name: "Actualize Cohort 1", curriculum: @foreign_curriculum, school_id: @other.id, start_date: Date.current - 5, status: :active)
    @foreign_cohort.cohort_instructor_assignments.create!(user: @foreign_instructor)
    @foreign_enrollment = @foreign_cohort.enrollments.create!(user: @foreign_student, status: :active)
    @foreign_enrollment.module_assignments.create!(curriculum_module: @foreign_module, unlocked: true)

    # Seed submissions in both schools
    @submission = Submission.create!(user: @student, enrollment: @enrollment, content_block: @exercise_block, text: "puts 'fizzbuzz'")
    @second_csg_submission = Submission.create!(user: @other_csg_student, enrollment: @other_csg_enrollment, content_block: @exercise_block, text: "puts 'other csg'")
    @paused_submission = Submission.create!(user: @paused_student, enrollment: @paused_enrollment, content_block: @exercise_block, text: "puts 'paused'")
    @paused_enrollment.update!(status: :paused)
    @foreign_submission = Submission.create!(user: @foreign_student, enrollment: @foreign_enrollment, content_block: @foreign_block, text: "puts 'foreign'")
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    ClerkAuth.define_singleton_method(:verify, @verify)
  end

  # =========================================================================
  # 1. GRADING FAMILY
  # =========================================================================

  test "submissions index, show, create, update enforce school boundary, own work, and paused CSG read/write" do
    # Admin omitting cohort_id sees ONLY CSG submissions (no foreign school bleed)
    get "/api/v1/submissions", headers: auth(@admin, "csg")
    assert_response :ok
    assert_includes response.headers["Cache-Control"].to_s, "no-store"
    ids = response.parsed_body.fetch("submissions").map { |s| s["id"] }
    assert_includes ids, @submission.id
    refute_includes ids, @foreign_submission.id

    # Admin filtering by foreign cohort_id gets 404
    get "/api/v1/submissions", params: { cohort_id: @foreign_cohort.id }, headers: auth(@admin, "csg")
    assert_response :not_found

    # Student sees ONLY own submissions
    get "/api/v1/submissions", headers: auth(@student, "csg")
    assert_response :ok
    assert_equal [ @submission.id ], response.parsed_body.fetch("submissions").map { |s| s["id"] }

    # Dual-role user acting in CSG (student role) sees ONLY own submissions, never other CSG or foreign
    get "/api/v1/submissions", headers: auth(@dual_role, "csg")
    assert_response :ok
    assert_empty response.parsed_body.fetch("submissions")

    # Student can read own submission, denied other CSG student (403), 404 on foreign submission
    get "/api/v1/submissions/#{@submission.id}", headers: auth(@student, "csg")
    assert_response :ok
    get "/api/v1/submissions/#{@second_csg_submission.id}", headers: auth(@student, "csg")
    assert_response :forbidden
    get "/api/v1/submissions/#{@foreign_submission.id}", headers: auth(@admin, "csg")
    assert_response :not_found

    # Unassigned instructor is denied CSG submission read (403)
    get "/api/v1/submissions/#{@submission.id}", headers: auth(@unassigned_instructor, "csg")
    assert_response :forbidden

    # Foreign staff using CSG selector is forbidden (403)
    get "/api/v1/submissions", headers: auth(@foreign_admin, "csg")
    assert_response :forbidden

    # Student creates a submission on CSG block -> stamped with school_id & curriculum_id
    post "/api/v1/submissions",
      params: { content_block_id: @second_exercise_block.id, text: "puts 'racecar'" },
      headers: auth(@student, "csg"), as: :json
    assert_response :created
    created = Submission.find(response.parsed_body.dig("submission", "id"))
    assert_equal @csg.id, created.school_id
    assert_equal @curriculum.id, created.curriculum_id

    # Student cannot submit to a foreign school's content block (404)
    post "/api/v1/submissions",
      params: { content_block_id: @foreign_block.id, text: "hack" },
      headers: auth(@student, "csg"), as: :json
    assert_response :not_found

    # Student updates own submission, cannot update another student's or foreign submission
    patch "/api/v1/submissions/#{created.id}",
      params: { text: "puts 'updated'" },
      headers: auth(@student, "csg"), as: :json
    assert_response :ok
    assert_equal "puts 'updated'", created.reload.text

    patch "/api/v1/submissions/#{@second_csg_submission.id}",
      params: { text: "hijack" },
      headers: auth(@student, "csg"), as: :json
    assert_response :forbidden

    patch "/api/v1/submissions/#{@foreign_submission.id}",
      params: { text: "hijack" },
      headers: auth(@student, "csg"), as: :json
    assert_response :not_found

    # Paused CSG enrollment: read own submissions preserved, write blocked
    get "/api/v1/submissions", headers: auth(@paused_student, "csg")
    assert_response :ok
    assert_equal [ @paused_submission.id ], response.parsed_body.fetch("submissions").map { |s| s["id"] }

    get "/api/v1/submissions/#{@paused_submission.id}", headers: auth(@paused_student, "csg")
    assert_response :ok

    post "/api/v1/submissions",
      params: { content_block_id: @second_exercise_block.id, text: "blocked while paused" },
      headers: auth(@paused_student, "csg"), as: :json
    assert_response :forbidden

    patch "/api/v1/submissions/#{@paused_submission.id}",
      params: { text: "blocked edit" },
      headers: auth(@paused_student, "csg"), as: :json
    assert_response :forbidden
  end

  test "submission grading enforces rubric pairing, retry idempotency, dual-role denial, and GitHub authorization" do
    # Dual-role user (global admin, CSG student) cannot grade CSG submission
    patch "/api/v1/submissions/#{@submission.id}/grade",
      params: { grade: "A", feedback: "Nice" },
      headers: auth(@dual_role, "csg"), as: :json
    assert_response :forbidden

    # Unassigned CSG instructor cannot grade CSG cohort submission
    patch "/api/v1/submissions/#{@submission.id}/grade",
      params: { grade: "A", feedback: "Nice" },
      headers: auth(@unassigned_instructor, "csg"), as: :json
    assert_response :forbidden

    # CSG admin cannot grade foreign submission (404)
    patch "/api/v1/submissions/#{@foreign_submission.id}/grade",
      params: { grade: "A", feedback: "Foreign" },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found

    # Foreign rubric criterion rejected (422)
    patch "/api/v1/submissions/#{@submission.id}/grade",
      params: {
        grade: "A",
        feedback: "Great",
        criterion_results: [ { rubric_criterion_id: @foreign_criterion.id, rating: "meets" } ]
      },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :unprocessable_entity
    assert_nil @submission.reload.grade

    # Same-school grading with criterion results snapshots rubric_id + school_id and persists one school-bound notification intent
    clear_enqueued_jobs
    original_updated_at = @submission.updated_at.iso8601(6)
    patch "/api/v1/submissions/#{@submission.id}/grade",
      params: {
        grade: "A",
        feedback: "Clean solution",
        base_submission_updated_at: original_updated_at,
        criterion_results: [ { rubric_criterion_id: @criterion.id, rating: "meets", comment: "Clear" } ]
      },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :ok
    assert_includes response.headers["Cache-Control"].to_s, "no-store"

    @submission.reload
    assert_equal "A", @submission.grade
    assert_equal @rubric.id, @submission.rubric_id
    assert_equal 1, @submission.submission_criterion_results.count
    assert_equal @rubric.id, @submission.submission_criterion_results.first.rubric_id
    assert_equal @csg.id, @submission.submission_criterion_results.first.school_id

    intents = SubmissionGradeNotificationIntent.where(submission_id: @submission.id).order(:id).to_a
    assert_equal 1, intents.size
    assert_equal [ @csg.id, @student.id, "pending" ], [ intents.first.school_id, intents.first.recipient_id, intents.first.status ]
    assert_equal 1, enqueued_jobs.count { |job| job["job_class"] == "SubmissionNotificationJob" }

    perform_enqueued_jobs only: SubmissionNotificationJob
    assert_equal "sent", intents.first.reload.status
    assert_equal 1, Notification.where(notifiable: @submission, user: @student, school_id: @csg.id).count

    # Retrying the same request after send completes returns 409 and sends 0 additional notifications
    patch "/api/v1/submissions/#{@submission.id}/grade",
      params: {
        grade: "A",
        feedback: "Clean solution",
        base_submission_updated_at: original_updated_at,
        criterion_results: [ { rubric_criterion_id: @criterion.id, rating: "meets", comment: "Clear" } ]
      },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :conflict
    assert_equal 1, SubmissionGradeNotificationIntent.where(submission_id: @submission.id).count
    assert_equal 1, @submission.reload.submission_criterion_results.count
    assert_equal 1, Notification.where(notifiable: @submission, user: @student, school_id: @csg.id).count

    # GitHub actions retain school and cohort authorization before integration checks.
    get "/api/v1/submissions/#{@foreign_submission.id}/github_issue", headers: auth(@admin, "csg")
    assert_response :not_found
    get "/api/v1/submissions/#{@submission.id}/github_issue", headers: auth(@dual_role, "csg")
    assert_response :forbidden
    get "/api/v1/submissions/#{@submission.id}/github_issue", headers: auth(@unassigned_instructor, "csg")
    assert_response :forbidden
    get "/api/v1/submissions/#{@submission.id}/github_issue", headers: auth(@instructor, "csg")
    assert_response :not_found
    assert_equal "No GitHub issue linked to this submission", response.parsed_body["error"]

    post "/api/v1/submissions/#{@foreign_submission.id}/retry_github_issue", headers: auth(@admin, "csg")
    assert_response :not_found
    post "/api/v1/submissions/#{@submission.id}/retry_github_issue", headers: auth(@instructor, "csg")
    assert_response :not_found
    assert_equal "No GitHub issue delivery found for this submission", response.parsed_body["error"]

    post "/api/v1/submissions/#{@foreign_submission.id}/evaluate_grade_suggestion", headers: auth(@admin, "csg")
    assert_response :not_found
    post "/api/v1/submissions/#{@submission.id}/evaluate_grade_suggestion", headers: auth(@dual_role, "csg")
    assert_response :forbidden
    post "/api/v1/submissions/#{@submission.id}/evaluate_grade_suggestion", headers: auth(@instructor, "csg")
    assert_response :forbidden
    assert_equal "feature_disabled", response.parsed_body["code"]
  end

  test "a scoped grade without ratings saves the rubric snapshot used by subsequent grading" do
    record_redo("Please revise")
    assert_equal @rubric.id, @submission.reload.rubric_id
    assert_empty @submission.submission_criterion_results

    replacement = @curriculum.rubrics.create!(title: "Replacement",
      rubric_criteria_attributes: [ { title: "New criterion", description: "New description", position: 0 } ])
    @exercise_block.update_columns(rubric_id: replacement.id)

    get "/api/v1/submissions/#{@submission.id}", headers: auth(@instructor, "csg")
    assert_response :ok
    assert_equal @rubric.id, response.parsed_body.dig("submission", "rubric", "id")

    patch "/api/v1/submissions/#{@submission.id}/grade",
      params: { grade: "A", base_submission_updated_at: @submission.updated_at.iso8601(6),
        criterion_results: [ { rubric_criterion_id: @criterion.id, rating: "exceeds" } ] },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :ok
    assert_equal @criterion.id, @submission.submission_criterion_results.sole.rubric_criterion_id
  end

  test "a scoped grade saves a school-owned suggestion decision" do
    features = { "github_app" => true, "github_grade_suggestions" => true }
    school_settings = SchoolSetting.method(:for_context)
    setting = SchoolSetting.new(features: features)
    school_id = @csg.id
    SchoolSetting.define_singleton_method(:for_context) { |context| context&.school_id == school_id ? setting : school_settings.call(context) }
    @cohort.update!(settings: { "features" => features })
    suggestion = SubmissionGradeSuggestion.create!(
      submission: @submission, enrollment: @enrollment, content_block: @exercise_block,
      outcome: "suggest_b", suggested_grade: "B", reason_code: "all_required_checks_passed",
      reason_summary: "Checks passed", evaluated_at: Time.current
    )

    patch "/api/v1/submissions/#{@submission.id}/grade",
      params: { grade: "B", base_submission_updated_at: @submission.updated_at.iso8601(6), suggestion_decision: "accepted" },
      headers: auth(@foreign_admin, "csg"), as: :json
    assert_response :forbidden
    assert_nil suggestion.reload.decided_by_id
    assert_nil @submission.reload.graded_by_id

    patch "/api/v1/submissions/#{@submission.id}/grade",
      params: { grade: "B", base_submission_updated_at: @submission.updated_at.iso8601(6), suggestion_decision: "accepted" },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :ok
    assert_equal [ @csg.id, "accepted", @instructor.id ], suggestion.reload.values_at(:school_id, :decision, :decided_by_id)
  ensure
    SchoolSetting.define_singleton_method(:for_context, school_settings)
  end

  test "submission batches reject mixed-school batches before any grade or send, and retry preserves one grade/send" do
    # Batch review scopes to school
    get "/api/v1/submissions/batch_review",
      params: { content_block_id: @exercise_block.id },
      headers: auth(@admin, "csg")
    assert_response :ok
    assert_includes response.headers["Cache-Control"].to_s, "no-store"

    get "/api/v1/submissions/batch_review",
      params: { content_block_id: @foreign_block.id },
      headers: auth(@admin, "csg")
    assert_response :ok
    assert_nil response.parsed_body["exercise"]
    assert_empty response.parsed_body.fetch("submissions")
    refute_includes response.parsed_body.fetch("exercises").map { |e| e["content_block_id"] }, @foreign_block.id

    old_details = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false

    # Mixed-school batch grade: one CSG submission + one foreign submission -> 404 BEFORE any grade or send!
    clear_enqueued_jobs
    post "/api/v1/submissions/batch_grade",
      params: {
        grade: "B",
        feedback: "Great",
        items: [
          { submission_id: @submission.id, expected_content_block_id: @exercise_block.id, base_submission_updated_at: @submission.updated_at.iso8601(6) },
          { submission_id: @foreign_submission.id, expected_content_block_id: @foreign_block.id, base_submission_updated_at: @foreign_submission.updated_at.iso8601(6) }
        ]
      },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found
    foreign_body = response.body
    assert_nil @submission.reload.grade
    assert_nil @foreign_submission.reload.grade
    assert_equal 0, SubmissionGradeNotificationIntent.count
    assert_equal 0, enqueued_jobs.count { |job| job["job_class"] == "SubmissionNotificationJob" }

    # Nonexistent ID produces identical 404 (no existence oracle)
    post "/api/v1/submissions/batch_grade",
      params: {
        grade: "B",
        feedback: "Great",
        items: [
          { submission_id: @submission.id, expected_content_block_id: @exercise_block.id, base_submission_updated_at: @submission.updated_at.iso8601(6) },
          { submission_id: 999_999_999, expected_content_block_id: @exercise_block.id, base_submission_updated_at: Time.current.iso8601(6) }
        ]
      },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found
    assert_equal foreign_body, response.body
    assert_nil @submission.reload.grade
    assert_equal 0, SubmissionGradeNotificationIntent.count

    # Same-school batch grade succeeds on non-rubric exercise and retry preserves one grade & one send intent
    batch_sub_1 = Submission.create!(user: @student, enrollment: @enrollment, content_block: @batch_block, text: "puts 1")
    batch_sub_2 = Submission.create!(user: @other_csg_student, enrollment: @other_csg_enrollment, content_block: @batch_block, text: "puts 2")
    batch_items = [
      { submission_id: batch_sub_1.id, expected_content_block_id: @batch_block.id, base_submission_updated_at: batch_sub_1.updated_at.iso8601(6) },
      { submission_id: batch_sub_2.id, expected_content_block_id: @batch_block.id, base_submission_updated_at: batch_sub_2.updated_at.iso8601(6) }
    ]
    clear_enqueued_jobs
    params = { grade: "B", feedback: "Batch great", items: batch_items }
    with_grade_enqueue_failure do
      post "/api/v1/submissions/batch_grade", params: params, headers: auth(@admin, "csg"), as: :json
    end
    assert_response :ok
    assert_empty response.parsed_body.fetch("skipped")
    assert_equal "B", batch_sub_1.reload.grade
    assert_equal "B", batch_sub_2.reload.grade
    ids = [ batch_sub_1.id, batch_sub_2.id ]
    intents = SubmissionGradeNotificationIntent.where(submission_id: ids)
    assert_equal %w[pending pending], intents.pluck(:status)
    assert_no_enqueued_jobs only: SubmissionNotificationJob

    assert_difference -> { Notification.where(notifiable_type: "Submission", notifiable_id: ids, school_id: @csg.id).count }, 2 do
      drain_grade_notifications
      drain_grade_notifications(now: 1.hour.from_now)
    end
    assert_equal %w[sent sent], intents.pluck(:status)
    assert_equal [ 1, 1 ], intents.pluck(:attempts)

    grade_versions = Submission.where(id: ids).order(:id).pluck(:graded_at, :updated_at)
    saved_intents = intents.order(:id).pluck(:id, :grade_version, :status, :updated_at)

    # Retrying the same request sends zero additional notifications
    clear_enqueued_jobs
    post "/api/v1/submissions/batch_grade",
      params: {
        grade: "B",
        feedback: "Batch great",
        items: batch_items
      },
      headers: auth(@admin, "csg"), as: :json
    assert_response :unprocessable_entity
    assert_equal grade_versions, Submission.where(id: ids).order(:id).pluck(:graded_at, :updated_at)
    assert_equal saved_intents, intents.order(:id).pluck(:id, :grade_version, :status, :updated_at)
    assert_equal 0, enqueued_jobs.count { |job| job["job_class"] == "SubmissionNotificationJob" }
  ensure
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = old_details
  end

  test "grade notification intent recovers after failed dispatch without tripping stale-grade check and rechecks recipients at dequeue" do
    clear_enqueued_jobs
    original_updated_at = @submission.updated_at.iso8601(6)

    with_grade_enqueue_failure do
      patch "/api/v1/submissions/#{@submission.id}/grade",
        params: {
          grade: "A",
          feedback: "Recovered grade",
          base_submission_updated_at: original_updated_at,
          criterion_results: [ { rubric_criterion_id: @criterion.id, rating: "meets", comment: "Clear" } ]
        },
        headers: auth(@instructor, "csg"), as: :json
    end
    assert_response :ok
    assert_no_enqueued_jobs only: SubmissionNotificationJob

    intent = SubmissionGradeNotificationIntent.find_by!(submission_id: @submission.id)
    assert_equal "pending", intent.status
    assert_equal "A", @submission.reload.grade
    assert_equal 0, Notification.where(notifiable: @submission, user: @student).count

    drain_grade_notifications
    drain_grade_notifications(now: 1.hour.from_now)
    assert_equal "sent", intent.reload.status
    assert_equal 1, intent.attempts
    assert_equal 1, Notification.where(notifiable: @submission, user: @student, school_id: @csg.id).count

    # Subsequent retry after recovery succeeds sees sent intent and trips stale-grade check with 0 extra sends
    clear_enqueued_jobs
    patch "/api/v1/submissions/#{@submission.id}/grade",
      params: {
        grade: "A",
        feedback: "Recovered grade",
        base_submission_updated_at: original_updated_at,
        criterion_results: [ { rubric_criterion_id: @criterion.id, rating: "meets", comment: "Clear" } ]
      },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :conflict
    assert_equal 0, enqueued_jobs.count { |job| job["job_class"] == "SubmissionNotificationJob" }
    assert_equal 1, Notification.where(notifiable: @submission, user: @student, school_id: @csg.id).count

    # Dequeue rechecks SchoolRecipients.eligible?: revoking student before job execution skips delivery
    sub2 = Submission.create!(user: @other_csg_student, enrollment: @other_csg_enrollment, content_block: @batch_block, text: "puts 2")
    clear_enqueued_jobs
    patch "/api/v1/submissions/#{sub2.id}/grade",
      params: { grade: "B", feedback: "Good", base_submission_updated_at: sub2.updated_at.iso8601(6) },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :ok
    intent2 = SubmissionGradeNotificationIntent.find_by!(submission_id: sub2.id)
    assert_equal "pending", intent2.status

    @csg.school_memberships.find_by!(user: @other_csg_student).update!(state: :revoked)
    perform_enqueued_jobs only: SubmissionNotificationJob
    assert_equal "ineligible", intent2.reload.status
    assert_equal 0, Notification.where(notifiable: sub2, user: @other_csg_student).count
  end

  test "a later eligible grade reuses the notice and keeps the previous retirement for audit" do
    first = record_redo("First grade")
    perform_enqueued_jobs only: SubmissionNotificationJob
    notice = Notification.find(first.reload.notification_id)
    Notification.where(id: notice.id).update_all(school_id: nil, legacy_push_retirement_reason: "ineligible_recipient")
    perform_enqueued_jobs only: PushNotificationJob
    assert_nil first.reload.web_push_attempted_at
    assert_nil first.expo_push_attempted_at

    second = nil
    travel 1.minute do
      second = record_redo("Second grade")
      assert_one_redo_push { perform_enqueued_jobs only: SubmissionNotificationJob }
    end

    assert_equal notice.id, second.reload.notification_id
    assert second.expo_push_attempted_at
    assert_equal [ @csg.id, nil ], notice.reload.values_at(:school_id, :legacy_push_retirement_reason)
    assert_equal "ineligible_recipient", notice.legacy_push_retirement_audit.fetch("reason")
  end

  test "the grade tick recovers an unavailable push enqueue and deduplicates replay by notification" do
    intent = record_redo("Please revise")
    enqueue_failure = PushNotificationJob.method(:perform_later)
    PushNotificationJob.define_singleton_method(:perform_later) { |*, **| raise "push queue unavailable" }
    begin
      perform_enqueued_jobs only: SubmissionNotificationJob
    ensure
      PushNotificationJob.define_singleton_method(:perform_later, enqueue_failure)
    end
    notice = Notification.find_by!(notifiable: @submission, user: @student)
    assert_equal [ "sent", notice.id ], intent.reload.values_at(:status, :notification_id)
    assert intent.push_available_at
    assert_no_enqueued_jobs only: PushNotificationJob

    assert_one_redo_push do
      drain_grade_notifications(now: 1.hour.from_now)
      drain_grade_notifications(now: 2.hours.from_now)
      assert_enqueued_jobs 2, only: PushNotificationJob
    end
    assert_nil intent.reload.push_available_at
    assert intent.web_push_attempted_at
    assert intent.expo_push_attempted_at
    assert_equal [ notice.id ], Notification.where(notifiable: @submission).ids
  end

  test "an unstarted provider request stays recoverable when a duplicate push job settles first" do
    intent = record_redo("Please revise")
    perform_enqueued_jobs only: SubmissionNotificationJob
    notice_id = intent.reload.notification_id
    replay = -> { PushNotificationJob.perform_now("Submission", intent.submission_id, [ notice_id ], grade_intent_id: intent.id) }
    web = WebPushNotificationService.method(:submission_changed)
    expo = ExpoPushNotificationService.method(:submission_changed)
    sent = []
    WebPushNotificationService.define_singleton_method(:submission_changed) do |_, _|
      replay.call
      raise PushDeliveryNotStarted.new(provider: "web_push", notification_ids: [ notice_id ])
    end
    ExpoPushNotificationService.define_singleton_method(:submission_changed) { |_, notices| sent << [ :expo, notices.sole.id ] }

    replay.call
    assert_nil intent.reload.web_push_attempted_at
    assert intent.push_available_at
    WebPushNotificationService.define_singleton_method(:submission_changed) { |_, notices| sent << [ :web, notices.sole.id ] }
    drain_grade_notifications(now: 1.hour.from_now)
    perform_enqueued_jobs only: PushNotificationJob
    assert_nil intent.reload.push_available_at
    assert_equal [ [ :expo, notice_id ], [ :web, notice_id ] ], sent
  ensure
    WebPushNotificationService.define_singleton_method(:submission_changed, web) if web
    ExpoPushNotificationService.define_singleton_method(:submission_changed, expo) if expo
  end

  test "push recovery stops after six requests without repeating an already attempted provider" do
    start = Time.current
    intent = record_redo("Please revise")
    web = WebPushNotificationService.method(:submission_changed)
    expo = ExpoPushNotificationService.method(:submission_changed)
    web_calls = []
    expo_calls = []
    WebPushNotificationService.define_singleton_method(:submission_changed) do |_, notices|
      web_calls << notices.sole.id
      raise PushDeliveryNotStarted.new(provider: "web_push", notification_ids: [ notices.sole.id ])
    end
    ExpoPushNotificationService.define_singleton_method(:submission_changed) { |_, notices| expo_calls << notices.sole.id }

    perform_enqueued_jobs only: SubmissionNotificationJob
    perform_enqueued_jobs only: PushNotificationJob
    (1..5).each do |hour|
      drain_grade_notifications(now: start + hour.hours)
      perform_enqueued_jobs only: PushNotificationJob
    end

    assert_no_enqueued_jobs(only: PushNotificationJob) { drain_grade_notifications(now: start + 6.hours) }
    assert_equal [ "sent", 6, "retry_limit", nil ], intent.reload.values_at(:status, :push_attempts, :push_error, :push_available_at)
    assert_equal [ intent.notification_id ] * 6, web_calls
    assert_equal [ intent.notification_id ], expo_calls
    assert_equal [ intent.notification_id ], Notification.where(notifiable: @submission).ids
  ensure
    WebPushNotificationService.define_singleton_method(:submission_changed, web) if web
    ExpoPushNotificationService.define_singleton_method(:submission_changed, expo) if expo
  end

  test "expired push recovery never issues another request" do
    intent = record_redo("Please revise")
    perform_enqueued_jobs only: SubmissionNotificationJob
    cutoff = intent.reload.dispatched_at + 24.hours

    assert_no_enqueued_jobs(only: PushNotificationJob) { drain_grade_notifications(now: cutoff) }
    assert_equal [ "sent", 1, "retry_window_expired", nil ],
      intent.reload.values_at(:status, :push_attempts, :push_error, :push_available_at)
    assert_equal [ intent.notification_id ], Notification.where(notifiable: @submission).ids
  end

  test "during a send hold, grade feedback still reaches the learner while new-submission alerts to staff are held" do
    SchoolSendHold.trip!(@csg.id, "push_budget", { "count" => 50_001 })
    feedback = @student.notifications.create!(notifiable: @submission, notification_type: :submission, school_id: @csg.id,
      title: "Graded", path: "/my-work")
    alert = @instructor.notifications.create!(notifiable: @submission, notification_type: :submission, school_id: @csg.id,
      title: "New submission", path: "/admin/grading")
    delivered = []
    originals = [ WebPushNotificationService, ExpoPushNotificationService ].to_h { |service| [ service, service.method(:submission_changed) ] }
    originals.each_key { |service| service.define_singleton_method(:submission_changed) { |_record, notices| delivered << notices.to_a.map(&:id) } }

    PushNotificationJob.perform_now("Submission", @submission.id, [ feedback.id ])
    PushNotificationJob.perform_now("Submission", @submission.id, [ alert.id ])
    PushNotificationJob.perform_now("Submission", @submission.id, [ feedback.id, alert.id ])

    assert_equal [ [ feedback.id ] ] * 4, delivered, "grade feedback only, from both providers each time"
    assert_equal 0, SendBudget.usage(@csg.id).fetch("push"), "exempt feedback is not charged; held alerts are not counted"
  ensure
    originals&.each { |service, original| service.define_singleton_method(:submission_changed, original) }
  end

  test "a school's send hold never blocks or fails the grade intent's redo email" do
    SchoolSendHold.trip!(@csg.id, "email_budget", { "count" => 5_001, "limit" => 5_000 })
    with_redo_transport do |requests, responses|
      responses << 200
      intent = record_redo("Please revise")
      perform_enqueued_jobs only: SubmissionNotificationJob
      assert_equal [ "sent", 1, nil ], intent.reload.values_at(:email_status, :email_attempts, :email_error)
      assert_equal 1, requests.size
    end
    assert SchoolSendHold.active_for(@csg.id), "the exempt email leaves the hold in place"
    assert_equal 0, SendBudget.usage(@csg.id).fetch("email"), "exempt email is not charged to the budget"
  end

  test "Resend invalid idempotent conflicts are final" do
    with_redo_transport do |requests, responses|
      responses << [ 409, { "retry-after" => "15" }, { "name" => "invalid_idempotent_request" } ]
      intent = record_redo("Please revise")
      assert_one_redo_push do
        perform_enqueued_jobs only: SubmissionNotificationJob
        drain_grade_notifications(now: 1.hour.from_now)
      end
      assert_equal [ "failed", 1, "invalid_idempotent_request" ], intent.reload.values_at(:email_status, :email_attempts, :email_error)
      assert_equal 1, requests.size
      assert_equal 1, Notification.where(notifiable: @submission, user: @student, school_id: @csg.id).count
    end
  end

  test "Redo replay stops 23 hours after the first ambiguous attempt" do
    with_redo_transport do |requests, responses|
      responses << Net::ReadTimeout.new
      intent = record_redo("Please revise")
      assert_one_redo_push do
        perform_enqueued_jobs only: SubmissionNotificationJob
        assert_equal "pending", intent.reload.email_status
        drain_grade_notifications(now: intent.email_first_attempted_at + 23.hours)
      end
      assert_equal [ "failed", 1, "idempotency_window_expired" ],
        intent.reload.values_at(:email_status, :email_attempts, :email_error)
      assert_equal 1, requests.size
      assert_equal 1, Notification.where(notifiable: @submission, user: @student, school_id: @csg.id).count
    end
  end

  test "Redo retry hints beyond the replay window end automatic delivery" do
    with_redo_transport do |requests, responses|
      responses << [ 429, { "retry-after" => 24.hours.to_i.to_s } ]
      intent = record_redo("Please revise")
      perform_enqueued_jobs only: SubmissionNotificationJob
      assert_equal [ "failed", 1, "idempotency_window_expired", nil ],
        intent.reload.values_at(:email_status, :email_attempts, :email_error, :email_available_at)
      assert_equal 1, requests.size
    end
  end

  test "permanent redo email rejection settles email and delivers one notification and push" do
    with_redo_transport do |requests, responses|
      responses << 422
      intent = record_redo("Please revise")
      assert_one_redo_push do
        perform_enqueued_jobs only: SubmissionNotificationJob
        drain_grade_notifications(now: 8.hours.from_now)
      end
      assert_equal [ "sent", "failed", 1, "rejected" ],
        intent.reload.values_at(:status, :email_status, :email_attempts, :email_error)
      assert_nil intent.email_available_at
      assert_equal 1, requests.size
      assert_equal 1, Notification.where(notifiable: @submission, user: @student, school_id: @csg.id).count
    end
  end

  test "transient redo email failures back off and stop at the attempt limit without duplicating other delivery" do
    freeze_time
    with_redo_transport do |requests, responses|
      now = Time.current
      retry_at = now + 3.hours
      responses.concat([
        [ 429, { "retry-after" => "3600" } ],
        [ 408, { "retry-after" => retry_at.httpdate } ],
        [ 409, { "retry-after" => retry_at.httpdate } ],
        Net::ReadTimeout.new
      ])
      intent = record_redo("Please revise")
      assert_one_redo_push do
        SubmissionGradeNotificationIntent.deliver!(intent.id, now: now)
        perform_enqueued_jobs only: PushNotificationJob
        assert_equal [ "sent", "pending", 1 ], intent.reload.values_at(:status, :email_status, :email_attempts)
        assert_equal now + 1.hour, intent.email_available_at
        SubmissionGradeNotificationIntent.deliver!(intent.id, now: now + 45.minutes)
        assert_equal 1, requests.size

        drain_grade_notifications(now: now + 1.hour)
        assert_equal 2, requests.size
        assert_equal [ 2, retry_at ], intent.reload.values_at(:email_attempts, :email_available_at)
        drain_grade_notifications(now: now + 2.hours)
        assert_equal 2, requests.size
        drain_grade_notifications(now: now + 4.hours)
        assert_equal [ 3, now + 6.hours ], intent.reload.values_at(:email_attempts, :email_available_at)
        [ 7, 8 ].each { |hours| drain_grade_notifications(now: now + hours.hours) }
      end
      assert_equal [ "sent", "failed", 4, "transient" ],
        intent.reload.values_at(:status, :email_status, :email_attempts, :email_error)
      assert_nil intent.email_available_at
      assert_equal 4, requests.size
      assert_equal 1, requests.map { |request| request.fetch(:headers).fetch("Idempotency-Key") }.uniq.size
      assert_equal [ 5 ], requests.pluck(:timeout).uniq
      assert_equal 1, Notification.where(notifiable: @submission, user: @student, school_id: @csg.id).count
    end
  end

  test "the grade drain carries ordered email work over after the shared deadline" do
    with_redo_transport do |requests, responses|
      responses.concat([ 201, 201, 201 ])
      first = record_redo("First")
      second = record_redo("Second", submission: @second_csg_submission)
      third_submission = Submission.create!(user: @student, enrollment: @enrollment, content_block: @batch_block, text: "puts 3")
      third = record_redo("Third", submission: third_submission)
      clock = lambda do
        next 60 if requests.any?
        next 10 if first.reload.status == "sent" && second.reload.status == "pending"
        next 35 if second.status == "sent"

        0
      end
      metrics = { claimed: 0, sent: 0, failed: 0 }

      SubmissionGradeNotificationIntent.drain_pending!(now: Time.current, metrics: metrics, monotonic: clock)

      assert_equal 2, metrics[:sent]
      assert_equal "pending", third.reload.status
      assert_equal "sent", first.reload.email_status
      assert_equal [ "sent", "pending", 0 ], second.reload.values_at(:status, :email_status, :email_attempts)
      assert_equal [ @student.email ], requests.map { |request| JSON.parse(request.fetch(:body)).fetch("to") }

      drain_grade_notifications(now: 1.hour.from_now)
      assert_equal "sent", second.reload.email_status
      assert_equal "sent", third.reload.email_status
      assert_equal [ @student.email, @other_csg_student.email, @student.email ], requests.map { |request| JSON.parse(request.fetch(:body)).fetch("to") }
    end
  end

  test "a newer grade cancels a pending redo retry and only current feedback is emailed" do
    with_redo_transport do |requests, responses|
      responses.concat([ 503, 201 ])
      older = record_redo("Old feedback")
      perform_enqueued_jobs only: SubmissionNotificationJob
      assert_equal "pending", older.reload.email_status

      latest = record_redo("New feedback")
      perform_enqueued_jobs only: SubmissionNotificationJob
      drain_grade_notifications(now: 8.hours.from_now)
      assert_equal "skipped", older.reload.email_status
      assert_equal "sent", latest.reload.email_status
      assert_equal 2, requests.size
      assert_includes JSON.parse(requests.last.fetch(:body)).fetch("html"), "New feedback"
    end
  end

  test "activation respects the school opt-in for GitHub issue delivery even with a verified binding" do
    installation = GithubAppInstallation.create!(
      cohort: @cohort,
      app_id: 12_345,
      installation_id: 99_001,
      account_login: "csg-student",
      account_id: 99_002,
      account_type: "User",
      repository_selection: "selected",
      connection_state: "connected",
      connected_at: Time.current,
      checked_at: Time.current
    )
    GithubRepositoryBinding.create!(
      enrollment: @enrollment,
      github_app_installation: installation,
      full_name: "csg-student/cohort-repo",
      repository_id: 987_654,
      github_user_id: "99002",
      github_username: "csg-student",
      verification_state: "verified",
      verified_at: Time.current,
      checked_at: Time.current
    )
    @cohort.update!(
      settings: @cohort.settings.merge(
        "features" => { "github_sync" => true, "github_app" => true, "github_issue_delivery_v2" => true }
      )
    )
    @submission.update!(github_repository_id: 987_654, commit_sha: "a" * 40, branch: "main", github_code_url: "https://github.com/csg-student/cohort-repo/blob/main/fizzbuzz.rb")

    get "/api/v1/submissions/#{@submission.id}", headers: auth(@instructor, "csg")
    assert_response :ok
    assert_equal false, response.parsed_body.dig("submission", "redo_posts_to_github")

    patch "/api/v1/submissions/#{@submission.id}/grade",
      params: {
        grade: "R",
        feedback: "Please fix edge cases",
        base_submission_updated_at: @submission.updated_at.iso8601(6),
        criterion_results: [ { rubric_criterion_id: @criterion.id, rating: "developing" } ]
      },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :ok
    assert_equal "R", @submission.reload.grade
    assert_equal 0, GithubIssueDelivery.where(submission_id: @submission.id).count
  end

  test "scoped grading_queue and my_work tolerate a missing SchoolSetting row when review SLA is configured" do
    SchoolSetting.delete_all
    @foreign_cohort.update!(review_sla_business_days: 2)

    get "/api/v1/grading_queue", headers: auth(@foreign_admin, "actualize")
    assert_response :ok
    assert_includes response.parsed_body.fetch("submissions").map { |s| s["id"] }, @foreign_submission.id

    get "/api/v1/my_work", headers: auth(@foreign_student, "actualize")
    assert_response :ok
  end

  test "Chicago review ends at local 11:59 PM after both DST changes" do
    @foreign_cohort.update!(review_sla_business_days: 1)
    [
      [ Time.utc(2027, 3, 15, 1), Time.utc(2027, 3, 16, 5), "2027-03-15T23:59:59.999999-05:00" ],
      [ Time.utc(2027, 11, 8, 1), Time.utc(2027, 11, 9, 6), "2027-11-08T23:59:59.999999-06:00" ]
    ].each do |submitted, midnight, expected_by|
      @foreign_submission.update_columns(created_at: submitted)
      travel_to(midnight - 1.second) do
        get "/api/v1/my_work", headers: auth(@foreign_student, "actualize")
        assert_response :ok
        item = response.parsed_body.fetch("my_work").fetch("waiting").find { |row| row["submission_id"] == @foreign_submission.id }
        assert_equal expected_by, item.fetch("expected_review_by")
      end
      [ [ midnight - 1.second, 0 ], [ midnight, 1 ] ].each do |now, count|
        travel_to(now) do
          get "/api/v1/grading_queue", headers: auth(@foreign_admin, "actualize")
          assert_response :ok
          assert_equal count, response.parsed_body.fetch("counts").fetch("overdue")
        end
      end
    end
  end

  test "new schedules inherit Chicago and weekly office hours preserve 6 PM across both DST changes" do
    slot_start = Time.utc(2027, 3, 8, 0)
    office_hour = @foreign_cohort.office_hours.create!(
      title: "Weekly help", starts_at: slot_start, ends_at: slot_start + 1.hour,
      meeting_url: "https://example.test/office-hours", recurrence: :weekly
    )
    config = PrivateMeetingConfig.create!(cohort: @foreign_cohort, instructor: @foreign_instructor)
    assert_equal "America/Chicago", office_hour.reload.timezone
    assert_equal "America/Chicago", config.reload.timezone
    [
      [ Time.utc(2027, 3, 14), Time.utc(2027, 3, 14, 23) ],
      [ Time.utc(2027, 11, 7), Time.utc(2027, 11, 8, 0) ]
    ].each do |from, expected|
      occurrence = office_hour.upcoming_occurrences(limit: 1, from: from).first
      assert_equal expected, occurrence[:starts_at].utc
      assert_equal [ 18, 0 ], [ occurrence[:starts_at].hour, occurrence[:starts_at].min ]
    end
  end

  test "grading_queue, submission_audits, and feedback_snippets scope strictly by school" do
    # Grading queue without cohort_id omits foreign school submissions
    get "/api/v1/grading_queue", headers: auth(@admin, "csg")
    assert_response :ok
    assert_includes response.headers["Cache-Control"].to_s, "no-store"
    ids = response.parsed_body.fetch("submissions").map { |s| s["id"] }
    assert_includes ids, @submission.id
    refute_includes ids, @foreign_submission.id

    get "/api/v1/grading_queue", params: { cohort_id: @foreign_cohort.id }, headers: auth(@admin, "csg")
    assert_response :not_found

    # Submission audits index & update
    get "/api/v1/submission_audits", headers: auth(@admin, "csg")
    assert_response :ok
    blocks = response.parsed_body.fetch("blocks")
    block_ids = blocks.map { |b| b["id"] }
    assert_includes block_ids, @audit_block.id
    refute_includes block_ids, @foreign_block.id

    digest = blocks.find { |b| b["id"] == @audit_block.id }.fetch("content_digest")
    patch "/api/v1/submission_audits/#{@audit_block.id}",
      params: { content_digest: digest },
      headers: auth(@foreign_admin, "csg"), as: :json
    assert_response :forbidden
    refute SubmissionAuditReview.exists?(content_block_id: @audit_block.id)

    patch "/api/v1/submission_audits/#{@audit_block.id}",
      params: { content_digest: digest },
      headers: auth(@admin, "csg"), as: :json
    assert_response :ok
    review = SubmissionAuditReview.find_by!(content_block_id: @audit_block.id)
    assert_equal @admin.id, review.reviewed_by_id
    assert_equal @csg.id, review.school_id
    assert_equal @curriculum.id, review.curriculum_id

    patch "/api/v1/submission_audits/#{@foreign_block.id}",
      params: { content_digest: "deadbeef", status: "verified" },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found

    # Feedback snippets CRUD + use
    foreign_snippet = FeedbackSnippet.create!(school_id: @other.id, created_by: @foreign_admin, title: "Foreign", body: "Other school")
    post "/api/v1/feedback_snippets",
      params: { feedback_snippet: { title: "Nice work", body: "Clear logic" } },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :created
    snippet = FeedbackSnippet.find(response.parsed_body.dig("feedback_snippet", "id"))
    assert_equal @csg.id, snippet.school_id

    get "/api/v1/feedback_snippets", headers: auth(@instructor, "csg")
    assert_response :ok
    snippet_ids = response.parsed_body.fetch("feedback_snippets").map { |s| s["id"] }
    assert_includes snippet_ids, snippet.id
    refute_includes snippet_ids, foreign_snippet.id

    patch "/api/v1/feedback_snippets/#{snippet.id}",
      params: { feedback_snippet: { title: "Updated" } },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :ok

    post "/api/v1/feedback_snippets/#{snippet.id}/use", headers: auth(@instructor, "csg")
    assert_response :ok

    delete "/api/v1/feedback_snippets/#{snippet.id}", headers: auth(@instructor, "csg")
    assert_response :no_content

    # Foreign snippet returns 404 on update, use, destroy
    patch "/api/v1/feedback_snippets/#{foreign_snippet.id}",
      params: { feedback_snippet: { title: "Hijack" } },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found
    post "/api/v1/feedback_snippets/#{foreign_snippet.id}/use", headers: auth(@admin, "csg")
    assert_response :not_found
    delete "/api/v1/feedback_snippets/#{foreign_snippet.id}", headers: auth(@admin, "csg")
    assert_response :not_found
  end

  # =========================================================================
  # 2. LEARNER PROGRESS & PLANS FAMILY
  # =========================================================================

  test "progress, knowledge_check_attempts, weekly_plan, my_work, and personal_pace enforce school boundary and paused CSG rules" do
    # Student updates progress on CSG block -> stamps school_id & curriculum_id
    patch "/api/v1/progress",
      params: { content_block_id: @reading_block.id, status: "in_progress" },
      headers: auth(@student, "csg"), as: :json
    assert_response :ok
    progress = Progress.find_by!(user_id: @student.id, content_block_id: @reading_block.id)
    assert_equal @csg.id, progress.school_id
    assert_equal @curriculum.id, progress.curriculum_id

    # Foreign content block returns 404
    patch "/api/v1/progress",
      params: { content_block_id: @foreign_block.id, status: "in_progress" },
      headers: auth(@student, "csg"), as: :json
    assert_response :not_found

    # Progress index & staff progress/student/:user_id
    get "/api/v1/progress", headers: auth(@student, "csg")
    assert_response :ok
    get "/api/v1/progress/student/#{@student.id}", headers: auth(@instructor, "csg")
    assert_response :ok
    get "/api/v1/progress/student/#{@foreign_student.id}", headers: auth(@admin, "csg")
    assert_response :not_found

    # Knowledge check attempt
    post "/api/v1/knowledge_checks/#{@check.id}/attempts",
      params: { selected_option: 0 },
      headers: auth(@student, "csg"), as: :json
    assert_response :created
    attempt = KnowledgeCheckAttempt.where(user_id: @student.id, knowledge_check_id: @check.id).last
    assert_equal @csg.id, attempt.school_id
    assert_equal @curriculum.id, attempt.curriculum_id

    post "/api/v1/knowledge_checks/#{@foreign_check.id}/attempts",
      params: { selected_option: 0 },
      headers: auth(@student, "csg"), as: :json
    assert_response :not_found

    # Weekly plan & my work (own work only, paused CSG read preserved)
    get "/api/v1/weekly_plan", headers: auth(@student, "csg")
    assert_response :ok
    get "/api/v1/my_work", headers: auth(@student, "csg")
    assert_response :ok
    assert_equal [ @submission.id ], my_work_submission_ids

    get "/api/v1/progress", headers: auth(@paused_student, "csg")
    assert_response :ok
    get "/api/v1/weekly_plan", headers: auth(@paused_student, "csg")
    assert_response :ok
    get "/api/v1/my_work", headers: auth(@paused_student, "csg")
    assert_response :ok
    assert_equal [ @paused_submission.id ], my_work_submission_ids

    patch "/api/v1/progress",
      params: { content_block_id: @reading_block.id, status: "in_progress" },
      headers: auth(@paused_student, "csg"), as: :json
    assert_response :forbidden

    # Personal pace show & update
    get "/api/v1/enrollments/#{@enrollment.id}/pace", headers: auth(@student, "csg")
    assert_response :ok
    get "/api/v1/enrollments/#{@other_csg_enrollment.id}/pace", headers: auth(@student, "csg")
    assert_response :forbidden
    get "/api/v1/enrollments/#{@foreign_enrollment.id}/pace", headers: auth(@admin, "csg")
    assert_response :not_found

    @cohort.update!(course_delivery: "guided", learner_pace_weeks: [ 12 ], settings: { "features" => { "learning_plans" => true } })
    patch "/api/v1/enrollments/#{@enrollment.id}/pace",
      params: { weeks: 12 },
      headers: auth(@student, "csg"), as: :json
    assert_response :ok
    assert_equal 12, response.parsed_body.dig("personal_pace", "weeks")
    patch "/api/v1/enrollments/#{@foreign_enrollment.id}/pace",
      params: { weeks: 12 },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found
  end

  test "progress is refused if the enrollment expires while the write waits for its lock" do
    started = Time.current.change(usec: 0)
    @enrollment.update_columns(access_expires_at: started + 1.minute)
    expired_at_lock = false
    expire_on_enrollment_lock = lambda do |_, _, _, _, query|
      next if expired_at_lock || !query.fetch(:sql).match?(/FROM "enrollments".*FOR UPDATE/m)

      travel_to(started + 2.minutes)
      expired_at_lock = true
    end

    travel_to(started)
    ActiveSupport::Notifications.subscribed(expire_on_enrollment_lock, "sql.active_record") do
      assert_no_difference -> { Progress.where(user: @student, content_block: @reading_block).count } do
        patch "/api/v1/progress",
          params: { content_block_id: @reading_block.id, status: "in_progress" },
          headers: auth(@student, "csg"), as: :json
      end
    end
    assert expired_at_lock
    assert_response :forbidden
  ensure
    travel_back
  end

  test "enrollment_restarts, learner_extensions, and learning_plans scope by school" do
    # Learner extensions index, create, update, destroy
    get "/api/v1/enrollments/#{@enrollment.id}/extensions", headers: auth(@instructor, "csg")
    assert_response :ok
    get "/api/v1/enrollments/#{@foreign_enrollment.id}/extensions", headers: auth(@admin, "csg")
    assert_response :not_found

    @cohort.cohort_module_submission_windows.create!(
      curriculum_module: @module, week_number: 1,
      submissions_close_at: 2.days.from_now, created_by: @admin, updated_by: @admin
    )

    post "/api/v1/enrollments/#{@enrollment.id}/extensions",
      params: { scope: "lesson", lesson_id: @lesson.id, submissions_close_at: 5.days.from_now.iso8601, reason: "Illness" },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :ok
    ext = LearnerExtension.find(response.parsed_body.dig("extensions", 0, "id"))
    assert_equal @csg.id, ext.school_id
    assert_equal @curriculum.id, ext.curriculum_id

    patch "/api/v1/enrollments/#{@enrollment.id}/extensions/#{ext.id}",
      params: { submissions_close_at: 7.days.from_now.iso8601, reason: "Extended illness", granted_by_id: @foreign_admin.id },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :ok

    patch "/api/v1/enrollments/#{@enrollment.id}/extensions/#{ext.id}",
      params: { submissions_close_at: 8.days.from_now.iso8601, reason: "Foreign grant" },
      headers: auth(@foreign_instructor, "csg"), as: :json
    assert_response :forbidden
    assert_equal @instructor.id, ext.reload.granted_by_id
    assert_equal "Extended illness", ext.reason

    delete "/api/v1/enrollments/#{@enrollment.id}/extensions/#{ext.id}",
      params: { reason: "Completed early" },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :ok

    # Foreign lesson and foreign module return identical status and body as missing IDs (no existence oracle)
    post "/api/v1/enrollments/#{@enrollment.id}/extensions",
      params: { scope: "lesson", lesson_id: @foreign_lesson.id, submissions_close_at: 5.days.from_now.iso8601, reason: "Cross school" },
      headers: auth(@admin, "csg"), as: :json
    foreign_lesson_status = response.status
    foreign_lesson_body = response.body

    post "/api/v1/enrollments/#{@enrollment.id}/extensions",
      params: { scope: "lesson", lesson_id: 999_999_999, submissions_close_at: 5.days.from_now.iso8601, reason: "Missing" },
      headers: auth(@admin, "csg"), as: :json
    assert_equal 404, foreign_lesson_status
    assert_equal [ response.status, response.body ], [ foreign_lesson_status, foreign_lesson_body ]

    post "/api/v1/enrollments/#{@enrollment.id}/extensions",
      params: { scope: "module", module_id: @foreign_module.id, week_number: 1, submissions_close_at: 5.days.from_now.iso8601, reason: "Cross school mod" },
      headers: auth(@admin, "csg"), as: :json
    foreign_module_status = response.status
    foreign_module_body = response.body

    post "/api/v1/enrollments/#{@enrollment.id}/extensions",
      params: { scope: "module", module_id: 999_999_999, week_number: 1, submissions_close_at: 5.days.from_now.iso8601, reason: "Missing mod" },
      headers: auth(@admin, "csg"), as: :json
    assert_equal 404, foreign_module_status
    assert_equal [ response.status, response.body ], [ foreign_module_status, foreign_module_body ]

    # Learning plans show & update
    get "/api/v1/enrollments/#{@enrollment.id}/learning_plan", headers: auth(@instructor, "csg")
    assert_response :ok
    get "/api/v1/enrollments/#{@foreign_enrollment.id}/learning_plan", headers: auth(@admin, "csg")
    assert_response :not_found

    patch "/api/v1/enrollments/#{@enrollment.id}/learning_plan",
      params: {
        learning_plan: {
          active: true,
          title: "Catch up plan",
          description: "Complete Week 1",
          change_summary: "Initial plan"
        }
      },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :ok
    plan = LearningPlan.find_by!(enrollment_id: @enrollment.id)
    assert_equal @csg.id, plan.school_id
    assert_equal @csg.id, plan.revisions.last.school_id

    # Enrollment restart (admin only, foreign enrollment 404)
    post "/api/v1/enrollments/#{@foreign_enrollment.id}/restart",
      params: { confirmation: "restart", restart_version: @foreign_enrollment.restart_version, reason: "Test" },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found

    post "/api/v1/enrollments/#{@other_csg_enrollment.id}/restart",
      params: { confirmation: "restart", restart_version: @other_csg_enrollment.restart_version, reason: "Fresh start" },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :forbidden

    post "/api/v1/enrollments/#{@other_csg_enrollment.id}/restart",
      params: { confirmation: @other_csg_student.email, restart_version: @other_csg_enrollment.restart_version, reason: "Fresh start" },
      headers: auth(@admin, "csg"), as: :json
    assert_response :created
    restart = EnrollmentRestart.where(enrollment_id: @other_csg_enrollment.id).last
    assert_equal @csg.id, restart.school_id
  end

  # =========================================================================
  # 3. SUPPORT FAMILY
  # =========================================================================

  test "help_requests, replies, interventions, notes, recovery_plans, check_ins, nudges, and support_queue scope by school" do
    # Seed foreign support rows to verify admin listings omit them even when cohort_id is omitted
    foreign_hr = HelpRequest.create!(
      student: @foreign_student, cohort: @foreign_cohort,
      context_type: :lesson, context_id: @foreign_lesson.id, context_label: @foreign_lesson.title,
      context_path: "/lessons/#{@foreign_lesson.id}", category: :concept, message: "Foreign help"
    )
    foreign_intervention = Intervention.create!(
      enrollment: @foreign_enrollment, help_request: foreign_hr, owner: @foreign_admin,
      created_by: @foreign_admin, trigger_type: :manual, status: :open, next_follow_up_at: 3.days.from_now
    )
    foreign_plan = RecoveryPlan.create!(
      enrollment: @foreign_enrollment, intervention: foreign_intervention, owner: @foreign_admin,
      created_by: @foreign_admin, source: :manual, target_pace: "1w", required_scope: "Core", next_check_in_at: 3.days.from_now
    )

    # Verify SchoolRecipients excludes cross-school global admins
    csg_ctx = SchoolContext.resolve(user: @admin, selector: "csg")
    csg_recipients = SchoolRecipients.cohort_staff(school: csg_ctx, cohort: @cohort).pluck(:id)
    assert_includes csg_recipients, @admin.id
    assert_includes csg_recipients, @instructor.id
    refute_includes csg_recipients, @foreign_admin.id
    refute_includes csg_recipients, @dual_role.id

    # Help request create (student in CSG) -> stamps school_id; foreign lesson rejected
    post "/api/v1/help_requests",
      params: {
        help_request: {
          cohort_id: @cohort.id, context_type: "lesson", context_id: @lesson.id,
          category: "concept", urgency: "normal", message: "Stuck on loops"
        }
      },
      headers: auth(@student, "csg"), as: :json
    assert_response :created
    hr = HelpRequest.find(response.parsed_body.dig("help_request", "id"))
    assert_equal @csg.id, hr.school_id

    post "/api/v1/help_requests",
      params: {
        help_request: {
          cohort_id: @foreign_cohort.id, context_type: "lesson", context_id: @foreign_lesson.id,
          category: "concept", message: "Cross school"
        }
      },
      headers: auth(@student, "csg"), as: :json
    assert_includes [ 403, 404, 422 ], response.status

    # Help requests index without cohort_id omits foreign_hr; staff gets Cache-Control: no-store
    get "/api/v1/help_requests", headers: auth(@admin, "csg")
    assert_response :ok
    assert_includes response.headers["Cache-Control"].to_s, "no-store"
    hr_ids = response.parsed_body.fetch("help_requests").map { |r| r["id"] }
    assert_includes hr_ids, hr.id
    refute_includes hr_ids, foreign_hr.id

    get "/api/v1/help_requests/#{hr.id}", headers: auth(@student, "csg")
    assert_response :ok
    get "/api/v1/help_requests/#{foreign_hr.id}", headers: auth(@admin, "csg")
    assert_response :not_found

    # Help request reply & update
    post "/api/v1/help_requests/#{hr.id}/replies",
      params: { reply: { body: "Try a while loop first" } },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :created
    assert_equal @csg.id, hr.replies.last.school_id

    post "/api/v1/help_requests/#{foreign_hr.id}/replies",
      params: { reply: { body: "Foreign hijack" } },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found

    owner_before = hr.reload.owner_id
    patch "/api/v1/help_requests/#{hr.id}",
      params: { help_request: { status: "acknowledged" } },
      headers: auth(@foreign_admin, "csg"), as: :json
    assert_response :forbidden
    assert_equal owner_before, hr.reload.owner_id

    patch "/api/v1/help_requests/#{hr.id}",
      params: { help_request: { status: "acknowledged", owner_id: @foreign_admin.id } },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :ok
    assert_equal @instructor.id, hr.reload.owner_id

    # Interventions create, index (no cohort filter), show, update, notes
    post "/api/v1/interventions",
      params: {
        intervention: {
          enrollment_id: @enrollment.id, help_request_id: hr.id,
          trigger_type: "manual", owner_id: @instructor.id, action_summary: "Check in"
        }
      },
      headers: auth(@admin, "csg"), as: :json
    assert_response :created
    intervention = Intervention.find(response.parsed_body.dig("intervention", "id"))
    assert_equal @csg.id, intervention.school_id

    # Cross-school owner / enrollment / help_request rejected
    post "/api/v1/interventions",
      params: {
        intervention: {
          enrollment_id: @other_csg_enrollment.id, trigger_type: "manual", owner_id: @foreign_admin.id
        }
      },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found

    post "/api/v1/interventions",
      params: {
        intervention: {
          enrollment_id: @other_csg_enrollment.id, help_request_id: foreign_hr.id, trigger_type: "manual"
        }
      },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found

    get "/api/v1/interventions", headers: auth(@admin, "csg")
    assert_response :ok
    assert_includes response.headers["Cache-Control"].to_s, "no-store"
    int_ids = response.parsed_body.fetch("interventions").map { |i| i["id"] }
    assert_includes int_ids, intervention.id
    refute_includes int_ids, foreign_intervention.id

    get "/api/v1/interventions/#{intervention.id}", headers: auth(@instructor, "csg")
    assert_response :ok
    get "/api/v1/interventions/#{foreign_intervention.id}", headers: auth(@admin, "csg")
    assert_response :not_found

    patch "/api/v1/interventions/#{intervention.id}",
      params: { intervention: { status: "monitoring", action_summary: "Met with student" } },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :ok

    patch "/api/v1/interventions/#{intervention.id}",
      params: { intervention: { owner_id: @foreign_admin.id } },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found
    assert_equal @instructor.id, intervention.reload.owner_id

    post "/api/v1/interventions/#{intervention.id}/notes",
      params: { note: { body: "Good progress" } },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :created
    assert_equal @csg.id, intervention.notes.last.school_id

    post "/api/v1/interventions/#{foreign_intervention.id}/notes",
      params: { note: { body: "Hijack" } },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found

    # Recovery plans create, index (no cohort filter), show, update, check_ins
    post "/api/v1/recovery_plans",
      params: {
        recovery_plan: {
          enrollment_id: @enrollment.id, intervention_id: intervention.id,
          source: "manual", owner_id: @instructor.id, target_pace: "1w", required_scope: "Week 1"
        }
      },
      headers: auth(@admin, "csg"), as: :json
    assert_response :created
    rp = RecoveryPlan.find(response.parsed_body.dig("recovery_plan", "id"))
    assert_equal @csg.id, rp.school_id

    post "/api/v1/recovery_plans",
      params: {
        recovery_plan: {
          enrollment_id: @other_csg_enrollment.id, intervention_id: foreign_intervention.id,
          source: "manual", target_pace: "1w", required_scope: "Week 1"
        }
      },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found

    get "/api/v1/recovery_plans", headers: auth(@admin, "csg")
    assert_response :ok
    assert_includes response.headers["Cache-Control"].to_s, "no-store"
    rp_ids = response.parsed_body.fetch("recovery_plans").map { |p| p["id"] }
    assert_includes rp_ids, rp.id
    refute_includes rp_ids, foreign_plan.id

    get "/api/v1/recovery_plans/#{rp.id}", headers: auth(@instructor, "csg")
    assert_response :ok
    get "/api/v1/recovery_plans/#{foreign_plan.id}", headers: auth(@admin, "csg")
    assert_response :not_found

    patch "/api/v1/recovery_plans/#{rp.id}",
      params: { recovery_plan: { target_pace: "2w" } },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :ok

    patch "/api/v1/recovery_plans/#{rp.id}",
      params: { recovery_plan: { owner_id: @foreign_admin.id } },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found
    assert_equal @instructor.id, rp.reload.owner_id

    post "/api/v1/recovery_plans/#{rp.id}/check_ins",
      params: { check_in: { body: "On track" } },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :created
    assert_equal @csg.id, rp.check_ins.last.school_id

    post "/api/v1/recovery_plans/#{foreign_plan.id}/check_ins",
      params: { check_in: { body: "Hijack" } },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found

    # Learner nudges index
    nudge = LearnerNudge.create!(
      enrollment: @enrollment, kind: "due_soon", threshold: "week_1", key: "n1",
      event_at: Time.current, school_date: Date.current, title: "Check in", path: "/my-work"
    )
    assert_equal @csg.id, nudge.school_id
    get "/api/v1/enrollments/#{@enrollment.id}/nudges", headers: auth(@instructor, "csg")
    assert_response :ok
    get "/api/v1/enrollments/#{@foreign_enrollment.id}/nudges", headers: auth(@admin, "csg")
    assert_response :not_found

    # Support queue without cohort filter omits foreign school rows
    get "/api/v1/support_queue", headers: auth(@admin, "csg")
    assert_response :ok
    assert_includes response.headers["Cache-Control"].to_s, "no-store"
    queue = response.parsed_body.fetch("support_queue")
    queue_hr_ids = queue.fetch("help_requests").pluck("id")
    assert_includes queue_hr_ids, hr.id
    refute_includes queue_hr_ids, foreign_hr.id
    assert_equal true, queue.fetch("interventions").find { |item| item["id"] == intervention.id }.fetch("owner_valid")
    assert_equal true, queue.fetch("recovery_plans").find { |item| item["id"] == rp.id }.fetch("owner_valid")

    @cohort.cohort_instructor_assignments.find_by!(user: @instructor).destroy!
    get "/api/v1/support_queue", headers: auth(@admin, "csg")
    assert_response :ok
    queue = response.parsed_body.fetch("support_queue")
    assert_equal false, queue.fetch("interventions").find { |item| item["id"] == intervention.id }.fetch("owner_valid")
    assert_equal false, queue.fetch("recovery_plans").find { |item| item["id"] == rp.id }.fetch("owner_valid")
  end

  test "support adopts existing untagged notices and closes requests after the owner loses membership" do
    help_request = HelpRequest.create!(student: @student, cohort: @cohort, owner: @instructor, context_type: :lesson,
      context_id: @lesson.id, context_label: @lesson.title, context_path: "/lessons/#{@lesson.id}",
      category: :concept, urgency: :normal, message: "Help with this exercise")
    intervention = Intervention.create!(enrollment: @enrollment, owner: @instructor, created_by: @admin,
      trigger_type: :manual, next_follow_up_at: 1.day.from_now)
    request_notice = Notification.create!(notifiable: help_request, user: @student, notification_type: :help_request, title: "Legacy help", path: "/help")
    intervention_notice = Notification.create!(notifiable: intervention, user: @instructor, notification_type: :intervention, title: "Legacy follow-up", path: "/admin/interventions")

    assert_equal [ request_notice.id ], NotificationDeliveryService.help_request_changed(help_request, push: false).map(&:id)
    assert_equal [ intervention_notice.id ], NotificationDeliveryService.intervention_follow_up_due(intervention, push: false).map(&:id)
    assert_equal @csg.id, request_notice.reload.school_id
    assert_equal @csg.id, intervention_notice.reload.school_id

    @csg.school_memberships.find_by!(user: @instructor).update!(state: :revoked)
    patch "/api/v1/help_requests/#{help_request.id}",
      params: { help_request: { status: "canceled" } },
      headers: auth(@student, "csg"), as: :json
    assert_response :ok
    assert help_request.reload.status_canceled?
    assert_equal @instructor.id, help_request.owner_id
  end

  # =========================================================================
  # 4. MEETINGS FAMILY + SCHOOL TIME ZONES
  # =========================================================================

  test "a meeting config keeps a revoked host and can be disabled, but cannot be re-enabled without an eligible host" do
    config = PrivateMeetingConfig.create!(cohort: @cohort, instructor: @instructor, enabled: true)
    @csg.school_memberships.find_by!(user: @instructor).update!(state: :revoked)

    config.update!(enabled: false)
    assert_equal [ false, @instructor.id ], config.reload.values_at(:enabled, :instructor_id)
    refute config.update(enabled: true)
    assert_includes config.errors[:instructor], "must be an instructor or admin"
  end

  test "tagged attribution rejects a foreign-only user even when model validation is bypassed" do
    assert_raises ActiveRecord::InvalidForeignKey do
      Submission.transaction(requires_new: true) do
        @submission.update_columns(graded_by_id: @foreign_admin.id)
      end
    end
    assert_nil @submission.reload.graded_by_id

    @submission.update_columns(graded_by_id: @instructor.id)
    @csg.school_memberships.find_by!(user: @instructor).update!(state: :revoked)
    assert_equal @instructor.id, @submission.reload.graded_by_id
  end

  test "office_hours, staff_private_meeting_configs/slots/meetings, and private_meetings scope by school and use school time zone" do
    # DB defaults remain Pacific/Guam (not altered in Wave 2 PR 4)
    assert_equal "Pacific/Guam", OfficeHour.columns_hash.fetch("timezone").default
    assert_equal "Pacific/Guam", PrivateMeetingConfig.columns_hash.fetch("timezone").default

    # Office hours in non-CSG school (Actualize -> America/Chicago) vs CSG (Pacific/Guam)
    oh_start = 2.days.from_now.change(sec: 0)
    post "/api/v1/cohorts/#{@foreign_cohort.id}/office_hours",
      params: { title: "Actualize OH", starts_at: oh_start.iso8601, ends_at: (oh_start + 1.hour).iso8601, meeting_url: "https://example.com/act-oh" },
      headers: auth(@foreign_admin, "actualize"), as: :json
    assert_response :created
    foreign_oh = OfficeHour.find(response.parsed_body.dig("office_hour", "id"))
    assert_equal @other.id, foreign_oh.school_id
    assert_equal "America/Chicago", foreign_oh.timezone

    post "/api/v1/cohorts/#{@cohort.id}/office_hours",
      params: { title: "CSG OH", starts_at: oh_start.iso8601, ends_at: (oh_start + 1.hour).iso8601, meeting_url: "https://example.com/csg-oh" },
      headers: auth(@admin, "csg"), as: :json
    assert_response :created
    csg_oh = OfficeHour.find(response.parsed_body.dig("office_hour", "id"))
    assert_equal @csg.id, csg_oh.school_id
    assert_equal "Pacific/Guam", csg_oh.timezone

    get "/api/v1/cohorts/#{@cohort.id}/office_hours", headers: auth(@student, "csg")
    assert_response :ok
    get "/api/v1/cohorts/#{@foreign_cohort.id}/office_hours", headers: auth(@admin, "csg")
    assert_response :not_found

    patch "/api/v1/cohorts/#{@cohort.id}/office_hours/#{csg_oh.id}",
      params: { title: "CSG OH Updated" },
      headers: auth(@admin, "csg"), as: :json
    assert_response :ok
    delete "/api/v1/cohorts/#{@cohort.id}/office_hours/#{csg_oh.id}", headers: auth(@admin, "csg")
    assert_response :no_content

    # Private meeting configs: non-CSG school defaults timezone to America/Chicago
    post "/api/v1/staff/private_meeting_configs",
      params: { cohort_id: @foreign_cohort.id, instructor_id: @foreign_instructor.id, enabled: true, duration_minutes: 30 },
      headers: auth(@foreign_admin, "actualize"), as: :json
    assert_response :created
    foreign_cfg = PrivateMeetingConfig.find_by!(cohort_id: @foreign_cohort.id)
    assert_equal @other.id, foreign_cfg.school_id
    assert_equal "America/Chicago", foreign_cfg.timezone

    post "/api/v1/staff/private_meeting_configs",
      params: { cohort_id: @cohort.id, instructor_id: @instructor.id, enabled: true, duration_minutes: 30 },
      headers: auth(@admin, "csg"), as: :json
    assert_response :created
    csg_cfg = PrivateMeetingConfig.find_by!(cohort_id: @cohort.id)
    assert_equal @csg.id, csg_cfg.school_id
    assert_equal "Pacific/Guam", csg_cfg.timezone

    # Cross-school instructor rejected on config create
    post "/api/v1/staff/private_meeting_configs",
      params: { cohort_id: @cohort.id, instructor_id: @foreign_instructor.id, enabled: true },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found

    # Staff slots create + destroy
    slot_start = 3.days.from_now.change(min: 0, sec: 0)
    post "/api/v1/staff/private_meeting_slots",
      params: { cohort_id: @cohort.id, starts_at: slot_start.iso8601 },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :created
    slot = PrivateMeetingSlot.find(response.parsed_body.dig("slots", 0, "id"))
    assert_equal @csg.id, slot.school_id
    assert_equal @cohort.id, slot.cohort_id

    post "/api/v1/staff/private_meeting_slots",
      params: { cohort_id: @cohort.id, starts_at: (slot_start + 2.hours).iso8601 },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :created
    second_slot = PrivateMeetingSlot.find(response.parsed_body.dig("slots", 0, "id"))

    post "/api/v1/staff/private_meeting_slots",
      params: { cohort_id: @foreign_cohort.id, starts_at: slot_start.iso8601 },
      headers: auth(@foreign_instructor, "actualize"), as: :json
    assert_response :created
    foreign_slot = PrivateMeetingSlot.find(response.parsed_body.dig("slots", 0, "id"))
    assert_equal @other.id, foreign_slot.school_id
    assert_equal @foreign_cohort.id, foreign_slot.cohort_id

    delete "/api/v1/staff/private_meeting_slots/#{foreign_slot.id}", headers: auth(@admin, "csg")
    assert_response :not_found

    # Student private meetings: index, create (book), update (reschedule), destroy (cancel)
    get "/api/v1/private_meetings", headers: auth(@student, "csg")
    assert_response :ok
    available_slot_ids = response.parsed_body.fetch("cohorts", []).flat_map { |c| c.fetch("slots", []).map { |s| s["id"] } }
    assert_includes available_slot_ids, slot.id
    refute_includes available_slot_ids, foreign_slot.id

    # Foreign slot booking returns 404
    post "/api/v1/private_meetings",
      params: { slot_id: foreign_slot.id },
      headers: auth(@student, "csg"), as: :json
    assert_response :not_found

    # Paused CSG enrollment blocked from booking
    post "/api/v1/private_meetings",
      params: { slot_id: slot.id },
      headers: auth(@paused_student, "csg"), as: :json
    assert_response :unprocessable_entity

    # Active CSG student books slot -> stamps school_id on booking and event
    post "/api/v1/private_meetings",
      params: { slot_id: slot.id },
      headers: auth(@student, "csg"), as: :json
    assert_response :created
    booking = PrivateMeetingBooking.find(response.parsed_body.dig("booking", "id"))
    assert_equal @csg.id, booking.school_id
    assert_equal @csg.id, booking.private_meeting_booking_events.last.school_id

    # Reschedule to second_slot
    patch "/api/v1/private_meetings/#{booking.id}",
      params: { slot_id: second_slot.id },
      headers: auth(@student, "csg"), as: :json
    assert_response :ok
    assert_equal second_slot.id, booking.reload.private_meeting_slot_id

    # Foreign student books foreign slot
    post "/api/v1/private_meetings",
      params: { slot_id: foreign_slot.id },
      headers: auth(@foreign_student, "actualize"), as: :json
    assert_response :created
    foreign_booking = PrivateMeetingBooking.find(response.parsed_body.dig("booking", "id"))

    # Staff private meetings index without cohort_id omits foreign booking AND foreign admin from admin_contacts
    get "/api/v1/staff/private_meetings", headers: auth(@admin, "csg")
    assert_response :ok
    assert_includes response.headers["Cache-Control"].to_s, "no-store"
    booking_ids = response.parsed_body.fetch("cohorts", []).flat_map { |c| c.fetch("bookings", []).map { |b| b["id"] } }
    assert_includes booking_ids, booking.id
    refute_includes booking_ids, foreign_booking.id

    get "/api/v1/staff/private_meetings", headers: auth(@instructor, "csg")
    assert_response :ok
    admin_contact_ids = response.parsed_body.fetch("admin_contacts", []).map { |c| c["id"] }
    assert_includes admin_contact_ids, @admin.id
    refute_includes admin_contact_ids, @foreign_admin.id
    refute_includes admin_contact_ids, @dual_role.id

    # Staff update booking zoom_url; foreign booking 404
    patch "/api/v1/staff/private_meetings/#{booking.id}",
      params: { zoom_url: "https://zoom.us/j/updated" },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :ok
    patch "/api/v1/staff/private_meetings/#{foreign_booking.id}",
      params: { zoom_url: "https://zoom.us/j/hijack" },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found

    # Revoking the host instructor's membership blocks new bookings and reschedules,
    # while keeping existing confirmed bookings visible and cancellable without notifying the revoked host.
    third_slot = csg_cfg.private_meeting_slots.create!(
      instructor: @instructor,
      starts_at: slot_start + 4.hours,
      ends_at: slot_start + 4.hours + csg_cfg.duration_minutes.minutes
    )
    @csg.school_memberships.find_by!(user: @instructor).update!(state: :revoked)

    # New booking blocked for another active student
    post "/api/v1/private_meetings",
      params: { slot_id: slot.id },
      headers: auth(@other_csg_student, "csg"), as: :json
    assert_response :unprocessable_entity

    # Reschedule blocked for student AND admin
    patch "/api/v1/private_meetings/#{booking.id}",
      params: { slot_id: third_slot.id },
      headers: auth(@student, "csg"), as: :json
    assert_response :unprocessable_entity

    patch "/api/v1/staff/private_meetings/#{booking.id}",
      params: { slot_id: third_slot.id },
      headers: auth(@admin, "csg"), as: :json
    assert_response :unprocessable_entity

    # Existing confirmed booking remains visible to the learner, with booking disabled
    get "/api/v1/private_meetings", headers: auth(@student, "csg")
    assert_response :ok
    cohort_payload = response.parsed_body.fetch("cohorts").find { |c| c["id"] == @cohort.id }
    assert_equal false, cohort_payload["booking_enabled"]
    assert_empty cohort_payload["slots"]
    assert_includes cohort_payload.fetch("bookings").map { |b| b["id"] }, booking.id

    # Learner can still cancel existing booking; revoked instructor receives no notification
    instructor_notifications_before = Notification.where(user: @instructor).count
    delete "/api/v1/private_meetings/#{booking.id}", headers: auth(@student, "csg")
    assert_response :ok
    assert_equal "canceled", booking.reload.status
    assert_equal instructor_notifications_before, Notification.where(user: @instructor).count

    # Admin can still delete unused slot
    delete "/api/v1/staff/private_meeting_slots/#{slot.id}", headers: auth(@admin, "csg")
    assert_response :no_content
  end

  private

  def my_work_submission_ids
    work = response.parsed_body.fetch("my_work")
    work.values_at("needs_you", "waiting", "graded").flatten.pluck("submission_id")
  end

  def record_redo(feedback, submission: @submission)
    patch "/api/v1/submissions/#{submission.id}/grade",
      params: { grade: "R", feedback: feedback, base_submission_updated_at: submission.reload.updated_at.iso8601(6) },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :ok
    SubmissionGradeNotificationIntent.find_by!(submission_id: submission.id, grade_version: submission.reload.graded_at.iso8601(6))
  end

  def assert_one_redo_push
    pushes = []
    original = WebPushNotificationService.method(:submission_changed)
    WebPushNotificationService.define_singleton_method(:submission_changed) do |submission, notifications|
      pushes << [ submission.id, notifications.pluck(:user_id) ]
    end

    yield
    perform_enqueued_jobs only: PushNotificationJob
    assert_equal [ [ @submission.id, [ @student.id ] ] ], pushes
  ensure
    WebPushNotificationService.define_singleton_method(:submission_changed, original)
  end

  def with_redo_transport
    previous_key = ENV["RESEND_API_KEY"]
    previous_sender = ENV["RESEND_FROM_EMAIL"]
    ENV["RESEND_API_KEY"] = "re_test"
    ENV["RESEND_FROM_EMAIL"] = "CSG <notifications@codeschoolofguam.com>"
    original = HTTParty.method(:post)
    requests = []
    responses = []
    fixture_transaction_depth = ActiveRecord::Base.connection.open_transactions
    check_transaction = -> { assert_equal fixture_transaction_depth, ActiveRecord::Base.connection.open_transactions }
    HTTParty.define_singleton_method(:post) do |_url, **options|
      check_transaction.call
      requests << options
      result = responses.shift
      raise result if result.is_a?(Exception)

      code, headers, body = Array(result)
      Struct.new(:code, :parsed_response, :headers).new(code, body || { "id" => "email-receipt" }, headers || {})
    end
    yield requests, responses
  ensure
    HTTParty.define_singleton_method(:post, original)
    ENV["RESEND_API_KEY"] = previous_key
    ENV["RESEND_FROM_EMAIL"] = previous_sender
  end

  def with_grade_enqueue_failure
    original = SubmissionNotificationJob.method(:perform_later)
    SubmissionNotificationJob.define_singleton_method(:perform_later) { |*, **| raise "queue unavailable" }
    yield
  ensure
    SubmissionNotificationJob.define_singleton_method(:perform_later, original)
  end

  def drain_grade_notifications(now: Time.current)
    task = ScheduledTick::TASKS.find { |entry| entry.name == "submission_grade_notifications" }
    assert ScheduledTick.new(now: now, tasks: [ task ], dry_run: false).call
  end

  def auth(user, school_slug = nil)
    headers = { "Authorization" => "Bearer #{user.clerk_id}" }
    headers["X-School-Slug"] = school_slug if school_slug
    headers
  end
end
