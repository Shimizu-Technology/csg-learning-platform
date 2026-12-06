require "test_helper"

class Ai::SpendLedgerConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup

  setup do
    @threads = []
    @saved_active_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    @school = School.create!(slug: "ai-race-#{SecureRandom.hex(4)}", name: "AI Concurrency School", time_zone: "Pacific/Guam")
    ENV["ACTIVE_SCHOOL_SLUGS"] = @school.slug

    %w[grading study_helper].each do |feature_key|
      AiFeatureApproval.create!(
        school: @school,
        feature_key: feature_key,
        status: "active",
        approval_reference: "APR-RACE-#{feature_key}",
        permitted_use: "Concurrency verification",
        policy_version: "2026-12-06",
        effective_on: Date.new(2026, 12, 6),
        disclosure_summary: "Synthetic concurrency disclosure"
      )
    end
    # Exact approved caps: $25 grading, $150 study_helper
    AiFeatureBudget.create!(school: @school, feature_key: "grading", monthly_limit_microdollars: 25_000_000)
    AiFeatureBudget.create!(school: @school, feature_key: "study_helper", monthly_limit_microdollars: 150_000_000)
  end

  teardown do
    finish_test_threads(@threads)
    if @school
      ledger_ids = AiSpendLedger.where(school_id: @school.id).select(:id)
      Notification.where(notifiable_type: "AiSpendLedger", notifiable_id: ledger_ids).delete_all
      AiAuditEvent.where(school_id: @school.id).delete_all
      AiDispatchClaim.where(school_id: @school.id).delete_all
      AiSpendLedger.where(school_id: @school.id).delete_all
      AiFeatureBudget.where(school_id: @school.id).delete_all
      AiFeatureApproval.where(school_id: @school.id).delete_all
      SchoolAuditEvent.where(school_id: @school.id).delete_all
      @school.destroy!
    end
    if @saved_active_slugs.nil?
      ENV.delete("ACTIVE_SCHOOL_SLUGS")
    else
      ENV["ACTIVE_SCHOOL_SLUGS"] = @saved_active_slugs
    end
  end

  test "concurrent reservations cannot overspend $25 grading cap or $150 study_helper cap and never transfer across features" do
    now = Time.utc(2026, 12, 10, 12, 0, 0)
    month = Ai::SpendLedger.billing_month_for(@school, at: now)

    # Pre-load grading to $24.90 so only 2 reservations of $0.05 fit under $25.00;
    # Pre-load study_helper to $149.90 so only 2 reservations of $0.05 fit under $150.00.
    AiSpendLedger.create!(school: @school, feature_key: "grading", billing_month: month, settled_microdollars: 24_900_000, held_microdollars: 0)
    AiSpendLedger.create!(school: @school, feature_key: "study_helper", billing_month: month, settled_microdollars: 149_900_000, held_microdollars: 0)

    barrier = Queue.new
    results = Queue.new
    worker_count = 6 # 6 threads per feature? Keep <= pool size: 4 grading + 4 study_helper in two waves or 4 concurrent per wave

    # Wave 1: 4 concurrent grading threads competing for 2 slots ($0.05 each) under $25.00
    4.times do |idx|
      @threads << Thread.new do
        ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
          barrier.pop
          res = Ai::SpendLedger.reserve_single!(
            school: @school,
            feature_key: "grading",
            reserved_microdollars: 50_000,
            prompt_version: "v1",
            dedupe_key: "race-grading-#{idx}",
            now: now
          )
          results << res.status
        end
      end
    end
    4.times { barrier << true }
    grading_statuses = 4.times.map { results.pop }

    assert_equal 2, grading_statuses.count(:reserved)
    assert_equal 2, grading_statuses.count(:budget_exceeded)

    grading_ledger = AiSpendLedger.find_by!(school_id: @school.id, feature_key: "grading", billing_month: month)
    assert_equal 25_000_000, grading_ledger.committed_microdollars

    # Even with grading at 100% ($25.00), study_helper still has its full $0.10 remaining under $150.00 (no bleed!)
    4.times do |idx|
      @threads << Thread.new do
        ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
          barrier.pop
          res = Ai::SpendLedger.reserve_single!(
            school: @school,
            feature_key: "study_helper",
            reserved_microdollars: 50_000,
            prompt_version: "v1",
            dedupe_key: "race-helper-#{idx}",
            now: now
          )
          results << res.status
        end
      end
    end
    4.times { barrier << true }
    helper_statuses = 4.times.map { results.pop }

    assert_equal 2, helper_statuses.count(:reserved)
    assert_equal 2, helper_statuses.count(:budget_exceeded)

    helper_ledger = AiSpendLedger.find_by!(school_id: @school.id, feature_key: "study_helper", billing_month: month)
    assert_equal 150_000_000, helper_ledger.committed_microdollars
    assert_equal 25_000_000, grading_ledger.reload.committed_microdollars
  end
end
