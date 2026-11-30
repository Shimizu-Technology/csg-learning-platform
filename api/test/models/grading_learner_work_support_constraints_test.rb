require "test_helper"

class GradingLearnerWorkSupportConstraintsTest < ActiveSupport::TestCase
  setup do
    @csg = School.csg || School.create!(id: School::CSG_ID, name: School::CSG_NAME, slug: School::CSG_SLUG, time_zone: School::CSG_TIME_ZONE)
    @other_school = School.create!(name: "Other School", slug: "other-constraints-#{SecureRandom.hex(4)}", time_zone: "America/Chicago")

    @admin = User.create!(clerk_id: "clerk_c_admin_#{SecureRandom.hex(4)}", email: "c-admin-#{SecureRandom.hex(4)}@example.com", role: :admin, first_name: "Csg", last_name: "Admin")
    @student = User.create!(clerk_id: "clerk_c_student_#{SecureRandom.hex(4)}", email: "c-student-#{SecureRandom.hex(4)}@example.com", role: :student, first_name: "Csg", last_name: "Student")
    @other_student = User.create!(clerk_id: "clerk_c_ostudent_#{SecureRandom.hex(4)}", email: "c-ostudent-#{SecureRandom.hex(4)}@example.com", role: :student, first_name: "Other", last_name: "Student")
    @other_admin = User.create!(clerk_id: "clerk_c_oadmin_#{SecureRandom.hex(4)}", email: "c-oadmin-#{SecureRandom.hex(4)}@example.com", role: :admin, first_name: "Other", last_name: "Admin")
    @unaffiliated_admin = User.create!(clerk_id: "clerk_c_unaff_#{SecureRandom.hex(4)}", email: "c-unaff-#{SecureRandom.hex(4)}@example.com", role: :admin, first_name: "Global", last_name: "Admin")

    SchoolMembership.create!(school: @csg, user: @admin, role: "admin", state: "active")
    SchoolMembership.create!(school: @csg, user: @student, role: "student", state: "active")
    SchoolMembership.create!(school: @other_school, user: @other_admin, role: "admin", state: "active")
    SchoolMembership.create!(school: @other_school, user: @other_student, role: "student", state: "active")

    with_active_schools("csg,#{@other_school.slug}") do
      @curriculum = Curriculum.create!(name: "CSG Cur", school_id: @csg.id)
      @other_curriculum = Curriculum.create!(name: "Other Cur", school_id: @other_school.id)
      @second_csg_curriculum = Curriculum.create!(name: "CSG Cur 2", school_id: @csg.id)

      @cohort = Cohort.create!(name: "CSG Cohort", curriculum: @curriculum, start_date: Date.current, status: :active, school_id: @csg.id)
      @other_cohort = Cohort.create!(name: "Other Cohort", curriculum: @other_curriculum, start_date: Date.current, status: :active, school_id: @other_school.id)

      @enrollment = Enrollment.create!(user: @student, cohort: @cohort, status: :active)
      @other_enrollment = Enrollment.create!(user: @other_student, cohort: @other_cohort, status: :active)

      @mod = @curriculum.modules.create!(name: "Mod 1", position: 0)
      @other_mod = @other_curriculum.modules.create!(name: "Other Mod", position: 0)

      @lesson = @mod.lessons.create!(title: "Lesson 1", position: 0, release_day: 0, published: true)
      @other_lesson = @other_mod.lessons.create!(title: "Other Lesson", position: 0, release_day: 0, published: true)

      @rubric = @curriculum.rubrics.create!(
        title: "CSG Rubric",
        rubric_criteria_attributes: [ { title: "Clarity", description: "Clear code", position: 0 } ]
      )
      @criterion = @rubric.rubric_criteria.first
      @other_rubric = @other_curriculum.rubrics.create!(
        title: "Other Rubric",
        rubric_criteria_attributes: [ { title: "Other Clarity", description: "Other", position: 0 } ]
      )
      @other_criterion = @other_rubric.rubric_criteria.first
      @second_csg_rubric = @curriculum.rubrics.create!(
        title: "CSG Rubric 2",
        rubric_criteria_attributes: [ { title: "Style", description: "Good style", position: 0 } ]
      )
      @second_csg_criterion = @second_csg_rubric.rubric_criteria.first

      @block = @lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Ex 1", submission_type: :text_submission, rubric: @rubric)
      @other_block = @other_lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Other Ex", submission_type: :text_submission, rubric: @other_rubric)

      @check_block = @lesson.content_blocks.create!(block_type: :checkpoint, position: 1, title: "Check 1")
      @check = KnowledgeCheck.create!(content_block: @check_block, prompt: "2+2?", options: %w[3 4], correct_option: 1, explanation: "2 + 2 = 4")
      @other_check_block = @other_lesson.content_blocks.create!(block_type: :checkpoint, position: 1, title: "Other Check")
      @other_check = KnowledgeCheck.create!(content_block: @other_check_block, prompt: "3+3?", options: %w[5 6], correct_option: 1, explanation: "3 + 3 = 6")
    end
  end

  test "same-school learning work, support, and booking rows satisfy all composite constraints" do
    with_active_schools("csg,#{@other_school.slug}") do
      submission = Submission.create!(user: @student, enrollment: @enrollment, content_block: @block, text: "hello", rubric_id: @rubric.id, grade: "A", graded_by_id: @admin.id, graded_at: Time.current)
      assert_equal [ @csg.id, @curriculum.id, @rubric.id ], [ submission.school_id, submission.curriculum_id, submission.rubric_id ]

      result = SubmissionCriterionResult.create!(submission: submission, rubric_criterion: @criterion, rating: :meets)
      assert_equal [ @csg.id, @rubric.id ], [ result.school_id, result.rubric_id ]

      # Changing block's current rubric preserves the historical submission + criterion result snapshot
      @block.update_column(:rubric_id, @second_csg_rubric.id)
      assert_equal @rubric.id, submission.reload.rubric_id
      assert_equal @rubric.id, result.reload.rubric_id

      progress = Progress.create!(user: @student, enrollment: @enrollment, content_block: @block, status: :completed)
      assert_equal [ @csg.id, @curriculum.id ], [ progress.school_id, progress.curriculum_id ]

      attempt = KnowledgeCheckAttempt.create!(user: @student, enrollment: @enrollment, knowledge_check: @check, selected_option: 1, correct: true)
      assert_equal [ @csg.id, @curriculum.id ], [ attempt.school_id, attempt.curriculum_id ]

      snippet = FeedbackSnippet.create!(school_id: @csg.id, created_by: @admin, title: "Nice", body: "Great work")
      assert_equal @csg.id, snippet.school_id

      audit = SubmissionAuditReview.create!(content_block: @block, reviewed_by: @admin, content_digest: "abc")
      assert_equal [ @csg.id, @curriculum.id ], [ audit.school_id, audit.curriculum_id ]

      restart = EnrollmentRestart.create!(enrollment: @enrollment, student: @student, cohort: @cohort, performed_by: @admin, snapshot: { ok: true }, records_removed: { progresses: 1 })
      assert_equal @csg.id, restart.school_id

      help_request = HelpRequest.create!(student: @student, cohort: @cohort, context_type: :lesson, context_id: @lesson.id, context_label: @lesson.title, context_path: "/lessons/#{@lesson.id}", category: :concept, message: "Help")
      assert_equal @csg.id, help_request.school_id

      reply = help_request.replies.create!(author: @admin, body: "On it")
      assert_equal @csg.id, reply.school_id

      intervention = Intervention.create!(enrollment: @enrollment, help_request: help_request, owner: @admin, created_by: @admin, trigger_type: :help_request, status: :open, next_follow_up_at: 1.week.from_now)
      assert_equal @csg.id, intervention.school_id

      note = intervention.notes.create!(author: @admin, body: "Checked in")
      assert_equal @csg.id, note.school_id

      plan = RecoveryPlan.create!(enrollment: @enrollment, enrollment_restart: restart, intervention: intervention, owner: @admin, created_by: @admin, source: :restart, target_pace: "1w", required_scope: "All", next_check_in_at: 1.week.from_now)
      assert_equal @csg.id, plan.school_id

      check_in = plan.check_ins.create!(author: @admin, body: "Progressing")
      assert_equal @csg.id, check_in.school_id

      office_hour = OfficeHour.create!(cohort: @cohort, created_by: @admin, title: "OH", starts_at: 1.day.from_now, ends_at: 1.day.from_now + 1.hour, meeting_url: "https://example.com/oh")
      assert_equal @csg.id, office_hour.school_id

      config = PrivateMeetingConfig.create!(cohort: @cohort, instructor: @admin)
      assert_equal @csg.id, config.school_id

      slot_start = 2.days.from_now.change(sec: 0)
      slot = config.private_meeting_slots.create!(instructor: @admin, starts_at: slot_start, ends_at: slot_start + config.duration_minutes.minutes)
      assert_equal [ @csg.id, @cohort.id ], [ slot.school_id, slot.cohort_id ]

      booking = PrivateMeetingBooking.create!(private_meeting_slot: slot, enrollment: @enrollment, cohort: @cohort, instructor: @admin, student: @student, week_number: 1, starts_at: slot.starts_at, ends_at: slot.ends_at)
      assert_equal @csg.id, booking.school_id

      event = booking.private_meeting_booking_events.create!(actor: @student, action: "booked")
      assert_equal @csg.id, event.school_id
    end
  end

  test "raw database constraints reject mismatched schools, curricula, rubrics, memberships, and booking pins" do
    now = Time.current

    # Submission: cross-school block rejected
    assert_db_constraint_violation do
      Submission.insert!({
        school_id: @csg.id, curriculum_id: @curriculum.id, content_block_id: @other_block.id,
        enrollment_id: @enrollment.id, user_id: @student.id, created_at: now, updated_at: now
      })
    end

    # Submission: wrong learner for enrollment rejected
    assert_db_constraint_violation do
      Submission.insert!({
        school_id: @csg.id, curriculum_id: @curriculum.id, content_block_id: @block.id,
        enrollment_id: @enrollment.id, user_id: @admin.id, created_at: now, updated_at: now
      })
    end

    # Submission: partial ownership key check constraint
    assert_db_constraint_violation do
      Submission.insert!({
        school_id: @csg.id, curriculum_id: nil, content_block_id: @block.id,
        enrollment_id: @enrollment.id, user_id: @student.id, created_at: now, updated_at: now
      })
    end

    # SubmissionGradeNotificationIntent: cross-school submission, non-member recipient, invalid status, duplicate version
    valid_sub_id = Submission.insert!({
      school_id: @csg.id, curriculum_id: @curriculum.id, rubric_id: @rubric.id,
      content_block_id: @block.id, enrollment_id: @enrollment.id, user_id: @student.id,
      created_at: now, updated_at: now
    }).first.fetch("id")

    assert_db_constraint_violation do
      SubmissionGradeNotificationIntent.insert!({
        school_id: @other_school.id, submission_id: valid_sub_id, recipient_id: @other_student.id,
        grade_version: 1, status: "pending", created_at: now, updated_at: now
      })
    end

    assert_db_constraint_violation do
      SubmissionGradeNotificationIntent.insert!({
        school_id: @csg.id, submission_id: valid_sub_id, recipient_id: @other_student.id,
        grade_version: 1, status: "pending", created_at: now, updated_at: now
      })
    end

    assert_db_constraint_violation do
      SubmissionGradeNotificationIntent.insert!({
        school_id: @csg.id, submission_id: valid_sub_id, recipient_id: @student.id,
        grade_version: "v1", status: "pending", attempts: -1, created_at: now, updated_at: now
      })
    end

    assert_db_constraint_violation do
      SubmissionGradeNotificationIntent.insert!({
        school_id: @csg.id, submission_id: valid_sub_id, recipient_id: @student.id,
        grade_version: "v1", status: "bogus", created_at: now, updated_at: now
      })
    end

    SubmissionGradeNotificationIntent.insert!({
      school_id: @csg.id, submission_id: valid_sub_id, recipient_id: @student.id,
      grade_version: "v1", status: "pending", created_at: now, updated_at: now
    })
    assert_raises(ActiveRecord::RecordNotUnique) do
      ApplicationRecord.transaction(requires_new: true) do
        SubmissionGradeNotificationIntent.insert!({
          school_id: @csg.id, submission_id: valid_sub_id, recipient_id: @student.id,
          grade_version: "v1", status: "pending", created_at: now, updated_at: now
        })
      end
    end

    # SubmissionCriterionResult: cross-school / mismatched rubric rejected
    sub_id = valid_sub_id

    assert_db_constraint_violation do
      SubmissionCriterionResult.insert!({
        school_id: @csg.id, rubric_id: @other_rubric.id, submission_id: sub_id,
        rubric_criterion_id: @other_criterion.id, rating: 1, created_at: now, updated_at: now
      })
    end

    assert_db_constraint_violation do
      SubmissionCriterionResult.insert!({
        school_id: @csg.id, rubric_id: @rubric.id, submission_id: sub_id,
        rubric_criterion_id: @second_csg_criterion.id, rating: 1, created_at: now, updated_at: now
      })
    end

    # Progress & KnowledgeCheckAttempt: cross-school block/check rejected
    assert_db_constraint_violation do
      Progress.insert!({
        school_id: @csg.id, curriculum_id: @curriculum.id, content_block_id: @other_block.id,
        enrollment_id: @enrollment.id, user_id: @student.id, status: 2, created_at: now, updated_at: now
      })
    end

    assert_db_constraint_violation do
      KnowledgeCheckAttempt.insert!({
        school_id: @csg.id, curriculum_id: @curriculum.id, knowledge_check_id: @other_check.id,
        enrollment_id: @enrollment.id, user_id: @student.id, selected_option: 1, correct: true, created_at: now, updated_at: now
      })
    end

    # LearnerExtension: cross-school lesson rejected
    assert_db_constraint_violation do
      LearnerExtension.insert!({
        school_id: @csg.id, curriculum_id: @curriculum.id, enrollment_id: @enrollment.id,
        scope: "lesson", lesson_id: @other_lesson.id, submissions_close_at: 3.days.from_now,
        reason: "Ext", granted_by_id: @admin.id, granted_at: now, created_at: now, updated_at: now
      })
    end

    # HelpRequest & Intervention & RecoveryPlan secondary edges
    other_hr_id = HelpRequest.insert!({
      school_id: @other_school.id, cohort_id: @other_cohort.id, student_id: @other_student.id,
      context_type: 0, context_source: 0, context_id: @other_lesson.id,
      context_label: "Other", context_path: "/lessons/#{@other_lesson.id}",
      category: 0, urgency: 0, status: 0, message: "Other help", created_at: now, updated_at: now
    }).first.fetch("id")

    assert_db_constraint_violation do
      Intervention.insert!({
        school_id: @csg.id, enrollment_id: @enrollment.id, help_request_id: other_hr_id,
        owner_id: @admin.id, created_by_id: @admin.id, trigger_type: 1, status: 0,
        severity: 0, next_follow_up_at: 1.week.from_now, created_at: now, updated_at: now
      })
    end

    other_int_id = Intervention.insert!({
      school_id: @other_school.id, enrollment_id: @other_enrollment.id,
      owner_id: @other_admin.id, created_by_id: @other_admin.id, trigger_type: 0, status: 0,
      severity: 0, next_follow_up_at: 1.week.from_now, created_at: now, updated_at: now
    }).first.fetch("id")

    assert_db_constraint_violation do
      RecoveryPlan.insert!({
        school_id: @csg.id, enrollment_id: @enrollment.id, intervention_id: other_int_id,
        owner_id: @admin.id, created_by_id: @admin.id, source: 2, status: 0,
        target_pace: "1w", required_scope: "All", check_in_cadence: "weekly",
        next_check_in_at: 1.week.from_now, created_at: now, updated_at: now
      })
    end

    # PrivateMeetingBooking pins: cohort, enrollment, slot, and participants
    config_id = PrivateMeetingConfig.insert!({
      school_id: @csg.id, cohort_id: @cohort.id, instructor_id: @admin.id, created_at: now, updated_at: now
    }).first.fetch("id")
    other_config_id = PrivateMeetingConfig.insert!({
      school_id: @other_school.id, cohort_id: @other_cohort.id, instructor_id: @other_admin.id, created_at: now, updated_at: now
    }).first.fetch("id")
    slot_id = PrivateMeetingSlot.insert!({
      school_id: @csg.id, cohort_id: @cohort.id, private_meeting_config_id: config_id,
      instructor_id: @admin.id, starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour,
      created_at: now, updated_at: now
    }).first.fetch("id")
    other_slot_id = PrivateMeetingSlot.insert!({
      school_id: @other_school.id, cohort_id: @other_cohort.id, private_meeting_config_id: other_config_id,
      instructor_id: @other_admin.id, starts_at: 3.days.from_now, ends_at: 3.days.from_now + 1.hour,
      created_at: now, updated_at: now
    }).first.fetch("id")

    # Booking with CSG enrollment but foreign slot rejected
    assert_db_constraint_violation do
      PrivateMeetingBooking.insert!({
        school_id: @csg.id, cohort_id: @cohort.id, enrollment_id: @enrollment.id,
        private_meeting_slot_id: other_slot_id, instructor_id: @admin.id, student_id: @student.id,
        week_number: 1, starts_at: 3.days.from_now, ends_at: 3.days.from_now + 1.hour,
        created_at: now, updated_at: now
      })
    end

    # Booking with CSG slot but mismatched student vs enrollment rejected
    assert_db_constraint_violation do
      PrivateMeetingBooking.insert!({
        school_id: @csg.id, cohort_id: @cohort.id, enrollment_id: @enrollment.id,
        private_meeting_slot_id: slot_id, instructor_id: @admin.id, student_id: @admin.id,
        week_number: 1, starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour,
        created_at: now, updated_at: now
      })
    end

    # Booking with CSG slot but foreign instructor rejected
    assert_db_constraint_violation do
      PrivateMeetingBooking.insert!({
        school_id: @csg.id, cohort_id: @cohort.id, enrollment_id: @enrollment.id,
        private_meeting_slot_id: slot_id, instructor_id: @other_admin.id, student_id: @student.id,
        week_number: 1, starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour,
        created_at: now, updated_at: now
      })
    end

    # FeedbackSnippet with foreign creator membership rejected
    assert_db_constraint_violation do
      FeedbackSnippet.insert!({
        school_id: @csg.id, created_by_id: @other_admin.id, title: "Bad", body: "Bad",
        created_at: now, updated_at: now
      })
    end
  end

  test "flag-off rollback leaves legacy writes working on school-owned parents even for a global admin without membership" do
    with_active_schools("") do
      snippet = FeedbackSnippet.create!(created_by: @unaffiliated_admin, title: "Legacy", body: "Legacy snippet")
      assert_nil snippet.school_id

      audit = SubmissionAuditReview.create!(content_block: @block, reviewed_by: @unaffiliated_admin, content_digest: "digest1")
      assert_nil audit.school_id
      assert_nil audit.curriculum_id

      office_hour = OfficeHour.create!(cohort: @cohort, created_by: @unaffiliated_admin, title: "Legacy OH", starts_at: 1.day.from_now, ends_at: 1.day.from_now + 1.hour, meeting_url: "https://example.com/oh")
      assert_nil office_hour.school_id

      config = PrivateMeetingConfig.create!(cohort: @cohort, instructor: @unaffiliated_admin)
      assert_nil config.school_id

      slot_start = 2.days.from_now.change(sec: 0)
      slot = config.private_meeting_slots.create!(instructor: @unaffiliated_admin, starts_at: slot_start, ends_at: slot_start + config.duration_minutes.minutes)
      assert_nil slot.school_id
      assert_nil slot.cohort_id

      help_request = HelpRequest.create!(student: @student, cohort: @cohort, context_type: :lesson, context_id: @lesson.id, context_label: @lesson.title, context_path: "/lessons/#{@lesson.id}", category: :concept, message: "Legacy help")
      assert_nil help_request.school_id

      reply = help_request.replies.create!(author: @unaffiliated_admin, body: "Legacy reply")
      assert_nil reply.school_id

      intervention = Intervention.create!(enrollment: @enrollment, help_request: help_request, owner: @unaffiliated_admin, created_by: @unaffiliated_admin, trigger_type: :manual, status: :open, next_follow_up_at: 1.week.from_now)
      assert_nil intervention.school_id

      plan = RecoveryPlan.create!(enrollment: @enrollment, intervention: intervention, owner: @unaffiliated_admin, created_by: @unaffiliated_admin, source: :manual, target_pace: "1w", required_scope: "All", next_check_in_at: 1.week.from_now)
      assert_nil plan.school_id

      submission = Submission.create!(user: @student, enrollment: @enrollment, content_block: @block, text: "legacy")
      assert_nil submission.school_id
      assert_nil submission.curriculum_id
    end
  end

  test "flag-off rollback lets a global admin without membership update rows tagged before rollback while activation enforces membership" do
    tagged = {}
    with_active_schools("csg") do
      @enrollment.module_assignments.create!(curriculum_module: @mod, unlocked: true)
      @cohort.cohort_module_submission_windows.create!(
        curriculum_module: @mod, week_number: 1,
        submissions_close_at: 2.days.from_now, created_by: @admin, updated_by: @admin
      )
      tagged[:submission] = Submission.create!(user: @student, enrollment: @enrollment, content_block: @block, text: "pre-rollback", rubric_id: @rubric.id, grade: "B", graded_by_id: @admin.id, graded_at: Time.current)
      tagged[:audit] = SubmissionAuditReview.create!(content_block: @block, reviewed_by: @admin, content_digest: "pre-rb")
      tagged[:suggestion] = SubmissionGradeSuggestion.create!(
        submission: tagged[:submission], enrollment: @enrollment, content_block: @block,
        outcome: "suggest_b", suggested_grade: "B", reason_code: "all_required_checks_passed",
        reason_summary: "Passed", evaluated_at: Time.current, decided_by: @admin, decided_at: Time.current, decision: "accepted"
      )
      tagged[:help_request] = HelpRequest.create!(
        student: @student, cohort: @cohort, context_type: :lesson, context_id: @lesson.id,
        context_label: @lesson.title, context_path: "/lessons/#{@lesson.id}",
        category: :concept, message: "Pre-rollback help", owner: @admin
      )
      tagged[:intervention] = Intervention.create!(
        enrollment: @enrollment, help_request: tagged[:help_request], owner: @admin, created_by: @admin,
        trigger_type: :manual, status: :open, next_follow_up_at: 1.week.from_now
      )
      tagged[:recovery_plan] = RecoveryPlan.create!(
        enrollment: @enrollment, intervention: tagged[:intervention], owner: @admin, created_by: @admin,
        source: :manual, target_pace: "1w", required_scope: "All", next_check_in_at: 1.week.from_now
      )
      tagged[:extension] = LearnerExtension.create!(
        enrollment: @enrollment, scope: "lesson", lesson: @lesson,
        submissions_close_at: 5.days.from_now, reason: "Pre-rollback", granted_by: @admin, granted_at: Time.current
      )
      tagged[:pm_config] = PrivateMeetingConfig.create!(cohort: @cohort, instructor: @admin)

      # Under activation, write paths reject an unaffiliated or foreign staff member
      tagged[:submission].graded_by_id = @unaffiliated_admin.id
      refute tagged[:submission].valid?
      tagged[:submission].reload

      tagged[:audit].reviewed_by = @unaffiliated_admin
      refute tagged[:audit].valid?
      tagged[:audit].reload

      tagged[:suggestion].decided_by = @unaffiliated_admin
      refute tagged[:suggestion].valid?
      tagged[:suggestion].reload

      tagged[:extension].granted_by = @unaffiliated_admin
      refute tagged[:extension].valid?
      tagged[:extension].reload
    end

    # Roll back activation: global admin with no school membership can update all 8 pre-tagged rows
    with_active_schools("") do
      tagged[:submission].update!(grade: "A", graded_by_id: @unaffiliated_admin.id, graded_at: Time.current)
      assert_equal @unaffiliated_admin.id, tagged[:submission].reload.graded_by_id
      assert_equal @csg.id, tagged[:submission].school_id

      tagged[:audit].update!(reviewed_by: @unaffiliated_admin, content_digest: "post-rb")
      assert_equal @unaffiliated_admin.id, tagged[:audit].reload.reviewed_by_id

      tagged[:suggestion].update!(decided_by: @unaffiliated_admin, decided_at: Time.current)
      assert_equal @unaffiliated_admin.id, tagged[:suggestion].reload.decided_by_id

      tagged[:help_request].update!(owner: @unaffiliated_admin, status: :acknowledged, acknowledged_at: Time.current)
      assert_equal @unaffiliated_admin.id, tagged[:help_request].reload.owner_id

      tagged[:intervention].update!(owner: @unaffiliated_admin)
      assert_equal @unaffiliated_admin.id, tagged[:intervention].reload.owner_id

      tagged[:recovery_plan].update!(owner: @unaffiliated_admin)
      assert_equal @unaffiliated_admin.id, tagged[:recovery_plan].reload.owner_id

      tagged[:extension].update!(granted_by: @unaffiliated_admin, granted_at: Time.current, reason: "Extended in rollback")
      assert_equal @unaffiliated_admin.id, tagged[:extension].reload.granted_by_id

      tagged[:pm_config].update!(instructor: @unaffiliated_admin)
      assert_equal @unaffiliated_admin.id, tagged[:pm_config].reload.instructor_id
    end
  end

  private

  def with_active_schools(value)
    previous = ENV["ACTIVE_SCHOOL_SLUGS"]
    ENV["ACTIVE_SCHOOL_SLUGS"] = value
    yield
  ensure
    previous.nil? ? ENV.delete("ACTIVE_SCHOOL_SLUGS") : ENV["ACTIVE_SCHOOL_SLUGS"] = previous
  end

  def assert_db_constraint_violation
    error = assert_raises(ActiveRecord::StatementInvalid) do
      ApplicationRecord.transaction(requires_new: true) { yield }
    end
    assert(
      error.cause.is_a?(PG::ForeignKeyViolation) || error.cause.is_a?(PG::CheckViolation),
      "Expected FK or CHECK violation, got #{error.cause.class}: #{error.message}"
    )
  end
end
