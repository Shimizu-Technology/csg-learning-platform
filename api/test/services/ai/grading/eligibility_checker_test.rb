require "test_helper"

class Ai::Grading::EligibilityCheckerTest < ActiveSupport::TestCase
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID].freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @csg = School.csg
    @school_b = School.create!(slug: "elig-school-b", name: "Eligibility School B", time_zone: "America/Chicago")

    @owner = User.create!(clerk_id: "elig_owner", email: "elig-owner@example.test", role: :admin)
    @csg_admin = User.create!(clerk_id: "elig_csg_admin", email: "elig-csg-admin@example.test", role: :admin)
    @school_b_admin = User.create!(clerk_id: "elig_b_admin", email: "elig-b-admin@example.test", role: :admin)
    @assigned_instructor = User.create!(clerk_id: "elig_assigned_inst", email: "elig-assigned@example.test", role: :instructor)
    @unassigned_instructor = User.create!(clerk_id: "elig_unassigned_inst", email: "elig-unassigned@example.test", role: :instructor)
    @observer = User.create!(clerk_id: "elig_observer", email: "elig-observer@example.test", role: :student)
    @learner = User.create!(clerk_id: "elig_learner", email: "elig-learner@example.test", role: :student)
    @school_b_learner = User.create!(clerk_id: "elig_b_learner", email: "elig-b-learner@example.test", role: :student)

    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@csg.slug},#{@school_b.slug}"
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s

    @csg.school_memberships.create!(user: @owner, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @csg_admin, role: :admin, state: :active)
    @school_b.school_memberships.create!(user: @school_b_admin, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @assigned_instructor, role: :instructor, state: :active)
    @csg.school_memberships.create!(user: @unassigned_instructor, role: :instructor, state: :active)
    @csg.school_memberships.create!(user: @observer, role: :observer, state: :active)
    @csg.school_memberships.create!(user: @learner, role: :student, state: :active)
    @school_b.school_memberships.create!(user: @school_b_learner, role: :student, state: :active)

    @csg_curriculum = Curriculum.create!(name: "CSG Elig Cur", school_id: @csg.id, status: :active, grading_scale: "letter_abc_redo")
    @pilot_cohort = Cohort.create!(
      name: "CSG Pilot", curriculum: @csg_curriculum, school_id: @csg.id,
      start_date: Date.current, status: :active,
      settings: { "features" => { "ai_grading_assistant" => true } }
    )
    @non_pilot_cohort = Cohort.create!(
      name: "CSG Non-Pilot", curriculum: @csg_curriculum, school_id: @csg.id,
      start_date: Date.current, status: :active,
      settings: { "features" => { "ai_grading_assistant" => true } }
    )
    CohortInstructorAssignment.create!(user: @assigned_instructor, cohort: @pilot_cohort, school_id: @csg.id)
    CohortInstructorAssignment.create!(user: @assigned_instructor, cohort: @non_pilot_cohort, school_id: @csg.id)

    @pilot_enrollment = Enrollment.create!(user: @learner, cohort: @pilot_cohort, school_id: @csg.id, curriculum_id: @csg_curriculum.id)
    @non_pilot_enrollment = Enrollment.create!(user: @learner, cohort: @non_pilot_cohort, school_id: @csg.id, curriculum_id: @csg_curriculum.id)

    @csg_module = CurriculumModule.create!(curriculum: @csg_curriculum, name: "Mod 1", position: 0)
    @csg_lesson = Lesson.create!(curriculum_module: @csg_module, title: "Lesson 1", position: 0, release_day: 0)
    @objective = LearningObjective.create!(
      curriculum: @csg_curriculum, code: "LO-1", title: "Explain REST",
      description: "Describe REST principles", success_criteria: "Lists verbs accurately", position: 0
    )

    @rubric = Rubric.create!(
      curriculum: @csg_curriculum,
      title: "Project Rubric",
      rubric_criteria_attributes: [
        { title: "Implementation", description: "Code works cleanly", position: 0 },
        { title: "Reflection", description: "Explains tradeoffs", position: 1 }
      ]
    )
    @criterion_artifact, @criterion_reflection = @rubric.rubric_criteria.ordered.to_a

    @text_block = ContentBlock.create!(
      lesson: @csg_lesson, block_type: :exercise, submission_type: :text_submission,
      title: "Written Prompt", body: "Explain HTTP verbs.", solution: "GET reads, POST creates.",
      position: 0, rubric: @rubric
    )
    @repo_block = ContentBlock.create!(
      lesson: @csg_lesson, block_type: :exercise, submission_type: :repo_url_submission,
      title: "Repo Project", body: "Build an API.", solution: "Reference implementation.",
      position: 1, rubric: @rubric
    )
    @repo_live_block = ContentBlock.create!(
      lesson: @csg_lesson, block_type: :exercise, submission_type: :repo_and_live_url_submission,
      title: "Live App", body: "Deploy app.", position: 2, rubric: @rubric
    )
    ObjectiveAlignment.create!(lesson: @csg_lesson, content_block: @text_block, learning_objective: @objective)

    # Enable CSG approval & school switch.
    AiFeatureApproval.create!(
      school: @csg, feature_key: "grading", status: "active",
      approval_reference: "ELIG-CSG-1", permitted_use: "Pilot grading", policy_version: "v1",
      effective_on: Date.current, disclosure_summary: "Disclosure"
    )
    csg_setting = SchoolSetting.find_or_create_for_context!(SchoolContext.for_school(@owner, @csg.id))
    csg_setting.update!(features: csg_setting.features.to_h.merge("ai_grading_assistant" => true))

    @config = AiGradingExerciseConfig.create!(
      school: @csg,
      pilot_cohort: @pilot_cohort,
      approved_exercise_ids: [ @text_block.id, @repo_block.id, @repo_live_block.id ],
      criterion_overrides: { @criterion_reflection.id.to_s => "reflection" },
      config_version: 1,
      gate_decision_ref: "GATE-ELIG-1",
      updated_by_user: @owner
    )

    # Set up School B with ALL switches, opt-in, approval, and config ON to verify hard Phase 1 CSG lock.
    @b_curriculum = Curriculum.create!(name: "School B Cur", school_id: @school_b.id, status: :active)
    @b_cohort = Cohort.create!(
      name: "School B Cohort", curriculum: @b_curriculum, school_id: @school_b.id,
      start_date: Date.current, status: :active,
      settings: { "features" => { "ai_grading_assistant" => true } }
    )
    @b_enrollment = Enrollment.create!(user: @school_b_learner, cohort: @b_cohort, school_id: @school_b.id, curriculum_id: @b_curriculum.id)
    @b_module = CurriculumModule.create!(curriculum: @b_curriculum, name: "B Mod", position: 0)
    @b_lesson = Lesson.create!(curriculum_module: @b_module, title: "B Lesson", position: 0, release_day: 0)
    @b_rubric = Rubric.create!(
      curriculum: @b_curriculum, title: "B Rubric",
      rubric_criteria_attributes: [ { title: "Clarity", description: "Clear writing", position: 0 } ]
    )
    @b_block = ContentBlock.create!(
      lesson: @b_lesson, block_type: :exercise, submission_type: :text_submission,
      title: "B Exercise", body: "Write answer.", position: 0, rubric: @b_rubric
    )
    AiFeatureApproval.create!(
      school: @school_b, feature_key: "grading", status: "active",
      approval_reference: "ELIG-B-1", permitted_use: "Grading", policy_version: "v1",
      effective_on: Date.current, disclosure_summary: "Disclosure"
    )
    b_setting = SchoolSetting.find_or_create_for_context!(SchoolContext.for_school(@school_b_admin, @school_b.id))
    b_setting.update!(features: b_setting.features.to_h.merge("ai_grading_assistant" => true))
    AiGradingExerciseConfig.create!(
      school: @school_b, pilot_cohort: @b_cohort, approved_exercise_ids: [ @b_block.id ],
      criterion_overrides: {}, config_version: 1, updated_by_user: @owner
    )

    @admin_context = SchoolContext.for_school(@csg_admin, @csg.id)
    @assigned_context = SchoolContext.for_school(@assigned_instructor, @csg.id)
    @unassigned_context = SchoolContext.for_school(@unassigned_instructor, @csg.id)
    @observer_context = SchoolContext.for_school(@observer, @csg.id)
    @school_b_admin_context = SchoolContext.for_school(@school_b_admin, @school_b.id)
  end

  teardown do
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "hard Phase 1 guard denies non-CSG school and non-pilot CSG cohort even when all switches and approvals are enabled" do
    b_submission = Submission.create!(
      user: @school_b_learner, enrollment: @b_enrollment, content_block: @b_block,
      submission_type: :text_submission, text: "Detailed answer.", num_submissions: 1
    )
    b_result = Ai::Grading::EligibilityChecker.call(
      school_context: @school_b_admin_context, actor: @school_b_admin, submission: b_submission
    )
    assert b_result.ineligible?
    assert_not b_result.eligible_for_provider?
    assert_equal :non_csg_school_outside_phase1_scope, b_result.reason

    non_pilot_submission = Submission.create!(
      user: @learner, enrollment: @non_pilot_enrollment, content_block: @text_block,
      submission_type: :text_submission, text: "Detailed answer.", num_submissions: 1
    )
    non_pilot_result = Ai::Grading::EligibilityChecker.call(
      school_context: @admin_context, actor: @csg_admin, submission: non_pilot_submission
    )
    assert non_pilot_result.ineligible?
    assert_not non_pilot_result.eligible_for_provider?
    assert_equal :cohort_outside_phase1_pilot_scope, non_pilot_result.reason
  end

  test "grader roles, learner exclusion, latest attempt, and dynamic code runner check fail closed" do
    older_attempt = Submission.create!(
      user: @learner, enrollment: @pilot_enrollment, content_block: @text_block,
      submission_type: :text_submission, text: "First draft.", num_submissions: 1,
      created_at: 2.hours.ago
    )
    latest_attempt = Submission.create!(
      user: @learner, enrollment: @pilot_enrollment, content_block: @text_block,
      submission_type: :text_submission, text: "Improved final draft.", num_submissions: 2,
      created_at: 1.hour.ago
    )

    # Active school admin and assigned instructor are allowed on latest attempt.
    assert Ai::Grading::EligibilityChecker.call(
      school_context: @admin_context, actor: @csg_admin, submission: latest_attempt
    ).eligible?
    assert Ai::Grading::EligibilityChecker.call(
      school_context: @assigned_context, actor: @assigned_instructor, submission: latest_attempt
    ).eligible?

    # Unassigned instructor and observer are denied.
    unassigned_res = Ai::Grading::EligibilityChecker.call(
      school_context: @unassigned_context, actor: @unassigned_instructor, submission: latest_attempt
    )
    assert unassigned_res.ineligible?
    assert_equal :grader_not_authorized, unassigned_res.reason

    observer_res = Ai::Grading::EligibilityChecker.call(
      school_context: @observer_context, actor: @observer, submission: latest_attempt
    )
    assert observer_res.ineligible?
    assert_equal :observer_not_allowed, observer_res.reason

    # Non-latest attempt is denied.
    stale_res = Ai::Grading::EligibilityChecker.call(
      school_context: @assigned_context, actor: @assigned_instructor, submission: older_attempt
    )
    assert stale_res.ineligible?
    assert_equal :not_latest_attempt, stale_res.reason

    # Excluded learner is denied for grading.
    exclusion = AiLearnerExclusion.create!(
      school: @csg, feature_key: "grading", user: @learner, active: true, set_at: Time.current
    )
    excl_res = Ai::Grading::EligibilityChecker.call(
      school_context: @assigned_context, actor: @assigned_instructor, submission: latest_attempt
    )
    assert excl_res.ineligible?
    assert_equal :learner_excluded, excl_res.reason
    exclusion.update!(active: false, cleared_at: Time.current)

    # Code runner enabled AFTER exercise was already approved still fails closed dynamically!
    @text_block.update!(submission_config: { "runner" => { "enabled" => true, "language" => "ruby" } })
    runner_res = Ai::Grading::EligibilityChecker.call(
      school_context: @assigned_context, actor: @assigned_instructor, submission: latest_attempt.reload
    )
    assert runner_res.ineligible?
    assert_not runner_res.eligible_for_provider?
    assert_equal :code_runner_enabled, runner_res.reason
  end

  test "a Python snapshot leaves AI grading eligibility unchanged" do
    submission = Submission.create!(user: @learner, enrollment: @pilot_enrollment, content_block: @text_block,
      submission_type: :text_submission, text: "GET reads and POST creates.")
    outcome = lambda do
      result = Ai::Grading::EligibilityChecker.call(school_context: @assigned_context, actor: @assigned_instructor, submission: Submission.find(submission.id))
      [ result.status, result.reason, result.eligible_for_provider? ]
    end
    python = { "runner" => { "enabled" => true, "language" => "python", "checks" => [ { "id" => "c1", "name" => "Check", "code" => "assert True" } ] } }
    snapshot = PythonSubmissionSnapshot.build(filename: "answer.py", submission_config: python, text: submission.text, loaded_checks_revision: nil)

    without = outcome.call
    submission.update!(runner_snapshot: snapshot)
    assert_equal without, outcome.call, "runner off"

    @text_block.update!(filename: "answer.py", submission_config: python)
    assert_equal :code_runner_enabled, outcome.call[1]
    with_runner = outcome.call
    submission.update!(runner_snapshot: nil)
    assert_equal with_runner, outcome.call, "runner on"
  end

  test "local zero-call short-circuits handle written, bare link, mixed notes-only, all-reflection notes-only, and attested excerpt" do
    # Ensure no provider client is ever invoked during eligibility checks.
    assert_zero_provider_calls do
      empty_text = Submission.create!(
        user: @learner, enrollment: @pilot_enrollment, content_block: @text_block,
        submission_type: :text_submission, text: "   \u200B  ", num_submissions: 1
      )
      res = Ai::Grading::EligibilityChecker.call(
        school_context: @assigned_context, actor: @assigned_instructor, submission: empty_text
      )
      assert res.insufficient_evidence?
      assert_not res.eligible_for_provider?
      assert_equal :empty_written_submission, res.reason

      # Bare repo link (blank notes, blank attested_excerpt) -> :insufficient_evidence.
      bare_repo = Submission.create!(
        user: @learner, enrollment: @pilot_enrollment, content_block: @repo_block,
        submission_type: :repo_url_submission, repo_url: "https://github.com/example/app",
        notes: "   ", num_submissions: 1
      )
      bare_res = Ai::Grading::EligibilityChecker.call(
        school_context: @assigned_context, actor: @assigned_instructor, submission: bare_repo, attested_excerpt: nil
      )
      assert bare_res.insufficient_evidence?
      assert_not bare_res.eligible_for_provider?
      assert_equal :bare_link_insufficient_evidence, bare_res.reason

      # Mixed-rubric notes-only link (1 default external_artifact + 1 reflection) -> :insufficient_evidence.
      notes_only_repo = Submission.create!(
        user: @learner, enrollment: @pilot_enrollment, content_block: @repo_block,
        submission_type: :repo_url_submission, repo_url: "https://github.com/example/app",
        notes: "I structured the router into modules to keep handlers small.", num_submissions: 2
      )
      mixed_res = Ai::Grading::EligibilityChecker.call(
        school_context: @assigned_context, actor: @assigned_instructor, submission: notes_only_repo, attested_excerpt: ""
      )
      assert mixed_res.insufficient_evidence?
      assert_not mixed_res.eligible_for_provider?
      assert_equal :external_artifact_excerpt_required, mixed_res.reason

      # Link with non-blank attested_excerpt -> :eligible (even with external_artifact criteria).
      excerpt_res = Ai::Grading::EligibilityChecker.call(
        school_context: @assigned_context,
        actor: @assigned_instructor,
        submission: notes_only_repo,
        attested_excerpt: "def index; render json: { ok: true }; end"
      )
      assert excerpt_res.eligible?
      assert excerpt_res.eligible_for_provider?

      # All-reflection-declared rubric: notes-only link becomes :eligible, while bare link STILL returns :insufficient_evidence!
      @config.update!(
        criterion_overrides: {
          @criterion_artifact.id.to_s => "reflection",
          @criterion_reflection.id.to_s => "reflection"
        },
        config_version: @config.config_version + 1
      )
      reflection_notes_res = Ai::Grading::EligibilityChecker.call(
        school_context: @assigned_context, actor: @assigned_instructor, submission: notes_only_repo, attested_excerpt: nil
      )
      assert reflection_notes_res.eligible?
      assert reflection_notes_res.eligible_for_provider?

      # Bare repo+live link STILL returns :insufficient_evidence even when all criteria are reflection.
      bare_live = Submission.create!(
        user: @learner, enrollment: @pilot_enrollment, content_block: @repo_live_block,
        submission_type: :repo_and_live_url_submission,
        repo_url: "https://github.com/example/live", live_url: "https://live.example.test",
        notes: nil, num_submissions: 1
      )
      bare_live_res = Ai::Grading::EligibilityChecker.call(
        school_context: @assigned_context, actor: @assigned_instructor, submission: bare_live
      )
      assert bare_live_res.insufficient_evidence?
      assert_not bare_live_res.eligible_for_provider?
      assert_equal :bare_link_insufficient_evidence, bare_live_res.reason
    end
  end

  test "FreshnessFingerprint invalidates on config, override, criterion text/order, and scale changes, and excludes content_block.solution" do
    submission = Submission.create!(
      user: @learner, enrollment: @pilot_enrollment, content_block: @text_block,
      submission_type: :text_submission, text: "GET retrieves resources; POST creates them.", num_submissions: 1
    )
    baseline_fp = Ai::Grading::FreshnessFingerprint.compute(submission: submission, config: @config)
    assert_equal 64, baseline_fp.length
    assert_equal baseline_fp, Ai::Grading::FreshnessFingerprint.compute(submission: submission, config: @config)

    suggestion = AiGradingSuggestion.create!(
      school: @csg, cohort: @pilot_cohort, submission: submission,
      learner_user: @learner, requested_by_user: @assigned_instructor,
      attempt_number: 1, status: "ready", input_fingerprint: baseline_fp,
      exercise_config_version: @config.config_version,
      content_expires_at: 90.days.from_now, metadata_expires_at: 12.months.from_now
    )
    assert Ai::Grading::FreshnessFingerprint.fresh?(suggestion, submission: submission, config: @config)

    # 1. Changing content_block.solution MUST NOT change the fingerprint or invalidate freshness!
    @text_block.update!(solution: "Completely rewritten instructor solution key that must never leak into grading fingerprint.")
    assert_equal baseline_fp, Ai::Grading::FreshnessFingerprint.compute(submission: submission.reload, config: @config)
    assert Ai::Grading::FreshnessFingerprint.fresh?(suggestion, submission: submission, config: @config)

    # 2. Changing criterion override invalidates fingerprint.
    @config.update!(
      criterion_overrides: {
        @criterion_artifact.id.to_s => "reflection",
        @criterion_reflection.id.to_s => "reflection"
      }
    )
    override_fp = Ai::Grading::FreshnessFingerprint.compute(submission: submission, config: @config)
    assert_not_equal baseline_fp, override_fp
    assert_not Ai::Grading::FreshnessFingerprint.fresh?(suggestion, submission: submission, config: @config)

    # Sync suggestion to current state before testing next mutations.
    suggestion.update!(input_fingerprint: override_fp, exercise_config_version: @config.config_version)
    assert Ai::Grading::FreshnessFingerprint.fresh?(suggestion, submission: submission, config: @config)

    # 3. Changing config_version invalidates freshness.
    @config.update!(config_version: @config.config_version + 1)
    assert_not Ai::Grading::FreshnessFingerprint.fresh?(suggestion, submission: submission, config: @config)
    v2_fp = Ai::Grading::FreshnessFingerprint.compute(submission: submission, config: @config)
    suggestion.update!(input_fingerprint: v2_fp, exercise_config_version: @config.config_version)
    assert Ai::Grading::FreshnessFingerprint.fresh?(suggestion, submission: submission, config: @config)

    # 4. Changing rubric criterion text invalidates fingerprint.
    @criterion_artifact.update!(description: "Code compiles and handles edge cases cleanly.")
    text_changed_fp = Ai::Grading::FreshnessFingerprint.compute(submission: submission, config: @config)
    assert_not_equal v2_fp, text_changed_fp
    assert_not Ai::Grading::FreshnessFingerprint.fresh?(suggestion, submission: submission, config: @config)
    suggestion.update!(input_fingerprint: text_changed_fp)

    # 5. Changing rubric criterion order invalidates fingerprint.
    @criterion_artifact.update!(position: 5)
    @criterion_reflection.update!(position: 0)
    reordered_fp = Ai::Grading::FreshnessFingerprint.compute(submission: submission, config: @config)
    assert_not_equal text_changed_fp, reordered_fp
    assert_not Ai::Grading::FreshnessFingerprint.fresh?(suggestion, submission: submission, config: @config)
    suggestion.update!(input_fingerprint: reordered_fp)

    # 6. Changing active grading scale invalidates fingerprint.
    @csg_curriculum.update!(grading_scale: "pass_redo")
    scale_changed_fp = Ai::Grading::FreshnessFingerprint.compute(submission: submission.reload, config: @config)
    assert_not_equal reordered_fp, scale_changed_fp
    assert_not Ai::Grading::FreshnessFingerprint.fresh?(suggestion, submission: submission, config: @config)
  end

  test "B1 fails closed on pinned exercise format change and raw prework_github_sync even when cohort disables github_sync" do
    # Scenario 1: text exercise approved, then edited to repo_url_submission -> :exercise_format_changed until re-pinned.
    text_submission = Submission.create!(
      user: @learner, enrollment: @pilot_enrollment, content_block: @text_block,
      submission_type: :text_submission, text: "HTTP 200 is OK.", num_submissions: 1
    )
    assert Ai::Grading::EligibilityChecker.call(
      school_context: @assigned_context, actor: @assigned_instructor, submission: text_submission
    ).eligible?

    @text_block.update!(submission_type: :repo_url_submission)
    repo_submission = Submission.create!(
      user: @learner, enrollment: @pilot_enrollment, content_block: @text_block,
      submission_type: :repo_url_submission, repo_url: "https://github.com/example/repo",
      notes: "Notes", num_submissions: 2, created_at: 1.minute.from_now
    )
    changed_res = Ai::Grading::EligibilityChecker.call(
      school_context: @assigned_context,
      actor: @assigned_instructor,
      submission: repo_submission.reload,
      attested_excerpt: "def hello; 'world'; end"
    )
    assert changed_res.ineligible?
    assert_not changed_res.eligible_for_provider?
    assert_equal :exercise_format_changed, changed_res.reason

    # After owner re-saves config with new gate_decision_ref, pinned format updates and eligibility succeeds.
    @config.update!(gate_decision_ref: "GATE-FORMAT-REPIN-2", config_version: @config.config_version + 1)
    assert_equal "repo_url_submission", @config.reload.approved_format_for(@text_block.id)
    repinned_res = Ai::Grading::EligibilityChecker.call(
      school_context: @assigned_context,
      actor: @assigned_instructor,
      submission: repo_submission.reload,
      attested_excerpt: "def hello; 'world'; end"
    )
    assert repinned_res.eligible?
    assert repinned_res.eligible_for_provider?

    # Scenario 2: approved block edited to prework_github_sync in a cohort with github_sync off
    # must fail closed BEFORE cohort downgrade to text_submission.
    @pilot_cohort.update!(settings: @pilot_cohort.settings.to_h.deep_merge("features" => { "github_sync" => false }))
    @text_block.update!(submission_type: :prework_github_sync)
    assert_equal "text_submission", @text_block.submission_type_for(@pilot_enrollment.reload),
      "Cohort with github_sync off downgrades prework_github_sync to text_submission"

    downgraded_submission = Submission.create!(
      user: @learner, enrollment: @pilot_enrollment, content_block: @text_block,
      submission_type: :text_submission, text: "Downgraded text answer.", num_submissions: 3,
      created_at: 2.minutes.from_now
    )
    sync_res = Ai::Grading::EligibilityChecker.call(
      school_context: @assigned_context, actor: @assigned_instructor, submission: downgraded_submission.reload
    )
    assert sync_res.ineligible?
    assert_not sync_res.eligible_for_provider?
    assert_equal :disallowed_submission_type, sync_res.reason
  end

  test "S2 unassigned CSG instructor gets grader_not_authorized without leaking learner exclusion, opt-in, or approval state" do
    submission = Submission.create!(
      user: @learner, enrollment: @pilot_enrollment, content_block: @text_block,
      submission_type: :text_submission, text: "Detailed HTTP explanation.", num_submissions: 1
    )

    # Set Manual-grading-only exclusion on learner, disable cohort opt-in, and revoke approval.
    AiLearnerExclusion.create!(
      school: @csg, feature_key: "grading", user: @learner, active: true, set_at: Time.current
    )
    res_with_exclusion = Ai::Grading::EligibilityChecker.call(
      school_context: @unassigned_context, actor: @unassigned_instructor, submission: submission
    )
    assert res_with_exclusion.ineligible?
    assert_equal :grader_not_authorized, res_with_exclusion.reason

    @pilot_cohort.update!(settings: { "features" => { "ai_grading_assistant" => false } })
    res_without_opt_in = Ai::Grading::EligibilityChecker.call(
      school_context: @unassigned_context, actor: @unassigned_instructor, submission: submission.reload
    )
    assert res_without_opt_in.ineligible?
    assert_equal :grader_not_authorized, res_without_opt_in.reason

    AiFeatureApproval.for_school_feature(@csg.id, "grading").update_all(status: "revoked", revoked_at: Time.current)
    res_without_approval = Ai::Grading::EligibilityChecker.call(
      school_context: @unassigned_context, actor: @unassigned_instructor, submission: submission.reload
    )
    assert res_without_approval.ineligible?
    assert_equal :grader_not_authorized, res_without_approval.reason
  end

  private

  def assert_zero_provider_calls
    original_new = Ai::AnthropicClient.method(:new)
    Ai::AnthropicClient.define_singleton_method(:new) { |*_, **_| raise "Provider must not be called during eligibility check" }
    yield
  ensure
    Ai::AnthropicClient.define_singleton_method(:new, original_new)
  end
end
