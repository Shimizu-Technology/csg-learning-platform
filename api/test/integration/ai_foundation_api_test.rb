require "test_helper"

class AiFoundationApiTest < ActionDispatch::IntegrationTest
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID].freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @csg = School.csg
    @csg.update!(time_zone: "Pacific/Guam")
    @school_b = School.create!(slug: "actualize-ai-test", name: "Actualize AI Test", time_zone: "America/Chicago")

    @owner = User.create!(clerk_id: "aif_owner", email: "aif-owner@example.test", role: :admin)
    @csg_admin = User.create!(clerk_id: "aif_csg_admin", email: "aif-csg-admin@example.test", role: :admin)
    @school_b_admin = User.create!(clerk_id: "aif_b_admin", email: "aif-b-admin@example.test", role: :admin)
    @assigned_instructor = User.create!(clerk_id: "aif_assigned_inst", email: "aif-assigned-inst@example.test", role: :instructor)
    @unassigned_instructor = User.create!(clerk_id: "aif_unassigned_inst", email: "aif-unassigned-inst@example.test", role: :instructor)
    @observer = User.create!(clerk_id: "aif_observer", email: "aif-observer@example.test", role: :student)
    @student_a = User.create!(clerk_id: "aif_student_a", email: "aif-student-a@example.test", role: :student)
    @student_b = User.create!(clerk_id: "aif_student_b", email: "aif-student-b@example.test", role: :student)
    @foreign_student = User.create!(clerk_id: "aif_foreign_student", email: "aif-foreign-student@example.test", role: :student)

    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@csg.slug},#{@school_b.slug}"
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s

    @csg.school_memberships.create!(user: @owner, role: :admin, state: :active)
    @school_b.school_memberships.create!(user: @owner, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @csg_admin, role: :admin, state: :active)
    @school_b.school_memberships.create!(user: @school_b_admin, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @assigned_instructor, role: :instructor, state: :active)
    @csg.school_memberships.create!(user: @unassigned_instructor, role: :instructor, state: :active)
    @csg.school_memberships.create!(user: @observer, role: :observer, state: :active)
    ObserverAcknowledgement.create!(school: @csg, user: @observer, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)
    @csg.school_memberships.create!(user: @student_a, role: :student, state: :active)
    @school_b.school_memberships.create!(user: @student_a, role: :student, state: :active)
    @csg.school_memberships.create!(user: @student_b, role: :student, state: :active)
    @school_b.school_memberships.create!(user: @foreign_student, role: :student, state: :active)

    @csg_curriculum = Curriculum.create!(name: "CSG AI Foundation Curriculum", school_id: @csg.id)
    @cohort_a = Cohort.create!(name: "CSG Cohort A", curriculum: @csg_curriculum, school_id: @csg.id, start_date: Date.current, status: :active)
    @cohort_b = Cohort.create!(name: "CSG Cohort B", curriculum: @csg_curriculum, school_id: @csg.id, start_date: Date.current, status: :active)

    @school_b_curriculum = Curriculum.create!(name: "School B AI Curriculum", school_id: @school_b.id)
    @cohort_school_b = Cohort.create!(name: "School B Cohort", curriculum: @school_b_curriculum, school_id: @school_b.id, start_date: Date.current, status: :active)

    CohortInstructorAssignment.create!(user: @assigned_instructor, cohort: @cohort_a, school_id: @csg.id)
    Enrollment.create!(user: @student_a, cohort: @cohort_a, school_id: @csg.id, curriculum_id: @csg_curriculum.id)
    Enrollment.create!(user: @student_b, cohort: @cohort_b, school_id: @csg.id, curriculum_id: @csg_curriculum.id)
    Enrollment.create!(user: @student_a, cohort: @cohort_school_b, school_id: @school_b.id, curriculum_id: @school_b_curriculum.id)
    Enrollment.create!(user: @foreign_student, cohort: @cohort_school_b, school_id: @school_b.id, curriculum_id: @school_b_curriculum.id)
  end

  teardown do
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "all ai_foundation endpoints fail closed when school context is inactive" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    as_user(@owner, school: @csg) do
      get "/api/v1/ai_foundation/approvals", headers: @headers
      assert_response :forbidden

      get "/api/v1/ai_foundation/budgets", headers: @headers
      assert_response :forbidden

      get "/api/v1/ai_foundation/exclusions", headers: @headers
      assert_response :forbidden

      get "/api/v1/ai_foundation/audit_events", headers: @headers
      assert_response :forbidden

      get "/api/v1/ai_foundation/usage_summary", headers: @headers
      assert_response :forbidden
    end
  end

  test "approvals: owner records, school admin 403 on create, owner and admin can revoke and disable switch" do
    payload = {
      feature_key: "grading",
      approval_reference: "CSG-2026-001",
      permitted_use: "Instructor-reviewed draft grading",
      policy_version: "v1.0",
      effective_on: "2026-12-06",
      provider_terms_verified_at: "2026-12-06T00:00:00Z",
      disclosure_summary: "Approved grading disclosure."
    }

    # School admin cannot create approval.
    as_user(@csg_admin, school: @csg) do
      post "/api/v1/ai_foundation/approvals", headers: @headers, params: payload, as: :json
      assert_response :forbidden
    end

    # Unknown feature returns 422.
    as_user(@owner, school: @csg) do
      post "/api/v1/ai_foundation/approvals", headers: @headers, params: payload.merge(feature_key: "unknown"), as: :json
      assert_response :unprocessable_entity
    end

    # Platform owner creates approval (audited).
    approval_id = nil
    assert_difference [ "AiFeatureApproval.count", "AiAuditEvent.count" ], 1 do
      as_user(@owner, school: @csg) do
        post "/api/v1/ai_foundation/approvals", headers: @headers, params: payload, as: :json
        assert_response :created
        body = response.parsed_body.fetch("approval")
        approval_id = body.fetch("id")
        assert_equal "active", body["status"]
        assert_equal @owner.id, body["approved_by_user_id"]
      end
    end

    audit = AiAuditEvent.order(:id).last
    assert_equal "approval_recorded", audit.event_type
    assert_equal @owner.id, audit.actor_user_id
    assert_equal approval_id, audit.payload_meta["approval_id"]

    # Duplicate active approval returns 422.
    as_user(@owner, school: @csg) do
      post "/api/v1/ai_foundation/approvals", headers: @headers, params: payload, as: :json
      assert_response :unprocessable_entity
    end

    # School admin reads own school approvals only; School B sees none.
    as_user(@csg_admin, school: @csg) do
      get "/api/v1/ai_foundation/approvals", headers: @headers
      assert_response :success
      assert_equal [ approval_id ], response.parsed_body["approvals"].map { |row| row["id"] }
    end
    as_user(@school_b_admin, school: @school_b) do
      get "/api/v1/ai_foundation/approvals", headers: @headers
      assert_response :success
      assert_empty response.parsed_body["approvals"]
    end

    # Foreign school cannot revoke CSG approval (404).
    as_user(@school_b_admin, school: @school_b) do
      post "/api/v1/ai_foundation/approvals/#{approval_id}/revoke", headers: @headers
      assert_response :not_found
    end

    # Instructor, student, observer receive 403 on index and revoke.
    [ @assigned_instructor, @student_a, @observer ].each do |user|
      as_user(user, school: @csg) do
        get "/api/v1/ai_foundation/approvals", headers: @headers
        assert_response :forbidden
        post "/api/v1/ai_foundation/approvals/#{approval_id}/revoke", headers: @headers
        assert_response :forbidden
      end
    end

    # Enable school switch as platform owner, then revoke as CSG school admin.
    as_user(@owner, school: @csg) do
      patch "/api/v1/feature_settings", headers: @headers, params: { features: { ai_grading_assistant: true } }, as: :json
      assert_response :success
      assert_equal true, SchoolSetting.find_by!(school_id: @csg.id).features["ai_grading_assistant"]
    end

    assert_difference [ "AiAuditEvent.count", "FeatureSwitchChange.count" ], 1 do
      as_user(@csg_admin, school: @csg) do
        post "/api/v1/ai_foundation/approvals/#{approval_id}/revoke", headers: @headers
        assert_response :success
        assert_equal "revoked", response.parsed_body.dig("approval", "status")
        assert_equal @csg_admin.id, response.parsed_body.dig("approval", "revoked_by_user_id")
        assert_equal true, response.parsed_body["switch_disabled"]
      end
    end

    assert_equal false, SchoolSetting.find_by!(school_id: @csg.id).features["ai_grading_assistant"]
    revoke_audit = AiAuditEvent.order(:id).last
    assert_equal "approval_revoked", revoke_audit.event_type
    assert_equal @csg_admin.id, revoke_audit.actor_user_id
    assert_equal true, revoke_audit.payload_meta["switch_disabled"]

    # FeatureSwitchChange diff renders cleanly in GET /api/v1/feature_settings/changes.
    as_user(@csg_admin, school: @csg) do
      get "/api/v1/feature_settings/changes", headers: @headers
      assert_response :success
      latest_diff = response.parsed_body.dig("changes", 0, "diff")
      assert_includes latest_diff, { "key" => "ai_grading_assistant", "from" => true, "to" => false }
    end

    # Double revoke fails with 422.
    as_user(@owner, school: @csg) do
      post "/api/v1/ai_foundation/approvals/#{approval_id}/revoke", headers: @headers
      assert_response :unprocessable_entity
    end

    # Platform owner can record a replacement approval and also revoke it.
    as_user(@owner, school: @csg) do
      post "/api/v1/ai_foundation/approvals", headers: @headers, params: payload.merge(approval_reference: "CSG-2026-002"), as: :json
      assert_response :created
      second_id = response.parsed_body.dig("approval", "id")

      post "/api/v1/ai_foundation/approvals/#{second_id}/revoke", headers: @headers
      assert_response :success
      assert_equal "revoked", response.parsed_body.dig("approval", "status")
      assert_equal false, response.parsed_body["switch_disabled"]
    end
  end

  test "budgets and reconciliations are platform-owner-only, audited, and school-scoped" do
    # School admin forbidden from mutating budgets.
    as_user(@csg_admin, school: @csg) do
      put "/api/v1/ai_foundation/budgets/grading", headers: @headers,
        params: { monthly_limit_microdollars: 25_000_000 }, as: :json
      assert_response :forbidden
    end

    # Platform owner sets initial budget and updates it, both audited with before/after metadata.
    as_user(@owner, school: @csg) do
      put "/api/v1/ai_foundation/budgets/grading", headers: @headers,
        params: { monthly_limit_microdollars: 25_000_000, warning_threshold_bps: 8000 }, as: :json
      assert_response :success
      assert_equal 25_000_000, response.parsed_body.dig("budget", "monthly_limit_microdollars")
      assert_equal @owner.id, response.parsed_body.dig("budget", "updated_by_user_id")
    end

    first_audit = AiAuditEvent.order(:id).last
    assert_equal "budget_updated", first_audit.event_type
    assert_nil first_audit.payload_meta["before_monthly_limit_microdollars"]
    assert_equal 25_000_000, first_audit.payload_meta["after_monthly_limit_microdollars"]
    assert_equal 8000, first_audit.payload_meta["after_warning_threshold_bps"]

    as_user(@owner, school: @csg) do
      put "/api/v1/ai_foundation/budgets/grading", headers: @headers,
        params: { monthly_limit_microdollars: 30_000_000, warning_threshold_bps: 8500 }, as: :json
      assert_response :success
    end

    second_audit = AiAuditEvent.order(:id).last
    assert_equal "budget_updated", second_audit.event_type
    assert_equal 25_000_000, second_audit.payload_meta["before_monthly_limit_microdollars"]
    assert_equal 30_000_000, second_audit.payload_meta["after_monthly_limit_microdollars"]
    assert_equal 8000, second_audit.payload_meta["before_warning_threshold_bps"]
    assert_equal 8500, second_audit.payload_meta["after_warning_threshold_bps"]

    # School admin can read own school budgets; School B sees none.
    as_user(@csg_admin, school: @csg) do
      get "/api/v1/ai_foundation/budgets", headers: @headers
      assert_response :success
      assert_equal [ "grading" ], response.parsed_body["budgets"].map { |b| b["feature_key"] }
    end
    as_user(@school_b_admin, school: @school_b) do
      get "/api/v1/ai_foundation/budgets", headers: @headers
      assert_response :success
      assert_empty response.parsed_body["budgets"]
    end

    # Seed an ambiguous_hold claim in CSG via Ai::SpendLedger.
    AiFeatureApproval.create!(
      school: @csg, feature_key: "grading", status: "active",
      approval_reference: "CSG-REC-1", permitted_use: "Grading",
      policy_version: "v1", effective_on: Date.current,
      disclosure_summary: "Disclosure", approved_by_user: @owner
    )
    reservation = Ai::SpendLedger.reserve_single!(
      school: @csg, feature_key: "grading", reserved_microdollars: 26_000,
      prompt_version: "p1", requester_user: @assigned_instructor, subject_user: @student_a, cohort: @cohort_a
    )
    assert reservation.ok?
    claim = reservation.claim
    assert Ai::SpendLedger.authorize_transport!(claim: claim, school: @csg).ok?
    assert Ai::SpendLedger.mark_ambiguous_hold!(claim: claim).ok?

    # School admin cannot reconcile (403).
    as_user(@csg_admin, school: @csg) do
      post "/api/v1/ai_foundation/reconciliations", headers: @headers,
        params: { claim_token: claim.claim_token, actual_microdollars: 12_000, note: "Admin attempt" }, as: :json
      assert_response :forbidden
    end

    # Foreign school context cannot reconcile CSG claim (404).
    as_user(@owner, school: @school_b) do
      post "/api/v1/ai_foundation/reconciliations", headers: @headers,
        params: { claim_token: claim.claim_token, actual_microdollars: 12_000, note: "Wrong school" }, as: :json
      assert_response :not_found
    end

    # Platform owner in CSG reconciles the claim.
    as_user(@owner, school: @csg) do
      post "/api/v1/ai_foundation/reconciliations", headers: @headers,
        params: { claim_token: claim.claim_token, actual_microdollars: 12_000, note: "Verified in console" }, as: :json
      assert_response :success
      assert_equal "reconciled", response.parsed_body.dig("claim", "status")
      assert_equal 12_000, response.parsed_body.dig("claim", "settled_microdollars")
      assert_equal 0, response.parsed_body.dig("ledger", "held_microdollars")
      assert_equal 12_000, response.parsed_body.dig("ledger", "settled_microdollars")
    end

    reconcile_audit = AiAuditEvent.order(:id).last
    assert_equal "reconciliation_applied", reconcile_audit.event_type
    assert_equal @owner.id, reconcile_audit.actor_user_id
    assert_equal 12_000, reconcile_audit.payload_meta["actual_microdollars"]

    # Reconciling an already-reconciled claim returns 422; invalid inputs return 422.
    as_user(@owner, school: @csg) do
      post "/api/v1/ai_foundation/reconciliations", headers: @headers,
        params: { claim_id: claim.id, actual_microdollars: 12_000, note: "Repeat" }, as: :json
      assert_response :unprocessable_entity

      post "/api/v1/ai_foundation/reconciliations", headers: @headers,
        params: { claim_id: claim.id, actual_microdollars: -1, note: "Negative" }, as: :json
      assert_response :unprocessable_entity
    end

    # Reconciling a second ambiguous_hold claim by claim_id succeeds.
    second_res = Ai::SpendLedger.reserve_single!(
      school: @csg, feature_key: "grading", reserved_microdollars: 10_000,
      prompt_version: "p1", requester_user: @assigned_instructor, subject_user: @student_a, cohort: @cohort_a
    )
    assert Ai::SpendLedger.authorize_transport!(claim: second_res.claim, school: @csg).ok?
    assert Ai::SpendLedger.mark_ambiguous_hold!(claim: second_res.claim).ok?
    as_user(@owner, school: @csg) do
      post "/api/v1/ai_foundation/reconciliations", headers: @headers,
        params: { claim_id: second_res.claim.id, actual_microdollars: 0, note: "Unbilled confirmed" }, as: :json
      assert_response :success
      assert_equal "reconciled", response.parsed_body.dig("claim", "status")
      assert_equal 0, response.parsed_body.dig("claim", "settled_microdollars")
    end
  end

  test "exclusions enforce can_teach_cohort?, audit set/clear, and isolate schools" do
    # Unassigned instructor, observer, and student receive 403.
    [ @unassigned_instructor, @observer, @student_a ].each do |user|
      as_user(user, school: @csg) do
        get "/api/v1/ai_foundation/exclusions", headers: @headers
        assert_response :forbidden
        post "/api/v1/ai_foundation/exclusions", headers: @headers,
          params: { feature_key: "grading", user_id: @student_a.id }, as: :json
        assert_response :forbidden
      end
    end

    # Assigned instructor (Cohort A) CANNOT exclude student_b (only in Cohort B) -> 403.
    as_user(@assigned_instructor, school: @csg) do
      post "/api/v1/ai_foundation/exclusions", headers: @headers,
        params: { feature_key: "grading", user_id: @student_b.id }, as: :json
      assert_response :forbidden
    end

    # Cross-school learner (foreign_student belongs only to School B) -> 404.
    as_user(@csg_admin, school: @csg) do
      post "/api/v1/ai_foundation/exclusions", headers: @headers,
        params: { feature_key: "grading", user_id: @foreign_student.id }, as: :json
      assert_response :not_found
    end
    as_user(@assigned_instructor, school: @csg) do
      post "/api/v1/ai_foundation/exclusions", headers: @headers,
        params: { feature_key: "grading", user_id: @foreign_student.id }, as: :json
      assert_response :not_found
    end

    # Assigned instructor CAN set exclusion for student_a (enrolled in Cohort A).
    exclusion_a_id = nil
    assert_difference [ "AiLearnerExclusion.count", "AiAuditEvent.count" ], 1 do
      as_user(@assigned_instructor, school: @csg) do
        post "/api/v1/ai_foundation/exclusions", headers: @headers,
          params: { feature_key: "grading", user_id: @student_a.id, cohort_id: @cohort_a.id }, as: :json
        assert_response :created
        exclusion_a_id = response.parsed_body.dig("exclusion", "id")
        assert_equal true, response.parsed_body.dig("exclusion", "active")
        assert_equal @assigned_instructor.id, response.parsed_body.dig("exclusion", "set_by_user_id")
      end
    end

    set_audit = AiAuditEvent.order(:id).last
    assert_equal "exclusion_set", set_audit.event_type
    assert_equal @assigned_instructor.id, set_audit.actor_user_id
    assert_equal @student_a.id, set_audit.subject_user_id
    assert_equal @cohort_a.id, set_audit.cohort_id

    # Cross-school isolation: student_a is ALSO enrolled in School B, but exclusion at CSG has zero effect on School B.
    as_user(@school_b_admin, school: @school_b) do
      get "/api/v1/ai_foundation/exclusions", headers: @headers
      assert_response :success
      assert_empty response.parsed_body["exclusions"]

      delete "/api/v1/ai_foundation/exclusions/#{exclusion_a_id}", headers: @headers
      assert_response :not_found
    end
    assert_not AiLearnerExclusion.for_school_feature(@school_b.id, "grading").active.exists?(user_id: @student_a.id)

    # School admin sets exclusion for student_b (in Cohort B).
    exclusion_b_id = nil
    as_user(@csg_admin, school: @csg) do
      post "/api/v1/ai_foundation/exclusions", headers: @headers,
        params: { feature_key: "grading", user_id: @student_b.id }, as: :json
      assert_response :created
      exclusion_b_id = response.parsed_body.dig("exclusion", "id")
    end

    # Assigned instructor's GET sees only student_a (Cohort A), NOT student_b (Cohort B).
    as_user(@assigned_instructor, school: @csg) do
      get "/api/v1/ai_foundation/exclusions", headers: @headers
      assert_response :success
      assert_equal [ @student_a.id ], response.parsed_body["exclusions"].map { |row| row["user_id"] }

      # Assigned instructor cannot clear student_b's exclusion (403).
      delete "/api/v1/ai_foundation/exclusions/#{exclusion_b_id}", headers: @headers
      assert_response :forbidden

      # Assigned instructor CAN clear student_a's exclusion (audited).
      delete "/api/v1/ai_foundation/exclusions/#{exclusion_a_id}", headers: @headers
      assert_response :success
      assert_equal false, response.parsed_body.dig("exclusion", "active")
      assert_equal @assigned_instructor.id, response.parsed_body.dig("exclusion", "cleared_by_user_id")
    end

    clear_audit = AiAuditEvent.order(:id).last
    assert_equal "exclusion_cleared", clear_audit.event_type
    assert_equal @assigned_instructor.id, clear_audit.actor_user_id
    assert_equal @student_a.id, clear_audit.subject_user_id

    # School admin sees student_b active, and can clear it.
    as_user(@csg_admin, school: @csg) do
      get "/api/v1/ai_foundation/exclusions", headers: @headers
      assert_response :success
      assert_equal [ @student_b.id ], response.parsed_body["exclusions"].map { |row| row["user_id"] }

      delete "/api/v1/ai_foundation/exclusions/#{exclusion_b_id}", headers: @headers
      assert_response :success
      assert_equal false, response.parsed_body.dig("exclusion", "active")

      # Idempotent clear does not create a duplicate audit event.
      assert_no_difference "AiAuditEvent.count" do
        delete "/api/v1/ai_foundation/exclusions/#{exclusion_b_id}", headers: @headers
        assert_response :success
      end

      # Re-setting a previously cleared exclusion reactivates it and records exclusion_set.
      assert_difference "AiAuditEvent.count", 1 do
        post "/api/v1/ai_foundation/exclusions", headers: @headers,
          params: { feature_key: "grading", user_id: @student_b.id }, as: :json
        assert_response :created
        assert_equal true, response.parsed_body.dig("exclusion", "active")
        assert_nil response.parsed_body.dig("exclusion", "cleared_at")
      end

      # Idempotent set on already-active exclusion returns 200 without duplicate audit.
      assert_no_difference "AiAuditEvent.count" do
        post "/api/v1/ai_foundation/exclusions", headers: @headers,
          params: { feature_key: "grading", user_id: @student_b.id }, as: :json
        assert_response :ok
      end
    end
  end

  test "audit_events and usage_summary return minimized school-scoped data and deny non-admins" do
    # Seed records in both CSG and School B.
    csg_approval = AiFeatureApproval.create!(
      school: @csg, feature_key: "grading", status: "active",
      approval_reference: "CSG-AUDIT-1", permitted_use: "Grading",
      policy_version: "v1", effective_on: Date.current,
      disclosure_summary: "CSG disclosure", approved_by_user: @owner
    )
    AiFeatureBudget.create!(
      school: @csg, feature_key: "grading",
      monthly_limit_microdollars: 25_000_000, warning_threshold_bps: 8000, updated_by_user: @owner
    )
    AiFeatureApproval.create!(
      school: @school_b, feature_key: "grading", status: "active",
      approval_reference: "SCHB-AUDIT-1", permitted_use: "Grading",
      policy_version: "v1", effective_on: Date.current,
      disclosure_summary: "School B disclosure", approved_by_user: @owner
    )
    AiFeatureBudget.create!(
      school: @school_b, feature_key: "grading",
      monthly_limit_microdollars: 10_000_000, warning_threshold_bps: 8000, updated_by_user: @owner
    )

    csg_month = Ai::SpendLedger.billing_month_for(@csg)
    AiSpendLedger.create!(
      school: @csg, feature_key: "grading", billing_month: csg_month,
      settled_microdollars: 1_500_000, held_microdollars: 500_000
    )
    AiDispatchClaim.create!(
      school: @csg, feature_key: "grading", turn_envelope_id: SecureRandom.uuid,
      allocation_index: 1, claim_token: SecureRandom.uuid, billing_month: csg_month,
      status: "ambiguous_hold", model_id: Ai::AnthropicClient::MODEL_ID,
      prompt_version: "v1", price_schedule_version: Ai::Pricing::CURRENT_VERSION,
      reserved_microdollars: 500_000, metadata_expires_at: 12.months.from_now
    )

    csg_event = AiAuditEvent.create!(
      school: @csg, feature_key: "grading", event_type: "approval_recorded",
      actor_user: @owner, payload_meta: { "approval_id" => csg_approval.id },
      expires_at: 12.months.from_now
    )
    AiAuditEvent.create!(
      school: @csg, feature_key: "grading", event_type: "config_updated",
      actor_user: @owner, payload_meta: { "expired" => true },
      expires_at: 1.minute.ago
    )
    AiAuditEvent.create!(
      school: @school_b, feature_key: "grading", event_type: "approval_recorded",
      actor_user: @owner, payload_meta: { "school" => "b" },
      expires_at: 12.months.from_now
    )

    # Students, observers, and instructors are denied (403).
    [ @student_a, @observer, @assigned_instructor ].each do |user|
      as_user(user, school: @csg) do
        get "/api/v1/ai_foundation/audit_events", headers: @headers
        assert_response :forbidden
        get "/api/v1/ai_foundation/usage_summary", headers: @headers
        assert_response :forbidden
      end
    end

    # CSG admin sees only CSG unexpired audit events.
    as_user(@csg_admin, school: @csg) do
      get "/api/v1/ai_foundation/audit_events", headers: @headers, params: { feature_key: "grading", limit: 250 }
      assert_response :success
      events = response.parsed_body.fetch("audit_events")
      assert_equal [ csg_event.id ], events.map { |e| e["id"] }
      assert_equal @csg.id, events.first["school_id"]

      get "/api/v1/ai_foundation/usage_summary", headers: @headers
      assert_response :success
      body = response.parsed_body
      assert_equal @csg.id, body["school_id"]
      assert_equal "Pacific/Guam", body["school_time_zone"]
      assert_equal csg_month, body["billing_month"]
      assert body["reset_at"].present?

      grading = body["features"].find { |f| f["feature_key"] == "grading" }
      assert_equal csg_approval.id, grading.dig("active_approval", "id")
      assert_equal 25_000_000, grading["monthly_limit_microdollars"]
      assert_equal 1_500_000, grading["settled_microdollars"]
      assert_equal 500_000, grading["held_microdollars"]
      assert_equal 23_000_000, grading["remaining_microdollars"]
      assert_equal 1, grading["ambiguous_hold_count"]
      assert_nil grading["warning_emitted_at"]

      assert_nil body["features"].find { |f| f["feature_key"] == "study_helper" }

      get "/api/v1/ai_foundation/usage_summary", headers: @headers, params: { feature_key: "study_helper" }
      assert_response :forbidden
      assert_equal "platform_owner_required", response.parsed_body["code"]
    end

    # Platform owner still sees study_helper in usage_summary.
    as_user(@owner, school: @csg) do
      get "/api/v1/ai_foundation/usage_summary", headers: @headers
      assert_response :success
      helper = response.parsed_body["features"].find { |f| f["feature_key"] == "study_helper" }
      assert_nil helper["active_approval"]
      assert_nil helper["monthly_limit_microdollars"]
      assert_equal 0, helper["settled_microdollars"]
      assert_equal 0, helper["held_microdollars"]
      assert_nil helper["remaining_microdollars"]
    end

    # School B sees only School B's timezone, ledger, and audit events.
    as_user(@school_b_admin, school: @school_b) do
      get "/api/v1/ai_foundation/usage_summary", headers: @headers
      assert_response :success
      assert_equal "America/Chicago", response.parsed_body["school_time_zone"]
      grading = response.parsed_body["features"].find { |f| f["feature_key"] == "grading" }
      assert_equal 10_000_000, grading["monthly_limit_microdollars"]
      assert_equal 0, grading["settled_microdollars"]
      assert_equal 0, grading["ambiguous_hold_count"]
    end

    # School-local billing month diverges across Pacific/Guam (UTC+10) and America/Chicago (UTC-6).
    travel_to Time.utc(2026, 12, 31, 20, 0, 0) do
      as_user(@csg_admin, school: @csg) do
        get "/api/v1/ai_foundation/usage_summary", headers: @headers, params: { feature_key: "grading" }
        assert_response :success
        assert_equal "2027-01", response.parsed_body["billing_month"]
        assert_equal 1, response.parsed_body["features"].size
      end
      as_user(@school_b_admin, school: @school_b) do
        get "/api/v1/ai_foundation/usage_summary", headers: @headers, params: { feature_key: "grading" }
        assert_response :success
        assert_equal "2026-12", response.parsed_body["billing_month"]
      end
    end

    # Unknown feature_key or event_type returns 422.
    as_user(@csg_admin, school: @csg) do
      get "/api/v1/ai_foundation/audit_events", headers: @headers, params: { event_type: "not_real" }
      assert_response :unprocessable_entity
      get "/api/v1/ai_foundation/usage_summary", headers: @headers, params: { feature_key: "not_real" }
      assert_response :unprocessable_entity
    end
  end

  test "only PlatformOwner can unpause a cost-overrun paused budget and usage_summary exposes dispatch_paused" do
    AiFeatureApproval.create!(
      school: @csg, feature_key: "grading", status: "active",
      approval_reference: "CSG-PAUSE-1", permitted_use: "Grading",
      policy_version: "v1", effective_on: Date.current,
      disclosure_summary: "Disclosure", approved_by_user: @owner
    )
    budget = AiFeatureBudget.create!(
      school: @csg, feature_key: "grading",
      monthly_limit_microdollars: 25_000_000, warning_threshold_bps: 8000,
      dispatch_paused: true, dispatch_paused_at: Time.current,
      dispatch_pause_reason: "observed_cost_exceeded_reservation",
      updated_by_user: @owner
    )

    # Usage summary exposes dispatch_paused state
    as_user(@csg_admin, school: @csg) do
      get "/api/v1/ai_foundation/usage_summary", headers: @headers, params: { feature_key: "grading" }
      assert_response :success
      grading = response.parsed_body.fetch("features").first
      assert_equal true, grading["dispatch_paused"]
      assert_equal "observed_cost_exceeded_reservation", grading["dispatch_pause_reason"]
      assert grading["dispatch_paused_at"].present?

      # School admin cannot unpause (403)
      put "/api/v1/ai_foundation/budgets/grading", headers: @headers,
        params: { monthly_limit_microdollars: 25_000_000, dispatch_paused: false }, as: :json
      assert_response :forbidden
    end
    assert budget.reload.dispatch_paused?

    # Non-boolean dispatch_paused rejected with 422
    as_user(@owner, school: @csg) do
      put "/api/v1/ai_foundation/budgets/grading", headers: @headers,
        params: { dispatch_paused: "false" }, as: :json
      assert_response :unprocessable_entity

      # Platform owner unpauses cleanly and clears pause timestamp/reason
      put "/api/v1/ai_foundation/budgets/grading", headers: @headers,
        params: { dispatch_paused: false }, as: :json
      assert_response :success
      body = response.parsed_body.fetch("budget")
      assert_equal false, body["dispatch_paused"]
      assert_nil body["dispatch_paused_at"]
      assert_nil body["dispatch_pause_reason"]
      assert_equal 25_000_000, body["monthly_limit_microdollars"]
    end

    audit = AiAuditEvent.where(school_id: @csg.id, feature_key: "grading", event_type: "budget_updated").order(:id).last
    assert_equal true, audit.payload_meta["before_dispatch_paused"]
    assert_equal false, audit.payload_meta["after_dispatch_paused"]
  end

  test "audit_events endpoint sanitizes payload_meta through allowlist and strips claim_token and unlisted keys" do
    reconcile_event = AiAuditEvent.create!(
      school: @csg,
      feature_key: "grading",
      event_type: "reconciliation_applied",
      actor_user: @owner,
      payload_meta: {
        "claim_id" => 101,
        "claim_token" => "secret-claim-token-uuid",
        "billing_month" => "2026-12",
        "reserved_microdollars" => 26_000,
        "actual_microdollars" => 12_000,
        "raw_prompt" => "must-not-leak"
      },
      expires_at: 12.months.from_now
    )
    release_event = AiAuditEvent.create!(
      school: @csg,
      feature_key: "grading",
      event_type: "unbilled_dispatch_released",
      actor_user: @owner,
      payload_meta: {
        "claim_id" => 102,
        "claim_token" => "another-secret-token",
        "billing_month" => "2026-12",
        "reason" => "http_429",
        "reserved_microdollars" => 26_000,
        "extra_unlisted" => "hidden"
      },
      expires_at: 12.months.from_now
    )

    as_user(@csg_admin, school: @csg) do
      get "/api/v1/ai_foundation/audit_events", headers: @headers, params: { feature_key: "grading" }
      assert_response :success
      events_by_id = response.parsed_body.fetch("audit_events").index_by { |e| e["id"] }

      rec_meta = events_by_id.fetch(reconcile_event.id).fetch("payload_meta")
      assert_equal 101, rec_meta["claim_id"]
      assert_equal 12_000, rec_meta["actual_microdollars"]
      assert_not rec_meta.key?("claim_token")
      assert_not rec_meta.key?("raw_prompt")

      rel_meta = events_by_id.fetch(release_event.id).fetch("payload_meta")
      assert_equal 102, rel_meta["claim_id"]
      assert_equal "http_429", rel_meta["reason"]
      assert_not rel_meta.key?("claim_token")
      assert_not rel_meta.key?("extra_unlisted")
    end

    helper_events = {
      readiness_set: AiAuditEvent.create!(
        school: @csg,
        feature_key: "study_helper",
        event_type: "readiness_set",
        actor_user: @owner,
        payload_meta: {
          "status" => "ready",
          "previous_status" => "pending",
          "family_notified_on" => "2026-12-06",
          "raw_text" => "strip-me",
          "claim_token" => "strip-token"
        },
        expires_at: 12.months.from_now
      ),
      readiness_cleared: AiAuditEvent.create!(
        school: @csg,
        feature_key: "study_helper",
        event_type: "readiness_cleared",
        actor_user: @owner,
        payload_meta: {
          "previous_status" => "ready",
          "raw_text" => "strip-me",
          "claim_token" => "strip-token"
        },
        expires_at: 12.months.from_now
      ),
      conversation_read: AiAuditEvent.create!(
        school: @csg,
        feature_key: "study_helper",
        event_type: "conversation_read",
        actor_user: @owner,
        payload_meta: {
          "access_path" => "instructor_review",
          "raw_text" => "strip-me",
          "claim_token" => "strip-token"
        },
        expires_at: 12.months.from_now
      ),
      test_cohort_set: AiAuditEvent.create!(
        school: @csg,
        feature_key: "study_helper",
        event_type: "test_cohort_set",
        actor_user: @owner,
        payload_meta: {
          "daily_limit_override" => 25,
          "previous_daily_limit_override" => 10,
          "raw_text" => "strip-me",
          "claim_token" => "strip-token"
        },
        expires_at: 12.months.from_now
      )
    }

    as_user(@csg_admin, school: @csg) do
      get "/api/v1/ai_foundation/audit_events", headers: @headers, params: { feature_key: "study_helper" }
      assert_response :success
      events_by_id = response.parsed_body.fetch("audit_events").index_by { |e| e["id"] }

      assert_equal(
        { "status" => "ready", "previous_status" => "pending", "family_notified_on" => "2026-12-06" },
        events_by_id.fetch(helper_events[:readiness_set].id).fetch("payload_meta")
      )
      assert_equal(
        { "previous_status" => "ready" },
        events_by_id.fetch(helper_events[:readiness_cleared].id).fetch("payload_meta")
      )
      assert_equal(
        { "access_path" => "instructor_review" },
        events_by_id.fetch(helper_events[:conversation_read].id).fetch("payload_meta")
      )
      assert_equal(
        { "daily_limit_override" => 25, "previous_daily_limit_override" => 10 },
        events_by_id.fetch(helper_events[:test_cohort_set].id).fetch("payload_meta")
      )
    end
  end

  test "PlatformOwner without School B membership reads School B 80 percent warning via GET /api/v1/notifications in CSG context" do
    # Remove owner's membership from School B so owner is only a member of CSG
    SchoolMembership.where(school_id: @school_b.id, user_id: @owner.id).delete_all

    AiFeatureApproval.create!(
      school: @school_b, feature_key: "grading", status: "active",
      approval_reference: "SCHB-WARN-1", permitted_use: "Grading",
      policy_version: "v1", effective_on: Date.current,
      disclosure_summary: "Disclosure", approved_by_user: @owner
    )
    AiFeatureBudget.create!(
      school: @school_b, feature_key: "grading",
      monthly_limit_microdollars: 100_000, warning_threshold_bps: 8000,
      updated_by_user: @owner
    )

    res = Ai::SpendLedger.reserve_single!(
      school: @school_b, feature_key: "grading", reserved_microdollars: 85_000, prompt_version: "v1"
    )
    assert res.ok?

    owner_notice = Notification.find_by!(user: @owner, notifiable: res.ledger)
    assert_nil owner_notice.school_id

    as_user(@owner, school: @csg) do
      get "/api/v1/notifications", headers: @headers
      assert_response :success
      ids = response.parsed_body.fetch("notifications").map { |n| n["id"] }
      assert_includes ids, owner_notice.id
    end

    as_user(@csg_admin, school: @csg) do
      get "/api/v1/notifications", headers: @headers
      assert_response :success
      ids = response.parsed_body.fetch("notifications").map { |n| n["id"] }
      assert_not_includes ids, owner_notice.id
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
