require "test_helper"
require "json"

class Ai::Grading::SuggestionGeneratorTest < ActiveSupport::TestCase
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID].freeze

  class FakeClient
    attr_reader :calls, :preflight_calls

    def initialize(&handler)
      @handler = handler
      @calls = []
      @preflight_calls = []
    end

    def preflight_check(**kwargs)
      @preflight_calls << kwargs
      Ai::AnthropicClient::PreflightResult.new(
        ok: true,
        error_code: nil,
        response: nil,
        feature_key: kwargs[:feature_key],
        max_output_tokens: kwargs[:max_tokens] || 1_000,
        serialized_body: "{}",
        estimated_input_tokens: 100,
        serialized_bytesize: 2,
        api_key: "fake-key"
      )
    end

    def create_message(**kwargs)
      @calls << kwargs
      @handler.call(kwargs)
    end
  end

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    Ai::ProcessSlot.reset!
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @csg = School.csg

    @owner = User.create!(clerk_id: "sgen_owner", email: "sgen-owner@example.test", role: :admin)
    @instructor = User.create!(clerk_id: "sgen_inst", email: "sgen-inst@example.test", role: :instructor)
    @learner = User.create!(clerk_id: "sgen_learner", email: "sgen-learner@example.test", first_name: "Ana", last_name: "Santos", role: :student)

    ENV["ACTIVE_SCHOOL_SLUGS"] = @csg.slug
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s

    @csg.school_memberships.create!(user: @owner, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @instructor, role: :instructor, state: :active)
    @csg.school_memberships.create!(user: @learner, role: :student, state: :active)

    @curriculum = Curriculum.create!(name: "CSG SGen Cur", school_id: @csg.id, status: :active, grading_scale: "letter_abc_redo")
    @cohort = Cohort.create!(
      name: "CSG SGen Pilot",
      curriculum: @curriculum,
      school_id: @csg.id,
      start_date: Date.current,
      status: :active,
      settings: { "features" => { "ai_grading_assistant" => true } }
    )
    @assignment = CohortInstructorAssignment.create!(user: @instructor, cohort: @cohort, school_id: @csg.id)
    @enrollment = Enrollment.create!(user: @learner, cohort: @cohort, school_id: @csg.id, curriculum_id: @curriculum.id)

    @mod = CurriculumModule.create!(curriculum: @curriculum, name: "Mod 1", position: 0)
    @lesson = Lesson.create!(curriculum_module: @mod, title: "Lesson 1", position: 0, release_day: 0)
    @rubric = Rubric.create!(
      curriculum: @curriculum,
      title: "SGen Rubric",
      rubric_criteria_attributes: [
        { title: "Accuracy", description: "Technically accurate", position: 0 },
        { title: "Clarity", description: "Clear explanation", position: 1 }
      ]
    )
    @crit_one, @crit_two = @rubric.rubric_criteria.ordered.to_a

    @text_block = ContentBlock.create!(
      lesson: @lesson,
      block_type: :exercise,
      submission_type: :text_submission,
      title: "HTTP Verbs",
      body: "Explain GET and POST.",
      solution: "NEVER_SEND_THIS_SOLUTION",
      position: 0,
      rubric: @rubric
    )
    @repo_block = ContentBlock.create!(
      lesson: @lesson,
      block_type: :exercise,
      submission_type: :repo_url_submission,
      title: "API Repo",
      body: "Build an API.",
      position: 1,
      rubric: @rubric
    )

    @approval = AiFeatureApproval.create!(
      school: @csg,
      feature_key: "grading",
      status: "active",
      approval_reference: "SGEN-APPROVAL-1",
      permitted_use: "Phase 1 grading pilot",
      policy_version: "v1",
      effective_on: Date.current,
      disclosure_summary: "Disclosure"
    )
    @budget = AiFeatureBudget.create!(
      school: @csg,
      feature_key: "grading",
      monthly_limit_microdollars: 25_000_000,
      warning_threshold_bps: 8_000,
      dispatch_paused: false
    )
    @setting = SchoolSetting.find_or_create_for_context!(SchoolContext.for_school(@owner, @csg.id))
    @setting.update!(features: @setting.features.to_h.merge("ai_grading_assistant" => true))

    @config = AiGradingExerciseConfig.create!(
      school: @csg,
      pilot_cohort: @cohort,
      approved_exercise_ids: [ @text_block.id, @repo_block.id ],
      criterion_overrides: { @crit_two.id.to_s => "reflection" },
      config_version: 1,
      gate_decision_ref: "GATE-SGEN-1",
      updated_by_user: @owner
    )

    @instructor_ctx = SchoolContext.for_school(@instructor, @csg.id)
    @submission = Submission.create!(
      user: @learner,
      enrollment: @enrollment,
      content_block: @text_block,
      submission_type: :text_submission,
      text: "GET retrieves resources without side effects. POST creates new resources."
    )
  end

  teardown do
    Ai::ProcessSlot.reset!
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  def digest_for(submission, attested_excerpt: nil)
    Ai::Grading::EvidenceBuilder.call(
      submission: submission,
      config: @config,
      criteria: @rubric.rubric_criteria.ordered.to_a,
      attested_excerpt: attested_excerpt
    ).screened_payload_digest
  end

  def call_generator(submission:, client:, attested_excerpt: nil, attested_excerpt_confirmed: false,
                     screened_payload_reviewed: true, screened_payload_digest: :auto, **kwargs)
    resolved_digest = if screened_payload_digest == :auto
      digest_for(submission, attested_excerpt: attested_excerpt)
    else
      screened_payload_digest
    end

    Ai::Grading::SuggestionGenerator.call(
      school_context: @instructor_ctx,
      actor: @instructor,
      submission: submission,
      attested_excerpt: attested_excerpt,
      attested_excerpt_confirmed: attested_excerpt_confirmed,
      screened_payload_reviewed: screened_payload_reviewed,
      screened_payload_digest: resolved_digest,
      client: client,
      **kwargs
    )
  end

  def ok_provider_response(content_text: nil)
    content_text ||= JSON.generate(
      criterion_ratings: [
        {
          criterion_id: @crit_one.id,
          rating: "exceeds",
          rationale: "Accurate definition.",
          claims: [
            {
              claim: "Accurately defines GET.",
              quotes: [ { segment_id: "written_answer", quote: "GET retrieves resources without side effects." } ]
            }
          ]
        },
        {
          criterion_id: @crit_two.id,
          rating: "meets",
          rationale: "Clear writing.",
          claims: [
            {
              claim: "Clearly explains POST.",
              quotes: [ { segment_id: "written_answer", quote: "POST creates new resources." } ]
            }
          ]
        }
      ],
      draft_feedback_sentences: [
        {
          sentence: "Clear distinction between GET and POST.",
          criterion_id: @crit_one.id,
          quotes: [ { segment_id: "written_answer", quote: "GET retrieves resources without side effects." } ]
        }
      ]
    )

    Ai::AnthropicClient::Response.new(
      status: :ok,
      error_code: nil,
      http_status: 200,
      provider_request_id: "req_test_123",
      model_id: Ai::AnthropicClient::MODEL_ID,
      content_text: content_text,
      usage: { input_tokens: 500, output_tokens: 120, cache_write_tokens: 0, cache_read_tokens: 0 },
      ambiguous: false,
      estimated_input_tokens: 550,
      serialized_bytesize: 1800,
      prompt_version: Ai::Grading::PromptBuilder::PROMPT_VERSION,
      teaching_guide_version: Ai::Grading::PromptBuilder::CSG_TEACHING_GUIDE_VERSION
    )
  end

  test "pre-transport barrier revoking approval, switch, opt-in, grader assignment, or exclusion aborts with 0 calls and releases hold" do
    scenarios = {
      approval_revoked: -> { @approval.update!(status: "revoked", revoked_at: Time.current) },
      school_switch_off: -> { @setting.update!(features: @setting.features.to_h.merge("ai_grading_assistant" => false)) },
      cohort_opt_out: -> { @cohort.update!(settings: { "features" => { "ai_grading_assistant" => false } }) },
      grader_unassigned: -> { @assignment.destroy! },
      learner_excluded: -> { AiLearnerExclusion.create!(school: @csg, user: @learner, feature_key: "grading", set_by_user: @owner, set_at: Time.current) }
    }

    scenarios.each do |label, revoke_proc|
      client = FakeClient.new { ok_provider_response }

      # Create a fresh submission per scenario so throttles don't collide across sub-scenarios.
      sub = Submission.create!(
        user: @learner,
        enrollment: @enrollment,
        content_block: @text_block,
        submission_type: :text_submission,
        text: "GET retrieves resources without side effects. POST creates new resources (#{label})."
      )

      result = call_generator(
        submission: sub,
        client: client,
        pre_transport_hook: ->(_claim) { revoke_proc.call }
      )

      assert_equal "unavailable", result.status, "Expected unavailable for #{label}"
      assert_equal 0, client.calls.size, "Expected 0 provider calls for #{label}"
      assert_equal "released_unsent", result.claim.reload.status, "Expected released_unsent for #{label}"
      ledger = AiSpendLedger.find_by!(school_id: @csg.id, feature_key: "grading", billing_month: result.claim.billing_month)
      assert_equal 0, ledger.held_microdollars, "Expected 0 held microdollars after release for #{label}"
      assert_equal 0, AiGradingSuggestion.where(submission_id: sub.id).count, "Expected no persisted suggestion for #{label}"

      # Restore state for next scenario
      @approval.update!(status: "active", revoked_at: nil)
      @setting.update!(features: @setting.features.to_h.merge("ai_grading_assistant" => true))
      @cohort.update!(settings: { "features" => { "ai_grading_assistant" => true } })
      @assignment = CohortInstructorAssignment.find_or_create_by!(user: @instructor, cohort: @cohort, school_id: @csg.id)
      AiLearnerExclusion.where(school: @csg, user: @learner, feature_key: "grading").delete_all
      AiThrottleBucket.delete_all
    end
  end

  test "post-transmission barrier revoking access settles usage and suppresses suggestion with cleared content" do
    client = FakeClient.new { ok_provider_response }

    result = call_generator(
      submission: @submission,
      client: client,
      post_transmission_hook: ->(_claim) {
        AiLearnerExclusion.create!(school: @csg, user: @learner, feature_key: "grading", set_by_user: @owner, set_at: Time.current)
      }
    )

    assert_equal 1, client.calls.size
    assert_equal "suppressed", result.status
    assert_equal "post_transmission_learner_excluded", result.safe_reason
    assert_nil result.suggestion

    claim = result.claim.reload
    assert_equal "settled", claim.status
    assert claim.settled_microdollars.positive?

    ledger = AiSpendLedger.find_by!(school_id: @csg.id, feature_key: "grading", billing_month: claim.billing_month)
    assert_equal 0, ledger.held_microdollars
    assert_equal claim.settled_microdollars, ledger.settled_microdollars

    persisted = AiGradingSuggestion.find_by!(ai_dispatch_claim_id: claim.id)
    assert_equal "suppressed", persisted.status
    assert persisted.suppressed?
    assert persisted.content_purged?
    assert_nil persisted.recommended_grade
    assert_nil persisted.draft_feedback
    assert_empty persisted.evidence_segments
    assert_empty persisted.validated_claims
    assert_empty persisted.criterion_ratings
  end

  test "ambiguous timeout retains unsettled hold on claim and marks suggestion interrupted while clearing dedupe_key" do
    client = FakeClient.new do
      Ai::AnthropicClient::Response.new(
        status: :error,
        error_code: :timeout,
        http_status: nil,
        provider_request_id: nil,
        model_id: Ai::AnthropicClient::MODEL_ID,
        content_text: nil,
        usage: nil,
        ambiguous: true,
        estimated_input_tokens: 550,
        serialized_bytesize: 1800,
        prompt_version: Ai::Grading::PromptBuilder::PROMPT_VERSION,
        teaching_guide_version: Ai::Grading::PromptBuilder::CSG_TEACHING_GUIDE_VERSION
      )
    end

    result = call_generator(
      submission: @submission,
      client: client
    )

    assert_equal 1, client.calls.size
    assert_equal "interrupted", result.status
    assert_equal "provider_timeout", result.safe_reason
    assert_equal "interrupted", result.suggestion.reload.status

    claim = result.claim.reload
    assert_equal "ambiguous_hold", claim.status
    assert_nil claim.dedupe_key
    ledger = AiSpendLedger.find_by!(school_id: @csg.id, feature_key: "grading", billing_month: claim.billing_month)
    assert_equal claim.reserved_microdollars, ledger.held_microdollars
    assert_equal 0, ledger.settled_microdollars
  end

  test "process-slot busy returns prompt process_busy with 0 calls, 0 reservations, and 0 throttle hits" do
    token = Ai::ProcessSlot.try_acquire(feature_key: "study_helper")
    client = FakeClient.new { ok_provider_response }

    result = call_generator(
      submission: @submission,
      client: client
    )

    assert_equal "unavailable", result.status
    assert_equal "process_busy", result.safe_reason
    assert_equal 0, client.calls.size
    assert_equal 0, AiDispatchClaim.count
    assert_equal 0, AiThrottleBucket.count
  ensure
    Ai::ProcessSlot.release(token)
  end

  test "double-click coalesces both completed fresh suggestions and active in-flight claims with 0 extra calls" do
    client = FakeClient.new { ok_provider_response }

    first = call_generator(
      submission: @submission,
      client: client
    )
    assert_equal "ready", first.status
    assert_equal false, first.coalesced?
    assert_equal 1, client.calls.size

    second = call_generator(
      submission: @submission,
      client: client
    )
    assert_equal "ready", second.status
    assert_equal true, second.coalesced?
    assert_equal first.suggestion.id, second.suggestion.id
    assert_equal 1, client.calls.size

    # Also test active in-flight claim coalescing on a new submission.
    sub2 = Submission.create!(
      user: @learner,
      enrollment: @enrollment,
      content_block: @text_block,
      submission_type: :text_submission,
      text: "GET is safe and idempotent. POST submits data to create resources."
    )
    fp = Ai::Grading::FreshnessFingerprint.compute(submission: sub2, config: @config)
    dedupe_key = "grading:s#{@csg.id}:sub#{sub2.id}:a#{sub2.num_submissions}:#{fp}"
    in_flight = Ai::SpendLedger.reserve_single!(
      school: @csg,
      feature_key: "grading",
      reserved_microdollars: 26_000,
      prompt_version: Ai::Grading::PromptBuilder::PROMPT_VERSION,
      dedupe_key: dedupe_key,
      fingerprint: fp,
      school_context: @instructor_ctx
    )
    assert in_flight.ok?

    coalesced_in_flight = call_generator(
      submission: sub2,
      client: client
    )
    assert_equal "pending", coalesced_in_flight.status
    assert_equal "in_flight_coalesced", coalesced_in_flight.safe_reason
    assert_equal true, coalesced_in_flight.coalesced?
    assert_equal 1, client.calls.size
  end

  test "attempt dispatch throttle blocks 4th dispatch on same attempt and actor_minute blocks 6th in 1 minute" do
    # actor_minute buckets are keyed by the UTC minute, so freeze mid-minute to keep all six calls in one window.
    # Freeze ahead of setup so sub_b is still created after @submission and stays the latest attempt.
    travel_to(Time.current.utc.beginning_of_minute + 1.minute + 30.seconds)

    # Trigger 3 interrupted dispatches on the same attempt (so they don't coalesce as ready) -> 4th is throttled!
    timeout_client = FakeClient.new do
      Ai::AnthropicClient::Response.new(
        status: :error,
        error_code: :timeout,
        http_status: nil,
        provider_request_id: nil,
        model_id: Ai::AnthropicClient::MODEL_ID,
        content_text: nil,
        usage: nil,
        ambiguous: true,
        estimated_input_tokens: 500,
        serialized_bytesize: 1200,
        prompt_version: Ai::Grading::PromptBuilder::PROMPT_VERSION,
        teaching_guide_version: Ai::Grading::PromptBuilder::CSG_TEACHING_GUIDE_VERSION
      )
    end

    3.times do
      res = call_generator(
        submission: @submission,
        client: timeout_client
      )
      assert_equal "interrupted", res.status
    end
    assert_equal 3, timeout_client.calls.size

    fourth = call_generator(
      submission: @submission,
      client: timeout_client
    )
    assert_equal "unavailable", fourth.status
    assert_equal "rate_limited", fourth.safe_reason
    assert_equal "attempt_dispatch", fourth.throttle_scope
    assert_equal 3, timeout_client.calls.size

    # Actor minute throttle (5/min): 3 used above + 2 on another submission = 5, 6th blocked!
    sub_b = Submission.create!(
      user: @learner,
      enrollment: @enrollment,
      content_block: @text_block,
      submission_type: :text_submission,
      text: "GET fetches data. POST submits new data for actor minute test."
    )
    2.times do
      res = call_generator(
        submission: sub_b,
        client: timeout_client
      )
      assert_equal "interrupted", res.status
    end
    assert_equal 5, timeout_client.calls.size

    sixth = call_generator(
      submission: sub_b,
      client: timeout_client
    )
    assert_equal "unavailable", sixth.status
    assert_equal "rate_limited", sixth.safe_reason
    assert_equal "actor_minute", sixth.throttle_scope
    assert_equal 5, timeout_client.calls.size
  end

  test "budget denial preserves budget_exceeded reason and school-local reset time with 0 calls" do
    @budget.update!(monthly_limit_microdollars: 1_000) # Well below worst-case grading reservation (26,000)
    client = FakeClient.new { ok_provider_response }

    now = Time.utc(2026, 12, 6, 10, 0, 0)
    result = call_generator(
      submission: @submission,
      client: client,
      now: now
    )

    assert_equal "unavailable", result.status
    assert_equal "budget_exceeded", result.safe_reason
    assert_equal 0, client.calls.size
    expected_reset = Ai::SpendLedger.next_billing_month_reset_at(@csg, at: now)
    assert_equal expected_reset, result.resets_at
    assert_equal @csg.time_zone, result.resets_at.time_zone.name
  end

  test "input-bound overflow and missing pricing stop with 0 calls and 0 reservations" do
    client = FakeClient.new { ok_provider_response }

    missing_pricing = call_generator(
      submission: @submission,
      client: client,
      price_schedule_version: "nonexistent_schedule_v99"
    )
    assert_equal "unavailable", missing_pricing.status
    assert_equal "pricing_unavailable", missing_pricing.safe_reason
    assert_equal 0, client.calls.size
    assert_equal 0, AiDispatchClaim.count

    oversized = Submission.create!(
      user: @learner,
      enrollment: @enrollment,
      content_block: @text_block,
      submission_type: :text_submission,
      text: "å" * 10_000 # > 8,000 conservative upper-bound tokens
    )

    overflow_res = call_generator(
      submission: oversized,
      client: client
    )
    assert_equal "unavailable", overflow_res.status
    assert_equal "input_bound_exceeded", overflow_res.safe_reason
    assert_equal 0, client.calls.size
    assert_equal 0, AiDispatchClaim.count
  end

  test "validation failure still settles provider usage once and definitive unbilled 4xx releases hold" do
    invalid_json_client = FakeClient.new { ok_provider_response(content_text: "not valid json at all") }
    val_res = call_generator(
      submission: @submission,
      client: invalid_json_client
    )
    assert_equal "validation_failed", val_res.status
    assert_equal "settled", val_res.claim.reload.status
    assert val_res.claim.settled_microdollars.positive?

    sub_4xx = Submission.create!(
      user: @learner,
      enrollment: @enrollment,
      content_block: @text_block,
      submission_type: :text_submission,
      text: "GET is safe. POST creates resources (4xx test)."
    )
    refusal_client = FakeClient.new do
      Ai::AnthropicClient::Response.new(
        status: :error,
        error_code: :provider_error,
        http_status: 429,
        provider_request_id: "req_429",
        model_id: Ai::AnthropicClient::MODEL_ID,
        content_text: nil,
        usage: nil,
        ambiguous: false,
        estimated_input_tokens: 400,
        serialized_bytesize: 1200,
        prompt_version: Ai::Grading::PromptBuilder::PROMPT_VERSION,
        teaching_guide_version: Ai::Grading::PromptBuilder::CSG_TEACHING_GUIDE_VERSION
      )
    end

    fail_res = call_generator(
      submission: sub_4xx,
      client: refusal_client
    )
    assert_equal "failed", fail_res.status
    assert_equal "released_unsent", fail_res.claim.reload.status
    ledger = AiSpendLedger.find_by!(school_id: @csg.id, feature_key: "grading", billing_month: fail_res.claim.billing_month)
    assert_equal 0, ledger.held_microdollars
  end

  test "bare link, mixed notes-only, unconfirmed excerpt, and blocked payload return 0 calls and 0 reservations" do
    client = FakeClient.new { ok_provider_response }

    bare_link = Submission.create!(
      user: @learner,
      enrollment: @enrollment,
      content_block: @repo_block,
      submission_type: :repo_url_submission,
      repo_url: "https://github.com/example/bare",
      notes: ""
    )
    bare_res = call_generator(
      submission: bare_link,
      client: client
    )
    assert_equal "insufficient_evidence", bare_res.status
    assert_equal "bare_link_insufficient_evidence", bare_res.safe_reason
    assert_equal 0, client.calls.size
    assert_equal 0, AiDispatchClaim.count

    mixed_notes = Submission.create!(
      user: @learner,
      enrollment: @enrollment,
      content_block: @repo_block,
      submission_type: :repo_url_submission,
      repo_url: "https://github.com/example/mixed",
      notes: "I built the endpoints and tested them locally."
    )
    mixed_res = call_generator(
      submission: mixed_notes,
      client: client
    )
    assert_equal "insufficient_evidence", mixed_res.status
    assert_equal "external_artifact_excerpt_required", mixed_res.safe_reason
    assert_equal 0, client.calls.size
    assert_equal 0, AiDispatchClaim.count

    unconfirmed_res = call_generator(
      submission: mixed_notes,
      attested_excerpt: "def index; render json: []; end",
      attested_excerpt_confirmed: false,
      client: client
    )
    assert_equal "ineligible", unconfirmed_res.status
    assert_equal "excerpt_attestation_required", unconfirmed_res.safe_reason
    assert_equal 0, client.calls.size
    assert_equal 0, AiDispatchClaim.count

    blocked_sub = Submission.create!(
      user: @learner,
      enrollment: @enrollment,
      content_block: @text_block,
      submission_type: :text_submission,
      text: "Here is my key:\n-----BEGIN PRIVATE KEY-----\ntruncated_unclosed_pem"
    )
    blocked_res = call_generator(
      submission: blocked_sub,
      screened_payload_digest: "unused",
      client: client
    )
    assert_equal "unavailable", blocked_res.status
    assert_equal "payload_blocked", blocked_res.safe_reason
    assert_includes blocked_res.block_reasons, "unredactable_secret_structure"
    assert_equal 0, client.calls.size
    assert_equal 0, AiDispatchClaim.count
  end

  test "S8 missing or mismatched screened_payload_digest stops with 0 calls, 0 reservations, and 0 throttle hits" do
    client = FakeClient.new { ok_provider_response }

    missing_review = call_generator(
      submission: @submission,
      client: client,
      screened_payload_reviewed: false,
      screened_payload_digest: digest_for(@submission)
    )
    assert_equal "ineligible", missing_review.status
    assert_equal "screened_payload_review_required", missing_review.safe_reason
    assert_equal 0, client.calls.size
    assert_equal 0, AiDispatchClaim.count
    assert_equal 0, AiThrottleBucket.count

    missing_digest = call_generator(
      submission: @submission,
      client: client,
      screened_payload_reviewed: true,
      screened_payload_digest: nil
    )
    assert_equal "ineligible", missing_digest.status
    assert_equal "screened_payload_review_required", missing_digest.safe_reason
    assert_equal 0, client.calls.size
    assert_equal 0, AiDispatchClaim.count
    assert_equal 0, AiThrottleBucket.count

    stale_digest = call_generator(
      submission: @submission,
      client: client,
      screened_payload_reviewed: true,
      screened_payload_digest: "0" * 64
    )
    assert_equal "ineligible", stale_digest.status
    assert_equal "screened_payload_changed", stale_digest.safe_reason
    assert_equal 0, client.calls.size
    assert_equal 0, AiDispatchClaim.count
    assert_equal 0, AiThrottleBucket.count
  end

  test "S1 three budget-denied or pre-transport-revoked attempts release throttle holds and do NOT burn 3-per-attempt quota" do
    client = FakeClient.new { ok_provider_response }

    # 3 budget-denied attempts on the same submission must leave attempt_dispatch committed=0, held=0.
    @budget.update!(monthly_limit_microdollars: 1_000)
    3.times do
      res = call_generator(submission: @submission, client: client)
      assert_equal "unavailable", res.status
      assert_equal "budget_exceeded", res.safe_reason
    end
    assert_equal 0, client.calls.size

    attempt_bucket = AiThrottleBucket.find_by!(
      school_id: @csg.id,
      feature_key: "grading",
      scope_type: "attempt_dispatch",
      scope_key: "submission:#{@submission.id}:attempt:#{@submission.num_submissions}"
    )
    assert_equal 0, attempt_bucket.committed_count
    assert_equal 0, attempt_bucket.held_count

    # Restore budget, then run 3 pre-transport-revoked attempts -> still 0 burned!
    @budget.update!(monthly_limit_microdollars: 25_000_000)
    3.times do
      res = call_generator(
        submission: @submission,
        client: client,
        pre_transport_hook: ->(_claim) { @approval.update!(status: "revoked", revoked_at: Time.current) }
      )
      assert_equal "unavailable", res.status
      assert_equal "unapproved", res.safe_reason
      @approval.update!(status: "active", revoked_at: nil)
    end
    assert_equal 0, client.calls.size
    attempt_bucket.reload
    assert_equal 0, attempt_bucket.committed_count
    assert_equal 0, attempt_bucket.held_count

    # Now a real dispatch succeeds on the same attempt!
    success = call_generator(submission: @submission, client: client)
    assert_equal "ready", success.status
    assert_equal 1, client.calls.size
    attempt_bucket.reload
    assert_equal 1, attempt_bucket.committed_count
    assert_equal 0, attempt_bucket.held_count
  end

  test "S2 preflight exception releases spend reservation and throttle holds with 0 calls" do
    [
      [ Ai::EvaluationInProductionError.new("no eval"), "evaluation_mode_forbidden" ],
      [ ArgumentError.new("bad arg"), "preflight_invalid_request" ],
      [ Ai::PricingUnavailableError.new("no price"), "pricing_unavailable" ]
    ].each_with_index do |(error, expected_reason), idx|
      sub = Submission.create!(
        user: @learner,
        enrollment: @enrollment,
        content_block: @text_block,
        submission_type: :text_submission,
        text: "GET retrieves data safely. POST creates resources (preflight #{idx})."
      )
      raising_client = Object.new
      raising_client.define_singleton_method(:preflight_check) { |**_kwargs| raise error }
      raising_client.define_singleton_method(:create_message) { |**_kwargs| flunk("provider must not be called") }

      result = call_generator(submission: sub, client: raising_client)
      assert_equal "unavailable", result.status
      assert_equal expected_reason, result.safe_reason
      assert_equal "released_unsent", result.claim.reload.status

      ledger = AiSpendLedger.find_by!(school_id: @csg.id, feature_key: "grading", billing_month: result.claim.billing_month)
      assert_equal 0, ledger.held_microdollars
      AiThrottleBucket.where(school_id: @csg.id, feature_key: "grading").each do |bucket|
        assert_equal 0, bucket.committed_count, "Expected 0 committed on #{bucket.scope_type}"
        assert_equal 0, bucket.held_count, "Expected 0 held on #{bucket.scope_type}"
      end
    end
  end

  test "S2 suggestion create failure after authorize_transport releases unbilled dispatch and throttle holds with 0 calls" do
    client = FakeClient.new { ok_provider_response }
    original_create = AiGradingSuggestion.method(:create!)

    AiGradingSuggestion.define_singleton_method(:create!) { |*_args, **_kwargs| raise ActiveRecord::StatementInvalid, "simulated db failure" }
    begin
      result = call_generator(submission: @submission, client: client)
    ensure
      AiGradingSuggestion.define_singleton_method(:create!, original_create)
    end

    assert_equal "unavailable", result.status
    assert_equal "suggestion_create_failed", result.safe_reason
    assert_equal 0, client.calls.size
    assert_equal "released_unsent", result.claim.reload.status

    ledger = AiSpendLedger.find_by!(school_id: @csg.id, feature_key: "grading", billing_month: result.claim.billing_month)
    assert_equal 0, ledger.held_microdollars
    AiThrottleBucket.where(school_id: @csg.id, feature_key: "grading").each do |bucket|
      assert_equal 0, bucket.committed_count
      assert_equal 0, bucket.held_count
    end
  end

  test "S2 create_message pre-network preflight error is treated as non-ambiguous unsent release instead of ambiguous_hold" do
    # Client without preflight_check whose create_message raises ArgumentError before network send.
    client_without_preflight = Object.new
    client_without_preflight.define_singleton_method(:create_message) do |**_kwargs|
      raise ArgumentError, "Pinned model mismatch"
    end

    result = call_generator(submission: @submission, client: client_without_preflight)
    assert_equal "failed", result.status
    assert_equal "provider_preflight_invalid_request", result.safe_reason
    assert_equal "released_unsent", result.claim.reload.status

    ledger = AiSpendLedger.find_by!(school_id: @csg.id, feature_key: "grading", billing_month: result.claim.billing_month)
    assert_equal 0, ledger.held_microdollars
  end

  test "S3 denied settle! triggers mark_ambiguous_hold! and marks suggestion interrupted with content withheld" do
    client = FakeClient.new { ok_provider_response }
    original_settle = Ai::SpendLedger.method(:settle!)

    Ai::SpendLedger.define_singleton_method(:settle!) do |claim: nil, **_kwargs|
      Ai::SpendLedger::Result.new(
        ok: false,
        status: :pricing_unavailable,
        claim: claim,
        claims: [],
        ledger: nil,
        resets_at: nil
      )
    end
    begin
      result = call_generator(submission: @submission, client: client)
    ensure
      Ai::SpendLedger.define_singleton_method(:settle!, original_settle)
    end

    assert_equal 1, client.calls.size
    assert_equal "interrupted", result.status
    assert_equal "settlement_pricing_unavailable", result.safe_reason

    claim = result.claim.reload
    assert_equal "ambiguous_hold", claim.status
    ledger = AiSpendLedger.find_by!(school_id: @csg.id, feature_key: "grading", billing_month: claim.billing_month)
    assert_equal claim.reserved_microdollars, ledger.held_microdollars
    assert_equal 0, ledger.settled_microdollars

    persisted = result.suggestion.reload
    assert_equal "interrupted", persisted.status
    assert_nil persisted.recommended_grade
    assert_nil persisted.draft_feedback
    assert_empty persisted.criterion_ratings
    assert_empty persisted.validated_claims
    assert_empty persisted.evidence_segments
    assert_equal "pricing_unavailable", persisted.validation_outcome["settlement_denied_reason"]
  end

  test "S9 final update locks suggestion row and does not overwrite non-pending status" do
    client = FakeClient.new { ok_provider_response }

    result = call_generator(
      submission: @submission,
      client: client,
      post_transmission_hook: ->(claim) {
        AiGradingSuggestion.find_by!(ai_dispatch_claim_id: claim.id).update!(status: "dismissed")
      }
    )

    assert_equal 1, client.calls.size
    assert_equal "dismissed", result.status
    persisted = result.suggestion.reload
    assert_equal "dismissed", persisted.status
    assert_nil persisted.recommended_grade
    assert_nil persisted.draft_feedback
  end

  test "N4 pre-transport freshness revocation on criterion title/order or exercise config change aborts with 0 calls and releases holds" do
    scenarios = {
      criterion_title_changed: -> { @crit_one.update!(title: "Accuracy Updated") },
      criterion_order_changed: -> {
        @crit_one.update!(position: 1)
        @crit_two.update!(position: 0)
      },
      exercise_config_changed: -> { @config.update!(config_version: @config.config_version + 1) }
    }

    scenarios.each do |label, mutate_proc|
      client = FakeClient.new { ok_provider_response }
      sub = Submission.create!(
        user: @learner,
        enrollment: @enrollment,
        content_block: @text_block,
        submission_type: :text_submission,
        text: "GET retrieves resources without side effects. POST creates resources (#{label})."
      )

      result = call_generator(
        submission: sub,
        client: client,
        pre_transport_hook: ->(_claim) { mutate_proc.call }
      )

      assert_equal "unavailable", result.status, "Expected unavailable for #{label}"
      assert_equal "stale_input", result.safe_reason, "Expected stale_input for #{label}"
      assert_equal 0, client.calls.size, "Expected 0 provider calls for #{label}"
      assert_equal "released_unsent", result.claim.reload.status, "Expected released_unsent for #{label}"
      ledger = AiSpendLedger.find_by!(school_id: @csg.id, feature_key: "grading", billing_month: result.claim.billing_month)
      assert_equal 0, ledger.held_microdollars, "Expected 0 held microdollars for #{label}"
      AiThrottleBucket.where(school_id: @csg.id, feature_key: "grading").each do |bucket|
        assert_equal 0, bucket.committed_count, "Expected 0 committed throttle for #{label} (#{bucket.scope_type})"
        assert_equal 0, bucket.held_count, "Expected 0 held throttle for #{label} (#{bucket.scope_type})"
      end
    end
  end
end
