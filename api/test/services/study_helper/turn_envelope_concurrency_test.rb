require "test_helper"

class StudyHelper::TurnEnvelopeConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup

  LIMIT = 1_000_000

  setup do
    @threads = []
    @saved_active_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    @school = School.create!(slug: "sh-race-#{SecureRandom.hex(4)}", name: "Helper Race School", time_zone: "Pacific/Guam")
    ENV["ACTIVE_SCHOOL_SLUGS"] = @school.slug
    @learners = 2.times.map do |idx|
      User.create!(clerk_id: "clerk_sh_race_#{idx}_#{SecureRandom.hex(4)}", email: "sh-race-#{idx}-#{SecureRandom.hex(4)}@example.test", role: :student)
    end
    AiFeatureApproval.create!(
      school: @school, feature_key: "study_helper", status: "active", approval_reference: "APR-SH-RACE",
      permitted_use: "Concurrency verification", policy_version: "2026-12-06",
      effective_on: Date.new(2026, 12, 6), disclosure_summary: "Synthetic concurrency disclosure"
    )
    AiFeatureBudget.create!(school: @school, feature_key: "study_helper", monthly_limit_microdollars: LIMIT)
    @w = StudyHelper::TurnEnvelope.allocation_microdollars
    @now = Time.utc(2026, 12, 10, 12, 0, 0)
    @month = Ai::SpendLedger.billing_month_for(@school, at: @now)
  end

  teardown do
    finish_test_threads(@threads)
    if @school
      AiAuditEvent.where(school_id: @school.id).delete_all
      AiDispatchClaim.where(school_id: @school.id).delete_all
      ledger_ids = AiSpendLedger.where(school_id: @school.id).select(:id)
      Notification.where(notifiable_type: "AiSpendLedger", notifiable_id: ledger_ids).delete_all
      AiSpendLedger.where(school_id: @school.id).delete_all
      AiFeatureBudget.where(school_id: @school.id).delete_all
      AiFeatureApproval.where(school_id: @school.id).delete_all
      SchoolAuditEvent.where(school_id: @school.id).delete_all
      @school.destroy!
    end
    delete_test_users(@learners)
    if @saved_active_slugs.nil?
      ENV.delete("ACTIVE_SCHOOL_SLUGS")
    else
      ENV["ACTIVE_SCHOOL_SLUGS"] = @saved_active_slugs
    end
  end

  test "two learners competing for the last envelope: exactly one reserves and the cap holds" do
    # Room for one envelope (two allocations) and not quite two.
    AiSpendLedger.create!(
      school: @school, feature_key: "study_helper", billing_month: @month,
      settled_microdollars: LIMIT - (4 * @w) + 1, held_microdollars: 0
    )

    statuses = race(@learners) do |learner|
      reserve!(learner: learner, turn_id: SecureRandom.uuid).status
    end

    assert_equal [ :budget_exceeded, :reserved ], statuses.sort
    assert_equal 2, AiDispatchClaim.where(school_id: @school.id, status: "reserved").count
    assert_equal 2 * @w, ledger.held_microdollars
    assert_operator ledger.committed_microdollars, :<=, LIMIT
  end

  test "a duplicate request racing on one turn id creates one envelope" do
    turn_id = SecureRandom.uuid
    statuses = race([ @learners.first.id ] * 2) do |learner_id|
      reserve!(learner: User.find(learner_id), turn_id: turn_id).status
    end

    assert_equal [ :duplicate_turn_envelope, :reserved ], statuses.sort
    assert_equal [ 1, 2 ], StudyHelper::TurnEnvelope.claims_for(turn_id).map(&:allocation_index)
    assert_equal 2 * @w, ledger.held_microdollars
  end

  test "one claim authorized from two processes is used once" do
    claim = reserve!(learner: @learners.first, turn_id: SecureRandom.uuid).claims.first
    statuses = race([ claim.claim_token ] * 2) do |claim_token|
      Ai::SpendLedger.authorize_transport!(claim: AiDispatchClaim.find_by!(claim_token: claim_token), school: @school, now: @now).status
    end

    assert_equal [ :claim_not_reserved, :dispatched ], statuses.sort
    assert_equal "dispatched", claim.reload.status
    assert_equal 2 * @w, ledger.held_microdollars
  end

  private

  def race(inputs)
    barrier = Queue.new
    ready = Queue.new
    results = Queue.new
    inputs.each do |input|
      @threads << Thread.new do
        ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
          ready << true
          barrier.pop
          results << yield(input)
        rescue StandardError => error
          results << error
        end
      end
    end
    # Release the workers only once all of them hold a connection.
    inputs.size.times { ready.pop(timeout: 10) }
    inputs.size.times { barrier << true }
    inputs.size.times.map { results.pop }
  end

  def reserve!(learner:, turn_id:)
    StudyHelper::TurnEnvelope.reserve!(
      turn_id: turn_id, school: @school, learner: learner, cohort: nil,
      prompt_version: "helper_v1", teaching_guide_version: "helper_guide_v1", now: @now
    )
  end

  def ledger
    AiSpendLedger.find_by!(school_id: @school.id, feature_key: "study_helper", billing_month: @month)
  end
end
