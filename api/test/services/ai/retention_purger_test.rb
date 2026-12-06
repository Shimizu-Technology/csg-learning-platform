require "test_helper"
require "stringio"

class Ai::RetentionPurgerTest < ActiveSupport::TestCase
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS].freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @csg = School.csg
    @school_b = School.create!(slug: "school-two-purge-test", name: "School Two Purge Test", time_zone: "America/Chicago")
    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@csg.slug},#{@school_b.slug}"

    @requester = User.create!(clerk_id: "rp_req", email: "rp-req@example.test", role: :instructor)
    @learner = User.create!(clerk_id: "rp_learner", email: "rp-learner@example.test", role: :student)
    @curriculum = Curriculum.create!(name: "Purge Curriculum", school_id: @csg.id)
    @cohort = Cohort.create!(name: "Purge Cohort", curriculum: @curriculum, school_id: @csg.id, start_date: Date.current, status: :active)

    AiFeatureApproval.create!(
      school: @csg,
      feature_key: "grading",
      status: "active",
      approval_reference: "RP-REF-1",
      permitted_use: "Draft grading",
      policy_version: "v1.0",
      effective_on: Date.new(2026, 12, 1),
      disclosure_summary: "Approved disclosure."
    )
    AiFeatureBudget.create!(
      school: @csg,
      feature_key: "grading",
      monthly_limit_microdollars: 25_000_000,
      warning_threshold_bps: 8000
    )

    Ai::RetentionPurger.reset_content_purgers!
    Ai::RetentionPurger.reset_metadata_purgers!
  end

  teardown do
    Ai::RetentionPurger.reset_content_purgers!
    Ai::RetentionPurger.reset_metadata_purgers!
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "sweeps expired reserved claims to released_unsent and expired dispatched claims to ambiguous_hold clearing dedupe_key" do
    t0 = Time.utc(2026, 12, 6, 10, 0, 0)

    r1 = Ai::SpendLedger.reserve_single!(
      school: @csg,
      feature_key: "grading",
      reserved_microdollars: 30_000,
      prompt_version: "v1",
      requester_user: @requester,
      subject_user: @learner,
      cohort: @cohort,
      dedupe_key: "stale-reserved",
      dedupe_ttl: 30,
      fingerprint: "fp-1",
      now: t0
    )
    assert r1.ok?

    r2 = Ai::SpendLedger.reserve_single!(
      school: @csg,
      feature_key: "grading",
      reserved_microdollars: 40_000,
      prompt_version: "v1",
      requester_user: @requester,
      subject_user: @learner,
      cohort: @cohort,
      dedupe_key: "stale-dispatched",
      dedupe_ttl: 30,
      fingerprint: "fp-2",
      now: t0
    )
    assert r2.ok?
    auth = Ai::SpendLedger.authorize_transport!(claim: r2.claim, school: @csg, now: t0 + 1)
    assert auth.ok?

    r3 = Ai::SpendLedger.reserve_single!(
      school: @csg,
      feature_key: "grading",
      reserved_microdollars: 20_000,
      prompt_version: "v1",
      requester_user: @requester,
      subject_user: @learner,
      cohort: @cohort,
      dedupe_key: "fresh-reserved",
      dedupe_ttl: 300,
      fingerprint: "fp-3",
      now: t0
    )
    assert r3.ok?

    ledger = AiSpendLedger.find_by!(school_id: @csg.id, feature_key: "grading", billing_month: r1.claim.billing_month)
    assert_equal 90_000, ledger.held_microdollars

    counts = Ai::RetentionPurger.new.call(now: t0 + 60, batch_size: 1)
    assert_equal 2, counts[:stale_claims_swept]

    # Expired reserved claim releases hold -> released_unsent; expired dispatched -> ambiguous_hold.
    assert_equal "released_unsent", r1.claim.reload.status
    assert_nil r1.claim.dedupe_key
    assert_equal "ambiguous_hold", r2.claim.reload.status
    assert_nil r2.claim.dedupe_key

    # Fresh claim remains untouched.
    assert_equal "reserved", r3.claim.reload.status
    assert_equal "fresh-reserved", r3.claim.dedupe_key

    # Ledger releases the expired reserved claim (30,000) while preserving dispatched (40,000) + fresh (20,000) = 60,000.
    assert_equal 60_000, ledger.reload.held_microdollars

    # Audit events recorded for both swept claims with outcome and reason.
    sweeps = AiAuditEvent.where(school_id: @csg.id, feature_key: "grading", event_type: "stale_claim_swept").order(:id).to_a
    assert_equal 2, sweeps.size
    assert_equal %w[reserved dispatched], sweeps.map { |e| e.payload_meta["previous_status"] }
    assert_equal %w[released_unsent ambiguous_hold], sweeps.map { |e| e.payload_meta["outcome"] }
    assert_equal %w[retention_purge retention_purge], sweeps.map { |e| e.payload_meta["reason"] }
    assert_equal [ 30_000, 40_000 ], sweeps.map { |e| e.payload_meta["reserved_microdollars"] }

    # Both swept dedupe_keys are now unblocked for explicit retry.
    assert Ai::SpendLedger.reserve_single!(
      school: @csg, feature_key: "grading", reserved_microdollars: 10_000,
      prompt_version: "v1", dedupe_key: "stale-reserved", dedupe_ttl: 300, now: t0 + 61
    ).ok?
    assert Ai::SpendLedger.reserve_single!(
      school: @csg, feature_key: "grading", reserved_microdollars: 10_000,
      prompt_version: "v1", dedupe_key: "stale-dispatched", dedupe_ttl: 300, now: t0 + 61
    ).ok?

    # Second run at the same time is idempotent.
    second = Ai::RetentionPurger.new.call(now: t0 + 60)
    assert_equal 0, second[:stale_claims_swept]
  end

  test "releases and deletes expired throttle holds while decrementing unexpired bucket held_count and deletes expired buckets" do
    t0 = Time.utc(2026, 12, 6, 10, 0, 0)

    # Active unexpired bucket with 1 expired hold, 1 fresh hold, and 1 committed hold (whose hold row expired).
    h_expired = Ai::Throttles.hold_quota!(
      school: @csg,
      feature_key: "study_helper",
      scope_key: "user:#{@learner.id}",
      window_key: "2026-12-06",
      limit: 10,
      expires_at: t0 + 24.hours,
      hold_ttl: 30,
      now: t0
    )
    assert h_expired.ok?

    h_fresh = Ai::Throttles.hold_quota!(
      school: @csg,
      feature_key: "study_helper",
      scope_key: "user:#{@learner.id}",
      window_key: "2026-12-06",
      limit: 10,
      expires_at: t0 + 24.hours,
      hold_ttl: 600,
      now: t0
    )
    assert h_fresh.ok?

    h_committed = Ai::Throttles.hold_quota!(
      school: @csg,
      feature_key: "study_helper",
      scope_key: "user:#{@learner.id}",
      window_key: "2026-12-06",
      limit: 10,
      expires_at: t0 + 24.hours,
      hold_ttl: 30,
      now: t0
    )
    assert Ai::Throttles.commit_quota!(hold_token: h_committed.hold_token, now: t0 + 1).ok?

    # Expired bucket with its own expired hold.
    expired_bucket_res = Ai::Throttles.hold_quota!(
      school: @csg,
      feature_key: "grading",
      scope_key: "user:#{@requester.id}",
      window_key: "2026-12-05",
      limit: 5,
      expires_at: t0 + 10,
      hold_ttl: 5,
      now: t0
    )
    assert expired_bucket_res.ok?

    unexpired_bucket = AiThrottleBucket.find_by!(school_id: @csg.id, feature_key: "study_helper", window_key: "2026-12-06")
    assert_equal 2, unexpired_bucket.held_count
    assert_equal 1, unexpired_bucket.committed_count

    counts = Ai::RetentionPurger.new.call(now: t0 + 60)
    assert_equal 2, counts[:throttle_holds_released]
    assert_equal 3, counts[:throttle_holds_deleted]
    assert_equal 1, counts[:throttle_buckets_deleted]

    # Unexpired bucket survives with accurate counts (held_count decremented by 1, committed_count untouched).
    unexpired_bucket.reload
    assert_equal 1, unexpired_bucket.held_count
    assert_equal 1, unexpired_bucket.committed_count

    # Only the fresh hold remains.
    assert AiThrottleHold.exists?(hold_token: h_fresh.hold_token)
    assert_not AiThrottleHold.exists?(hold_token: h_expired.hold_token)
    assert_not AiThrottleHold.exists?(hold_token: h_committed.hold_token)
    assert_not AiThrottleBucket.exists?(school_id: @csg.id, feature_key: "grading", window_key: "2026-12-05")
  end

  test "invokes registered feature content purgers and supports retained content probes" do
    t0 = Time.utc(2026, 12, 6, 12, 0, 0)
    invocations = []

    Ai::RetentionPurger.register_content_purger(
      "grading",
      ->(feature_key:, now:, batch_size:) {
        invocations << [ feature_key, now, batch_size ]
        7
      },
      retained_probe: ->(school_id:, feature_key:, now:) { school_id == @csg.id && feature_key == "grading" && now <= t0 }
    )

    Ai::RetentionPurger.register_content_purger("study_helper") do |now:|
      invocations << [ "study_helper", now, nil ]
      { purged: 3 }
    end

    assert Ai::RetentionPurger.has_retained_content?(school_id: @csg.id, feature_key: "grading", now: t0)
    assert_not Ai::RetentionPurger.has_retained_content?(school_id: @csg.id, feature_key: "grading", now: t0 + 1)
    assert_not Ai::RetentionPurger.has_retained_content?(school_id: @school_b.id, feature_key: "grading", now: t0)
    assert_not Ai::RetentionPurger.has_retained_content?(school_id: @csg.id, feature_key: "study_helper", now: t0)

    counts = Ai::RetentionPurger.new.call(now: t0, batch_size: 50)
    assert_equal 10, counts[:feature_content_purged]
    assert_equal [ [ "grading", t0, 50 ], [ "study_helper", t0, nil ] ], invocations

    Ai::RetentionPurger.unregister_content_purger("grading")
    assert_not Ai::RetentionPurger.has_retained_content?(school_id: @csg.id, feature_key: "grading", now: t0)
  end

  test "invokes registered feature metadata purgers in step 4 after content purgers, reports metrics, and supports unregister and idempotency" do
    t0 = Time.utc(2026, 12, 6, 12, 0, 0)
    order = []
    remaining_metadata = 4

    Ai::RetentionPurger.register_content_purger("study_helper") do |feature_key:, now:, batch_size:|
      order << [ :content, feature_key, now, batch_size ]
      2
    end

    Ai::RetentionPurger.register_metadata_purger("study_helper") do |feature_key:, now:, batch_size:|
      order << [ :metadata, feature_key, now, batch_size ]
      purged = remaining_metadata
      remaining_metadata = 0
      { deleted: purged }
    end

    Ai::RetentionPurger.register_metadata_purger("grading", ->(now:) {
      order << [ :metadata, "grading", now, nil ]
      1
    })

    metrics = {}
    counts = Ai::RetentionPurger.new.call(now: t0, metrics: metrics, batch_size: 25)
    assert_equal 2, counts[:feature_content_purged]
    assert_equal 5, counts[:feature_metadata_purged]
    assert_equal 5, metrics[:feature_metadata_purged]
    assert_equal 7, metrics[:claimed]
    assert_equal [
      [ :content, "study_helper", t0, 25 ],
      [ :metadata, "grading", t0, nil ],
      [ :metadata, "study_helper", t0, 25 ]
    ], order

    # Second run is idempotent for exhausted study_helper metadata purger
    Ai::RetentionPurger.unregister_metadata_purger("grading")
    rerun_metrics = {}
    rerun = Ai::RetentionPurger.new.call(now: t0, metrics: rerun_metrics, batch_size: 25)
    assert_equal 0, rerun[:feature_metadata_purged]
    assert_equal 2, rerun_metrics[:claimed]

    Ai::RetentionPurger.reset_metadata_purgers!
    assert_empty Ai::RetentionPurger.registered_metadata_purgers
  end

  test "deletes expired audit events without touching active learner exclusions, deletes expired finalized claims, and scrubs expired unsettled claims while keeping held_microdollars" do
    t0 = Time.utc(2026, 12, 6, 10, 0, 0)
    t_future = t0 + 13.months

    # Active exclusion + expired exclusion_set audit event.
    exclusion = AiLearnerExclusion.create!(
      school: @csg,
      feature_key: "grading",
      user: @learner,
      active: true,
      set_by_user: @requester,
      set_at: t0
    )
    expired_audit = AiAuditEvent.create!(
      school: @csg,
      feature_key: "grading",
      event_type: "exclusion_set",
      actor_user: @requester,
      subject_user: @learner,
      payload_meta: { "exclusion_id" => exclusion.id },
      expires_at: t0 + 12.months,
      created_at: t0
    )
    fresh_audit = AiAuditEvent.create!(
      school: @csg,
      feature_key: "grading",
      event_type: "config_updated",
      actor_user: @requester,
      payload_meta: { "version" => 2 },
      expires_at: t_future + 1.day,
      created_at: t0
    )

    # Finalized settled claim past metadata_expires_at -> deleted.
    settled_res = Ai::SpendLedger.reserve_single!(
      school: @csg,
      feature_key: "grading",
      reserved_microdollars: 25_000,
      prompt_version: "v1",
      requester_user: @requester,
      subject_user: @learner,
      cohort: @cohort,
      fingerprint: "fp-settled",
      now: t0
    )
    assert Ai::SpendLedger.authorize_transport!(claim: settled_res.claim, school: @csg, check_exclusion: false, now: t0 + 1).ok?
    assert Ai::SpendLedger.settle!(claim: settled_res.claim, usage: { input_tokens: 1000, output_tokens: 200 }, now: t0 + 2).ok?

    # Unsettled ambiguous_hold claim past metadata_expires_at -> RETAINED with personal fields nulled!
    ambiguous_res = Ai::SpendLedger.reserve_single!(
      school: @csg,
      feature_key: "grading",
      reserved_microdollars: 35_000,
      prompt_version: "v1",
      requester_user: @requester,
      subject_user: @learner,
      cohort: @cohort,
      dedupe_key: "ambig-key",
      fingerprint: "fp-ambiguous",
      now: t0
    )
    assert Ai::SpendLedger.authorize_transport!(claim: ambiguous_res.claim, school: @csg, check_exclusion: false, now: t0 + 1).ok?
    assert Ai::SpendLedger.mark_ambiguous_hold!(claim: ambiguous_res.claim, provider_request_id: "req_ambig_1", now: t0 + 2).ok?

    # Fresh settled claim (metadata_expires_at > t_future) -> kept.
    fresh_claim = AiDispatchClaim.create!(
      school: @csg,
      feature_key: "grading",
      turn_envelope_id: SecureRandom.uuid,
      allocation_index: 1,
      claim_token: SecureRandom.uuid,
      billing_month: settled_res.claim.billing_month,
      status: "settled",
      requester_user: @requester,
      subject_user: @learner,
      cohort: @cohort,
      model_id: Ai::AnthropicClient::MODEL_ID,
      prompt_version: "v1",
      price_schedule_version: Ai::Pricing::CURRENT_VERSION,
      reserved_microdollars: 10_000,
      settled_microdollars: 5_000,
      metadata_expires_at: t_future + 10.days
    )

    ledger = AiSpendLedger.find_by!(school_id: @csg.id, feature_key: "grading", billing_month: settled_res.claim.billing_month)
    assert_equal 35_000, ledger.held_microdollars

    counts = Ai::RetentionPurger.new.call(now: t_future)
    assert_equal 1, counts[:audit_events_deleted]
    assert_equal 1, counts[:finalized_claims_deleted]
    assert_equal 1, counts[:unsettled_claims_scrubbed]

    # Expired audit deleted, fresh audit kept, active exclusion NEVER cleared!
    assert_not AiAuditEvent.exists?(expired_audit.id)
    assert AiAuditEvent.exists?(fresh_audit.id)
    assert exclusion.reload.active?

    # Expired finalized claim deleted, fresh finalized claim kept.
    assert_not AiDispatchClaim.exists?(settled_res.claim.id)
    assert AiDispatchClaim.exists?(fresh_claim.id)

    # Expired unsettled claim RETAINED with financial/reconciliation data intact and personal fields nulled!
    scrubbed = ambiguous_res.claim.reload
    assert_equal "ambiguous_hold", scrubbed.status
    assert_equal 35_000, scrubbed.reserved_microdollars
    assert_equal "req_ambig_1", scrubbed.provider_request_id
    assert_nil scrubbed.requester_user_id
    assert_nil scrubbed.subject_user_id
    assert_nil scrubbed.cohort_id
    assert_nil scrubbed.dedupe_key
    assert_nil scrubbed.fingerprint
    assert_equal 35_000, ledger.reload.held_microdollars

    # Idempotent re-run does not re-scrub already scrubbed claim.
    rerun = Ai::RetentionPurger.new.call(now: t_future)
    assert_equal 0, rerun[:unsettled_claims_scrubbed]
    assert_equal 0, rerun[:audit_events_deleted]
    assert_equal 0, rerun[:finalized_claims_deleted]
  end

  test "ScheduledTick executes ai_retention_purge cleanly, idempotently, and supports dry_run" do
    t0 = Time.utc(2026, 12, 6, 14, 0, 0)
    task = ScheduledTick::TASKS.find { |entry| entry.name == "ai_retention_purge" }
    assert_not_nil task
    assert_nil task.daily_hour
    assert_equal false, task.hold_lock

    expired_event = AiAuditEvent.create!(
      school: @csg,
      feature_key: "grading",
      event_type: "config_updated",
      payload_meta: {},
      expires_at: t0 - 1.minute,
      created_at: t0 - 1.year
    )

    log = StringIO.new
    logger = ActiveSupport::Logger.new(log)

    # Dry run does not delete records or write ScheduledTaskRun.
    assert_no_difference [ "AiAuditEvent.count", "ScheduledTaskRun.count" ] do
      assert ScheduledTick.new(now: t0, dry_run: true, tasks: [ task ], logger: logger).call
    end
    assert_includes log.string, '"name":"ai_retention_purge","status":"would_run"'
    assert_includes log.string, '"would_claim":1'

    # Real tick deletes the expired event and records metrics.
    assert ScheduledTick.new(now: t0, tasks: [ task ], logger: logger).call
    assert_not AiAuditEvent.exists?(expired_event.id)
    run_state = ScheduledTaskRun.find_by!(name: "ai_retention_purge")
    assert_equal "run", run_state.last_result["status"]
    assert_equal 1, run_state.last_result["audit_events_deleted"]
    assert_equal 1, run_state.last_result["claimed"]

    # Next hourly slot is a clean zero-claim no-op.
    assert ScheduledTick.new(now: t0 + 1.hour, tasks: [ task ], logger: logger).call
    assert_equal 0, run_state.reload.last_result["claimed"]
  end

  test "isolates failing feature purger so remaining purgers and 12-month metadata purges still run before re-raising" do
    t0 = Time.utc(2026, 12, 6, 10, 0, 0)
    t_future = t0 + 13.months

    expired_audit = AiAuditEvent.create!(
      school: @csg,
      feature_key: "grading",
      event_type: "config_updated",
      actor_user: @requester,
      payload_meta: { "version" => 1 },
      expires_at: t0 + 12.months,
      created_at: t0
    )

    settled_res = Ai::SpendLedger.reserve_single!(
      school: @csg, feature_key: "grading", reserved_microdollars: 25_000,
      prompt_version: "v1", requester_user: @requester, subject_user: @learner, cohort: @cohort, now: t0
    )
    assert Ai::SpendLedger.authorize_transport!(claim: settled_res.claim, school: @csg, now: t0 + 1).ok?
    assert Ai::SpendLedger.settle!(claim: settled_res.claim, usage: { input_tokens: 1_000, output_tokens: 100 }, now: t0 + 2).ok?

    ambiguous_res = Ai::SpendLedger.reserve_single!(
      school: @csg, feature_key: "grading", reserved_microdollars: 30_000,
      prompt_version: "v1", requester_user: @requester, subject_user: @learner, cohort: @cohort,
      fingerprint: "fp-isolated", now: t0
    )
    assert Ai::SpendLedger.authorize_transport!(claim: ambiguous_res.claim, school: @csg, now: t0 + 1).ok?
    assert Ai::SpendLedger.mark_ambiguous_hold!(claim: ambiguous_res.claim, now: t0 + 2).ok?

    study_helper_content_ran = false
    study_helper_metadata_ran = false

    Ai::RetentionPurger.register_content_purger("grading") do |**|
      raise RuntimeError, "grading content purge boom"
    end
    Ai::RetentionPurger.register_content_purger("study_helper") do |**|
      study_helper_content_ran = true
      2
    end
    Ai::RetentionPurger.register_metadata_purger("study_helper") do |**|
      study_helper_metadata_ran = true
      1
    end

    reported = []
    metrics = {}
    orig_report = Rails.error.method(:report)
    begin
      Rails.error.define_singleton_method(:report) do |error, **kwargs|
        reported << [ error.message, kwargs[:context] ]
      end

      err = assert_raises(RuntimeError) do
        Ai::RetentionPurger.new.call(now: t_future, metrics: metrics)
      end
      assert_equal "grading content purge boom", err.message
    ensure
      Rails.error.define_singleton_method(:report, orig_report)
    end

    assert study_helper_content_ran, "subsequent content purger must still run"
    assert study_helper_metadata_ran, "metadata purger must still run"
    assert_not AiAuditEvent.exists?(expired_audit.id), "expired audit events must still be deleted"
    assert_not AiDispatchClaim.exists?(settled_res.claim.id), "expired finalized claims must still be deleted"

    scrubbed = ambiguous_res.claim.reload
    assert_nil scrubbed.requester_user_id
    assert_nil scrubbed.subject_user_id
    assert_nil scrubbed.cohort_id
    assert_nil scrubbed.fingerprint

    assert_equal 1, metrics[:errors]
    assert_equal 2, metrics[:feature_content_purged]
    assert_equal 1, metrics[:feature_metadata_purged]
    assert_equal 1, metrics[:audit_events_deleted]
    assert_equal 1, metrics[:finalized_claims_deleted]
    assert_equal 1, metrics[:unsettled_claims_scrubbed]
    assert_equal [ [ "grading content purge boom", { task: "ai_retention_purge", step: "feature_content_purge:grading" } ] ], reported
  end
end
