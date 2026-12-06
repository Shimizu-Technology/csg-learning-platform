require "test_helper"

class AiFoundationDeletionTest < ActiveSupport::TestCase
  EXPECTED_AI_DISPOSABLE_USER_REFS = %w[
    ai_feature_approvals.approved_by_user_id
    ai_feature_approvals.revoked_by_user_id
    ai_feature_budgets.updated_by_user_id
    ai_dispatch_claims.requester_user_id
    ai_dispatch_claims.subject_user_id
    ai_dispatch_claims.reconciled_by_user_id
    ai_learner_exclusions.user_id
    ai_learner_exclusions.set_by_user_id
    ai_learner_exclusions.cleared_by_user_id
    ai_audit_events.actor_user_id
    ai_audit_events.subject_user_id
  ].freeze

  test "User.hard_delete_blocking_references excludes all 11 AI user FK columns and Cohort retained history excludes ai tables" do
    blocking = User.hard_delete_blocking_references
    EXPECTED_AI_DISPOSABLE_USER_REFS.each do |ref|
      assert_includes User::HARD_DELETE_DISPOSABLE_REFERENCES, ref
      refute_includes blocking, ref, "#{ref} must not block user hard deletion"
    end

    cohort_constraints = Cohort.const_get(:RETAINED_HISTORY_CONSTRAINTS)
    assert cohort_constraints.none? { |name| name.include?("ai_") }, "No ai_* table may be in Cohort::RETAINED_HISTORY_CONSTRAINTS"
  end

  test "deleting a user referenced by all 11 AI columns succeeds and preserves unsettled financial holds" do
    school = School.create!(slug: "ai-del-user-#{SecureRandom.hex(4)}", name: "AI Delete User School", time_zone: "Pacific/Guam")
    curriculum = Curriculum.create!(school_id: school.id, name: "AI Delete Curriculum")
    cohort = Cohort.create!(school_id: school.id, curriculum: curriculum, name: "AI Delete Cohort", start_date: Date.current)
    other_learner = User.create!(clerk_id: "clerk_other_#{SecureRandom.hex(4)}", email: "other-#{SecureRandom.hex(4)}@example.test", role: :student)
    target = User.create!(clerk_id: "pending_#{SecureRandom.uuid}", email: "ai-target-#{SecureRandom.hex(4)}@example.test", role: :student)
    now = Time.current

    approval = AiFeatureApproval.create!(
      school: school, feature_key: "grading", status: "revoked",
      approval_reference: "APR-DEL-1", permitted_use: "test", policy_version: "v1",
      effective_on: Date.current, disclosure_summary: "test",
      approved_by_user: target, revoked_by_user: target, revoked_at: now
    )
    budget = AiFeatureBudget.create!(
      school: school, feature_key: "grading", monthly_limit_microdollars: 25_000_000, updated_by_user: target
    )
    ledger = AiSpendLedger.create!(
      school: school, feature_key: "grading", billing_month: "2026-12", settled_microdollars: 0, held_microdollars: 26_000
    )
    unsettled_claim = AiDispatchClaim.create!(
      school: school, feature_key: "grading", turn_envelope_id: SecureRandom.uuid, allocation_index: 1,
      claim_token: SecureRandom.uuid, billing_month: "2026-12", status: "ambiguous_hold",
      requester_user: target, subject_user: target, reconciled_by_user: target, cohort: cohort,
      model_id: "claude-sonnet-5-5", prompt_version: "v1", price_schedule_version: "sonnet_5_5_v1",
      reserved_microdollars: 26_000, metadata_expires_at: 12.months.from_now
    )
    own_exclusion = AiLearnerExclusion.create!(
      school: school, feature_key: "grading", user: target, active: true,
      set_by_user: target, cleared_by_user: target, set_at: now
    )
    other_exclusion = AiLearnerExclusion.create!(
      school: school, feature_key: "grading", user: other_learner, active: true,
      set_by_user: target, cleared_by_user: target, set_at: now
    )
    audit = AiAuditEvent.create!(
      school: school, feature_key: "grading", event_type: "exclusion_set",
      actor_user: target, subject_user: target, cohort: cohort,
      payload_meta: { "active" => true }, expires_at: 12.months.from_now, created_at: now
    )

    assert_empty target.hard_delete_blockers
    assert target.safe_to_hard_delete?
    target.destroy!

    assert_not User.exists?(target.id)
    assert_not AiLearnerExclusion.exists?(own_exclusion.id)

    # Unsettled financial hold & ledger survive with user FKs nulled
    unsettled_claim.reload
    assert_equal "ambiguous_hold", unsettled_claim.status
    assert_equal 26_000, unsettled_claim.reserved_microdollars
    assert_nil unsettled_claim.requester_user_id
    assert_nil unsettled_claim.subject_user_id
    assert_nil unsettled_claim.reconciled_by_user_id
    assert_equal 26_000, ledger.reload.held_microdollars

    # Other AI records survive with user FKs nulled
    assert_nil approval.reload.approved_by_user_id
    assert_nil approval.revoked_by_user_id
    assert_nil budget.reload.updated_by_user_id
    assert_nil other_exclusion.reload.set_by_user_id
    assert_nil other_exclusion.cleared_by_user_id
    assert other_exclusion.active?
    assert_nil audit.reload.actor_user_id
    assert_nil audit.subject_user_id
  end

  test "deleting a cohort with AI claims and audit rows succeeds, preserves unsettled holds, and keeps school exclusions active" do
    school = School.create!(slug: "ai-del-cohort-#{SecureRandom.hex(4)}", name: "AI Delete Cohort School", time_zone: "Pacific/Guam")
    curriculum = Curriculum.create!(school_id: school.id, name: "AI Cohort Curriculum")
    cohort = Cohort.create!(school_id: school.id, curriculum: curriculum, name: "AI Cohort", start_date: Date.current)
    learner = User.create!(clerk_id: "clerk_cohort_del_#{SecureRandom.hex(4)}", email: "cohort-del-#{SecureRandom.hex(4)}@example.test", role: :student)
    now = Time.current

    ledger = AiSpendLedger.create!(
      school: school, feature_key: "grading", billing_month: "2026-12", settled_microdollars: 0, held_microdollars: 26_000
    )
    claim = AiDispatchClaim.create!(
      school: school, feature_key: "grading", turn_envelope_id: SecureRandom.uuid, allocation_index: 1,
      claim_token: SecureRandom.uuid, billing_month: "2026-12", status: "ambiguous_hold",
      subject_user: learner, cohort: cohort,
      model_id: "claude-sonnet-5-5", prompt_version: "v1", price_schedule_version: "sonnet_5_5_v1",
      reserved_microdollars: 26_000, metadata_expires_at: 12.months.from_now
    )
    audit = AiAuditEvent.create!(
      school: school, feature_key: "grading", event_type: "stale_claim_swept",
      subject_user: learner, cohort: cohort,
      payload_meta: { "claim_id" => claim.id }, expires_at: 12.months.from_now, created_at: now
    )
    exclusion = AiLearnerExclusion.create!(
      school: school, feature_key: "grading", user: learner, active: true, set_at: now
    )

    assert cohort.destroy
    assert_not Cohort.exists?(cohort.id)

    assert_nil claim.reload.cohort_id
    assert_equal 26_000, claim.reserved_microdollars
    assert_equal 26_000, ledger.reload.held_microdollars
    assert_nil audit.reload.cohort_id
    assert exclusion.reload.active?, "Cohort deletion must keep school-wide learner exclusion active"
  end
end
