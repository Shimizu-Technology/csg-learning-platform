require "test_helper"

class Ai::SpendLedgerTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @saved_active_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    @saved_owner_id = ENV["PLATFORM_OWNER_USER_ID"]

    @guam_school = School.create!(slug: "csg-ai-test", name: "Guam Test School", time_zone: "Pacific/Guam")
    @chicago_school = School.create!(slug: "chicago-ai-test", name: "Chicago Test School", time_zone: "America/Chicago")
    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@guam_school.slug},#{@chicago_school.slug}"

    @owner = User.create!(clerk_id: "clerk_ai_owner_#{SecureRandom.hex(4)}", email: "owner-#{SecureRandom.hex(4)}@example.test", role: :admin)
    @school_admin = User.create!(clerk_id: "clerk_ai_sadmin_#{SecureRandom.hex(4)}", email: "sadmin-#{SecureRandom.hex(4)}@example.test", role: :admin)
    @student = User.create!(clerk_id: "clerk_ai_student_#{SecureRandom.hex(4)}", email: "student-#{SecureRandom.hex(4)}@example.test", role: :student)
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s
  end

  teardown do
    if @saved_active_slugs.nil?
      ENV.delete("ACTIVE_SCHOOL_SLUGS")
    else
      ENV["ACTIVE_SCHOOL_SLUGS"] = @saved_active_slugs
    end
    if @saved_owner_id.nil?
      ENV.delete("PLATFORM_OWNER_USER_ID")
    else
      ENV["PLATFORM_OWNER_USER_ID"] = @saved_owner_id
    end
  end

  test "fails closed on unknown feature, missing/inactive school, unapproved, unbudgeted, or missing pricing" do
    # Unknown feature
    res = Ai::SpendLedger.reserve_single!(
      school: @guam_school, feature_key: "unknown", reserved_microdollars: 26_000, prompt_version: "v1"
    )
    assert_equal :unknown_feature, res.status

    # Missing school
    res = Ai::SpendLedger.reserve_single!(
      school: nil, feature_key: "grading", reserved_microdollars: 26_000, prompt_version: "v1"
    )
    assert_equal :missing_school, res.status

    # Inactive school
    ENV["ACTIVE_SCHOOL_SLUGS"] = "other-school"
    res = Ai::SpendLedger.reserve_single!(
      school: @guam_school, feature_key: "grading", reserved_microdollars: 26_000, prompt_version: "v1"
    )
    assert_equal :inactive_school, res.status
    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@guam_school.slug},#{@chicago_school.slug}"

    # Unapproved
    res = Ai::SpendLedger.reserve_single!(
      school: @guam_school, feature_key: "grading", reserved_microdollars: 26_000, prompt_version: "v1"
    )
    assert_equal :unapproved, res.status

    approve_feature!(@guam_school, "grading")

    # Unbudgeted
    res = Ai::SpendLedger.reserve_single!(
      school: @guam_school, feature_key: "grading", reserved_microdollars: 26_000, prompt_version: "v1"
    )
    assert_equal :missing_budget, res.status

    set_budget!(@guam_school, "grading", 25_000_000)

    # Unverified price schedule
    res = Ai::SpendLedger.reserve_single!(
      school: @guam_school, feature_key: "grading", reserved_microdollars: 26_000,
      prompt_version: "v1", price_schedule_version: "nonexistent_v9"
    )
    assert_equal :pricing_unavailable, res.status

    assert_equal 0, AiDispatchClaim.where(school_id: @guam_school.id).count
  end

  test "enforces monthly budget cap with school-local reset timestamp and emits 80 percent warning once per month" do
    approve_feature!(@guam_school, "grading")
    set_budget!(@guam_school, "grading", 100_000, warning_threshold_bps: 8000)
    now = Time.utc(2026, 12, 15, 5, 0, 0)

    # First reserve: 50,000 (50% < 80%) => no warning
    r1 = Ai::SpendLedger.reserve_single!(
      school: @guam_school, feature_key: "grading", reserved_microdollars: 50_000, prompt_version: "v1", now: now
    )
    assert r1.ok?
    assert_nil r1.ledger.warning_emitted_at
    assert_equal 0, AiAuditEvent.where(school_id: @guam_school.id, event_type: "budget_warning_emitted").count

    # Second reserve: 35,000 => 85,000 (85% >= 80%) => warning emitted once
    r2 = Ai::SpendLedger.reserve_single!(
      school: @guam_school, feature_key: "grading", reserved_microdollars: 35_000, prompt_version: "v1", now: now
    )
    assert r2.ok?
    assert_not_nil r2.ledger.warning_emitted_at
    assert_equal 1, AiAuditEvent.where(school_id: @guam_school.id, event_type: "budget_warning_emitted").count

    # Third reserve: 10,000 => 95,000 => warning NOT duplicated
    r3 = Ai::SpendLedger.reserve_single!(
      school: @guam_school, feature_key: "grading", reserved_microdollars: 10_000, prompt_version: "v1", now: now
    )
    assert r3.ok?
    assert_equal 1, AiAuditEvent.where(school_id: @guam_school.id, event_type: "budget_warning_emitted").count

    # Fourth reserve: 10,000 => 105,000 > 100,000 => denied with Guam-local reset timestamp
    r4 = Ai::SpendLedger.reserve_single!(
      school: @guam_school, feature_key: "grading", reserved_microdollars: 10_000, prompt_version: "v1", now: now
    )
    assert r4.denied?
    assert_equal :budget_exceeded, r4.status
    assert_equal Time.find_zone("Pacific/Guam").local(2027, 1, 1, 0, 0, 0), r4.resets_at
  end

  test "school-local billing month differs between Pacific/Guam and America/Chicago and rollover moves holds safely" do
    approve_feature!(@guam_school, "grading")
    set_budget!(@guam_school, "grading", 100_000)
    approve_feature!(@chicago_school, "grading")
    set_budget!(@chicago_school, "grading", 100_000)

    # 2026-12-31 15:00 UTC is 2027-01-01 01:00 in Pacific/Guam and 2026-12-31 09:00 in America/Chicago
    boundary_utc = Time.utc(2026, 12, 31, 15, 0, 0)
    assert_equal "2027-01", Ai::SpendLedger.billing_month_for(@guam_school, at: boundary_utc)
    assert_equal "2026-12", Ai::SpendLedger.billing_month_for(@chicago_school, at: boundary_utc)

    # Reserve in Guam at 2026-12-31 23:59 Guam time (2026-12-31 13:59 UTC) => billing_month "2026-12"
    before_midnight = Time.utc(2026, 12, 31, 13, 59, 50)
    after_midnight = Time.utc(2026, 12, 31, 14, 0, 10)

    reserved = Ai::SpendLedger.reserve_single!(
      school: @guam_school, feature_key: "grading", reserved_microdollars: 26_000,
      prompt_version: "v1", now: before_midnight
    )
    assert reserved.ok?
    assert_equal "2026-12", reserved.claim.billing_month

    # Authorize transport AFTER midnight in Guam => moves hold from 2026-12 to 2027-01 with zero double-charge
    auth = Ai::SpendLedger.authorize_transport!(
      claim: reserved.claim, school: @guam_school, now: after_midnight
    )
    assert auth.ok?
    assert_equal "dispatched", auth.claim.status
    assert_equal "2027-01", auth.claim.billing_month

    dec_ledger = AiSpendLedger.find_by!(school_id: @guam_school.id, feature_key: "grading", billing_month: "2026-12")
    jan_ledger = AiSpendLedger.find_by!(school_id: @guam_school.id, feature_key: "grading", billing_month: "2027-01")
    assert_equal 0, dec_ledger.held_microdollars
    assert_equal 26_000, jan_ledger.held_microdollars

    # Rollover denied when new month lacks headroom: fill 2027-01 to 90,000, reserve 20,000 in 2026-12, try rollover
    jan_ledger.update!(settled_microdollars: 64_000) # 64,000 settled + 26,000 held = 90,000 / 100,000
    reserved2 = Ai::SpendLedger.reserve_single!(
      school: @guam_school, feature_key: "grading", reserved_microdollars: 20_000,
      prompt_version: "v1", now: before_midnight
    )
    assert reserved2.ok?
    assert_equal 20_000, dec_ledger.reload.held_microdollars

    denied_rollover = Ai::SpendLedger.authorize_transport!(
      claim: reserved2.claim, school: @guam_school, now: after_midnight
    )
    assert denied_rollover.denied?
    assert_equal :rollover_budget_exceeded, denied_rollover.status
    assert_equal "released_unsent", reserved2.claim.reload.status
    assert_equal 0, dec_ledger.reload.held_microdollars
    assert_equal 26_000, jan_ledger.reload.held_microdollars
  end

  test "stale crashed-claim expiry sweeps reserved to released_unsent and dispatched to ambiguous_hold and unblocks retry" do
    approve_feature!(@guam_school, "grading")
    set_budget!(@guam_school, "grading", 200_000)
    t0 = Time.utc(2026, 12, 10, 10, 0, 0)

    # Case 1: Expired `reserved` claim (never handed to HTTP transport) -> released_unsent, releases hold
    first = Ai::SpendLedger.reserve_single!(
      school: @guam_school, feature_key: "grading", reserved_microdollars: 26_000,
      prompt_version: "v1", dedupe_key: "attempt:42:fp1", dedupe_ttl: 30, now: t0
    )
    assert first.ok?

    # Before dedupe_expires_at: duplicate request coalesces with :duplicate_in_flight
    dup = Ai::SpendLedger.reserve_single!(
      school: @guam_school, feature_key: "grading", reserved_microdollars: 26_000,
      prompt_version: "v1", dedupe_key: "attempt:42:fp1", dedupe_ttl: 30, now: t0 + 10
    )
    assert dup.denied?
    assert_equal :duplicate_in_flight, dup.status
    assert_equal first.claim.id, dup.claim.id
    assert_equal first.claim.id, Ai::SpendLedger.find_active_dedupe_claim(
      school: @guam_school, feature_key: "grading", dedupe_key: "attempt:42:fp1", now: t0 + 10
    ).id

    # After dedupe_expires_at: active read ignores stale claim
    assert_nil Ai::SpendLedger.find_active_dedupe_claim(
      school: @guam_school, feature_key: "grading", dedupe_key: "attempt:42:fp1", now: t0 + 35
    )

    # Fresh explicit retry sweeps expired reserved claim to released_unsent, releases hold, clears dedupe_key, logs audit, and reserves fresh claim
    retry_res = Ai::SpendLedger.reserve_single!(
      school: @guam_school, feature_key: "grading", reserved_microdollars: 26_000,
      prompt_version: "v1", dedupe_key: "attempt:42:fp1", dedupe_ttl: 30, now: t0 + 35
    )
    assert retry_res.ok?
    refute_equal first.claim.id, retry_res.claim.id

    first.claim.reload
    assert_equal "released_unsent", first.claim.status
    assert_nil first.claim.dedupe_key

    # Ledger holds ONLY the fresh retry (26,000), because expired reserved claim released its 26,000 hold
    ledger = AiSpendLedger.find_by!(school_id: @guam_school.id, feature_key: "grading", billing_month: first.claim.billing_month)
    assert_equal 26_000, ledger.held_microdollars

    reserved_audit = AiAuditEvent.where(school_id: @guam_school.id, feature_key: "grading", event_type: "stale_claim_swept").order(:id).last
    assert_equal first.claim.id, reserved_audit.payload_meta["claim_id"]
    assert_equal "reserved", reserved_audit.payload_meta["previous_status"]
    assert_equal "released_unsent", reserved_audit.payload_meta["outcome"]
    assert_equal "dedupe_rollover", reserved_audit.payload_meta["reason"]
    assert_equal 26_000, reserved_audit.payload_meta["reserved_microdollars"]

    # Case 2: Expired `dispatched` claim (potentially billed) -> ambiguous_hold, keeps full hold
    assert Ai::SpendLedger.authorize_transport!(claim: retry_res.claim, school: @guam_school, now: t0 + 36).ok?
    assert_nil Ai::SpendLedger.sweep_expired_claim!(retry_res.claim, now: t0 + 50)

    retry_after_dispatch = Ai::SpendLedger.reserve_single!(
      school: @guam_school, feature_key: "grading", reserved_microdollars: 26_000,
      prompt_version: "v1", dedupe_key: "attempt:42:fp1", dedupe_ttl: 30, now: t0 + 70
    )
    assert retry_after_dispatch.ok?
    refute_equal retry_res.claim.id, retry_after_dispatch.claim.id

    retry_res.claim.reload
    assert_equal "ambiguous_hold", retry_res.claim.status
    assert_nil retry_res.claim.dedupe_key

    # Ledger holds BOTH the swept dispatched claim (26,000) AND the fresh retry (26,000) = 52,000
    assert_equal 52_000, ledger.reload.held_microdollars

    dispatched_audit = AiAuditEvent.where(school_id: @guam_school.id, feature_key: "grading", event_type: "stale_claim_swept").order(:id).last
    assert_equal retry_res.claim.id, dispatched_audit.payload_meta["claim_id"]
    assert_equal "dispatched", dispatched_audit.payload_meta["previous_status"]
    assert_equal "ambiguous_hold", dispatched_audit.payload_meta["outcome"]
    assert_equal "dedupe_rollover", dispatched_audit.payload_meta["reason"]
    assert_equal 26_000, dispatched_audit.payload_meta["reserved_microdollars"]

    # Sweeping an already-swept claim is a no-op
    assert_nil Ai::SpendLedger.sweep_expired_claim!(retry_res.claim, now: t0 + 75)
  end

  test "2-call turn envelope releases unused allocation, settles idempotently, preserves ambiguous holds, and enforces owner-only reconciliation" do
    approve_feature!(@guam_school, "study_helper")
    set_budget!(@guam_school, "study_helper", 150_000_000)
    now = Time.utc(2026, 12, 10, 12, 0, 0)

    env = Ai::SpendLedger.reserve_turn_envelope!(
      school: @guam_school,
      feature_key: "study_helper",
      allocations: [ 27_000, 27_000 ],
      prompt_version: "helper_v1",
      teaching_guide_version: "guide_v2",
      dedupe_key: "turn:99",
      subject_user: @student,
      now: now
    )
    assert env.ok?
    assert_equal 2, env.claims.size
    alloc1, alloc2 = env.claims
    assert_equal alloc1.turn_envelope_id, alloc2.turn_envelope_id
    assert_equal 1, alloc1.allocation_index
    assert_equal 2, alloc2.allocation_index
    refute_equal alloc1.claim_token, alloc2.claim_token
    assert_equal 54_000, env.ledger.held_microdollars

    # Authorize and settle allocation 1
    auth1 = Ai::SpendLedger.authorize_transport!(claim: alloc1, school: @guam_school, now: now)
    assert auth1.ok?
    # Re-authorizing same claim is denied
    assert_equal :claim_not_reserved, Ai::SpendLedger.authorize_transport!(claim: alloc1, school: @guam_school, now: now).status

    settled1 = Ai::SpendLedger.settle!(
      claim: alloc1,
      usage: { input_tokens: 1_000, output_tokens: 200 }, # 2,000 + 2,000 = 4,000
      provider_request_id: "req_turn_1",
      now: now
    )
    assert settled1.ok?
    assert_equal :settled, settled1.status
    assert_equal 4_000, settled1.claim.settled_microdollars
    assert_equal 27_000, settled1.ledger.held_microdollars
    assert_equal 4_000, settled1.ledger.settled_microdollars

    # Duplicate settlement is idempotent and does not double-charge
    dup_settle = Ai::SpendLedger.settle!(
      claim: alloc1,
      usage: { input_tokens: 1_000, output_tokens: 200 },
      now: now
    )
    assert dup_settle.ok?
    assert_equal :already_settled, dup_settle.status
    assert_equal 4_000, settled1.ledger.reload.settled_microdollars

    # Release unused allocation 2 (idempotent)
    rel2 = Ai::SpendLedger.release_unused_allocation!(claim: alloc2, now: now)
    assert rel2.ok?
    assert_equal :released_unsent, rel2.status
    assert_equal 0, rel2.ledger.held_microdollars
    assert_equal :released_unsent, Ai::SpendLedger.release_unused_allocation!(claim: alloc2, now: now).status

    # Ambiguous hold preservation + manual reconciliation (school admin denied; platform owner succeeds & audits)
    amb_res = Ai::SpendLedger.reserve_single!(
      school: @guam_school, feature_key: "study_helper", reserved_microdollars: 27_000,
      prompt_version: "helper_v1", now: now
    )
    assert Ai::SpendLedger.authorize_transport!(claim: amb_res.claim, school: @guam_school, now: now).ok?
    amb = Ai::SpendLedger.mark_ambiguous_hold!(claim: amb_res.claim, provider_request_id: "req_timeout_1", now: now)
    assert amb.ok?
    assert_equal "ambiguous_hold", amb.claim.status
    assert_equal 27_000, settled1.ledger.reload.held_microdollars

    # School admin denied reconciliation
    denied_rec = Ai::SpendLedger.reconcile!(
      claim: amb.claim, actor: @school_admin, actual_microdollars: 9_500, note: "Checked console", now: now
    )
    assert denied_rec.denied?
    assert_equal :forbidden, denied_rec.status
    assert_equal "ambiguous_hold", amb.claim.reload.status
    assert_equal 27_000, settled1.ledger.reload.held_microdollars

    # Platform owner succeeds and audits
    ok_rec = Ai::SpendLedger.reconcile!(
      claim: amb.claim, actor: @owner, actual_microdollars: 9_500, note: "Verified in Anthropic Console", now: now
    )
    assert ok_rec.ok?
    assert_equal :reconciled, ok_rec.status
    assert_equal 9_500, ok_rec.claim.settled_microdollars
    assert_equal @owner.id, ok_rec.claim.reconciled_by_user_id
    assert_equal 0, ok_rec.ledger.held_microdollars
    assert_equal 13_500, ok_rec.ledger.settled_microdollars

    audit = AiAuditEvent.find_by!(school_id: @guam_school.id, feature_key: "study_helper", event_type: "reconciliation_applied")
    assert_equal @owner.id, audit.actor_user_id
    assert_equal 27_000, audit.payload_meta["ledger_held_before"]
    assert_equal 0, audit.payload_meta["ledger_held_after"]
    assert_equal 4_000, audit.payload_meta["ledger_settled_before"]
    assert_equal 13_500, audit.payload_meta["ledger_settled_after"]
  end

  test "authorize_transport releases unsent hold when learner exclusion or approval revocation commits before handoff" do
    approval = approve_feature!(@guam_school, "grading")
    set_budget!(@guam_school, "grading", 200_000)
    now = Time.utc(2026, 12, 10, 12, 0, 0)

    # Case 1: Learner excluded before transport
    res1 = Ai::SpendLedger.reserve_single!(
      school: @guam_school, feature_key: "grading", reserved_microdollars: 26_000,
      prompt_version: "v1", subject_user: @student, now: now
    )
    AiLearnerExclusion.create!(school: @guam_school, feature_key: "grading", user: @student, active: true, set_at: now)
    auth1 = Ai::SpendLedger.authorize_transport!(claim: res1.claim, school: @guam_school, now: now)
    assert_equal :learner_excluded, auth1.status
    assert_equal "released_unsent", res1.claim.reload.status
    assert_equal 0, res1.ledger.reload.held_microdollars

    # Clear exclusion, then revoke approval before transport
    AiLearnerExclusion.where(school: @guam_school, user: @student).update_all(active: false, cleared_at: now)
    res2 = Ai::SpendLedger.reserve_single!(
      school: @guam_school, feature_key: "grading", reserved_microdollars: 26_000,
      prompt_version: "v1", subject_user: @student, now: now
    )
    approval.update!(status: "revoked", revoked_at: now)
    auth2 = Ai::SpendLedger.authorize_transport!(claim: res2.claim, school: @guam_school, now: now)
    assert_equal :unapproved, auth2.status
    assert_equal "released_unsent", res2.claim.reload.status
    assert_equal 0, res2.ledger.reload.held_microdollars
  end

  test "reserve_turn_envelope supports optional caller-supplied turn_envelope_id with UUID validation and duplicate rollback" do
    approve_feature!(@guam_school, "study_helper")
    set_budget!(@guam_school, "study_helper", 500_000)
    now = Time.utc(2026, 12, 10, 12, 0, 0)

    # Malformed turn_envelope_id fails closed with zero DB mutations
    [ "not-a-uuid", "", "12345", 42 ].each do |bad_id|
      res = Ai::SpendLedger.reserve_turn_envelope!(
        school: @guam_school,
        feature_key: "study_helper",
        allocations: [ 27_000, 27_000 ],
        prompt_version: "helper_v1",
        turn_envelope_id: bad_id,
        now: now
      )
      assert res.denied?
      assert_equal :invalid_turn_envelope_id, res.status
    end
    assert_equal 0, AiDispatchClaim.where(school_id: @guam_school.id).count
    assert_equal 0, AiSpendLedger.where(school_id: @guam_school.id).count

    # Valid caller-supplied UUID (mixed case normalized to lowercase)
    supplied_uuid = SecureRandom.uuid.upcase
    ok_res = Ai::SpendLedger.reserve_turn_envelope!(
      school: @guam_school,
      feature_key: "study_helper",
      allocations: [ 27_000, 27_000 ],
      prompt_version: "helper_v1",
      turn_envelope_id: supplied_uuid,
      now: now
    )
    assert ok_res.ok?
    assert_equal [ supplied_uuid.downcase, supplied_uuid.downcase ], ok_res.claims.map(&:turn_envelope_id)
    assert_equal 54_000, ok_res.ledger.held_microdollars

    # Duplicate turn_envelope_id rolls back cleanly without inflating held_microdollars
    dup_res = Ai::SpendLedger.reserve_turn_envelope!(
      school: @guam_school,
      feature_key: "study_helper",
      allocations: [ 27_000, 27_000 ],
      prompt_version: "helper_v1",
      turn_envelope_id: supplied_uuid,
      now: now
    )
    assert dup_res.denied?
    assert_equal :duplicate_turn_envelope, dup_res.status
    assert_nil dup_res.claim
    assert_equal [], dup_res.claims
    assert_nil dup_res.ledger
    assert_nil dup_res.resets_at
    assert_equal 54_000, ok_res.ledger.reload.held_microdollars
    assert_equal 2, AiDispatchClaim.where(school_id: @guam_school.id).count
  end

  test "80 percent budget warning sends in-app Notification once per month to active school admins and platform owner only" do
    approve_feature!(@guam_school, "grading")
    set_budget!(@guam_school, "grading", 100_000, warning_threshold_bps: 8000)

    instructor = User.create!(clerk_id: "clerk_ai_instr_#{SecureRandom.hex(4)}", email: "instr-#{SecureRandom.hex(4)}@example.test", role: :instructor)
    observer = User.create!(clerk_id: "clerk_ai_obs_#{SecureRandom.hex(4)}", email: "obs-#{SecureRandom.hex(4)}@example.test", role: :student)
    paused_admin = User.create!(clerk_id: "clerk_ai_padmin_#{SecureRandom.hex(4)}", email: "padmin-#{SecureRandom.hex(4)}@example.test", role: :admin)
    archived_admin = User.create!(clerk_id: "clerk_ai_aadmin_#{SecureRandom.hex(4)}", email: "aadmin-#{SecureRandom.hex(4)}@example.test", role: :admin, archived_at: Time.current)
    other_school_admin = User.create!(clerk_id: "clerk_ai_oadmin_#{SecureRandom.hex(4)}", email: "oadmin-#{SecureRandom.hex(4)}@example.test", role: :admin)

    @guam_school.school_memberships.create!(user: @school_admin, role: :admin, state: :active)
    @guam_school.school_memberships.create!(user: @student, role: :student, state: :active)
    @guam_school.school_memberships.create!(user: instructor, role: :instructor, state: :active)
    @guam_school.school_memberships.create!(user: observer, role: :observer, state: :active)
    @guam_school.school_memberships.create!(user: paused_admin, role: :admin, state: :paused)
    @guam_school.school_memberships.create!(user: archived_admin, role: :admin, state: :active)
    @chicago_school.school_memberships.create!(user: other_school_admin, role: :admin, state: :active)

    now = Time.utc(2026, 12, 15, 5, 0, 0)

    # Cross 80% threshold: notifies @school_admin + @owner (in-app only, zero jobs)
    assert_no_enqueued_jobs do
      res = Ai::SpendLedger.reserve_single!(
        school: @guam_school,
        feature_key: "grading",
        reserved_microdollars: 85_000,
        prompt_version: "v1",
        subject_user: @student,
        now: now
      )
      assert res.ok?

      notices = Notification.where(notifiable: res.ledger).order(:user_id).to_a
      assert_equal [ @owner.id, @school_admin.id ].sort, notices.map(&:user_id)
      notices_by_user = notices.index_by(&:user_id)
      # Active school admin gets school-scoped notification; platform owner without school membership gets platform-routed (nil school_id) notification
      assert_equal @guam_school.id, notices_by_user.fetch(@school_admin.id).school_id
      assert_nil notices_by_user.fetch(@owner.id).school_id
      notices.each do |notice|
        assert_equal "system", notice.notification_type
        assert_equal "/admin/settings", notice.path
        assert_includes notice.title, "80%"
        assert_includes notice.body, "2026-12"
        assert_not_includes notice.body, @student.email
      end

      # Visibility check: active school admin sees it; student, instructor, observer, other school admin do not
      admin_ctx = SchoolContext.for_school(@school_admin, @guam_school.id)
      student_ctx = SchoolContext.for_school(@student, @guam_school.id)
      instructor_ctx = SchoolContext.for_school(instructor, @guam_school.id)
      other_admin_ctx = SchoolContext.for_school(other_school_admin, @chicago_school.id)

      assert Notification.visible_to(@school_admin, context: admin_ctx).exists?(notifiable: res.ledger)
      assert_not Notification.visible_to(@student, context: student_ctx).exists?(notifiable: res.ledger)
      assert_not Notification.visible_to(instructor, context: instructor_ctx).exists?(notifiable: res.ledger)
      assert_not Notification.visible_to(other_school_admin, context: other_admin_ctx).exists?(notifiable: res.ledger)
    end

    # Subsequent reserve in same month does NOT duplicate notifications
    assert_no_difference "Notification.count" do
      res2 = Ai::SpendLedger.reserve_single!(
        school: @guam_school, feature_key: "grading", reserved_microdollars: 10_000, prompt_version: "v1", now: now + 10
      )
      assert res2.ok?
    end

    # Month rollover inside authorize_transport! emits notification once for the new month
    before_midnight = Time.utc(2026, 12, 31, 13, 59, 50)
    after_midnight = Time.utc(2026, 12, 31, 14, 0, 10)
    set_budget_limit = AiFeatureBudget.find_by!(school: @guam_school, feature_key: "grading")
    set_budget_limit.update!(monthly_limit_microdollars: 200_000)
    # Give owner an active admin membership too to verify deduplication by user_id
    @guam_school.school_memberships.create!(user: @owner, role: :admin, state: :active)

    dec_reserve = Ai::SpendLedger.reserve_single!(
      school: @guam_school, feature_key: "grading", reserved_microdollars: 100_000, prompt_version: "v1", now: before_midnight
    )
    assert dec_reserve.ok?
    jan_ledger = AiSpendLedger.create!(
      school: @guam_school, feature_key: "grading", billing_month: "2027-01",
      settled_microdollars: 70_000, held_microdollars: 0
    )

    assert_difference "Notification.count", 2 do
      auth = Ai::SpendLedger.authorize_transport!(claim: dec_reserve.claim, school: @guam_school, now: after_midnight)
      assert auth.ok?
    end
    jan_notices = Notification.where(notifiable: jan_ledger).order(:user_id).to_a
    assert_equal [ @owner.id, @school_admin.id ].sort, jan_notices.map(&:user_id)
    assert_equal [ @guam_school.id, @guam_school.id ], jan_notices.map(&:school_id)
    assert_not_nil jan_ledger.reload.warning_emitted_at

    # Resilient to pre-existing Notification unique index conflict inside reservation transaction
    feb_ledger = AiSpendLedger.create!(
      school: @guam_school, feature_key: "grading", billing_month: "2027-02",
      settled_microdollars: 150_000, held_microdollars: 0
    )
    Notification.create!(
      user: @owner, notifiable: feb_ledger, school_id: @guam_school.id,
      notification_type: :system, title: "Preexisting", path: "/admin/settings"
    )
    feb_now = Time.utc(2027, 2, 10, 5, 0, 0)
    assert_difference "Notification.count", 1 do
      feb_res = Ai::SpendLedger.reserve_single!(
        school: @guam_school, feature_key: "grading", reserved_microdollars: 20_000, prompt_version: "v1", now: feb_now
      )
      assert feb_res.ok?
      assert_equal 20_000, feb_ledger.reload.held_microdollars
    end
  end

  test "AiAuditEvent accepts all seven study_helper audit event types in model and DB CHECK constraint" do
    helper_event_types = %w[
      readiness_set
      readiness_cleared
      ladder_reset
      conversation_read
      review_marked
      worrying_alert_sent
      test_cohort_set
    ]
    now = Time.utc(2026, 12, 10, 12, 0, 0)

    helper_event_types.each do |event_type|
      event = AiAuditEvent.create!(
        school: @guam_school,
        feature_key: "study_helper",
        event_type: event_type,
        payload_meta: { "kind" => event_type },
        expires_at: now + AiAuditEvent::DEFAULT_RETENTION,
        created_at: now
      )
      assert_equal event_type, event.event_type
    end
  end

  private

  def approve_feature!(school, feature_key)
    AiFeatureApproval.create!(
      school: school,
      feature_key: feature_key,
      status: "active",
      approval_reference: "APR-#{feature_key.upcase}-001",
      permitted_use: "Phase 1 foundation testing",
      policy_version: "2026-12-06",
      effective_on: Date.new(2026, 12, 6),
      disclosure_summary: "Synthetic test disclosure",
      approved_by_user: @owner
    )
  end

  def set_budget!(school, feature_key, limit_microdollars, warning_threshold_bps: 8000)
    AiFeatureBudget.create!(
      school: school,
      feature_key: feature_key,
      monthly_limit_microdollars: limit_microdollars,
      warning_threshold_bps: warning_threshold_bps,
      updated_by_user: @owner
    )
  end
end
