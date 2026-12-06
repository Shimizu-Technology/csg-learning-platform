require "test_helper"

class AiGradingExerciseConfigTest < ActionDispatch::IntegrationTest
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID].freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @csg = School.csg
    @school_b = School.create!(slug: "grading-cfg-school-b", name: "Grading Config School B", time_zone: "America/Chicago")

    @owner = User.create!(clerk_id: "gcfg_owner", email: "gcfg-owner@example.test", role: :admin)
    @csg_admin = User.create!(clerk_id: "gcfg_csg_admin", email: "gcfg-csg-admin@example.test", role: :admin)
    @assigned_instructor = User.create!(clerk_id: "gcfg_assigned_inst", email: "gcfg-assigned@example.test", role: :instructor)
    @unassigned_instructor = User.create!(clerk_id: "gcfg_unassigned_inst", email: "gcfg-unassigned@example.test", role: :instructor)
    @observer = User.create!(clerk_id: "gcfg_observer", email: "gcfg-observer@example.test", role: :student)
    @learner = User.create!(clerk_id: "gcfg_learner", email: "gcfg-learner@example.test", role: :student)

    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@csg.slug},#{@school_b.slug}"
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s

    @csg.school_memberships.create!(user: @owner, role: :admin, state: :active)
    @school_b.school_memberships.create!(user: @owner, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @csg_admin, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @assigned_instructor, role: :instructor, state: :active)
    @csg.school_memberships.create!(user: @unassigned_instructor, role: :instructor, state: :active)
    @csg.school_memberships.create!(user: @observer, role: :observer, state: :active)
    ObserverAcknowledgement.create!(school: @csg, user: @observer, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)
    @csg.school_memberships.create!(user: @learner, role: :student, state: :active)

    @csg_curriculum = Curriculum.create!(name: "CSG Grading Config Cur", school_id: @csg.id, status: :active)
    @pilot_cohort = Cohort.create!(name: "CSG Pilot Cohort", curriculum: @csg_curriculum, school_id: @csg.id, start_date: Date.current, status: :active)
    @other_cohort = Cohort.create!(name: "CSG Non-Pilot Cohort", curriculum: @csg_curriculum, school_id: @csg.id, start_date: Date.current, status: :active)
    CohortInstructorAssignment.create!(user: @assigned_instructor, cohort: @pilot_cohort, school_id: @csg.id)
    @enrollment = Enrollment.create!(user: @learner, cohort: @pilot_cohort, school_id: @csg.id, curriculum_id: @csg_curriculum.id)

    @csg_module = CurriculumModule.create!(curriculum: @csg_curriculum, name: "Module 1", position: 0)
    @csg_lesson = Lesson.create!(curriculum_module: @csg_module, title: "Lesson 1", position: 0, release_day: 0)

    @rubric = Rubric.create!(
      curriculum: @csg_curriculum,
      title: "Exercise Rubric",
      rubric_criteria_attributes: [
        { title: "Correctness", description: "Meets requirements", position: 0 },
        { title: "Reflection", description: "Explains design decisions", position: 1 }
      ]
    )
    @criterion_code, @criterion_reflection = @rubric.rubric_criteria.ordered.to_a

    @text_block = ContentBlock.create!(
      lesson: @csg_lesson, block_type: :exercise, submission_type: :text_submission,
      title: "Written Exercise", body: "Explain HTTP status codes.", position: 0, rubric: @rubric
    )
    @repo_block = ContentBlock.create!(
      lesson: @csg_lesson, block_type: :exercise, submission_type: :repo_url_submission,
      title: "Repo Exercise", body: "Build a CLI app.", position: 1, rubric: @rubric
    )
    @repo_live_block = ContentBlock.create!(
      lesson: @csg_lesson, block_type: :exercise, submission_type: :repo_and_live_url_submission,
      title: "Live App Exercise", body: "Deploy a web app.", position: 2, rubric: @rubric
    )
    @manual_block = ContentBlock.create!(
      lesson: @csg_lesson, block_type: :exercise, submission_type: :manual_complete,
      title: "Manual Exercise", body: "Mark done.", position: 3, rubric: @rubric
    )
    @github_sync_block = ContentBlock.create!(
      lesson: @csg_lesson, block_type: :exercise, submission_type: :prework_github_sync,
      title: "GitHub Sync Exercise", body: "Sync repo.", position: 4, rubric: @rubric
    )
    @runner_block = ContentBlock.create!(
      lesson: @csg_lesson, block_type: :exercise, submission_type: :text_submission,
      title: "Runner Exercise", body: "Pass ruby tests.", position: 5, rubric: @rubric,
      submission_config: { "runner" => { "enabled" => true, "language" => "ruby" } }
    )
    @no_rubric_block = ContentBlock.create!(
      lesson: @csg_lesson, block_type: :exercise, submission_type: :text_submission,
      title: "No Rubric Exercise", body: "Write essay.", position: 6, rubric: nil
    )

    @school_b_curriculum = Curriculum.create!(name: "School B Cur", school_id: @school_b.id, status: :active)
    @school_b_cohort = Cohort.create!(name: "School B Cohort", curriculum: @school_b_curriculum, school_id: @school_b.id, start_date: Date.current, status: :active)
    @school_b_module = CurriculumModule.create!(curriculum: @school_b_curriculum, name: "B Mod", position: 0)
    @school_b_lesson = Lesson.create!(curriculum_module: @school_b_module, title: "B Lesson", position: 0, release_day: 0)
    @school_b_rubric = Rubric.create!(
      curriculum: @school_b_curriculum,
      title: "School B Rubric",
      rubric_criteria_attributes: [ { title: "Quality", description: "Works well", position: 0 } ]
    )
    @school_b_block = ContentBlock.create!(
      lesson: @school_b_lesson, block_type: :exercise, submission_type: :text_submission,
      title: "School B Exercise", body: "Explain concepts.", position: 0, rubric: @school_b_rubric
    )

    Ai::Grading::Phase1ScopeGuard.register_cohort_opt_in_gate!
  end

  teardown do
    Ai::Grading::Phase1ScopeGuard.register_cohort_opt_in_gate!
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "inactive school context fails closed on GET and PUT" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    as_user(@owner, school: @csg) do
      get "/api/v1/ai_foundation/grading_exercise_config", headers: @headers
      assert_response :forbidden

      put "/api/v1/ai_foundation/grading_exercise_config",
        headers: @headers,
        params: { pilot_cohort_id: @pilot_cohort.id, approved_exercise_ids: [ @text_block.id ] },
        as: :json
      assert_response :forbidden
    end
  end

  test "only platform owner can PUT; school admin, assigned/unassigned instructors, observer, and learner get 403" do
    payload = {
      pilot_cohort_id: @pilot_cohort.id,
      approved_exercise_ids: [ @text_block.id ],
      criterion_overrides: {},
      gate_decision_ref: "GATE-2026-12-06-A"
    }

    [ @csg_admin, @assigned_instructor, @unassigned_instructor, @observer, @learner ].each do |actor|
      as_user(actor, school: @csg) do
        put "/api/v1/ai_foundation/grading_exercise_config", headers: @headers, params: payload, as: :json
        assert_response :forbidden, "Expected 403 on PUT for #{actor.email}"
      end
    end
    assert_equal 0, AiGradingExerciseConfig.count

    # GET access: unassigned instructor, observer, learner denied 403; owner, admin, assigned instructor allowed 200.
    [ @unassigned_instructor, @observer, @learner ].each do |actor|
      as_user(actor, school: @csg) do
        get "/api/v1/ai_foundation/grading_exercise_config", headers: @headers
        assert_response :forbidden, "Expected 403 on GET for #{actor.email}"
      end
    end

    [ @owner, @csg_admin, @assigned_instructor ].each do |actor|
      as_user(actor, school: @csg) do
        get "/api/v1/ai_foundation/grading_exercise_config", headers: @headers
        assert_response :success
        assert_nil response.parsed_body["grading_exercise_config"]
      end
    end
  end

  test "platform owner CRUD audits before/after with actor and timestamp, validates exercise rules, enforces gate_decision_ref on expansion, and invalidates freshness" do
    # Reject invalid exercise types, runner-enabled, missing rubric, cross-school, and bad criterion overrides.
    as_user(@owner, school: @csg) do
      [
        { pilot_cohort_id: @pilot_cohort.id, approved_exercise_ids: [ @manual_block.id ] },
        { pilot_cohort_id: @pilot_cohort.id, approved_exercise_ids: [ @github_sync_block.id ] },
        { pilot_cohort_id: @pilot_cohort.id, approved_exercise_ids: [ @runner_block.id ] },
        { pilot_cohort_id: @pilot_cohort.id, approved_exercise_ids: [ @no_rubric_block.id ] },
        { pilot_cohort_id: @pilot_cohort.id, approved_exercise_ids: [ @school_b_block.id ] },
        { pilot_cohort_id: @school_b_cohort.id, approved_exercise_ids: [ @text_block.id ] },
        {
          pilot_cohort_id: @pilot_cohort.id,
          approved_exercise_ids: [ @text_block.id ],
          criterion_overrides: { @school_b_rubric.rubric_criteria.first.id.to_s => "reflection" }
        },
        {
          pilot_cohort_id: @pilot_cohort.id,
          approved_exercise_ids: [ @text_block.id ],
          criterion_overrides: { @criterion_code.id.to_s => "invalid_kind" }
        }
      ].each do |bad_payload|
        put "/api/v1/ai_foundation/grading_exercise_config", headers: @headers, params: bad_payload, as: :json
        assert_response :unprocessable_entity, "Expected 422 for payload #{bad_payload.inspect}"
      end
    end
    assert_equal 0, AiGradingExerciseConfig.count

    # Create initial valid config.
    assert_difference [ "AiGradingExerciseConfig.count", "AiAuditEvent.count" ], 1 do
      as_user(@owner, school: @csg) do
        put "/api/v1/ai_foundation/grading_exercise_config",
          headers: @headers,
          params: {
            pilot_cohort_id: @pilot_cohort.id,
            approved_exercise_ids: [ @text_block.id ],
            criterion_overrides: {},
            gate_decision_ref: "GATE-INIT-1"
          },
          as: :json
        assert_response :success
        body = response.parsed_body.fetch("grading_exercise_config")
        assert_equal @pilot_cohort.id, body["pilot_cohort_id"]
        assert_equal [ @text_block.id ], body["approved_exercise_ids"]
        assert_equal({ @text_block.id.to_s => "text_submission" }, body["approved_exercise_formats"])
        assert_equal({}, body["criterion_overrides"])
        assert_equal 1, body["config_version"]
        assert_equal "GATE-INIT-1", body["gate_decision_ref"]
        assert_equal @owner.id, body["updated_by_user_id"]
      end
    end

    config = AiGradingExerciseConfig.find_by!(school_id: @csg.id)
    assert_equal "external_artifact", config.evidence_kind_for(@criterion_code.id)
    assert_equal "external_artifact", config.evidence_kind_for(@criterion_reflection.id)

    create_audit = AiAuditEvent.order(:id).last
    assert_equal "grading", create_audit.feature_key
    assert_equal "config_updated", create_audit.event_type
    assert_equal @owner.id, create_audit.actor_user_id
    assert_equal @csg.id, create_audit.school_id
    assert create_audit.created_at.present?
    assert_equal "grading_exercise_config_updated", create_audit.payload_meta["action"]
    assert_nil create_audit.payload_meta["before"]
    assert_equal [ @text_block.id ], create_audit.payload_meta.dig("after", "approved_exercise_ids")
    assert_equal({ @text_block.id.to_s => "text_submission" }, create_audit.payload_meta.dig("after", "approved_exercise_formats"))
    assert_equal({}, create_audit.payload_meta.dig("after", "criterion_overrides"))

    # Build a suggestion with current FreshnessFingerprint before expanding config.
    submission = Submission.create!(
      user: @learner,
      enrollment: @enrollment,
      content_block: @text_block,
      submission_type: :text_submission,
      text: "HTTP 200 means OK and 404 means Not Found.",
      num_submissions: 1
    )
    initial_fp = Ai::Grading::FreshnessFingerprint.compute(submission: submission, config: config)
    suggestion = AiGradingSuggestion.create!(
      school: @csg,
      cohort: @pilot_cohort,
      submission: submission,
      learner_user: @learner,
      requested_by_user: @assigned_instructor,
      attempt_number: 1,
      status: "ready",
      input_fingerprint: initial_fp,
      exercise_config_version: config.config_version,
      content_expires_at: 90.days.from_now,
      metadata_expires_at: 12.months.from_now
    )
    assert Ai::Grading::FreshnessFingerprint.fresh?(suggestion, submission: submission, config: config)

    # Expanding approved_exercise_ids WITHOUT a new gate_decision_ref (same or blank) -> 422.
    as_user(@owner, school: @csg) do
      put "/api/v1/ai_foundation/grading_exercise_config",
        headers: @headers,
        params: { approved_exercise_ids: [ @text_block.id, @repo_block.id ] },
        as: :json
      assert_response :unprocessable_entity

      put "/api/v1/ai_foundation/grading_exercise_config",
        headers: @headers,
        params: { approved_exercise_ids: [ @text_block.id, @repo_block.id ], gate_decision_ref: "GATE-INIT-1" },
        as: :json
      assert_response :unprocessable_entity

      # Adding a new reflection override WITHOUT a new distinct gate_decision_ref -> 422.
      put "/api/v1/ai_foundation/grading_exercise_config",
        headers: @headers,
        params: {
          criterion_overrides: { @criterion_reflection.id.to_s => "reflection" },
          gate_decision_ref: "GATE-INIT-1"
        },
        as: :json
      assert_response :unprocessable_entity
    end
    assert_equal 1, config.reload.config_version

    # Expanding exercises + reflection override WITH a new distinct gate_decision_ref -> 200, version bumps to 2.
    assert_difference "AiAuditEvent.count", 1 do
      as_user(@owner, school: @csg) do
        put "/api/v1/ai_foundation/grading_exercise_config",
          headers: @headers,
          params: {
            approved_exercise_ids: [ @text_block.id, @repo_block.id, @repo_live_block.id ],
            criterion_overrides: { @criterion_reflection.id.to_s => "reflection" },
            gate_decision_ref: "GATE-EXPAND-2"
          },
          as: :json
        assert_response :success
        body = response.parsed_body.fetch("grading_exercise_config")
        assert_equal 2, body["config_version"]
        assert_equal "GATE-EXPAND-2", body["gate_decision_ref"]
      end
    end

    config.reload
    assert_equal "external_artifact", config.evidence_kind_for(@criterion_code.id)
    assert_equal "reflection", config.evidence_kind_for(@criterion_reflection.id)
    assert_not Ai::Grading::FreshnessFingerprint.fresh?(suggestion, submission: submission, config: config),
      "Updating AiGradingExerciseConfig must invalidate existing suggestion freshness"

    update_audit = AiAuditEvent.order(:id).last
    assert_equal "grading_exercise_config_updated", update_audit.payload_meta["action"]
    assert_equal 1, update_audit.payload_meta.dig("before", "config_version")
    assert_equal 2, update_audit.payload_meta.dig("after", "config_version")
    assert_equal [ @text_block.id ], update_audit.payload_meta.dig("before", "approved_exercise_ids")
    assert_equal [ @text_block.id, @repo_block.id, @repo_live_block.id ].sort,
      update_audit.payload_meta.dig("after", "approved_exercise_ids")

    # Narrowing update (removing exercise & reverting reflection) works WITHOUT a new gate_decision_ref.
    assert_difference "AiAuditEvent.count", 1 do
      as_user(@owner, school: @csg) do
        put "/api/v1/ai_foundation/grading_exercise_config",
          headers: @headers,
          params: {
            approved_exercise_ids: [ @text_block.id ],
            criterion_overrides: {}
          },
          as: :json
        assert_response :success
        assert_equal 3, response.parsed_body.dig("grading_exercise_config", "config_version")
      end
    end

    # Audit events endpoint exposes structured before/after for grading config_updated,
    # and strips before/after for non-grading config_updated events (N5).
    AiAuditEvent.create!(
      school_id: @csg.id,
      feature_key: "study_helper",
      event_type: "config_updated",
      actor_user_id: @owner.id,
      payload_meta: {
        "action" => "study_helper_config_updated",
        "config_id" => 99,
        "version" => 1,
        "updated_fields" => [ "prompt" ],
        "before" => { "secret" => "must_strip" },
        "after" => { "secret" => "must_strip" }
      },
      expires_at: 12.months.from_now,
      created_at: Time.current
    )

    as_user(@csg_admin, school: @csg) do
      get "/api/v1/ai_foundation/audit_events", headers: @headers, params: { feature_key: "grading", event_type: "config_updated" }
      assert_response :success
      events = response.parsed_body.fetch("audit_events")
      assert_equal 3, events.size
      latest_meta = events.first.fetch("payload_meta")
      assert_equal "grading_exercise_config_updated", latest_meta["action"]
      assert_equal 2, latest_meta.dig("before", "config_version")
      assert_equal 3, latest_meta.dig("after", "config_version")
      assert_equal({ @text_block.id.to_s => "text_submission" }, latest_meta.dig("after", "approved_exercise_formats"))

      get "/api/v1/ai_foundation/audit_events", headers: @headers, params: { feature_key: "study_helper", event_type: "config_updated" }
      assert_response :success
      helper_meta = response.parsed_body.fetch("audit_events").first.fetch("payload_meta")
      assert_equal 99, helper_meta["config_id"]
      assert_not helper_meta.key?("before")
      assert_not helper_meta.key?("after")
      assert_not helper_meta.key?("action")
    end
  end

  test "B1 and S1/N4 enforce pinned formats, reject reserved override keys, full-history case-insensitive gate_decision_ref, reflection create ref, and pilot cohort change" do
    as_user(@owner, school: @csg) do
      # Reject reserved underscore keys and non-positive-integer keys in criterion_overrides with 422.
      [
        { "_approved_exercise_formats" => "reflection" },
        { "_used_gate_decision_refs" => "external_artifact" },
        { "_custom" => "reflection" },
        { "0" => "reflection" },
        { "-1" => "reflection" }
      ].each do |bad_overrides|
        put "/api/v1/ai_foundation/grading_exercise_config",
          headers: @headers,
          params: {
            pilot_cohort_id: @pilot_cohort.id,
            approved_exercise_ids: [ @text_block.id ],
            criterion_overrides: bad_overrides,
            gate_decision_ref: "GATE-BAD-KEY"
          },
          as: :json
        assert_response :unprocessable_entity, "Expected 422 for bad criterion_overrides #{bad_overrides.inspect}"
      end

      # Model layer also rejects injected reserved keys.
      injected = AiGradingExerciseConfig.new(
        school: @csg,
        pilot_cohort: @pilot_cohort,
        approved_exercise_ids: [ @text_block.id ],
        criterion_overrides: { "_approved_exercise_formats" => { @text_block.id.to_s => "text_submission" } }
      )
      assert_not injected.valid?

      # Initial create declaring a reflection override with blank gate_decision_ref -> 422 (S1).
      put "/api/v1/ai_foundation/grading_exercise_config",
        headers: @headers,
        params: {
          pilot_cohort_id: @pilot_cohort.id,
          approved_exercise_ids: [ @text_block.id ],
          criterion_overrides: { @criterion_reflection.id.to_s => "reflection" },
          gate_decision_ref: "   "
        },
        as: :json
      assert_response :unprocessable_entity
      assert_equal 0, AiGradingExerciseConfig.count

      # Initial create with GATE-1 succeeds.
      put "/api/v1/ai_foundation/grading_exercise_config",
        headers: @headers,
        params: {
          pilot_cohort_id: @pilot_cohort.id,
          approved_exercise_ids: [ @text_block.id ],
          criterion_overrides: {},
          gate_decision_ref: "GATE-1"
        },
        as: :json
      assert_response :success
      body = response.parsed_body.fetch("grading_exercise_config")
      assert_equal({ @text_block.id.to_s => "text_submission" }, body["approved_exercise_formats"])
      assert_equal({}, body["criterion_overrides"])
      assert_not body["criterion_overrides"].keys.any? { |k| k.start_with?("_") }

      # Expand with GATE-2 succeeds.
      put "/api/v1/ai_foundation/grading_exercise_config",
        headers: @headers,
        params: {
          approved_exercise_ids: [ @text_block.id, @repo_block.id ],
          gate_decision_ref: "GATE-2"
        },
        as: :json
      assert_response :success

      # Narrowing update drops repo_block and clears gate_decision_ref; historical refs must NOT be dropped.
      put "/api/v1/ai_foundation/grading_exercise_config",
        headers: @headers,
        params: {
          approved_exercise_ids: [ @text_block.id ],
          gate_decision_ref: nil
        },
        as: :json
      assert_response :success

      # Re-expanding with GATE-1 (A -> B -> narrow -> A reuse) -> 422!
      put "/api/v1/ai_foundation/grading_exercise_config",
        headers: @headers,
        params: {
          approved_exercise_ids: [ @text_block.id, @repo_block.id ],
          gate_decision_ref: "GATE-1"
        },
        as: :json
      assert_response :unprocessable_entity

      # Re-expanding with case-only trick "gate-2" -> 422!
      put "/api/v1/ai_foundation/grading_exercise_config",
        headers: @headers,
        params: {
          approved_exercise_ids: [ @text_block.id, @repo_block.id ],
          gate_decision_ref: "gate-2"
        },
        as: :json
      assert_response :unprocessable_entity

      # Changing pilot_cohort_id to a different non-nil cohort without a new unused gate_decision_ref -> 422 (N4).
      put "/api/v1/ai_foundation/grading_exercise_config",
        headers: @headers,
        params: {
          pilot_cohort_id: @other_cohort.id,
          gate_decision_ref: "GATE-2"
        },
        as: :json
      assert_response :unprocessable_entity

      # Changing pilot_cohort_id WITH a fresh unused gate_decision_ref -> 200.
      put "/api/v1/ai_foundation/grading_exercise_config",
        headers: @headers,
        params: {
          pilot_cohort_id: @other_cohort.id,
          gate_decision_ref: "GATE-3"
        },
        as: :json
      assert_response :success
      assert_equal @other_cohort.id, response.parsed_body.dig("grading_exercise_config", "pilot_cohort_id")

      # B1: Editing approved text_block to repo_url_submission requires a new unused gate_decision_ref to re-pin format.
      @text_block.update!(submission_type: :repo_url_submission)
      put "/api/v1/ai_foundation/grading_exercise_config",
        headers: @headers,
        params: {
          approved_exercise_ids: [ @text_block.id ],
          gate_decision_ref: "gate-3"
        },
        as: :json
      assert_response :unprocessable_entity

      put "/api/v1/ai_foundation/grading_exercise_config",
        headers: @headers,
        params: {
          approved_exercise_ids: [ @text_block.id ],
          gate_decision_ref: "GATE-4"
        },
        as: :json
      assert_response :success
      assert_equal(
        { @text_block.id.to_s => "repo_url_submission" },
        response.parsed_body.dig("grading_exercise_config", "approved_exercise_formats")
      )

      # B1: Editing approved block to prework_github_sync cannot be approved even if cohort has github_sync off.
      @other_cohort.update!(settings: @other_cohort.settings.to_h.deep_merge("features" => { "github_sync" => false }))
      @text_block.update!(submission_type: :prework_github_sync)
      put "/api/v1/ai_foundation/grading_exercise_config",
        headers: @headers,
        params: {
          approved_exercise_ids: [ @text_block.id ],
          gate_decision_ref: "GATE-5"
        },
        as: :json
      assert_response :unprocessable_entity
    end
  end

  test "Phase 1 cohort opt-in gate only allows the designated CSG pilot cohort to opt in" do
    AiFeatureApproval.create!(
      school: @csg, feature_key: "grading", status: "active",
      approval_reference: "CSG-OPTIN-1", permitted_use: "Pilot grading", policy_version: "v1",
      effective_on: Date.current, disclosure_summary: "Pilot disclosure"
    )
    AiFeatureApproval.create!(
      school: @school_b, feature_key: "grading", status: "active",
      approval_reference: "B-OPTIN-1", permitted_use: "Pilot grading", policy_version: "v1",
      effective_on: Date.current, disclosure_summary: "Pilot disclosure"
    )
    AiGradingExerciseConfig.create!(
      school: @csg, pilot_cohort: @pilot_cohort, approved_exercise_ids: [ @text_block.id ],
      criterion_overrides: {}, config_version: 1, updated_by_user: @owner
    )
    AiGradingExerciseConfig.create!(
      school: @school_b, pilot_cohort: @school_b_cohort, approved_exercise_ids: [ @school_b_block.id ],
      criterion_overrides: {}, config_version: 1, updated_by_user: @owner
    )

    as_user(@owner, school: @csg) do
      patch "/api/v1/feature_settings", headers: @headers, params: { features: { ai_grading_assistant: true } }, as: :json
      assert_response :success
    end
    as_user(@owner, school: @school_b) do
      patch "/api/v1/feature_settings", headers: @headers, params: { features: { ai_grading_assistant: true } }, as: :json
      assert_response :success
    end

    # Non-pilot CSG cohort cannot opt in.
    as_user(@csg_admin, school: @csg) do
      patch "/api/v1/cohorts/#{@other_cohort.id}/feature_settings",
        headers: @headers, params: { features: { ai_grading_assistant: true } }, as: :json
      assert_response :unprocessable_entity
      assert_includes response.parsed_body["reasons"], "cohort_outside_phase1_pilot_scope"

      # Designated CSG pilot cohort CAN opt in.
      patch "/api/v1/cohorts/#{@pilot_cohort.id}/feature_settings",
        headers: @headers, params: { features: { ai_grading_assistant: true } }, as: :json
      assert_response :success
      assert_equal true, response.parsed_body.dig("features", "ai_grading_assistant")
    end

    # Non-CSG school cohort cannot opt in even with its own config + school switch + approval.
    as_user(@owner, school: @school_b) do
      patch "/api/v1/cohorts/#{@school_b_cohort.id}/feature_settings",
        headers: @headers, params: { features: { ai_grading_assistant: true } }, as: :json
      assert_response :unprocessable_entity
      assert_includes response.parsed_body["reasons"], "non_csg_school_outside_phase1_scope"
    end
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
