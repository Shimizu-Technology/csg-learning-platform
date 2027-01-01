require "test_helper"
require "webmock"
require "minitest/mock"

class StudyHelper::ProviderCallTest < ActiveSupport::TestCase
  include WebMock::API

  ENDPOINT = "https://api.anthropic.com/v1/messages".freeze
  USAGE = { input_tokens: 1_000, output_tokens: 100 }.freeze # 2,000 + 1,000 microdollars
  USAGE_COST = 3_000

  # Delegates preflight to the real client and scripts the provider reply.
  class ScriptedClient
    attr_reader :sends

    def initialize(&reply)
      @real = Ai::AnthropicClient.new(api_key: "test-prod-key")
      @reply = reply
      @sends = 0
    end

    def preflight_check(**args) = @real.preflight_check(**args)

    def create_message(**args)
      @sends += 1
      @reply.call(args)
    end
  end

  setup do
    WebMock.enable!
    WebMock.reset!
    WebMock.disable_net_connect!(allow_localhost: true)
    @saved_env = {}
    %w[ACTIVE_SCHOOL_SLUGS AI_PROVIDER_TIMEOUT_SECONDS ANTHROPIC_API_KEY].each do |key|
      @saved_env[key] = ENV[key]
      ENV.delete(key)
    end
    @school = School.create!(slug: "sh-envelope-#{SecureRandom.hex(3)}", name: "Envelope School", time_zone: "Pacific/Guam")
    ENV["ACTIVE_SCHOOL_SLUGS"] = @school.slug
    @learner = User.create!(clerk_id: "clerk_sh_#{SecureRandom.hex(4)}", email: "sh-#{SecureRandom.hex(4)}@example.test", role: :student)
    @approval = AiFeatureApproval.create!(
      school: @school, feature_key: "study_helper", status: "active", approval_reference: "APR-HELPER",
      permitted_use: "Envelope verification", policy_version: "2026-12-06",
      effective_on: Date.new(2026, 12, 6), disclosure_summary: "Synthetic disclosure"
    )
    @budget = AiFeatureBudget.create!(school: @school, feature_key: "study_helper", monthly_limit_microdollars: 1_000_000)
    @w = StudyHelper::TurnEnvelope.allocation_microdollars
    @request = {
      system: "Helper rules.",
      messages: [ { role: "user", content: "Why does my loop never stop?" } ],
      prompt_version: "helper_v1",
      teaching_guide_version: "helper_guide_v1"
    }
  end

  teardown do
    @saved_env.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    WebMock.reset!
    WebMock.disable!
  end

  test "allocations are priced at the helper ceilings and claims outlive the turn" do
    assert_equal 69_500, @w
    assert_equal 65.0, StudyHelper::TurnEnvelope.turn_seconds
    assert_equal 95.0, StudyHelper::TurnEnvelope.claim_ttl_seconds

    now = Time.utc(2026, 12, 10, 12, 0, 0)
    travel_to now
    reservation = reserve!(now: now)
    assert reservation.ok?
    claim_one, claim_two = reservation.claims
    assert_equal [ 1, 2 ], [ claim_one.allocation_index, claim_two.allocation_index ]
    assert_equal [ @w, @w ], reservation.claims.map(&:reserved_microdollars)
    assert_equal [ @learner.id ] * 2, reservation.claims.map(&:subject_user_id)
    assert_equal [ "helper_guide_v1" ] * 2, reservation.claims.map(&:teaching_guide_version)
    assert_equal [ now + 95 ] * 2, reservation.claims.map(&:dedupe_expires_at)
    refute_equal claim_one.claim_token, claim_two.claim_token
    assert_equal 2 * @w, ledger.held_microdollars
  end

  test "a passing first reply settles claim 1 and the unused claim 2 is released" do
    stub = stub_ok_reply
    turn_id = SecureRandom.uuid
    claim_one, claim_two = reserve!(turn_id: turn_id).claims

    first = call_provider(claim_one)
    assert first.settled?
    assert_equal "settled", first.claim.status
    assert_equal USAGE_COST, first.claim.settled_microdollars
    assert_equal "req_ok", first.claim.provider_request_id
    assert_requested(stub, times: 1)

    released = StudyHelper::TurnEnvelope.release_reserved_claims!(turn_id)
    assert_equal [ :released_unsent ], released.map(&:status)
    assert_equal "released_unsent", claim_two.reload.status
    assert_equal 0, ledger.held_microdollars
    assert_equal USAGE_COST, ledger.settled_microdollars
    assert_envelope_closed(turn_id)
  end

  test "a blocked first reply leads to a corrective call on claim 2 with its own authorization and settlement" do
    stub = stub_ok_reply
    turn_id = SecureRandom.uuid
    claim_one, claim_two = reserve!(turn_id: turn_id).claims

    assert call_provider(claim_one).settled?
    second = call_provider(claim_two, request: @request.merge(system: "Helper rules.\n\nCorrective instructions."))
    assert second.settled?
    assert_requested(stub, times: 2)
    assert_not_nil claim_one.reload.transmitted_at
    assert_not_nil claim_two.reload.transmitted_at
    assert_equal 0, ledger.held_microdollars
    assert_equal 2 * USAGE_COST, ledger.settled_microdollars

    # Each claim is used once.
    again = call_provider(claim_two)
    assert_equal :authorization_refused, again.status
    assert_equal :claim_not_reserved, again.error_code
    assert_requested(stub, times: 2)
    assert_envelope_closed(turn_id)
  end

  test "access revoked after the first call stops the second call and releases claim 2" do
    stub = stub_ok_reply

    # Availability (passed as permission_check) fails before call 2.
    turn_id = SecureRandom.uuid
    claim_one, claim_two = reserve!(turn_id: turn_id).claims
    assert call_provider(claim_one).settled?
    refused = call_provider(claim_two, permission_check: -> { false })
    assert_equal :authorization_refused, refused.status
    assert_equal :permission_revoked, refused.error_code
    assert_equal "released_unsent", refused.claim.status
    assert_envelope_closed(turn_id)

    # The learner is excluded after call 1.
    excluded_turn = SecureRandom.uuid
    claim_one, claim_two = reserve!(turn_id: excluded_turn).claims
    assert call_provider(claim_one).settled?
    exclusion = AiLearnerExclusion.create!(school: @school, feature_key: "study_helper", user: @learner, active: true, set_at: Time.current)
    refused = call_provider(claim_two)
    assert_equal :learner_excluded, refused.error_code
    assert_equal "released_unsent", refused.claim.status
    assert_envelope_closed(excluded_turn)
    exclusion.update!(active: false, cleared_at: Time.current)

    # The school's approval is revoked after call 1.
    revoked_turn = SecureRandom.uuid
    claim_one, claim_two = reserve!(turn_id: revoked_turn).claims
    assert call_provider(claim_one).settled?
    @approval.update!(status: "revoked", revoked_at: Time.current)
    refused = call_provider(claim_two)
    assert_equal :unapproved, refused.error_code
    assert_equal "released_unsent", refused.claim.status
    assert_envelope_closed(revoked_turn)

    assert_requested(stub, times: 3)
    assert_equal 0, ledger.held_microdollars
    assert_equal 3 * USAGE_COST, ledger.settled_microdollars
  end

  test "an ambiguous first call keeps its full hold and never leads to a corrective call" do
    stub = stub_request(:post, ENDPOINT).to_timeout
    turn_id = SecureRandom.uuid
    claim_one, claim_two = reserve!(turn_id: turn_id).claims

    first = call_provider(claim_one, client: Ai::AnthropicClient.new(api_key: "test-prod-key", timeout_seconds: 1))
    assert_equal :ambiguous, first.status
    assert_equal :timeout, first.error_code
    assert_equal "ambiguous_hold", first.claim.status

    corrective = call_provider(claim_two)
    assert_equal :corrective_not_allowed, corrective.status
    assert_equal "reserved", corrective.claim.status
    assert_requested(stub, times: 1)

    StudyHelper::TurnEnvelope.release_reserved_claims!(turn_id)
    assert_equal "released_unsent", claim_two.reload.status

    # Nothing releases the ambiguous charge.
    assert_equal :invalid_state, Ai::SpendLedger.release_unused_allocation!(claim: claim_one).status
    assert_equal :invalid_state, Ai::SpendLedger.release_unbilled_dispatch!(claim: claim_one, reason: "retry").status
    assert_nil Ai::SpendLedger.sweep_expired_claim!(claim_one, now: 1.day.from_now)
    assert_equal "ambiguous_hold", claim_one.reload.status
    assert_equal @w, ledger.held_microdollars
    assert_envelope_closed(turn_id)
  end

  test "a 5xx first call is ambiguous too" do
    stub_request(:post, ENDPOINT).to_return(status: 529, body: "{}")
    turn_id = SecureRandom.uuid
    claim_one, claim_two = reserve!(turn_id: turn_id).claims

    first = call_provider(claim_one)
    assert_equal :ambiguous, first.status
    assert_equal "ambiguous_hold", first.claim.status
    assert_equal :corrective_not_allowed, call_provider(claim_two).status
    StudyHelper::TurnEnvelope.release_reserved_claims!(turn_id)
    assert_equal @w, ledger.held_microdollars
    assert_envelope_closed(turn_id)
  end

  test "a definite non-billed error releases the dispatched claim on either call" do
    # Call 1 gets a 429: released as unbilled, no corrective call.
    stub = stub_request(:post, ENDPOINT).to_return(status: 429, body: "{}")
    turn_id = SecureRandom.uuid
    claim_one, claim_two = reserve!(turn_id: turn_id).claims
    first = call_provider(claim_one)
    assert_equal :unbilled_error, first.status
    assert_equal "released_unsent", first.claim.status
    assert_nil first.claim.settled_microdollars
    assert_equal :corrective_not_allowed, call_provider(claim_two).status
    assert_requested(stub, times: 1)
    StudyHelper::TurnEnvelope.release_reserved_claims!(turn_id)
    assert_envelope_closed(turn_id)

    audit = AiAuditEvent.where(school_id: @school.id, feature_key: "study_helper", event_type: "unbilled_dispatch_released").last
    assert_equal claim_one.id, audit.payload_meta["claim_id"]
    assert_equal "provider_error:429", audit.payload_meta["reason"]

    # Call 1 settles, call 2 gets a 400.
    replies = [ ok_response, error_response(http_status: 400) ]
    client = ScriptedClient.new { replies.shift }
    turn_id = SecureRandom.uuid
    claim_one, claim_two = reserve!(turn_id: turn_id).claims
    assert call_provider(claim_one, client: client).settled?
    second = call_provider(claim_two, client: client)
    assert_equal :unbilled_error, second.status
    assert_equal "released_unsent", second.claim.status
    assert_envelope_closed(turn_id)

    assert_equal 0, ledger.held_microdollars
    assert_equal USAGE_COST, ledger.settled_microdollars
  end

  test "a settle that returns pricing_unavailable keeps the hold and allows no corrective call" do
    turn_id = SecureRandom.uuid
    claim_one, claim_two = reserve!(turn_id: turn_id).claims
    client = ScriptedClient.new do
      claim_one.update_column(:price_schedule_version, "missing_v99")
      ok_response
    end

    first = call_provider(claim_one, client: client)
    assert_equal :settle_failed, first.status
    assert_equal :pricing_unavailable, first.error_code
    assert_equal "ambiguous_hold", first.claim.status
    assert_equal :corrective_not_allowed, call_provider(claim_two, client: client).status
    assert_equal 1, client.sends

    StudyHelper::TurnEnvelope.release_reserved_claims!(turn_id)
    assert_equal @w, ledger.held_microdollars
    assert_equal 0, ledger.settled_microdollars
    assert_envelope_closed(turn_id)
  end

  test "an unbilled release that finds the claim already swept leaves it held" do
    turn_id = SecureRandom.uuid
    claim_one, = reserve!(turn_id: turn_id).claims
    client = ScriptedClient.new do
      # The process stalled past the dispatched claim's expiry and the sweep ran.
      Ai::SpendLedger.sweep_expired_claim!(claim_one, now: 10.minutes.from_now)
      error_response(http_status: 400)
    end

    first = call_provider(claim_one, client: client)
    assert_equal :ambiguous, first.status
    assert_equal "ambiguous_hold", first.claim.status
    StudyHelper::TurnEnvelope.release_reserved_claims!(turn_id)
    assert_equal @w, ledger.held_microdollars
    assert_envelope_closed(turn_id)
  end

  test "an exception from the client holds the claim and re-raises" do
    turn_id = SecureRandom.uuid
    claim_one, claim_two = reserve!(turn_id: turn_id).claims
    client = ScriptedClient.new { raise Errno::ECONNRESET }

    assert_raises(Errno::ECONNRESET) { call_provider(claim_one, client: client) }
    assert_equal "ambiguous_hold", claim_one.reload.status
    assert_equal :corrective_not_allowed, call_provider(claim_two, client: client).status
    StudyHelper::TurnEnvelope.release_reserved_claims!(turn_id)
    assert_equal @w, ledger.held_microdollars
    assert_envelope_closed(turn_id)
  end

  test "a local preflight refusal never authorizes the claim" do
    turn_id = SecureRandom.uuid
    claim_one, = reserve!(turn_id: turn_id).claims

    too_long = call_provider(claim_one, request: @request.merge(messages: [ { role: "user", content: "word " * Ai::Features.token_limits_for("study_helper")[:max_input_tokens] } ]))
    assert_equal :preflight_refused, too_long.status
    assert_equal :input_bound_exceeded, too_long.error_code
    assert_equal "reserved", too_long.claim.status
    assert_nil too_long.claim.transmitted_at

    no_key = call_provider(claim_one, client: Ai::AnthropicClient.new(api_key: nil))
    assert_equal :missing_api_key, no_key.error_code
    assert_equal "reserved", no_key.claim.status

    assert_not_requested(:post, ENDPOINT)
    StudyHelper::TurnEnvelope.release_reserved_claims!(turn_id)
    assert_equal 0, ledger.held_microdollars
    assert_envelope_closed(turn_id)
  end

  test "authorization refusals release the claim before any call" do
    stub = stub_ok_reply

    stale_turn = SecureRandom.uuid
    claim_one, = reserve!(turn_id: stale_turn).claims
    stale = call_provider(claim_one, freshness_check: -> { false })
    assert_equal :stale_input, stale.error_code
    assert_equal "released_unsent", stale.claim.status
    StudyHelper::TurnEnvelope.release_reserved_claims!(stale_turn)
    assert_envelope_closed(stale_turn)

    switched_off_turn = SecureRandom.uuid
    claim_one, = reserve!(turn_id: switched_off_turn).claims
    assert_equal :switches_disabled, call_provider(claim_one, switches_check: -> { false }).error_code
    StudyHelper::TurnEnvelope.release_reserved_claims!(switched_off_turn)
    assert_envelope_closed(switched_off_turn)

    # Dispatch paused after call 1 (for example by a cost overrun).
    paused_turn = SecureRandom.uuid
    claim_one, claim_two = reserve!(turn_id: paused_turn).claims
    assert call_provider(claim_one).settled?
    @budget.update!(dispatch_paused: true)
    paused = call_provider(claim_two)
    assert_equal :dispatch_paused, paused.error_code
    assert_equal "released_unsent", paused.claim.status
    assert_envelope_closed(paused_turn)

    assert_requested(stub, times: 1)
    assert_equal 0, ledger.held_microdollars
  end

  test "reservation refusals leave no claims" do
    used = 1_000_000 - (2 * @w) + 1
    AiSpendLedger.create!(school: @school, feature_key: "study_helper", billing_month: month, settled_microdollars: used, held_microdollars: 0)
    over_cap = reserve!
    assert_equal :budget_exceeded, over_cap.status
    assert_not_nil over_cap.resets_at
    ledger.update!(settled_microdollars: 0)

    turn_id = SecureRandom.uuid
    assert reserve!(turn_id: turn_id).ok?
    duplicate = reserve!(turn_id: turn_id)
    assert_equal :duplicate_turn_envelope, duplicate.status
    assert_equal 2, StudyHelper::TurnEnvelope.claims_for(turn_id).size
    assert_equal 2 * @w, ledger.held_microdollars
    StudyHelper::TurnEnvelope.release_reserved_claims!(turn_id)

    @budget.update!(dispatch_paused: true)
    assert_equal :dispatch_paused, reserve!.status
    @budget.update!(dispatch_paused: false)

    @approval.update!(status: "revoked", revoked_at: Time.current)
    assert_equal :unapproved, reserve!.status

    assert_equal 0, AiDispatchClaim.where(school_id: @school.id, status: %w[reserved dispatched]).count
    assert_equal 0, ledger.held_microdollars
  end

  test "reserve! and the release path refuse a blank or non-UUID turn id before any ledger call" do
    [ nil, "", "  ", "turn-1", 42, SecureRandom.uuid.delete("-") ].each do |bad_id|
      assert_raises(ArgumentError, "reserve! accepted #{bad_id.inspect}") { reserve!(turn_id: bad_id) }
      assert_raises(ArgumentError, "release accepted #{bad_id.inspect}") do
        StudyHelper::TurnEnvelope.release_reserved_claims!(bad_id)
      end
      assert_raises(ArgumentError, "claims_for accepted #{bad_id.inspect}") do
        StudyHelper::TurnEnvelope.claims_for(bad_id)
      end
    end

    # Nothing reached the ledger: no claims, no ledger row, no audit event.
    assert_equal 0, AiDispatchClaim.where(school_id: @school.id).count
    assert_equal 0, AiSpendLedger.where(school_id: @school.id).count
    assert_equal 0, AiAuditEvent.where(school_id: @school.id).count

    # A reserved envelope is still released through its UUID, in any letter case.
    turn_id = SecureRandom.uuid
    assert reserve!(turn_id: turn_id.upcase).ok?
    assert_equal 2, StudyHelper::TurnEnvelope.claims_for(turn_id).size
    assert_equal [ :released_unsent ] * 2, StudyHelper::TurnEnvelope.release_reserved_claims!(turn_id.upcase).map(&:status)
    assert_equal 0, ledger.held_microdollars
  end

  test "reserve! refuses a missing or unpersisted learner before any ledger call" do
    [ nil, User.new(clerk_id: "clerk_unsaved", email: "unsaved@example.test", role: :student), @learner.id ].each do |bad_learner|
      assert_raises(ArgumentError, "reserve! accepted #{bad_learner.inspect}") { reserve!(learner: bad_learner) }
    end

    assert_equal 0, AiDispatchClaim.where(school_id: @school.id).count
    assert_equal 0, AiSpendLedger.where(school_id: @school.id).count
    assert_equal 0, AiAuditEvent.where(school_id: @school.id).count
  end

  test "claim 2 needs claim 1 of its own envelope settled, not any earlier settled turn of the learner" do
    stub_ok_reply

    # An earlier turn of the same learner settled both calls.
    earlier_turn = SecureRandom.uuid
    earlier_one, earlier_two = reserve!(turn_id: earlier_turn).claims
    assert call_provider(earlier_one).settled?
    assert call_provider(earlier_two).settled?

    # The new turn's first call is ambiguous.
    stub_request(:post, ENDPOINT).to_timeout
    turn_id = SecureRandom.uuid
    claim_one, claim_two = reserve!(turn_id: turn_id).claims
    first = call_provider(claim_one, client: Ai::AnthropicClient.new(api_key: "test-prod-key", timeout_seconds: 1))
    assert_equal "ambiguous_hold", first.claim.status

    corrective = call_provider(claim_two)
    assert_equal :corrective_not_allowed, corrective.status
    assert_equal "reserved", corrective.claim.status
    assert_nil corrective.claim.transmitted_at
    assert_requested(:post, ENDPOINT, times: 3) # two earlier calls and the timed-out first call, no corrective

    StudyHelper::TurnEnvelope.release_reserved_claims!(turn_id)
    assert_envelope_closed(turn_id)
  end

  test "claim 2 is refused while claim 1 is still reserved or dispatched" do
    stub = stub_ok_reply

    # Claim 1 has not been sent.
    reserved_turn = SecureRandom.uuid
    _, claim_two = reserve!(turn_id: reserved_turn).claims
    refused = call_provider(claim_two)
    assert_equal :corrective_not_allowed, refused.status
    assert_equal "reserved", refused.claim.status
    StudyHelper::TurnEnvelope.release_reserved_claims!(reserved_turn)
    assert_envelope_closed(reserved_turn)

    # Claim 1 was authorized and is in flight.
    dispatched_turn = SecureRandom.uuid
    claim_one, claim_two = reserve!(turn_id: dispatched_turn).claims
    assert Ai::SpendLedger.authorize_transport!(claim: claim_one, school: @school).ok?
    assert_equal "dispatched", claim_one.reload.status
    refused = call_provider(claim_two)
    assert_equal :corrective_not_allowed, refused.status
    assert_equal "reserved", refused.claim.status

    assert_not_requested(stub)
    assert_equal 2 * @w, ledger.held_microdollars # the dispatched envelope still holds both allocations
  end

  test "allocation_allowed? refuses a claim of another feature" do
    claim_one, = reserve!.claims
    claim_one.feature_key = "grading"
    assert_not StudyHelper::TurnEnvelope.allocation_allowed?(claim_one)
  end

  test "an exception while closing the claim holds it and re-raises" do
    turn_id = SecureRandom.uuid
    claim_one, = reserve!(turn_id: turn_id).claims
    long_id = "r" * 200
    response = ok_response.with(provider_request_id: long_id)
    client = ScriptedClient.new { response }

    assert_raises(ActiveRecord::ActiveRecordError) { call_provider(claim_one, client: client) }
    assert_equal "ambiguous_hold", claim_one.reload.status
    StudyHelper::TurnEnvelope.release_reserved_claims!(turn_id)
    assert_equal @w, ledger.held_microdollars
    assert_envelope_closed(turn_id)
  end

  test "a month change between the two calls reserves and settles each claim against its own month" do
    stub = stub_ok_reply
    reserved_at = Time.utc(2026, 12, 31, 13, 59, 58) # 23:59:58 on Dec 31 in Guam
    call_one_at = reserved_at + 1
    call_two_at = Time.utc(2026, 12, 31, 14, 0, 20) # 00:00:20 on Jan 1 in Guam

    # Claim 2 moves to the new month when it is authorized there.
    turn_id = SecureRandom.uuid
    claim_one, claim_two = reserve!(turn_id: turn_id, now: reserved_at).claims
    assert_equal %w[2026-12 2026-12], [ claim_one.billing_month, claim_two.billing_month ]
    travel_to(call_one_at) { assert call_provider(claim_one).settled? }
    travel_to(call_two_at) { assert call_provider(claim_two).settled? }
    assert_equal "2026-12", claim_one.reload.billing_month
    assert_equal "2027-01", claim_two.reload.billing_month
    assert_equal [ 0, USAGE_COST ], ledger_amounts("2026-12")
    assert_equal [ 0, USAGE_COST ], ledger_amounts("2027-01")
    assert_envelope_closed(turn_id)

    # An unused claim 2 releases from the month it was reserved in.
    turn_id = SecureRandom.uuid
    claim_one, claim_two = reserve!(turn_id: turn_id, now: reserved_at).claims
    travel_to(call_one_at) { assert call_provider(claim_one).settled? }
    travel_to(call_two_at) { StudyHelper::TurnEnvelope.release_reserved_claims!(turn_id) }
    assert_equal "2026-12", claim_two.reload.billing_month
    assert_equal [ 0, 2 * USAGE_COST ], ledger_amounts("2026-12")
    assert_equal [ 0, USAGE_COST ], ledger_amounts("2027-01")
    assert_envelope_closed(turn_id)

    # A full new month refuses the move and releases claim 2 from the old month.
    turn_id = SecureRandom.uuid
    claim_one, claim_two = reserve!(turn_id: turn_id, now: reserved_at).claims
    AiSpendLedger.find_by!(school_id: @school.id, feature_key: "study_helper", billing_month: "2027-01")
      .update!(settled_microdollars: 1_000_000 - @w + 1)
    travel_to(call_one_at) { assert call_provider(claim_one).settled? }
    refused = travel_to(call_two_at) { call_provider(claim_two) }
    assert_equal :rollover_budget_exceeded, refused.error_code
    assert_equal "released_unsent", refused.claim.status
    assert_equal "2026-12", refused.claim.billing_month
    assert_equal [ 0, 3 * USAGE_COST ], ledger_amounts("2026-12")
    assert_equal 0, ledger_amounts("2027-01").first
    assert_envelope_closed(turn_id)

    assert_requested(stub, times: 4)
  end

  test "a closed availability check refuses transport, releases the claim and makes no provider call" do
    claim_one, claim_two = reserve!.claims
    closed = StudyHelper::Availability::Result.new(reason: StudyHelper::Availability::NOT_READY)

    refused = call_provider(claim_one, availability: closed)

    assert_equal [ :authorization_refused, :permission_revoked ], [ refused.status, refused.error_code ]
    assert_equal "released_unsent", refused.claim.status
    assert_equal :corrective_not_allowed, call_provider(claim_two).status
    assert_not_requested(:post, ENDPOINT)
  end

  test "availability for another learner than the claim's refuses transport" do
    claim_one, = reserve!.claims
    other = User.create!(clerk_id: "clerk_sh_other_#{SecureRandom.hex(4)}", email: "sh-other-#{SecureRandom.hex(4)}@example.test", role: :student)

    refused = call_provider(claim_one, subject_user: other)

    assert_equal [ :authorization_refused, :permission_revoked ], [ refused.status, refused.error_code ]
    assert_not_requested(:post, ENDPOINT)
  end

  test "availability for the same learner at another school than the claim's refuses transport" do
    claim_one, = reserve!.claims
    school_b = School.create!(slug: "sh-envelope-b-#{SecureRandom.hex(3)}", name: "Envelope School B", time_zone: "Pacific/Guam")
    client = ScriptedClient.new { ok_response }

    refused = call_provider(claim_one, subject_school: school_b, client: client)

    assert_equal [ :authorization_refused, :permission_revoked ], [ refused.status, refused.error_code ]
    assert_equal "released_unsent", refused.claim.status
    assert_equal 0, client.sends
    assert_equal [ @w, 0 ], [ ledger.held_microdollars, ledger.settled_microdollars ], "School A is billed nothing"
  end

  test "availability for another cohort than the claim's refuses transport" do
    curriculum = Curriculum.create!(name: "Envelope course", school_id: @school.id)
    cohort, other = [ "Envelope Cohort", "Other Envelope Cohort" ].map do |name|
      Cohort.create!(name: name, curriculum: curriculum, school_id: @school.id, start_date: Date.current, status: :active)
    end
    client = ScriptedClient.new { ok_response }
    claim, = reserve!(cohort: cohort).claims

    refused = call_provider(claim, subject_cohort: other, client: client)

    assert_equal [ :authorization_refused, :permission_revoked ], [ refused.status, refused.error_code ]
    assert_equal "released_unsent", refused.claim.status
    assert_equal 0, client.sends

    # The claim's own cohort dispatches.
    claim, = reserve!(cohort: cohort).claims
    assert call_provider(claim, subject_cohort: cohort, client: client).settled?
    assert_equal 1, client.sends
  end

  test "ProviderCall won't run without an availability subject" do
    claim_one, = reserve!.claims

    [ nil, -> { true } ].each do |availability|
      assert_raises(ArgumentError) do
        StudyHelper::ProviderCall.run(claim: claim_one, school: @school, request: @request, availability: availability,
          client: Ai::AnthropicClient.new(api_key: "test-prod-key"))
      end
    end
    assert_equal "reserved", claim_one.reload.status
    assert_not_requested(:post, ENDPOINT)
  end

  test "ProviderCall refuses claims from other features, so grading's single-call path is untouched" do
    AiFeatureApproval.create!(
      school: @school, feature_key: "grading", status: "active", approval_reference: "APR-GRADING",
      permitted_use: "Envelope verification", policy_version: "2026-12-06",
      effective_on: Date.new(2026, 12, 6), disclosure_summary: "Synthetic disclosure"
    )
    AiFeatureBudget.create!(school: @school, feature_key: "grading", monthly_limit_microdollars: 1_000_000)
    grading = Ai::SpendLedger.reserve_single!(
      school: @school, feature_key: "grading", reserved_microdollars: 26_000, prompt_version: "grading_v1"
    )
    assert grading.ok?
    assert_equal [ 1 ], grading.claims.map(&:allocation_index)

    assert_raises(ArgumentError) { call_provider(grading.claim) }
    assert_equal "reserved", grading.claim.reload.status
    assert_not_requested(:post, ENDPOINT)
  end

  private

  def reserve!(turn_id: SecureRandom.uuid, learner: @learner, cohort: nil, now: Time.current)
    StudyHelper::TurnEnvelope.reserve!(
      turn_id: turn_id, school: @school, learner: learner, cohort: cohort,
      prompt_version: "helper_v1", teaching_guide_version: "helper_guide_v1", now: now
    )
  end

  # Availability itself is covered in StudyHelperAvailabilityTest; here it
  # answers with `availability` for the claim's learner at its school (or
  # `subject_user` at `subject_school` in `subject_cohort`).
  def call_provider(claim, request: @request, client: Ai::AnthropicClient.new(api_key: "test-prod-key"),
                    availability: StudyHelper::Availability::Result.available, subject_user: @learner,
                    subject_school: @school, subject_cohort: nil, **checks)
    context = SchoolContext.new(user_id: subject_user.id, school_id: subject_school.id, school_slug: subject_school.slug,
      membership_id: nil, state: "active", role: "student")
    subject = StudyHelper::Availability::Subject.new(user: subject_user, context: context, cohort: subject_cohort, block: nil)
    StudyHelper::Availability.stub(:check, availability) do
      StudyHelper::ProviderCall.run(claim: claim, school: @school, request: request, client: client, availability: subject, **checks)
    end
  end

  def month
    Ai::SpendLedger.billing_month_for(@school)
  end

  def ledger
    AiSpendLedger.find_by!(school_id: @school.id, feature_key: "study_helper", billing_month: month)
  end

  def ledger_amounts(billing_month)
    row = AiSpendLedger.find_by!(school_id: @school.id, feature_key: "study_helper", billing_month: billing_month)
    [ row.held_microdollars, row.settled_microdollars ]
  end

  # No claim of the envelope stays reserved or dispatched, and no claim that
  # never reached the provider ends settled.
  def assert_envelope_closed(turn_id)
    claims = StudyHelper::TurnEnvelope.claims_for(turn_id)
    assert_equal 2, claims.size
    claims.each do |claim|
      assert_not_includes %w[reserved dispatched], claim.status, "claim #{claim.allocation_index} left #{claim.status}"
      assert_not_equal "settled", claim.status, "unsent claim #{claim.allocation_index} settled" if claim.transmitted_at.nil?
    end
  end

  def stub_ok_reply
    stub_request(:post, ENDPOINT).to_return(
      status: 200,
      headers: { "content-type" => "application/json", "request-id" => "req_ok" },
      body: JSON.generate(
        id: "msg_ok", model: "claude-sonnet-5-5",
        content: [ { type: "text", text: "{\"reply\":\"What did you expect the loop to do?\"}" } ],
        usage: USAGE
      )
    )
  end

  def ok_response
    build_response(status: :ok, http_status: 200, usage: USAGE.merge(cache_write_tokens: 0, cache_read_tokens: 0), content_text: "{}")
  end

  def error_response(http_status:)
    build_response(status: :error, error_code: :provider_error, http_status: http_status)
  end

  def build_response(status:, http_status:, error_code: nil, usage: nil, content_text: nil)
    Ai::AnthropicClient::Response.new(
      status: status, error_code: error_code, http_status: http_status, provider_request_id: "req_scripted",
      model_id: Ai::AnthropicClient::MODEL_ID, content_text: content_text, usage: usage,
      ambiguous: status != :ok && (http_status >= 500 || http_status == 408),
      estimated_input_tokens: nil, serialized_bytesize: nil,
      prompt_version: @request[:prompt_version], teaching_guide_version: @request[:teaching_guide_version]
    )
  end
end
