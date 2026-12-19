require "test_helper"
require "minitest/mock"

# Owner-only usage endpoint (GET /api/v1/study_helper/review/usage) and
# non-owner money-gap closure on /api/v1/ai_foundation/* for study_helper
# (p3.03, #723).
class StudyHelperOwnerUsageTest < ActionDispatch::IntegrationTest
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID].freeze
  NOW = Time.utc(2026, 12, 20, 12, 0, 0)

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @school_a = School.create!(slug: "sh-usage-a-#{SecureRandom.hex(3)}", name: "Chicago Academy", time_zone: "America/Chicago")
    @school_b = School.create!(slug: "sh-usage-b-#{SecureRandom.hex(3)}", name: "Tokyo Coding Lab", time_zone: "Asia/Tokyo")
    @school_idle = School.create!(slug: "sh-usage-idle-#{SecureRandom.hex(3)}", name: "Idle School", time_zone: "UTC")
    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@school_a.slug},#{@school_b.slug},#{@school_idle.slug}"

    @owner = member!(:admin, @school_b)
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s

    @admin_a = member!(:admin, @school_a)
    @instructor_a = member!(:instructor, @school_a)
    @learner_a = member!(:student, @school_a)
    @observer_a = User.create!(clerk_id: "shuse_obs_#{SecureRandom.hex(3)}", email: "obs-#{SecureRandom.hex(3)}@example.test", role: :student)
    @school_a.school_memberships.create!(user: @observer_a, role: :observer, state: :active)
    ObserverAcknowledgement.create!(school: @school_a, user: @observer_a, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)

    @cohort_a, @block_a = course!(@school_a)
    @cohort_b, @block_b = course!(@school_b)
    @learner_b = member!(:student, @school_b)
    CohortInstructorAssignment.create!(user: @instructor_a, cohort: @cohort_a, school_id: @school_a.id)
    Enrollment.create!(user: @learner_a, cohort: @cohort_a, school_id: @school_a.id, curriculum_id: @cohort_a.curriculum_id)
    Enrollment.create!(user: @learner_b, cohort: @cohort_b, school_id: @school_b.id, curriculum_id: @cohort_b.curriculum_id)

    travel_to NOW
  end

  teardown do
    travel_back
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "owner usage endpoint is owner-only (404 for non-owners, 403 for observers), no-store, and writes nothing" do
    AiFeatureBudget.create!(
      school: @school_a, feature_key: "study_helper",
      monthly_limit_microdollars: 25_000_000, warning_threshold_bps: 8000, updated_by_user: @owner
    )

    [
      [ @admin_a, @school_a, 404 ],
      [ @instructor_a, @school_a, 404 ],
      [ @learner_a, @school_a, 404 ],
      [ @observer_a, @school_a, 403 ]
    ].each do |user, school, expected_status|
      as_user(user, school: school) do
        get "/api/v1/study_helper/review/usage", headers: @headers
        assert_equal expected_status, response.status, "#{user.email} expected #{expected_status}"
        refute_includes response.body, "Chicago Academy"
      end
    end

    assert_no_difference [ "AiAuditEvent.count", "AiSpendLedger.count", "AiFeatureBudget.count" ] do
      as_user(@owner, school: @school_b) do
        get "/api/v1/study_helper/review/usage", headers: @headers
        assert_response :success
        assert_equal "private, no-store", response.headers["Cache-Control"]
      end
    end

    ENV["PLATFORM_OWNER_USER_ID"] = ""
    as_user(@owner, school: @school_b) do
      get "/api/v1/study_helper/review/usage", headers: @headers
      assert_response :not_found
    end
  end

  test "returns held plus settled spend, paused state, no-budget, no-messages, multiple schools, and excludes idle schools and learner text" do
    # School A: budget set, settled + held spend, dispatch paused, student & assistant messages + test cohort message.
    AiFeatureBudget.create!(
      school: @school_a, feature_key: "study_helper",
      monthly_limit_microdollars: 25_000_000, warning_threshold_bps: 8000,
      dispatch_paused: true, dispatch_paused_at: NOW - 1.hour, dispatch_pause_reason: "manual_pause",
      updated_by_user: @owner
    )
    AiSpendLedger.create!(
      school: @school_a, feature_key: "study_helper",
      billing_month: Ai::SpendLedger.billing_month_for(@school_a, at: NOW),
      settled_microdollars: 18_500_000, held_microdollars: 2_500_000
    )
    # Prior month spend should not be counted in current month.
    AiSpendLedger.create!(
      school: @school_a, feature_key: "study_helper",
      billing_month: "2026-11",
      settled_microdollars: 9_000_000, held_microdollars: 0
    )

    test_cohort_a, test_block_a = course!(@school_a)
    StudyHelperTestCohort.create!(school: @school_a, cohort: test_cohort_a, daily_limit_override: 5)
    thread_a = create_thread!(@school_a, @cohort_a, @block_a, @learner_a, at: NOW - 2.hours)
    create_message!(thread_a, role: "student", body: "Secret learner question otter-42", at: NOW - 2.hours)
    create_message!(thread_a, role: "assistant", body: "Helper reply should not be counted", at: NOW - 2.hours + 5.seconds)
    test_thread_a = create_thread!(@school_a, test_cohort_a, test_block_a, @learner_a, at: NOW - 1.hour)
    create_message!(test_thread_a, role: "student", body: "Test cohort message", at: NOW - 1.hour)

    # School B: NO budget set, has spend this month, NO messages.
    AiSpendLedger.create!(
      school: @school_b, feature_key: "study_helper",
      billing_month: Ai::SpendLedger.billing_month_for(@school_b, at: NOW),
      settled_microdollars: 4_500, held_microdollars: 1_000
    )

    # School C: NO budget, NO spend, has a learner message in window.
    school_c = School.create!(slug: "sh-usage-c-#{SecureRandom.hex(3)}", name: "UTC Study School", time_zone: "UTC")
    cohort_c, block_c = course!(school_c)
    learner_c = member!(:student, school_c)
    thread_c = create_thread!(school_c, cohort_c, block_c, learner_c, at: NOW - 1.day)
    create_message!(thread_c, role: "student", body: "One message without budget", at: NOW - 1.day)

    # School D: budget set, 0 spend, 0 messages -> included.
    school_d = School.create!(slug: "sh-usage-d-#{SecureRandom.hex(3)}", name: "Quiet Budget School", time_zone: "UTC")
    AiFeatureBudget.create!(
      school: school_d, feature_key: "study_helper",
      monthly_limit_microdollars: 10_000_000, warning_threshold_bps: 8000, updated_by_user: @owner
    )

    # Idle school: only grading budget/spend and an old (15 days ago) study_helper message -> excluded.
    AiFeatureBudget.create!(
      school: @school_idle, feature_key: "grading",
      monthly_limit_microdollars: 15_000_000, warning_threshold_bps: 8000, updated_by_user: @owner
    )
    AiSpendLedger.create!(
      school: @school_idle, feature_key: "grading",
      billing_month: "2026-12", settled_microdollars: 500_000, held_microdollars: 0
    )
    idle_cohort, idle_block = course!(@school_idle)
    idle_learner = member!(:student, @school_idle)
    old_thread = create_thread!(@school_idle, idle_cohort, idle_block, idle_learner, at: NOW - 15.days)
    create_message!(old_thread, role: "student", body: "Too old to include", at: NOW - 15.days)

    as_user(@owner, school: @school_b) do
      get "/api/v1/study_helper/review/usage", headers: @headers
      assert_response :success
    end

    # No learner identity or message text leaks.
    refute_includes response.body, @learner_a.email
    refute_includes response.body, "otter-42"

    schools = response.parsed_body.fetch("schools")
    assert_equal [ @school_a.id, @school_b.id, school_c.id, school_d.id ], schools.map { |entry| entry.dig("school", "id") }
    refute_includes schools.map { |entry| entry.dig("school", "id") }, @school_idle.id

    entry_a = schools[0]
    assert_equal "Chicago Academy", entry_a.dig("school", "name")
    assert_equal "2026-12", entry_a["billing_month"]
    assert_equal "America/Chicago", entry_a["time_zone"]
    assert_equal "2027-01-01", entry_a["reset_date"]
    assert_equal 25_000_000, entry_a["monthly_limit_microdollars"]
    assert_equal 8000, entry_a["warning_threshold_bps"]
    assert_equal 18_500_000, entry_a["settled_microdollars"]
    assert_equal 2_500_000, entry_a["held_microdollars"]
    assert_equal 21_000_000, entry_a["committed_microdollars"]
    assert_equal 4_000_000, entry_a["remaining_microdollars"]
    assert_equal true, entry_a["dispatch_paused"]
    assert_equal 14, entry_a["messages_per_day"].size
    assert_equal "2026-12-07", entry_a["messages_per_day"].first["date"]
    assert_equal "2026-12-20", entry_a["messages_per_day"].last["date"]
    # 2 learner messages (regular + test cohort); assistant reply excluded.
    assert_equal 2, entry_a["messages_per_day"].last["count"]
    assert_equal 0, entry_a["messages_per_day"].first["count"]

    entry_b = schools[1]
    assert_nil entry_b["monthly_limit_microdollars"]
    assert_nil entry_b["remaining_microdollars"]
    assert_nil entry_b["warning_threshold_bps"]
    assert_equal 4_500, entry_b["settled_microdollars"]
    assert_equal 1_000, entry_b["held_microdollars"]
    assert_equal 5_500, entry_b["committed_microdollars"]
    assert_equal false, entry_b["dispatch_paused"]
    assert_equal 14, entry_b["messages_per_day"].size
    assert entry_b["messages_per_day"].all? { |day| day["count"] == 0 }

    entry_c = schools[2]
    assert_nil entry_c["monthly_limit_microdollars"]
    assert_equal 0, entry_c["committed_microdollars"]
    assert_equal 1, entry_c["messages_per_day"].sum { |day| day["count"] }

    entry_d = schools[3]
    assert_equal 10_000_000, entry_d["monthly_limit_microdollars"]
    assert_equal 10_000_000, entry_d["remaining_microdollars"]
    assert_equal 0, entry_d["committed_microdollars"]
    assert_equal 0, entry_d["messages_per_day"].sum { |day| day["count"] }
  end

  test "respects school-local month and day boundaries across non-Guam time zones and DST transitions" do
    # 1. Month rollover boundary: Dec 31 20:00 UTC is 2026-12-31 14:00 in America/Chicago
    #    and 2027-01-01 05:00 in Asia/Tokyo.
    travel_to Time.utc(2026, 12, 31, 20, 0, 0) do
      AiFeatureBudget.create!(
        school: @school_a, feature_key: "study_helper",
        monthly_limit_microdollars: 20_000_000, warning_threshold_bps: 8000, updated_by_user: @owner
      )
      AiFeatureBudget.create!(
        school: @school_b, feature_key: "study_helper",
        monthly_limit_microdollars: 20_000_000, warning_threshold_bps: 8000, updated_by_user: @owner
      )
      AiSpendLedger.create!(
        school: @school_a, feature_key: "study_helper", billing_month: "2026-12",
        settled_microdollars: 3_000_000, held_microdollars: 0
      )
      AiSpendLedger.create!(
        school: @school_b, feature_key: "study_helper", billing_month: "2027-01",
        settled_microdollars: 1_200_000, held_microdollars: 0
      )

      # Just before and after Chicago midnight for Dec 18 (day 1 of 14-day window: Dec 18..Dec 31).
      # Dec 18 00:00 CST = Dec 18 06:00 UTC.
      thread_a = create_thread!(@school_a, @cohort_a, @block_a, @learner_a, at: Time.utc(2026, 12, 18, 6, 5, 0))
      create_message!(thread_a, role: "student", body: "Before window", at: Time.utc(2026, 12, 18, 5, 59, 0)) # Dec 17 23:59 CST -> outside
      create_message!(thread_a, role: "student", body: "In window", at: Time.utc(2026, 12, 18, 6, 1, 0))      # Dec 18 00:01 CST -> day 1

      as_user(@owner, school: @school_b) do
        get "/api/v1/study_helper/review/usage", headers: @headers
        assert_response :success
      end

      by_id = response.parsed_body.fetch("schools").index_by { |row| row.dig("school", "id") }
      assert_equal "2026-12", by_id[@school_a.id]["billing_month"]
      assert_equal "2027-01-01", by_id[@school_a.id]["reset_date"]
      assert_equal 3_000_000, by_id[@school_a.id]["committed_microdollars"]
      assert_equal "2026-12-18", by_id[@school_a.id]["messages_per_day"].first["date"]
      assert_equal 1, by_id[@school_a.id]["messages_per_day"].first["count"]
      assert_equal "2026-12-31", by_id[@school_a.id]["messages_per_day"].last["date"]

      assert_equal "2027-01", by_id[@school_b.id]["billing_month"]
      assert_equal "2027-02-01", by_id[@school_b.id]["reset_date"]
      assert_equal 1_200_000, by_id[@school_b.id]["committed_microdollars"]
      assert_equal "2026-12-19", by_id[@school_b.id]["messages_per_day"].first["date"]
      assert_equal "2027-01-01", by_id[@school_b.id]["messages_per_day"].last["date"]
    end

    # 2. Daylight-saving fall-back in America/Chicago (2026-11-01, clocks fall back at 02:00 CDT -> 01:00 CST).
    #    Window ends 2026-11-03 (14 days: Oct 21 .. Nov 3).
    #    2026-11-01 starts at 05:00 UTC (CDT, UTC-5) and ends at 2026-11-02 06:00 UTC (CST, UTC-6) — a 25-hour local day!
    travel_to Time.utc(2026, 11, 3, 18, 0, 0) do
      thread_dst = create_thread!(@school_a, @cohort_a, @block_a, @learner_a, at: Time.utc(2026, 11, 2, 5, 30, 0))
      # Oct 31 23:30 CDT = Nov 1 04:30 UTC -> 2026-10-31
      create_message!(thread_dst, role: "student", body: "Oct 31 late", at: Time.utc(2026, 11, 1, 4, 30, 0))
      # Nov 1 00:30 CDT = Nov 1 05:30 UTC -> 2026-11-01
      create_message!(thread_dst, role: "student", body: "Nov 1 early", at: Time.utc(2026, 11, 1, 5, 30, 0))
      # Nov 1 23:30 CST = Nov 2 05:30 UTC -> still 2026-11-01 (after fall-back!)
      create_message!(thread_dst, role: "student", body: "Nov 1 late CST", at: Time.utc(2026, 11, 2, 5, 30, 0))
      # Nov 2 00:30 CST = Nov 2 06:30 UTC -> 2026-11-02
      create_message!(thread_dst, role: "student", body: "Nov 2 early CST", at: Time.utc(2026, 11, 2, 6, 30, 0))

      as_user(@owner, school: @school_b) do
        get "/api/v1/study_helper/review/usage", headers: @headers
        assert_response :success
      end

      entry = response.parsed_body.fetch("schools").find { |row| row.dig("school", "id") == @school_a.id }
      days = entry.fetch("messages_per_day").to_h { |day| [ day["date"], day["count"] ] }
      assert_equal 14, days.size
      assert_equal "2026-10-21", entry["messages_per_day"].first["date"]
      assert_equal "2026-11-03", entry["messages_per_day"].last["date"]
      assert_equal 1, days["2026-10-31"]
      assert_equal 2, days["2026-11-01"]
      assert_equal 1, days["2026-11-02"]
    end
  end

  test "aggregates in a fixed number of SQL queries regardless of school count" do
    AiFeatureBudget.create!(
      school: @school_a, feature_key: "study_helper",
      monthly_limit_microdollars: 25_000_000, warning_threshold_bps: 8000, updated_by_user: @owner
    )
    one_school_queries = count_sql_queries { StudyHelper::OwnerUsage.schools(now: NOW) }

    4.times do |i|
      school = School.create!(slug: "sh-usage-q-#{i}-#{SecureRandom.hex(2)}", name: "Query School #{i}", time_zone: "UTC")
      AiFeatureBudget.create!(
        school: school, feature_key: "study_helper",
        monthly_limit_microdollars: 15_000_000, warning_threshold_bps: 8000, updated_by_user: @owner
      )
      AiSpendLedger.create!(
        school: school, feature_key: "study_helper", billing_month: "2026-12",
        settled_microdollars: 100_000 * (i + 1), held_microdollars: 50_000
      )
      cohort, block = course!(school)
      learner = member!(:student, school)
      thread = create_thread!(school, cohort, block, learner, at: NOW - i.days)
      create_message!(thread, role: "student", body: "Message #{i}", at: NOW - i.days)
    end

    many_schools_queries = count_sql_queries { StudyHelper::OwnerUsage.schools(now: NOW) }
    assert_equal one_school_queries, many_schools_queries, "Query count must not grow with school count"
    assert_operator many_schools_queries, :<=, 4, "Expected at most 4 SQL queries, got #{many_schools_queries}"
  end

  test "budget_reached matches StudyHelper::Limits just under, at the stopping point, zero limit, no budget, and pricing unavailable" do
    envelope = 2 * StudyHelper::TurnEnvelope.allocation_microdollars
    limit = envelope + 1_000_000
    billing_month = Ai::SpendLedger.billing_month_for(@school_a, at: NOW)

    budget = AiFeatureBudget.create!(
      school: @school_a, feature_key: "study_helper",
      monthly_limit_microdollars: limit, warning_threshold_bps: 8000, updated_by_user: @owner
    )
    ledger = AiSpendLedger.create!(
      school: @school_a, feature_key: "study_helper", billing_month: billing_month,
      settled_microdollars: limit - envelope, held_microdollars: 0
    )

    # School B: zero limit, zero spend -> budget_reached is true.
    AiFeatureBudget.create!(
      school: @school_b, feature_key: "study_helper",
      monthly_limit_microdollars: 0, warning_threshold_bps: 8000, updated_by_user: @owner
    )

    # Idle school: no budget, has spend -> budget_reached is false.
    AiSpendLedger.create!(
      school: @school_idle, feature_key: "study_helper",
      billing_month: Ai::SpendLedger.billing_month_for(@school_idle, at: NOW),
      settled_microdollars: 50_000, held_microdollars: 0
    )

    # Just under: committed + envelope == limit -> room for one more turn -> false.
    assert_equal false, StudyHelper::Limits.budget_reached?(school: @school_a, now: NOW)
    assert_equal true, StudyHelper::Limits.budget_reached?(school: @school_b, now: NOW)
    assert_equal false, StudyHelper::Limits.budget_reached?(school: @school_idle, now: NOW)

    as_user(@owner, school: @school_b) do
      get "/api/v1/study_helper/review/usage", headers: @headers
      assert_response :success
    end
    by_id = response.parsed_body.fetch("schools").index_by { |row| row.dig("school", "id") }
    assert_equal false, by_id[@school_a.id]["budget_reached"]
    assert_equal true, by_id[@school_b.id]["budget_reached"]
    assert_equal false, by_id[@school_idle.id]["budget_reached"]

    # At the stopping point: 1 microdollar more leaves no room for a whole turn -> true.
    ledger.update!(held_microdollars: 1)
    assert_equal true, StudyHelper::Limits.budget_reached?(school: @school_a, now: NOW)

    as_user(@owner, school: @school_b) do
      get "/api/v1/study_helper/review/usage", headers: @headers
      assert_response :success
    end
    by_id = response.parsed_body.fetch("schools").index_by { |row| row.dig("school", "id") }
    assert_equal true, by_id[@school_a.id]["budget_reached"]

    # Pricing unavailable: same fail-false handling as StudyHelper::Limits.budget_reached?.
    StudyHelper::TurnEnvelope.stub(:allocation_microdollars, -> { raise Ai::PricingUnavailableError, "missing" }) do
      assert_equal false, StudyHelper::Limits.budget_reached?(school: @school_a, now: NOW)
      assert_equal false, StudyHelper::Limits.budget_reached_for?(budget: budget, ledger: ledger)
      entries = StudyHelper::OwnerUsage.schools(now: NOW).index_by { |row| row.dig(:school, :id) }
      assert_equal false, entries[@school_a.id][:budget_reached]
      assert_equal false, entries[@school_b.id][:budget_reached]
    end
  end

  test "closes study_helper money gap on ai_foundation endpoints while leaving grading unchanged and owner unrestricted" do
    billing_month = Ai::SpendLedger.billing_month_for(@school_a, at: NOW)

    %w[grading study_helper].each do |feature|
      AiFeatureBudget.create!(
        school: @school_a, feature_key: feature,
        monthly_limit_microdollars: feature == "grading" ? 30_000_000 : 12_000_000,
        warning_threshold_bps: 8000, updated_by_user: @owner
      )
      AiSpendLedger.create!(
        school: @school_a, feature_key: feature, billing_month: billing_month,
        settled_microdollars: feature == "grading" ? 2_000_000 : 1_500_000,
        held_microdollars: 250_000
      )
    end

    study_events = {
      budget_updated: AiAuditEvent.create!(
        school: @school_a, feature_key: "study_helper", event_type: "budget_updated", actor_user: @owner,
        payload_meta: {
          "budget_id" => 10, "created" => true,
          "before_monthly_limit_microdollars" => nil, "after_monthly_limit_microdollars" => 12_000_000,
          "before_warning_threshold_bps" => nil, "after_warning_threshold_bps" => 8000,
          "before_dispatch_paused" => nil, "after_dispatch_paused" => false
        },
        expires_at: 12.months.from_now
      ),
      budget_warning: AiAuditEvent.create!(
        school: @school_a, feature_key: "study_helper", event_type: "budget_warning_emitted", actor_user: nil,
        payload_meta: {
          "billing_month" => billing_month,
          "settled_microdollars" => 9_000_000, "held_microdollars" => 600_000,
          "monthly_limit_microdollars" => 12_000_000, "warning_threshold_bps" => 8000
        },
        expires_at: 12.months.from_now
      ),
      reconciliation: AiAuditEvent.create!(
        school: @school_a, feature_key: "study_helper", event_type: "reconciliation_applied", actor_user: @owner,
        payload_meta: {
          "claim_id" => 77, "billing_month" => billing_month,
          "reserved_microdollars" => 50_000, "actual_microdollars" => 12_000,
          "ledger_held_before" => 50_000, "ledger_held_after" => 0,
          "ledger_settled_before" => 100_000, "ledger_settled_after" => 112_000
        },
        expires_at: 12.months.from_now
      ),
      stale_claim: AiAuditEvent.create!(
        school: @school_a, feature_key: "study_helper", event_type: "stale_claim_swept", actor_user: nil,
        payload_meta: {
          "claim_id" => 78, "billing_month" => billing_month,
          "previous_status" => "reserved", "outcome" => "released_unsent",
          "reason" => "expired", "reserved_microdollars" => 50_000
        },
        expires_at: 12.months.from_now
      ),
      unbilled: AiAuditEvent.create!(
        school: @school_a, feature_key: "study_helper", event_type: "unbilled_dispatch_released", actor_user: @owner,
        payload_meta: {
          "claim_id" => 79, "billing_month" => billing_month,
          "reason" => "http_429", "reserved_microdollars" => 50_000
        },
        expires_at: 12.months.from_now
      ),
      overrun: AiAuditEvent.create!(
        school: @school_a, feature_key: "study_helper", event_type: "cost_overrun", actor_user: @owner,
        payload_meta: {
          "billing_month" => billing_month, "claim_id" => 80,
          "reserved_microdollars" => 50_000, "actual_microdollars" => 75_000
        },
        expires_at: 12.months.from_now
      )
    }

    grading_budget_event = AiAuditEvent.create!(
      school: @school_a, feature_key: "grading", event_type: "budget_updated", actor_user: @owner,
      payload_meta: {
        "budget_id" => 11, "created" => true,
        "before_monthly_limit_microdollars" => nil, "after_monthly_limit_microdollars" => 30_000_000,
        "before_warning_threshold_bps" => nil, "after_warning_threshold_bps" => 8000,
        "before_dispatch_paused" => nil, "after_dispatch_paused" => false
      },
      expires_at: 12.months.from_now
    )

    # 1. School admin: grading untouched, study_helper money completely hidden.
    as_user(@admin_a, school: @school_a) do
      get "/api/v1/ai_foundation/budgets", headers: @headers
      assert_response :success
      assert_equal [ "grading" ], response.parsed_body.fetch("budgets").map { |row| row["feature_key"] }
      assert_equal 30_000_000, response.parsed_body.dig("budgets", 0, "monthly_limit_microdollars")

      get "/api/v1/ai_foundation/usage_summary", headers: @headers
      assert_response :success
      assert_equal [ "grading" ], response.parsed_body.fetch("features").map { |row| row["feature_key"] }
      assert_equal 30_000_000, response.parsed_body.dig("features", 0, "monthly_limit_microdollars")
      assert_equal 2_000_000, response.parsed_body.dig("features", 0, "settled_microdollars")

      get "/api/v1/ai_foundation/usage_summary", headers: @headers, params: { feature_key: "grading" }
      assert_response :success
      assert_equal [ "grading" ], response.parsed_body.fetch("features").map { |row| row["feature_key"] }

      get "/api/v1/ai_foundation/usage_summary", headers: @headers, params: { feature_key: "study_helper" }
      assert_response :forbidden
      assert_equal "platform_owner_required", response.parsed_body["code"]

      get "/api/v1/ai_foundation/audit_events", headers: @headers
      assert_response :success
      events_by_id = response.parsed_body.fetch("audit_events").index_by { |e| e["id"] }

      # Grading audit event retains all money and threshold keys.
      grading_meta = events_by_id.fetch(grading_budget_event.id).fetch("payload_meta")
      assert_equal 30_000_000, grading_meta["after_monthly_limit_microdollars"]
      assert_equal 8000, grading_meta["after_warning_threshold_bps"]

      # Study helper audit events remain present with non-money keys only.
      assert_equal(
        { "budget_id" => 10, "created" => true, "before_dispatch_paused" => nil, "after_dispatch_paused" => false },
        events_by_id.fetch(study_events[:budget_updated].id).fetch("payload_meta")
      )
      assert_equal(
        { "billing_month" => billing_month },
        events_by_id.fetch(study_events[:budget_warning].id).fetch("payload_meta")
      )
      assert_equal(
        { "claim_id" => 77, "billing_month" => billing_month },
        events_by_id.fetch(study_events[:reconciliation].id).fetch("payload_meta")
      )
      assert_equal(
        { "claim_id" => 78, "billing_month" => billing_month, "previous_status" => "reserved", "outcome" => "released_unsent", "reason" => "expired" },
        events_by_id.fetch(study_events[:stale_claim].id).fetch("payload_meta")
      )
      assert_equal(
        { "claim_id" => 79, "billing_month" => billing_month, "reason" => "http_429" },
        events_by_id.fetch(study_events[:unbilled].id).fetch("payload_meta")
      )
      assert_equal(
        { "billing_month" => billing_month, "claim_id" => 80 },
        events_by_id.fetch(study_events[:overrun].id).fetch("payload_meta")
      )
    end

    # 2. Instructor, learner, and observer remain forbidden on all three foundation endpoints.
    [ @instructor_a, @learner_a, @observer_a ].each do |user|
      as_user(user, school: @school_a) do
        get "/api/v1/ai_foundation/budgets", headers: @headers
        assert_response :forbidden
        get "/api/v1/ai_foundation/usage_summary", headers: @headers
        assert_response :forbidden
        get "/api/v1/ai_foundation/usage_summary", headers: @headers, params: { feature_key: "study_helper" }
        assert_response :forbidden
        get "/api/v1/ai_foundation/audit_events", headers: @headers
        assert_response :forbidden
      end
    end

    # 3. Platform owner still sees everything on all three foundation endpoints.
    @school_a.school_memberships.create!(user: @owner, role: :admin, state: :active)
    as_user(@owner, school: @school_a) do
      get "/api/v1/ai_foundation/budgets", headers: @headers
      assert_response :success
      assert_equal %w[grading study_helper], response.parsed_body.fetch("budgets").map { |row| row["feature_key"] }

      get "/api/v1/ai_foundation/usage_summary", headers: @headers
      assert_response :success
      assert_equal %w[grading study_helper], response.parsed_body.fetch("features").map { |row| row["feature_key"] }

      get "/api/v1/ai_foundation/usage_summary", headers: @headers, params: { feature_key: "study_helper" }
      assert_response :success
      assert_equal 12_000_000, response.parsed_body.dig("features", 0, "monthly_limit_microdollars")
      assert_equal 1_500_000, response.parsed_body.dig("features", 0, "settled_microdollars")

      get "/api/v1/ai_foundation/audit_events", headers: @headers, params: { feature_key: "study_helper" }
      assert_response :success
      events_by_id = response.parsed_body.fetch("audit_events").index_by { |e| e["id"] }
      assert_equal 12_000_000, events_by_id.fetch(study_events[:budget_updated].id).dig("payload_meta", "after_monthly_limit_microdollars")
      assert_equal 8000, events_by_id.fetch(study_events[:budget_updated].id).dig("payload_meta", "after_warning_threshold_bps")
      assert_equal 112_000, events_by_id.fetch(study_events[:reconciliation].id).dig("payload_meta", "ledger_settled_after")
    end
  end

  private

  def member!(role, school)
    user = User.create!(
      clerk_id: "shuse_#{role}_#{SecureRandom.hex(3)}",
      email: "#{role}-#{SecureRandom.hex(3)}@example.test",
      role: role,
      first_name: role.to_s.capitalize,
      last_name: "Tester"
    )
    school.school_memberships.create!(user: user, role: role, state: :active)
    user
  end

  def course!(school)
    curriculum = Curriculum.create!(name: "Course #{SecureRandom.hex(2)}", school_id: school.id)
    mod = CurriculumModule.create!(curriculum: curriculum, name: "Module 1", position: 1, school_id: school.id)
    lesson = Lesson.create!(curriculum_module: mod, title: "Lesson 1", position: 1, release_day: 0, school_id: school.id)
    block = ContentBlock.create!(
      lesson: lesson, block_type: :exercise, position: 1, title: "Exercise 1",
      body: "<p>Solve it</p>", solution: "puts 1", school_id: school.id, curriculum_id: curriculum.id
    )
    cohort = Cohort.create!(name: "Cohort #{SecureRandom.hex(2)}", curriculum: curriculum, school_id: school.id, start_date: Date.new(2026, 12, 1), status: :active)
    [ cohort, block ]
  end

  def create_thread!(school, cohort, block, learner, at:)
    StudyHelperThread.create!(
      school: school, cohort: cohort, user: learner,
      curriculum_id: cohort.curriculum_id, content_block: block,
      learner_visible: true, message_count: 1, last_message_at: at,
      metadata_expires_at: at + StudyHelperThread::METADATA_RETENTION,
      created_at: at, updated_at: at
    )
  end

  def create_message!(thread, role:, body:, at:)
    StudyHelperMessage.create!(
      school_id: thread.school_id, thread: thread,
      role: role, visibility: "student", kind: role == "student" ? "student" : "reply",
      body: body,
      model_id: "test-model", prompt_version: "p1", teaching_guide_version: "tg1",
      reply_check_version: "rc1", helper_logic_version: "hl1",
      content_expires_at: at + StudyHelperMessage::CONTENT_RETENTION,
      created_at: at
    )
  end

  def count_sql_queries(&block)
    count = 0
    callback = lambda do |_name, _start, _finish, _id, payload|
      next if payload[:cached] || %w[SCHEMA TRANSACTION].include?(payload[:name])

      count += 1
    end
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record", &block)
    count
  end

  def as_user(user, school:, &block)
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| { "sub" => user.clerk_id, "email" => user.email, "iss" => "https://test.clerk.invalid" } }
    @headers = { "Authorization" => "Bearer test_token", "X-School-Slug" => school.slug }
    block.call
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
