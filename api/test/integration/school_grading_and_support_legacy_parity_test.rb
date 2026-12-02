require "test_helper"

# Captured on origin/main at 2849eed4fc3bc5baa3279874070bc6227fe46f90.
# To regenerate, fetch origin and export that pinned main commit into a
# disposable scratch directory (git archive 2849eed4fc3bc5baa3279874070bc6227fe46f90 api docs
# | tar -x -C "$scratch"), copy this test to the same path inside "$scratch/api",
# assert and print both DATABASE_URL and PRIMARY_DATABASE_URL for a unique local test DB, then run
# RAILS_ENV=test bin/rails db:schema:load and:
# CAPTURE_GRADING_AND_SUPPORT_GOLDENS=/absolute/path/to/school_grading_and_support_legacy.json \
#   bin/rails test test/integration/school_grading_and_support_legacy_parity_test.rb
# Point the output at api/test/fixtures in the PR worktree, update the baseline
# SHA above, and drop the disposable database. CI reads the committed fixture.
class SchoolGradingAndSupportLegacyParityTest < ActionDispatch::IntegrationTest
  setup do
    @activation = ENV.delete("ACTIVE_SCHOOL_SLUGS")
    @old_details = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      user = User.find_by!(clerk_id: token)
      { "sub" => token, "email" => user.email, "iss" => "https://test.clerk.invalid" }
    end
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @old_details
    ClerkAuth.define_singleton_method(:verify, @verify)
  end

  test "flag-off CSG grading, learner work, support, and meeting bytes survive equivalent memberships, other-school roles and stale selectors" do
    travel_to Time.utc(2026, 11, 29, 10) do
      school = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
      admin = User.create!(id: 41001, email: "parity-g-admin@example.test", clerk_id: "parity-g-admin", role: :admin, first_name: "CSG", last_name: "Admin")
      teacher = User.create!(id: 41002, email: "parity-g-teacher@example.test", clerk_id: "parity-g-teacher", role: :instructor, first_name: "CSG", last_name: "Inst")
      student = User.create!(id: 41003, email: "parity-g-student@example.test", clerk_id: "parity-g-student", role: :student, first_name: "CSG", last_name: "Student")
      student2 = User.create!(id: 41004, email: "parity-g-student2@example.test", clerk_id: "parity-g-student2", role: :student, first_name: "CSG", last_name: "StudentTwo")
      other_only = User.create!(id: 41005, email: "parity-g-other@example.test", clerk_id: "parity-g-other", role: :instructor, first_name: "Other", last_name: "Inst")
      other = School.create!(id: 42501, name: "Other school", slug: "other", time_zone: "UTC")
      other.school_memberships.create!(user: other_only, role: :instructor, state: :active)

      curriculum = Curriculum.create!(id: 41101, name: "CSG Grading Parity Curriculum", status: :active)
      mod = curriculum.modules.create!(id: 41201, name: "Week One", position: 0, day_offset: 0, schedule_days: "daily")
      lesson = mod.all_lessons.create!(id: 41301, title: "Parity Lesson", lesson_type: :exercise, position: 0, release_day: 0, published: true)
      rubric = curriculum.rubrics.create!(
        id: 41401,
        title: "Parity Rubric",
        rubric_criteria_attributes: [ { title: "Clarity", description: "Clear code", position: 0 } ]
      )
      criterion = rubric.rubric_criteria.sole
      criterion.update_columns(id: 41402)
      ex_block = lesson.content_blocks.create!(
        id: 41501, block_type: :exercise, position: 0, title: "FizzBuzz",
        body: "Write FizzBuzz", filename: "fb.rb", submission_type: :text_submission, rubric: rubric
      )
      batch_block = lesson.content_blocks.create!(
        id: 41502, block_type: :exercise, position: 1, title: "Batch Drill",
        body: "Quick drill", filename: "drill.rb", submission_type: :text_submission
      )
      read_block = lesson.content_blocks.create!(
        id: 41503, block_type: :text, position: 2, title: "Reading", body: "Read this"
      )
      lesson.content_blocks.create!(
        id: 41504, block_type: :exercise, position: 3, title: "Audit Target",
        body: "Create a new repo and submit your GitHub link", submission_type: :manual_complete
      )
      check_block = lesson.content_blocks.create!(id: 41505, block_type: :checkpoint, position: 4, title: "Quick Check")
      kc = check_block.create_knowledge_check!(
        id: 41601, prompt: "2+2?", options: %w[3 4], correct_option: 1, explanation: "Four"
      )

      cohort = Cohort.create!(id: 41701, name: "CSG Parity Cohort", curriculum: curriculum, start_date: Date.new(2026, 11, 24), status: :active)
      cohort.cohort_instructor_assignments.create!(id: 41751, user: teacher)
      enrollment = cohort.enrollments.create!(id: 41801, user: student, status: :active)
      enrollment.mark_joined!
      enrollment.module_assignments.create!(id: 41851, curriculum_module: mod, unlocked: true)
      enrollment2 = cohort.enrollments.create!(id: 41802, user: student2, status: :active)
      enrollment2.mark_joined!
      enrollment2.module_assignments.create!(id: 41852, curriculum_module: mod, unlocked: true)
      cohort.cohort_module_submission_windows.create!(
        id: 41881, curriculum_module: mod, week_number: 1,
        submissions_close_at: Time.utc(2026, 12, 2, 10, 0, 0), created_by: admin, updated_by: admin
      )

      # The submissions index sorts on created_at alone.
      sub = Submission.create!(id: 41901, user: student, enrollment: enrollment, content_block: ex_block, text: "puts 'fb'", created_at: 2.minutes.ago)
      batch_sub = Submission.create!(id: 41902, user: student, enrollment: enrollment, content_block: batch_block, text: "puts 1", created_at: 1.minute.ago)
      stagger_batch_completion = lambda do
        # Recent activity sorts on completed_at alone. Both grade requests use
        # the same frozen clock, so stagger the earlier request's fixture row.
        enrollment.progresses.find_by!(content_block: batch_block).update_columns(completed_at: 5.seconds.ago)
      end

      hr = HelpRequest.create!(
        id: 42001, student: student, cohort: cohort,
        context_type: :lesson, context_id: lesson.id, context_label: lesson.title,
        context_path: "/lessons/#{lesson.id}", category: :concept, message: "Need help",
        created_at: Time.utc(2026, 11, 29, 9, 0, 0), updated_at: Time.utc(2026, 11, 29, 9, 0, 0)
      )
      intv = Intervention.create!(
        id: 42051, enrollment: enrollment, help_request: hr, owner: admin, created_by: admin,
        trigger_type: :manual, status: :open, next_follow_up_at: Time.utc(2026, 12, 5, 10, 0, 0)
      )
      rp = RecoveryPlan.create!(
        id: 42101, enrollment: enrollment, intervention: intv, owner: admin, created_by: admin,
        source: :manual, target_pace: "1w", required_scope: "Week 1", next_check_in_at: Time.utc(2026, 12, 5, 10, 0, 0)
      )
      FeedbackSnippet.create!(id: 42151, created_by: admin, title: "Good", body: "Nice job")
      LearnerNudge.create!(
        id: 42201, enrollment: enrollment, kind: "due_soon", threshold: "week_1", key: "k1",
        event_at: Time.utc(2026, 11, 29, 8, 0, 0), school_date: Date.new(2026, 11, 29), title: "Due soon", path: "/my-work"
      )
      OfficeHour.create!(
        id: 42251, cohort: cohort, created_by: admin, title: "Weekly OH",
        starts_at: Time.utc(2026, 12, 2, 18, 0, 0), ends_at: Time.utc(2026, 12, 2, 19, 0, 0),
        meeting_url: "https://example.com/oh"
      )
      cfg = PrivateMeetingConfig.create!(id: 42301, cohort: cohort, instructor: teacher, enabled: true, duration_minutes: 30)
      slot = cfg.private_meeting_slots.create!(
        id: 42351, instructor: teacher,
        starts_at: Time.utc(2026, 12, 3, 18, 0, 0), ends_at: Time.utc(2026, 12, 3, 18, 30, 0)
      )

      requests = [
        # Grading family
        [ :get, "/api/v1/submissions", admin, nil, :ok ],
        [ :get, "/api/v1/submissions", student, nil, :ok ],
        [ :get, "/api/v1/submissions", other_only, nil, :forbidden ],
        [ :get, "/api/v1/submissions?user_id=999999&module_id=999999", admin, nil, :ok ],
        [ :get, "/api/v1/submissions?cohort_id=999999", admin, nil, :not_found ],
        [ :get, "/api/v1/submissions/#{sub.id}", admin, nil, :ok ],
        [ :get, "/api/v1/submissions/#{sub.id}", student, nil, :ok ],
        [ :get, "/api/v1/submissions/39999", admin, nil, :not_found ],
        [ :get, "/api/v1/grading_queue", admin, nil, :ok ],
        [ :get, "/api/v1/grading_queue?student_id=999999&lesson_id=999999&module_id=999999", admin, nil, :ok ],
        [ :get, "/api/v1/grading_queue?cohort_id=999999", admin, nil, :not_found ],
        [ :get, "/api/v1/submissions/batch_review", admin, nil, :ok ],
        [ :get, "/api/v1/submissions/batch_review?content_block_id=999999&module_id=999999", admin, nil, :ok ],
        [ :get, "/api/v1/submissions/batch_review?cohort_id=999999", admin, nil, :not_found ],
        [ :post, "/api/v1/submissions/batch_grade", admin, {
          grade: "B", feedback: "Good",
          items: [
            { submission_id: batch_sub.id, expected_content_block_id: batch_block.id, base_submission_updated_at: batch_sub.updated_at.iso8601(6) },
            { submission_id: 999_999, expected_content_block_id: batch_block.id, base_submission_updated_at: Time.current.iso8601(6) }
          ]
        }, :ok, stagger_batch_completion ],
        # The learner progress index has no explicit ordering. Capture it
        # after one completion, then use both in the staff activity response.
        [ :get, "/api/v1/progress", student, nil, :ok ],
        [ :patch, "/api/v1/submissions/#{sub.id}/grade", teacher, {
          grade: "A", feedback: "Nice", base_submission_updated_at: sub.updated_at.iso8601(6),
          criterion_results: [ { rubric_criterion_id: criterion.id, rating: "meets", comment: "Clear" } ]
        }, :ok ],
        [ :get, "/api/v1/submission_audits", admin, nil, :ok ],
        [ :get, "/api/v1/feedback_snippets", teacher, nil, :ok ],
        [ :post, "/api/v1/feedback_snippets", teacher, { feedback_snippet: { title: "Parity", body: "Great" } }, :created ],

        # Learner progress and plans family
        [ :get, "/api/v1/progress/student/#{student.id}", teacher, nil, :ok ],
        [ :get, "/api/v1/progress/student/39999", admin, nil, :not_found ],
        [ :patch, "/api/v1/progress", student, { content_block_id: read_block.id, status: "in_progress" }, :ok ],
        [ :post, "/api/v1/knowledge_checks/#{kc.id}/attempts", student, { selected_option: 1 }, :created ],
        [ :get, "/api/v1/weekly_plan", student, nil, :ok ],
        [ :get, "/api/v1/my_work", student, nil, :ok ],
        [ :get, "/api/v1/enrollments/#{enrollment.id}/extensions", teacher, nil, :ok ],
        [ :get, "/api/v1/enrollments/#{enrollment.id}/learning_plan", teacher, nil, :ok ],
        [ :get, "/api/v1/enrollments/#{enrollment.id}/pace", student, nil, :ok ],
        [ :get, "/api/v1/enrollments/#{enrollment.id}/nudges", teacher, nil, :ok ],

        # Support family
        [ :get, "/api/v1/help_requests", admin, nil, :ok ],
        [ :get, "/api/v1/help_requests?cohort_id=999999&student_id=999999", admin, nil, :ok ],
        [ :get, "/api/v1/help_requests/#{hr.id}", admin, nil, :ok ],
        [ :post, "/api/v1/help_requests", student2, {
          help_request: { cohort_id: cohort.id, context_type: "lesson", context_id: lesson.id, category: "concept", message: "Question" }
        }, :created ],
        [ :post, "/api/v1/help_requests/#{hr.id}/replies", teacher, { reply: { body: "Answer" } }, :created ],
        [ :get, "/api/v1/interventions", admin, nil, :ok ],
        [ :get, "/api/v1/interventions?enrollment_id=999999&owner_id=999999", admin, nil, :ok ],
        [ :get, "/api/v1/interventions/#{intv.id}", teacher, nil, :ok ],
        [ :post, "/api/v1/interventions", admin, { intervention: { enrollment_id: enrollment2.id, trigger_type: "manual", owner_id: 999_999 } }, :not_found ],
        [ :post, "/api/v1/interventions", admin, { intervention: { enrollment_id: enrollment2.id, help_request_id: 999_999, trigger_type: "manual" } }, :not_found ],
        [ :get, "/api/v1/recovery_plans", admin, nil, :ok ],
        [ :get, "/api/v1/recovery_plans?enrollment_id=999999", admin, nil, :ok ],
        [ :get, "/api/v1/recovery_plans/#{rp.id}", teacher, nil, :ok ],
        [ :post, "/api/v1/recovery_plans", admin, { recovery_plan: { enrollment_id: enrollment2.id, source: "manual", owner_id: 999_999, target_pace: "1w", required_scope: "All" } }, :not_found ],
        [ :get, "/api/v1/support_queue", admin, nil, :ok ],
        [ :get, "/api/v1/support_queue?lesson_id=999999&module_id=999999&student_id=999999", admin, nil, :ok ],
        [ :get, "/api/v1/support_queue?cohort_id=999999", admin, nil, :forbidden ],

        # Meetings family
        [ :get, "/api/v1/cohorts/#{cohort.id}/office_hours", student, nil, :ok ],
        [ :post, "/api/v1/cohorts/#{cohort.id}/office_hours", admin, {
          title: "New OH", starts_at: Time.utc(2026, 12, 4, 18, 0, 0).iso8601,
          ends_at: Time.utc(2026, 12, 4, 19, 0, 0).iso8601, meeting_url: "https://example.com/oh2"
        }, :created ],
        [ :get, "/api/v1/staff/private_meetings", admin, nil, :ok ],
        [ :get, "/api/v1/staff/private_meetings", teacher, nil, :ok ],
        [ :get, "/api/v1/staff/private_meetings?cohort_id=999999&student_id=999999", admin, nil, :ok ],
        [ :get, "/api/v1/private_meetings", student, nil, :ok ],
        [ :post, "/api/v1/private_meetings", student, { slot_id: slot.id }, :created ]
      ]

      baseline = legacy_responses(requests)
      [ admin, teacher, student, student2 ].each do |user|
        school.school_memberships.create!(user: user, role: user.role, state: :active)
      end
      other.school_memberships.create!(user: admin, role: :student, state: :revoked)
      other.school_memberships.create!(user: student, role: :admin, state: :active)
      stale_selector = legacy_responses(requests, selector: "stale-school")

      if (output = ENV["CAPTURE_GRADING_AND_SUPPORT_GOLDENS"]).present?
        File.write(output, JSON.pretty_generate(baseline) + "\n")
      end
      golden_path = output.presence || Rails.root.join("test/fixtures/school_grading_and_support_legacy.json")
      expected = JSON.parse(File.read(golden_path))
      assert_equal expected.size, baseline.size
      requests.each_with_index do |(method, path, _, _, _), idx|
        assert_equal expected[idx], baseline[idx], "#{method} #{path}"
        assert_equal expected[idx], stale_selector[idx], "#{method} #{path} with memberships and stale selector"
      end
    end
  end

  test "flag-off rollback allows global admin without membership to write on school-owned parents without stamping ownership or no-store" do
    skip "Runs only once ownership columns exist" unless Submission.column_names.include?("school_id")

    csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"

    unaffiliated_admin = User.create!(email: "w2p4-rb-admin@example.test", clerk_id: "w2p4-rb-admin", role: :admin, first_name: "Rollback", last_name: "Admin")
    student = User.create!(email: "w2p4-rb-stu@example.test", clerk_id: "w2p4-rb-stu", role: :student, first_name: "Rollback", last_name: "Student")
    csg.school_memberships.create!(user: student, role: :student, state: :active)

    curriculum = Curriculum.create!(name: "Rollback Cur", status: :active, school_id: csg.id)
    mod = curriculum.modules.create!(name: "Week 1", position: 0, day_offset: 0, schedule_days: "daily")
    lesson = mod.all_lessons.create!(title: "Lesson 1", lesson_type: :exercise, position: 0, release_day: 0, published: true)
    block = lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Ex 1", body: "Body", filename: "ex1.rb", submission_type: :text_submission)
    cohort = Cohort.create!(name: "Rollback Cohort", curriculum: curriculum, school_id: csg.id, start_date: Date.current - 5, status: :active)
    enrollment = cohort.enrollments.create!(user: student, status: :active)
    enrollment.module_assignments.create!(curriculum_module: mod, unlocked: true)

    ENV.delete("ACTIVE_SCHOOL_SLUGS")

    submission = Submission.create!(user: student, enrollment: enrollment, content_block: block, text: "puts 1")
    assert_nil submission.school_id
    assert_nil submission.curriculum_id

    post "/api/v1/submissions/batch_grade",
      params: {
        grade: "B",
        feedback: "Rollback batch",
        items: [
          { submission_id: submission.id, expected_content_block_id: block.id, base_submission_updated_at: submission.updated_at.iso8601(6) },
          { submission_id: 999_999_999, expected_content_block_id: block.id, base_submission_updated_at: Time.current.iso8601(6) }
        ]
      },
      headers: auth(unaffiliated_admin), as: :json
    assert_response :ok
    assert_equal "B", submission.reload.grade
    refute_includes response.headers["Cache-Control"].to_s, "no-store"

    post "/api/v1/feedback_snippets",
      params: { feedback_snippet: { title: "Rollback Snippet", body: "Hello" } },
      headers: auth(unaffiliated_admin), as: :json
    assert_response :created
    assert_nil FeedbackSnippet.find(response.parsed_body.dig("feedback_snippet", "id")).school_id

    oh_start = 2.days.from_now.change(sec: 0)
    post "/api/v1/cohorts/#{cohort.id}/office_hours",
      params: { title: "Rollback OH", starts_at: oh_start.iso8601, ends_at: (oh_start + 1.hour).iso8601, meeting_url: "https://example.com/oh" },
      headers: auth(unaffiliated_admin), as: :json
    assert_response :created
    oh = OfficeHour.find(response.parsed_body.dig("office_hour", "id"))
    assert_nil oh.school_id
    assert_equal "Pacific/Guam", oh.timezone

    post "/api/v1/staff/private_meeting_configs",
      params: { cohort_id: cohort.id, instructor_id: unaffiliated_admin.id, enabled: true, duration_minutes: 30 },
      headers: auth(unaffiliated_admin), as: :json
    assert_response :created
    cfg = PrivateMeetingConfig.find_by!(cohort_id: cohort.id)
    assert_nil cfg.school_id
    assert_equal "Pacific/Guam", cfg.timezone

    slot_start = 3.days.from_now.change(min: 0, sec: 0)
    post "/api/v1/staff/private_meeting_slots",
      params: { cohort_id: cohort.id, starts_at: slot_start.iso8601 },
      headers: auth(unaffiliated_admin), as: :json
    assert_response :created
    slot = PrivateMeetingSlot.find(response.parsed_body.dig("slots", 0, "id"))
    assert_nil slot.school_id
    assert_nil slot.cohort_id

    post "/api/v1/interventions",
      params: { intervention: { enrollment_id: enrollment.id, trigger_type: "manual", owner_id: unaffiliated_admin.id } },
      headers: auth(unaffiliated_admin), as: :json
    assert_response :created
    intervention = Intervention.find(response.parsed_body.dig("intervention", "id"))
    assert_nil intervention.school_id

    post "/api/v1/recovery_plans",
      params: { recovery_plan: { enrollment_id: enrollment.id, intervention_id: intervention.id, source: "manual", owner_id: unaffiliated_admin.id, target_pace: "1w", required_scope: "All" } },
      headers: auth(unaffiliated_admin), as: :json
    assert_response :created
    assert_nil RecoveryPlan.find(response.parsed_body.dig("recovery_plan", "id")).school_id

    post "/api/v1/help_requests",
      params: { help_request: { cohort_id: cohort.id, context_type: "lesson", context_id: lesson.id, category: "concept", message: "Rollback help" } },
      headers: auth(student), as: :json
    assert_response :created
    hr = HelpRequest.find(response.parsed_body.dig("help_request", "id"))
    assert_nil hr.school_id

    post "/api/v1/help_requests/#{hr.id}/replies",
      params: { reply: { body: "Rollback reply" } },
      headers: auth(unaffiliated_admin), as: :json
    assert_response :created
    assert_nil hr.replies.last.school_id
  end

  test "flag-off backfilled staff can update stamped rows with byte-identical responses" do
    skip "Runs only once ownership columns exist" unless Submission.column_names.include?("school_id")

    csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"

    csg_admin = User.create!(email: "w2p4-pre-admin@example.test", clerk_id: "w2p4-pre-admin", role: :admin, first_name: "Csg", last_name: "Admin")
    backfilled_admin = User.create!(email: "w2p4-unaff-admin@example.test", clerk_id: "w2p4-unaff-admin", role: :admin, first_name: "Global", last_name: "Admin")
    student = User.create!(email: "w2p4-pre-stu@example.test", clerk_id: "w2p4-pre-stu", role: :student, first_name: "Pre", last_name: "Student")
    csg.school_memberships.create!(user: csg_admin, role: :admin, state: :active)
    csg.school_memberships.create!(user: student, role: :student, state: :active)

    curriculum = Curriculum.create!(name: "Pre-Rollback Cur", status: :active, school_id: csg.id)
    mod = curriculum.modules.create!(name: "Week 1", position: 0, day_offset: 0, schedule_days: "daily")
    lesson = mod.all_lessons.create!(title: "Lesson 1", lesson_type: :exercise, position: 0, release_day: 0, published: true)
    rubric_a = curriculum.rubrics.create!(
      title: "Rubric A",
      rubric_criteria_attributes: [ { title: "Clarity A", description: "A", position: 0 } ]
    )
    criterion_a = rubric_a.rubric_criteria.sole
    rubric_b = curriculum.rubrics.create!(
      title: "Rubric B",
      rubric_criteria_attributes: [ { title: "Clarity B", description: "B", position: 0 } ]
    )
    criterion_b = rubric_b.rubric_criteria.sole
    block = lesson.content_blocks.create!(
      block_type: :exercise, position: 0, title: "Ex 1",
      body: "Write FizzBuzz", filename: "ex1.rb",
      submission_type: :text_submission, rubric: rubric_a
    )
    audit_block = lesson.content_blocks.create!(
      block_type: :exercise, position: 1, title: "Audit Block",
      body: "Create a new repo and submit your GitHub link",
      submission_type: :manual_complete
    )

    cohort = Cohort.create!(name: "Pre-Rollback Cohort", curriculum: curriculum, school_id: csg.id, start_date: Date.current - 5, status: :active)
    enrollment = cohort.enrollments.create!(user: student, status: :active)
    enrollment.module_assignments.create!(curriculum_module: mod, unlocked: true)
    cohort.cohort_module_submission_windows.create!(
      curriculum_module: mod, week_number: 1,
      submissions_close_at: 2.days.from_now, created_by: csg_admin, updated_by: csg_admin
    )

    # Create and grade a submission while activation is ON (stamping school_id + rubric_a snapshot)
    tagged_sub = Submission.create!(user: student, enrollment: enrollment, content_block: block, text: "puts 1")
    patch "/api/v1/submissions/#{tagged_sub.id}/grade",
      params: {
        grade: "B",
        feedback: "Graded under Rubric A",
        base_submission_updated_at: tagged_sub.updated_at.iso8601(6),
        criterion_results: [ { rubric_criterion_id: criterion_a.id, rating: "meets" } ]
      },
      headers: auth(csg_admin).merge("X-School-Slug" => "csg"), as: :json
    assert_response :ok
    assert_equal [ csg.id, rubric_a.id ], [ tagged_sub.reload.school_id, tagged_sub.rubric_id ]

    tagged_hr = HelpRequest.create!(
      student: student, cohort: cohort, context_type: :lesson, context_id: lesson.id,
      context_label: lesson.title, context_path: "/lessons/#{lesson.id}",
      category: :concept, message: "Tagged help", owner: csg_admin
    )
    tagged_int = Intervention.create!(
      enrollment: enrollment, help_request: tagged_hr, owner: csg_admin, created_by: csg_admin,
      trigger_type: :manual, status: :open, next_follow_up_at: 1.week.from_now
    )
    tagged_rp = RecoveryPlan.create!(
      enrollment: enrollment, intervention: tagged_int, owner: csg_admin, created_by: csg_admin,
      source: :manual, target_pace: "1w", required_scope: "All", next_check_in_at: 1.week.from_now
    )
    tagged_ext = LearnerExtension.create!(
      enrollment: enrollment, scope: "lesson", lesson: lesson,
      submissions_close_at: 5.days.from_now, reason: "Tagged ext", granted_by: csg_admin, granted_at: Time.current
    )
    tagged_cfg = PrivateMeetingConfig.create!(cohort: cohort, instructor: csg_admin, enabled: true, duration_minutes: 30)
    slot_start = LearningCalendar.today.tomorrow.in_time_zone(tagged_cfg.timezone).change(hour: 12)
    tagged_slot = tagged_cfg.private_meeting_slots.create!(instructor: csg_admin, starts_at: slot_start, ends_at: slot_start + 30.minutes)
    tagged_booking = PrivateMeetingBooking.create!(
      private_meeting_slot: tagged_slot, enrollment: enrollment, cohort: cohort, instructor: csg_admin, student: student,
      week_number: tagged_cfg.week_for(slot_start), starts_at: slot_start, ends_at: slot_start + 30.minutes
    )
    assert_equal csg.id, tagged_booking.school_id
    # Seed a historical rubric replacement. The authoring guard now prevents
    # replacing the exercise rubric while criterion feedback exists.
    block.update_columns(rubric_id: rubric_b.id)
    assert_equal rubric_a.id, tagged_sub.reload.rubric_id
    assert tagged_sub.submission_criterion_results.sole.valid?
    ENV.delete("ACTIVE_SCHOOL_SLUGS")

    tagged_audit = SubmissionAuditReview.create!(
      content_block: audit_block, reviewed_by: csg_admin, content_digest: "legacy-digest"
    )
    assert_nil tagged_audit.school_id
    refute csg.school_memberships.exists?(user: backfilled_admin)
    with_env_owner(backfilled_admin) do
      CsgMembershipBackfill.new(apply: true, confirm: CsgMembershipBackfill::CONFIRMATION, output: StringIO.new).run
    end
    assert csg.school_memberships.find_by!(user: backfilled_admin).active?

    new_staff = User.create!(email: "w2p4-new-staff@example.test", clerk_id: "w2p4-new-staff", role: :instructor)
    assert_equal [ "instructor", "active" ], new_staff.csg_membership.values_at(:role, :state)
    promoted = User.create!(email: "w2p4-promoted@example.test", clerk_id: "w2p4-promoted", role: :student)
    promoted.update!(role: :admin)
    assert_equal [ "admin", "active" ], promoted.reload.csg_membership.values_at(:role, :state)

    require Rails.root.join("db/migrate/20261201140000_constrain_mutable_staff_attribution").to_s
    features = { "github_app" => true, "github_grade_suggestions" => true }
    SchoolSetting.current.update!(features: features)
    cohort.update!(settings: { "features" => features })
    suggestion = SubmissionGradeSuggestion.create!(
      school_id: csg.id, curriculum_id: curriculum.id,
      submission: tagged_sub, enrollment: enrollment, content_block: block,
      outcome: "suggest_b", suggested_grade: "B", reason_code: "all_required_checks_passed",
      reason_summary: "Checks passed", evaluated_at: Time.current
    )
    meeting_cohort = Cohort.create!(
      name: "Backfilled meeting cohort", curriculum: curriculum, school_id: csg.id, start_date: Date.current, status: :active
    )
    # Stamp the legacy audit using the same ownership values as #467.
    SubmissionAuditReview.where(id: tagged_audit.id).update_all(school_id: csg.id, curriculum_id: curriculum.id)
    assert_equal csg.id, tagged_audit.reload.school_id
    requests = [
      [ :patch, "/api/v1/submissions/#{tagged_sub.id}/grade", backfilled_admin, {
        grade: "B", base_submission_updated_at: tagged_sub.reload.updated_at.iso8601(6), suggestion_decision: "accepted"
      }, :ok, -> {
        assert_equal backfilled_admin.id, tagged_sub.reload.graded_by_id
        assert_equal backfilled_admin.id, suggestion.reload.decided_by_id
      } ],
      [ :put, "/api/v1/submission_audits/#{audit_block.id}", backfilled_admin, {
        content_digest: SubmissionAudit.digest(audit_block)
      }, :ok, -> { assert_equal backfilled_admin.id, tagged_audit.reload.reviewed_by_id } ],
      [ :patch, "/api/v1/help_requests/#{tagged_hr.id}", backfilled_admin, {
        help_request: { status: "acknowledged", owner_id: backfilled_admin.id }
      }, :ok, -> { assert_equal backfilled_admin.id, tagged_hr.reload.owner_id } ],
      [ :patch, "/api/v1/interventions/#{tagged_int.id}", backfilled_admin, {
        intervention: { owner_id: backfilled_admin.id }
      }, :ok, -> { assert_equal backfilled_admin.id, tagged_int.reload.owner_id } ],
      [ :patch, "/api/v1/recovery_plans/#{tagged_rp.id}", backfilled_admin, {
        recovery_plan: { owner_id: backfilled_admin.id }
      }, :ok, -> { assert_equal backfilled_admin.id, tagged_rp.reload.owner_id } ],
      [ :patch, "/api/v1/enrollments/#{enrollment.id}/extensions/#{tagged_ext.id}", backfilled_admin, {
        submissions_close_at: 7.days.from_now.iso8601, reason: "Updated after backfill"
      }, :ok, -> { assert_equal backfilled_admin.id, tagged_ext.reload.granted_by_id } ],
      [ :post, "/api/v1/staff/private_meeting_configs", backfilled_admin, {
        cohort_id: meeting_cohort.id, instructor_id: backfilled_admin.id
      }, :created, -> { assert_equal backfilled_admin.id, PrivateMeetingConfig.find_by!(cohort: meeting_cohort).instructor_id } ]
    ]
    travel_to Time.current do
      before_migration = nil
      ActiveRecord::Base.transaction(requires_new: true) do
        ConstrainMutableStaffAttribution.new.migrate(:down)
        tagged_cfg.update!(instructor: backfilled_admin)
        before_migration = legacy_responses(requests)
        raise ActiveRecord::Rollback
      end
      ActiveRecord::Base.transaction(requires_new: true) do
        tagged_cfg.reload.update!(instructor: backfilled_admin)
        assert_equal before_migration, legacy_responses(requests)
        raise ActiveRecord::Rollback
      end
      tagged_cfg.reload
    end

    # 1. Regrading the pre-tagged submission with Rubric B succeeds for the backfilled admin
    patch "/api/v1/submissions/#{tagged_sub.id}/grade",
      params: {
        grade: "A",
        feedback: "Regraded under Rubric B after rollback",
        base_submission_updated_at: tagged_sub.reload.updated_at.iso8601(6),
        criterion_results: [ { rubric_criterion_id: criterion_b.id, rating: "exceeds" } ]
      },
      headers: auth(backfilled_admin), as: :json
    assert_response :ok
    assert_equal "A", tagged_sub.reload.grade
    assert_equal backfilled_admin.id, tagged_sub.graded_by_id
    assert_equal rubric_b.id, tagged_sub.rubric_id
    assert_equal [ criterion_b.id ], tagged_sub.submission_criterion_results.pluck(:rubric_criterion_id)

    # 2. Updating all other pre-tagged rows via HTTP succeeds for the backfilled admin
    patch "/api/v1/help_requests/#{tagged_hr.id}",
      params: { help_request: { status: "acknowledged", owner_id: backfilled_admin.id } },
      headers: auth(backfilled_admin), as: :json
    assert_response :ok
    assert_equal backfilled_admin.id, tagged_hr.reload.owner_id

    patch "/api/v1/interventions/#{tagged_int.id}",
      params: { intervention: { owner_id: backfilled_admin.id } },
      headers: auth(backfilled_admin), as: :json
    assert_response :ok
    assert_equal backfilled_admin.id, tagged_int.reload.owner_id

    patch "/api/v1/recovery_plans/#{tagged_rp.id}",
      params: { recovery_plan: { owner_id: backfilled_admin.id } },
      headers: auth(backfilled_admin), as: :json
    assert_response :ok
    assert_equal backfilled_admin.id, tagged_rp.reload.owner_id

    patch "/api/v1/enrollments/#{enrollment.id}/extensions/#{tagged_ext.id}",
      params: { submissions_close_at: 7.days.from_now.iso8601, reason: "Updated after rollback" },
      headers: auth(backfilled_admin), as: :json
    assert_response :ok
    assert_equal backfilled_admin.id, tagged_ext.reload.granted_by_id

    legacy_slot = tagged_cfg.private_meeting_slots.create!(
      instructor: csg_admin, starts_at: slot_start + 1.hour, ends_at: slot_start + 90.minutes
    )
    assert_nil legacy_slot.school_id
    patch "/api/v1/staff/private_meetings/#{tagged_booking.id}",
      params: { slot_id: legacy_slot.id }, headers: auth(csg_admin), as: :json
    assert_response :ok
    assert_equal [ legacy_slot.id, csg_admin.id, csg.id ],
      tagged_booking.reload.values_at(:private_meeting_slot_id, :instructor_id, :school_id)

    tagged_cfg.update!(instructor: backfilled_admin)
    new_host_slot = tagged_cfg.private_meeting_slots.create!(
      instructor: backfilled_admin, starts_at: slot_start + 2.hours, ends_at: slot_start + 150.minutes
    )
    patch "/api/v1/staff/private_meetings/#{tagged_booking.id}",
      params: { slot_id: new_host_slot.id }, headers: auth(backfilled_admin), as: :json
    assert_response :ok
    assert_equal [ new_host_slot.id, backfilled_admin.id, csg.id ],
      tagged_booking.reload.values_at(:private_meeting_slot_id, :instructor_id, :school_id)

    put "/api/v1/submission_audits/#{audit_block.id}",
      params: { content_digest: SubmissionAudit.digest(audit_block) },
      headers: auth(backfilled_admin), as: :json
    assert_response :ok
    assert_equal backfilled_admin.id, tagged_audit.reload.reviewed_by_id
  end

  private

  def with_env_owner(user)
    previous_id = ENV["PLATFORM_OWNER_USER_ID"]
    previous_emails = ENV.delete("OWNER_ADMIN_EMAILS")
    ENV["PLATFORM_OWNER_USER_ID"] = user.id.to_s
    yield
  ensure
    ENV["PLATFORM_OWNER_USER_ID"] = previous_id
    ENV["OWNER_ADMIN_EMAILS"] = previous_emails
  end

  # x-maintenance-mode reports the platform maintenance switch on every response; maintenance_mode_test covers it.
  VOLATILE_HEADERS = %w[x-request-id x-runtime date x-maintenance-mode].freeze
  SEQUENCE_TABLES = %w[
    activity_events feedback_snippets help_request_replies help_requests
    knowledge_check_attempts notifications office_hours
    private_meeting_booking_events private_meeting_bookings private_meeting_configs progresses
    submission_criterion_results
  ].freeze

  def legacy_responses(requests, selector: nil)
    captured = nil
    reset_deterministic_sequences!
    ActiveRecord::Base.transaction(requires_new: true) do
      captured = requests.map do |method, path, user, params, expected_status, after_response|
        headers = { "Authorization" => "Bearer #{user.clerk_id}" }
        headers["X-School-Slug"] = selector if selector
        public_send(method, path, headers: headers, params: params, as: :json)
        assert_response expected_status, "#{method} #{path}"
        after_response&.call
        [ response.status, response.body.dup, normalized_headers(response) ]
      end
      raise ActiveRecord::Rollback
    end
    captured
  end

  def reset_deterministic_sequences!
    conn = ActiveRecord::Base.connection
    SEQUENCE_TABLES.each do |table|
      next unless conn.table_exists?(table) && conn.column_exists?(table, :id)

      max_id = conn.select_value("SELECT COALESCE(MAX(id), 0) FROM #{conn.quote_table_name(table)}").to_i
      seq = conn.default_sequence_name(table, "id")
      conn.execute("SELECT setval(#{conn.quote(seq)}, #{max_id > 0 ? max_id : 1}, #{max_id > 0})")
    end
  end

  def normalized_headers(resp)
    resp.headers.to_h
      .reject { |key, _| VOLATILE_HEADERS.include?(key.downcase) }
      .sort.to_h
  end

  def auth(user)
    { "Authorization" => "Bearer #{user.clerk_id}" }
  end
end
