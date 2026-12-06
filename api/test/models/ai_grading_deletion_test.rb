require "test_helper"

class AiGradingDeletionTest < ActiveSupport::TestCase
  EXPECTED_GRADING_DISPOSABLE_USER_REFS = %w[
    ai_grading_exercise_configs.updated_by_user_id
    ai_grading_suggestions.learner_user_id
    ai_grading_suggestions.requested_by_user_id
    ai_grading_decision_events.learner_user_id
    ai_grading_decision_events.actor_user_id
  ].freeze

  ENV_KEYS = %w[PLATFORM_OWNER_USER_ID].freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    Ai::Grading::Purger.register!
  end

  teardown do
    Ai::Grading::Purger.register!
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "User.hard_delete_blocking_references excludes all 5 grading user FK columns and Cohort retained history excludes ai tables" do
    blocking = User.hard_delete_blocking_references
    EXPECTED_GRADING_DISPOSABLE_USER_REFS.each do |ref|
      assert_includes User::HARD_DELETE_DISPOSABLE_REFERENCES, ref
      refute_includes blocking, ref, "#{ref} must not block user hard deletion"
    end

    cohort_constraints = Cohort.const_get(:RETAINED_HISTORY_CONSTRAINTS)
    assert cohort_constraints.none? { |name| name.include?("ai_") }
  end

  test "deleting a user scrubs unpublished grading suggestions, de-identifies decision events and config links, and preserves unsettled holds" do
    school = School.create!(slug: "ai-grade-del-u-#{SecureRandom.hex(4)}", name: "AI Grade Del U", time_zone: "UTC")
    curriculum = Curriculum.create!(school_id: school.id, name: "Del U Cur")
    cohort = Cohort.create!(school_id: school.id, curriculum: curriculum, name: "Del U Cohort", start_date: Date.current)
    target = User.create!(clerk_id: "pending_#{SecureRandom.uuid}", email: "gdel-u-#{SecureRandom.hex(4)}@example.test", role: :student)
    other_learner = User.create!(clerk_id: "clerk_other_#{SecureRandom.hex(4)}", email: "gdel-other-#{SecureRandom.hex(4)}@example.test", role: :student)
    now = Time.current

    config = AiGradingExerciseConfig.create!(
      school: school, pilot_cohort: cohort, approved_exercise_ids: [], criterion_overrides: {},
      config_version: 1, updated_by_user: target
    )
    ledger = AiSpendLedger.create!(
      school: school, feature_key: "grading", billing_month: "2026-12", settled_microdollars: 0, held_microdollars: 32_000
    )
    unsettled_claim = AiDispatchClaim.create!(
      school: school, feature_key: "grading", turn_envelope_id: SecureRandom.uuid, allocation_index: 1,
      claim_token: SecureRandom.uuid, billing_month: "2026-12", status: "ambiguous_hold",
      requester_user: target, subject_user: target, cohort: cohort,
      model_id: "claude-sonnet-5-5", prompt_version: "v1", price_schedule_version: "sonnet_5_5_v1",
      reserved_microdollars: 32_000, metadata_expires_at: 12.months.from_now
    )
    suggestion = AiGradingSuggestion.create!(
      school: school, cohort: cohort, learner_user: target, requested_by_user: target,
      ai_dispatch_claim: unsettled_claim, attempt_number: 1, status: "ready",
      input_fingerprint: "fp-user-del-1", exercise_config_version: 1,
      evidence_segments: [ { "id" => "seg1", "text" => "Learner submitted work" } ],
      attested_excerpt: "def hello; 'world'; end",
      attested_excerpt_confirmed_at: now,
      validated_claims: [ { "claim" => "Uses method" } ],
      criterion_ratings: [ { "criterion_id" => 1, "rating" => "meets" } ],
      recommended_grade: "B",
      draft_feedback: "Nice work on the method.",
      content_expires_at: 90.days.from_now,
      metadata_expires_at: 12.months.from_now
    )
    other_suggestion = AiGradingSuggestion.create!(
      school: school, cohort: cohort, learner_user: other_learner, requested_by_user: target,
      attempt_number: 1, status: "ready",
      input_fingerprint: "fp-other-1", exercise_config_version: 1,
      draft_feedback: "Other learner feedback stays intact.",
      content_expires_at: 90.days.from_now,
      metadata_expires_at: 12.months.from_now
    )
    decision = AiGradingDecisionEvent.create!(
      school: school, cohort: cohort, learner_user: target, actor_user: target,
      ai_grading_suggestion: suggestion, attempt_number: 1,
      grade_disposition: "adopted", feedback_disposition: "edited",
      metadata: { "learner_id" => target.id, "safe_count" => 2 },
      metadata_expires_at: 12.months.from_now
    )

    assert_empty target.hard_delete_blockers
    assert target.safe_to_hard_delete?
    target.destroy!

    assert_not User.exists?(target.id)

    # Target learner's unpublished suggestion content is completely scrubbed & suppressed.
    suggestion.reload
    assert_equal [], suggestion.evidence_segments
    assert_nil suggestion.attested_excerpt
    assert_nil suggestion.attested_excerpt_confirmed_at
    assert_equal [], suggestion.validated_claims
    assert_equal [], suggestion.criterion_ratings
    assert_nil suggestion.recommended_grade
    assert_nil suggestion.draft_feedback
    assert suggestion.content_purged_at.present?
    assert suggestion.suppressed_at.present?
    assert_nil suggestion.learner_user_id
    assert_nil suggestion.requested_by_user_id

    # Other learner's suggestion keeps its content, with requester user FK nulled.
    other_suggestion.reload
    assert_equal "Other learner feedback stays intact.", other_suggestion.draft_feedback
    assert_nil other_suggestion.requested_by_user_id
    assert_equal other_learner.id, other_suggestion.learner_user_id

    # Decision event & config user links are de-identified.
    decision.reload
    assert_nil decision.learner_user_id
    assert_nil decision.actor_user_id
    assert_equal({ "safe_count" => 2 }, decision.metadata)
    assert_nil config.reload.updated_by_user_id

    # Unsettled financial hold & ledger survive intact.
    unsettled_claim.reload
    assert_equal "ambiguous_hold", unsettled_claim.status
    assert_equal 32_000, unsettled_claim.reserved_microdollars
    assert_equal 32_000, ledger.reload.held_microdollars
  end

  test "deleting a cohort scrubs cohort grading suggestions, de-identifies links, preserves unsettled holds, and keeps school exclusions active" do
    school = School.create!(slug: "ai-grade-del-c-#{SecureRandom.hex(4)}", name: "AI Grade Del C", time_zone: "UTC")
    curriculum = Curriculum.create!(school_id: school.id, name: "Del C Cur")
    cohort = Cohort.create!(school_id: school.id, curriculum: curriculum, name: "Del C Cohort", start_date: Date.current)
    learner = User.create!(clerk_id: "clerk_cdel_#{SecureRandom.hex(4)}", email: "cdel-#{SecureRandom.hex(4)}@example.test", role: :student)
    now = Time.current

    config = AiGradingExerciseConfig.create!(
      school: school, pilot_cohort: cohort, approved_exercise_ids: [], criterion_overrides: {}, config_version: 1
    )
    ledger = AiSpendLedger.create!(
      school: school, feature_key: "grading", billing_month: "2026-12", settled_microdollars: 0, held_microdollars: 28_000
    )
    claim = AiDispatchClaim.create!(
      school: school, feature_key: "grading", turn_envelope_id: SecureRandom.uuid, allocation_index: 1,
      claim_token: SecureRandom.uuid, billing_month: "2026-12", status: "ambiguous_hold",
      subject_user: learner, cohort: cohort,
      model_id: "claude-sonnet-5-5", prompt_version: "v1", price_schedule_version: "sonnet_5_5_v1",
      reserved_microdollars: 28_000, metadata_expires_at: 12.months.from_now
    )
    suggestion = AiGradingSuggestion.create!(
      school: school, cohort: cohort, learner_user: learner, ai_dispatch_claim: claim,
      attempt_number: 1, status: "ready", input_fingerprint: "fp-cohort-del-1", exercise_config_version: 1,
      evidence_segments: [ { "id" => "seg1", "text" => "Cohort submission text" } ],
      attested_excerpt: "puts 'hi'",
      draft_feedback: "Good effort.",
      content_expires_at: 90.days.from_now,
      metadata_expires_at: 12.months.from_now
    )
    decision = AiGradingDecisionEvent.create!(
      school: school, cohort: cohort, learner_user: learner, ai_grading_suggestion: suggestion,
      attempt_number: 1, grade_disposition: "overridden", feedback_disposition: "dismissed",
      metadata: {}, metadata_expires_at: 12.months.from_now
    )
    exclusion = AiLearnerExclusion.create!(
      school: school, feature_key: "grading", user: learner, active: true, set_at: now
    )

    assert cohort.destroy
    assert_not Cohort.exists?(cohort.id)

    suggestion.reload
    assert_nil suggestion.cohort_id
    assert_equal [], suggestion.evidence_segments
    assert_nil suggestion.attested_excerpt
    assert_nil suggestion.draft_feedback
    assert suggestion.content_purged_at.present?
    assert suggestion.suppressed_at.present?

    assert_nil decision.reload.cohort_id
    assert_nil config.reload.pilot_cohort_id

    # Unsettled hold and school-wide learner exclusion stay intact.
    assert_equal "ambiguous_hold", claim.reload.status
    assert_equal 28_000, claim.reserved_microdollars
    assert_equal 28_000, ledger.reload.held_microdollars
    assert exclusion.reload.active?, "Cohort deletion must keep school-wide learner exclusion active"
  end

  test "OperatorPurger and RetentionPurger invoke registered grading purgers cleanly" do
    school_a = School.create!(slug: "ai-grade-purge-a-#{SecureRandom.hex(4)}", name: "Purge A", time_zone: "UTC")
    school_b = School.create!(slug: "ai-grade-purge-b-#{SecureRandom.hex(4)}", name: "Purge B", time_zone: "America/Chicago")
    owner = User.create!(clerk_id: "clerk_op_own_#{SecureRandom.hex(4)}", email: "op-own-#{SecureRandom.hex(4)}@example.test", role: :admin)
    learner = User.create!(clerk_id: "clerk_op_lrn_#{SecureRandom.hex(4)}", email: "op-lrn-#{SecureRandom.hex(4)}@example.test", role: :student)
    ENV["PLATFORM_OWNER_USER_ID"] = owner.id.to_s
    now = Time.utc(2026, 12, 6, 12, 0, 0)

    # 1. OperatorPurger: school-scoped purge scrubs School A grading rows and leaves School B untouched.
    s_a = AiGradingSuggestion.create!(
      school: school_a, learner_user: learner, requested_by_user: owner,
      attempt_number: 1, status: "ready", input_fingerprint: "fp-a", exercise_config_version: 1,
      attested_excerpt: "secret school A code", draft_feedback: "School A feedback",
      content_expires_at: now + 90.days, metadata_expires_at: now + 12.months
    )
    d_a = AiGradingDecisionEvent.create!(
      school: school_a, learner_user: learner, actor_user: owner, ai_grading_suggestion: s_a,
      attempt_number: 1, grade_disposition: "adopted", feedback_disposition: "adopted",
      metadata: {}, metadata_expires_at: now + 12.months
    )
    s_b = AiGradingSuggestion.create!(
      school: school_b, learner_user: learner, requested_by_user: owner,
      attempt_number: 1, status: "ready", input_fingerprint: "fp-b", exercise_config_version: 1,
      attested_excerpt: "school B code", draft_feedback: "School B feedback",
      content_expires_at: now + 90.days, metadata_expires_at: now + 12.months
    )

    op_result = Ai::OperatorPurger.new.call(school: school_a, target_user_id: learner.id, actor: owner, feature_key: "grading", now: now)
    assert op_result.ok?
    assert_operator op_result.counts[:user_content_purged], :>=, 2

    s_a.reload
    assert_nil s_a.attested_excerpt
    assert_nil s_a.draft_feedback
    assert_nil s_a.learner_user_id
    assert_nil s_a.requested_by_user_id
    assert s_a.content_purged_at.present?
    assert s_a.suppressed_at.present?
    assert_nil d_a.reload.learner_user_id

    s_b.reload
    assert_equal "school B code", s_b.attested_excerpt
    assert_equal learner.id, s_b.learner_user_id

    # 2. RetentionPurger: content purge, retained_probe, and metadata purge deleting all expired suggestions
    # while leaving unsettled AiDispatchClaim and its held_microdollars completely intact.
    assert Ai::RetentionPurger.has_retained_content?(school_id: school_b.id, feature_key: "grading", now: now)
    assert_not Ai::RetentionPurger.has_retained_content?(school_id: school_a.id, feature_key: "grading", now: now)

    school_b.school_memberships.create!(user: learner, role: :student, state: :active)
    b_curriculum = Curriculum.create!(school_id: school_b.id, name: "Purge B Cur")
    b_cohort = Cohort.create!(school_id: school_b.id, curriculum: b_curriculum, name: "Purge B Cohort", start_date: Date.current)
    b_enrollment = Enrollment.create!(user: learner, cohort: b_cohort, school_id: school_b.id, curriculum_id: b_curriculum.id)
    b_module = CurriculumModule.create!(curriculum: b_curriculum, name: "B Mod", position: 0)
    b_lesson = Lesson.create!(curriculum_module: b_module, title: "B Lesson", position: 0, release_day: 0)
    b_block = ContentBlock.create!(
      lesson: b_lesson, block_type: :exercise, submission_type: :text_submission,
      title: "B Exercise", body: "Write answer.", position: 0
    )
    b_submission = Submission.create!(
      user: learner, enrollment: b_enrollment, content_block: b_block,
      submission_type: :text_submission, text: "Answer text", num_submissions: 1
    )

    b_ledger = AiSpendLedger.create!(
      school: school_b, feature_key: "grading", billing_month: "2025-11",
      settled_microdollars: 18_000, held_microdollars: 25_000
    )
    settled_claim = AiDispatchClaim.create!(
      school: school_b, feature_key: "grading", turn_envelope_id: SecureRandom.uuid, allocation_index: 1,
      claim_token: SecureRandom.uuid, billing_month: "2025-11", status: "settled",
      model_id: "claude-sonnet-5-5", prompt_version: "v1", price_schedule_version: "sonnet_5_5_v1",
      reserved_microdollars: 20_000, settled_microdollars: 18_000, metadata_expires_at: now - 1.day
    )
    unsettled_claim = AiDispatchClaim.create!(
      school: school_b, feature_key: "grading", turn_envelope_id: SecureRandom.uuid, allocation_index: 1,
      claim_token: SecureRandom.uuid, billing_month: "2025-11", status: "ambiguous_hold",
      model_id: "claude-sonnet-5-5", prompt_version: "v1", price_schedule_version: "sonnet_5_5_v1",
      reserved_microdollars: 25_000, metadata_expires_at: now - 1.day
    )

    expired_content_only = AiGradingSuggestion.create!(
      school: school_b, learner_user: learner, attempt_number: 1, status: "ready",
      input_fingerprint: "fp-exp-content", exercise_config_version: 1,
      attested_excerpt: "expired excerpt", draft_feedback: "expired draft",
      content_expires_at: now - 1.hour, metadata_expires_at: now + 9.months
    )
    expired_settled_meta = AiGradingSuggestion.create!(
      school: school_b, ai_dispatch_claim: settled_claim, attempt_number: 1, status: "ready",
      input_fingerprint: "fp-exp-settled", exercise_config_version: 1,
      content_expires_at: now - 9.months, content_purged_at: now - 9.months,
      metadata_expires_at: now - 1.day
    )
    expired_unsettled_meta = AiGradingSuggestion.create!(
      school: school_b, learner_user: learner, submission: b_submission, ai_dispatch_claim: unsettled_claim,
      attempt_number: 1, status: "ready",
      input_fingerprint: "fp-exp-unsettled", exercise_config_version: 1,
      content_expires_at: now - 9.months, content_purged_at: now - 9.months,
      metadata_expires_at: now - 1.day
    )
    expired_decision = AiGradingDecisionEvent.create!(
      school: school_b, attempt_number: 1, grade_disposition: "adopted", feedback_disposition: "adopted",
      metadata: {}, metadata_expires_at: now - 1.day
    )
    unexpired_decision = AiGradingDecisionEvent.create!(
      school: school_b, ai_grading_suggestion: expired_unsettled_meta,
      attempt_number: 1, grade_disposition: "edited", feedback_disposition: "edited",
      metadata: {}, metadata_expires_at: now + 30.days
    )

    counts = Ai::RetentionPurger.new.call(now: now)
    assert_equal 1, counts[:feature_content_purged]
    assert_operator counts[:feature_metadata_purged], :>=, 3

    # Content-expired suggestion had its content scrubbed while metadata row remains.
    expired_content_only.reload
    assert_nil expired_content_only.attested_excerpt
    assert_nil expired_content_only.draft_feedback
    assert expired_content_only.content_purged_at.present?

    # Expired suggestions (both settled AND unsettled claims) & expired decision event were deleted outright.
    assert_not AiGradingSuggestion.exists?(expired_settled_meta.id)
    assert_not AiGradingSuggestion.exists?(expired_unsettled_meta.id),
      "Metadata-expired suggestion must be deleted outright so zero submission_id/attempt_number survives"
    assert_equal 0, AiGradingSuggestion.where(submission_id: b_submission.id).count
    assert_not AiGradingDecisionEvent.exists?(expired_decision.id)
    assert AiGradingDecisionEvent.exists?(unexpired_decision.id)
    assert_nil unexpired_decision.reload.ai_grading_suggestion_id

    # Unsettled AiDispatchClaim and its held_microdollars remain 100% intact!
    assert AiDispatchClaim.exists?(unsettled_claim.id)
    assert_equal "ambiguous_hold", unsettled_claim.reload.status
    assert_equal 25_000, unsettled_claim.reserved_microdollars
    assert_equal 25_000, b_ledger.reload.held_microdollars
  end
end
