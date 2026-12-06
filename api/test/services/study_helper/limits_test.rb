require "test_helper"

class StudyHelper::LimitsTest < ActiveSupport::TestCase
  TTL = 95.seconds

  setup do
    @school = School.create!(slug: "sh-limits-#{SecureRandom.hex(4)}", name: "Study Helper Limits", time_zone: "Pacific/Guam")
    @curriculum = Curriculum.create!(name: "Limits Curriculum", school_id: @school.id)
    @cohort = Cohort.create!(name: "Limits Cohort", curriculum: @curriculum, school_id: @school.id, start_date: Date.current, status: :active)
    @test_cohort = Cohort.create!(name: "Limits Test Cohort", curriculum: @curriculum, school_id: @school.id, start_date: Date.current, status: :active)
    @learner = User.create!(clerk_id: "sh_limits_#{SecureRandom.hex(4)}", email: "sh-limits-#{SecureRandom.hex(4)}@example.test", role: :student)
    @now = Time.utc(2026, 12, 10, 2, 0, 0) # 12:00 in Guam
  end

  test "the 30th message of the day is admitted and the 31st is refused" do
    30.times do |i|
      hold = hold!(now: @now + i)
      assert hold.ok?, "message #{i + 1} should be admitted"
      assert Ai::Throttles.commit_quota!(hold_token: hold.hold_token, now: @now + i).ok?
    end

    refused = hold!(now: @now + 31)
    refute refused.ok?
    assert_equal :quota_exceeded, refused.status
    assert_equal 30, refused.limit
  end

  test "a reply or fallback commits once however many times commit runs" do
    hold = hold!
    assert_equal :committed, Ai::Throttles.commit_quota!(hold_token: hold.hold_token).status
    assert_equal :already_committed, Ai::Throttles.commit_quota!(hold_token: hold.hold_token).status

    assert_equal 1, daily_bucket.committed_count
    assert_equal 0, daily_bucket.held_count
  end

  test "a turn that ends with no saved reply releases its hold and uses no message" do
    29.times { Ai::Throttles.commit_quota!(hold_token: hold!.hold_token) }

    # Busy, budget stop, provider failure: the exit path releases the hold.
    3.times do
      hold = hold!
      assert hold.ok?
      assert_equal :released, Ai::Throttles.release_quota!(hold_token: hold.hold_token).status
    end
    assert_equal 29, daily_bucket.committed_count

    # A released hold can't be committed afterwards.
    late = hold!
    Ai::Throttles.release_quota!(hold_token: late.hold_token)
    refute Ai::Throttles.commit_quota!(hold_token: late.hold_token).ok?

    assert hold!.ok?, "the 30th message is still available"
  end

  test "releasing a message hold never touches spend" do
    ledger = AiSpendLedger.create!(
      school_id: @school.id, feature_key: "study_helper", billing_month: "2026-12",
      settled_microdollars: 24_000, held_microdollars: 64_000
    )
    hold = hold!

    assert_no_difference -> { AiDispatchClaim.count } do
      Ai::Throttles.release_quota!(hold_token: hold.hold_token)
    end
    ledger.reload
    assert_equal 24_000, ledger.settled_microdollars
    assert_equal 64_000, ledger.held_microdollars
  end

  test "a crashed request doesn't lock the learner out or use a message after its deadline" do
    29.times { Ai::Throttles.commit_quota!(hold_token: hold!.hold_token) }
    crashed = hold!(now: @now)

    # Before the hold expires, the 31st would go past the limit.
    refute hold!(now: @now + TTL - 1).ok?

    # Right after it expires the learner's next send is admitted.
    next_send = hold!(now: @now + TTL)
    assert next_send.ok?
    assert_equal "released", AiThrottleHold.find_by!(hold_token: crashed.hold_token).status

    # The crashed request can't count its message after waking late.
    late_commit = Ai::Throttles.commit_quota!(hold_token: crashed.hold_token, now: @now + TTL + 1)
    refute late_commit.ok?
    assert_equal :already_released, late_commit.status
    assert_equal 29, daily_bucket.committed_count
  end

  test "hold_daily! reports the next school-local midnight as reset_at, not the bucket retention expiry" do
    la_school = School.create!(slug: "sh-limits-la-#{SecureRandom.hex(4)}", name: "Study Helper Limits LA", time_zone: "America/Los_Angeles")
    la_curriculum = Curriculum.create!(name: "Limits LA Curriculum", school_id: la_school.id)
    la_cohort = Cohort.create!(name: "Limits LA Cohort", curriculum: la_curriculum, school_id: la_school.id, start_date: Date.current, status: :active)
    midnight = Time.utc(2026, 12, 11, 8, 0, 0) # 00:00 on Dec 11 in Los Angeles (UTC-8)

    {
      "just before midnight" => [ midnight - 1, "2026-12-11T00:00:00-08:00" ],
      "at midnight" => [ midnight, "2026-12-12T00:00:00-08:00" ],
      "just after midnight" => [ midnight + 1, "2026-12-12T00:00:00-08:00" ]
    }.each do |label, (now, expected)|
      held = StudyHelper::Limits.hold_daily!(school: la_school, user: @learner, cohort: la_cohort, hold_ttl: TTL, now: now)
      assert held.ok?, label
      assert_equal expected, held.reset_at.iso8601, label
      assert_equal Time.zone.parse(expected), held.reset_at, label
      assert_equal held.reset_at + 1.day, AiThrottleBucket.find_by!(school_id: la_school.id, scope_type: "actor_daily_quota", window_key: StudyHelper::Limits.day_window(school: la_school, now: now)).expires_at, label
    end
  ensure
    AiThrottleHold.where(school_id: la_school.id).delete_all if la_school
    AiThrottleBucket.where(school_id: la_school.id).delete_all if la_school
    la_cohort&.destroy!
    la_curriculum&.destroy!
    SchoolAuditEvent.where(school_id: la_school.id).delete_all if la_school
    la_school&.destroy!
  end

  test "the day resets at school-local midnight" do
    before_midnight = Time.utc(2026, 12, 10, 13, 59, 30) # 23:59:30 on Dec 10 in Guam
    after_midnight = Time.utc(2026, 12, 10, 14, 0, 0)    # 00:00 on Dec 11 in Guam

    assert_equal "2026-12-10", StudyHelper::Limits.day_window(school: @school, now: before_midnight)
    assert_equal "2026-12-11", StudyHelper::Limits.day_window(school: @school, now: after_midnight)
    assert_equal after_midnight, StudyHelper::Limits.resets_at(school: @school, now: before_midnight)
    assert_equal "2026-12-11T00:00:00+10:00", StudyHelper::Limits.resets_at(school: @school, now: before_midnight).iso8601

    29.times { |i| Ai::Throttles.commit_quota!(hold_token: hold!(now: before_midnight - 60 + i).hold_token) }
    in_flight = hold!(now: before_midnight)
    assert in_flight.ok?
    refute hold!(now: before_midnight + 1).ok?

    # The hold taken before midnight commits on its own day.
    assert Ai::Throttles.commit_quota!(hold_token: in_flight.hold_token, now: after_midnight + 5).ok?
    assert_equal 30, daily_bucket(window: "2026-12-10").committed_count

    # The new school day starts at zero.
    fresh = hold!(now: after_midnight + 10)
    assert fresh.ok?
    assert_equal 0, fresh.committed_count
    assert_equal 1, fresh.held_count

    # The bucket outlives its day so a late commit always finds it.
    assert_equal after_midnight + 1.day, daily_bucket(window: "2026-12-10").expires_at
  end

  test "a test cohort's override sets the daily limit and the hold rules apply at it" do
    StudyHelperTestCohort.create!(school: @school, cohort: @test_cohort, daily_limit_override: 6)

    assert_equal 6, StudyHelper::Limits.daily_limit_for(@test_cohort)
    assert_equal 30, StudyHelper::Limits.daily_limit_for(@cohort)

    5.times { Ai::Throttles.commit_quota!(hold_token: hold!(cohort: @test_cohort).hold_token) }

    released = hold!(cohort: @test_cohort)
    assert released.ok?
    Ai::Throttles.release_quota!(hold_token: released.hold_token)

    sixth = hold!(cohort: @test_cohort)
    assert sixth.ok?
    assert_equal 6, sixth.limit
    refute hold!(cohort: @test_cohort).ok?, "a second in-flight hold would pass the limit of 6"

    Ai::Throttles.commit_quota!(hold_token: sixth.hold_token)
    Ai::Throttles.commit_quota!(hold_token: sixth.hold_token)
    seventh = hold!(cohort: @test_cohort)
    refute seventh.ok?
    assert_equal 6, seventh.limit
    assert_equal 6, daily_bucket.committed_count
  end

  test "a test cohort without an override keeps the default limit" do
    StudyHelperTestCohort.create!(school: @school, cohort: @test_cohort)

    assert_equal 30, StudyHelper::Limits.daily_limit_for(@test_cohort)
  end

  test "the database refuses an override outside 1 to 30" do
    [ 0, 31 ].each do |value|
      assert_raises(ActiveRecord::StatementInvalid) do
        StudyHelperTestCohort.transaction(requires_new: true) do
          StudyHelperTestCohort.insert!({ school_id: @school.id, cohort_id: @test_cohort.id, daily_limit_override: value })
        end
      end
    end
    refute StudyHelperTestCohort.new(school: @school, cohort: @test_cohort, daily_limit_override: 31).valid?
  end

  test "burst limits count at admission and refuse the 7th message in a minute" do
    6.times do
      assert StudyHelper::Limits.check_burst!(school: @school, user: @learner, now: @now).ok?
    end

    refused = StudyHelper::Limits.check_burst!(school: @school, user: @learner, now: @now + 30)
    refute refused.ok?
    assert_equal "actor_minute", refused.scope_type
    assert_equal 6, school_minute_bucket.committed_count, "a refusal rolls back the school count"

    assert StudyHelper::Limits.check_burst!(school: @school, user: @learner, now: @now + 60).ok?
  end

  test "burst limits refuse the 31st message across the school in a minute" do
    learners = 6.times.map do |i|
      User.create!(clerk_id: "sh_burst_#{i}_#{SecureRandom.hex(3)}", email: "sh-burst-#{i}-#{SecureRandom.hex(3)}@example.test", role: :student)
    end
    learners.first(5).each do |learner|
      6.times { assert StudyHelper::Limits.check_burst!(school: @school, user: learner, now: @now).ok? }
    end

    refused = StudyHelper::Limits.check_burst!(school: @school, user: learners.last, now: @now)
    refute refused.ok?
    assert_equal "school_minute", refused.scope_type
    assert_nil AiThrottleBucket.find_by(school_id: @school.id, feature_key: "study_helper", scope_type: "actor_minute", scope_key: learners.last.id.to_s)
  end

  private

  def hold!(cohort: @cohort, now: @now)
    StudyHelper::Limits.hold_daily!(school: @school, user: @learner, cohort: cohort, hold_ttl: TTL, now: now)
  end

  def daily_bucket(window: "2026-12-10")
    AiThrottleBucket.find_by!(
      school_id: @school.id, feature_key: "study_helper", scope_type: "actor_daily_quota",
      scope_key: @learner.id.to_s, window_key: window
    )
  end

  def school_minute_bucket
    AiThrottleBucket.find_by!(school_id: @school.id, feature_key: "study_helper", scope_type: "school_minute", scope_key: @school.id.to_s)
  end
end
