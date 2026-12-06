require "test_helper"

class Ai::ThrottlesTest < ActiveSupport::TestCase
  setup do
    @school = School.create!(slug: "throttle-school-#{SecureRandom.hex(4)}", name: "Throttle School", time_zone: "Pacific/Guam")
  end

  test "enforces grading burst, school-local day, school minute, and per-attempt limits atomically" do
    now = Time.utc(2026, 12, 10, 12, 0, 0)

    # Attempt limit is 3 per attempt; 4th on same attempt is denied and rolls back other buckets
    3.times do
      res = Ai::Throttles.check_and_increment_grading!(
        school: @school, actor_key: "grader:1", attempt_key: "attempt:100", now: now
      )
      assert res.ok?
    end

    fourth_same_attempt = Ai::Throttles.check_and_increment_grading!(
      school: @school, actor_key: "grader:1", attempt_key: "attempt:100", now: now
    )
    assert fourth_same_attempt.throttled?
    assert_equal "attempt_dispatch", fourth_same_attempt.scope_type

    # Grader minute limit is 5; because 4th attempt rolled back, grader:1 still has 2 remaining in this minute!
    assert Ai::Throttles.check_and_increment_grading!(
      school: @school, actor_key: "grader:1", attempt_key: "attempt:101", now: now
    ).ok?
    assert Ai::Throttles.check_and_increment_grading!(
      school: @school, actor_key: "grader:1", attempt_key: "attempt:102", now: now
    ).ok?

    sixth_in_minute = Ai::Throttles.check_and_increment_grading!(
      school: @school, actor_key: "grader:1", attempt_key: "attempt:103", now: now
    )
    assert sixth_in_minute.throttled?
    assert_equal "actor_minute", sixth_in_minute.scope_type

    # School minute limit (20/min) spans multiple graders
    3.times do |g|
      5.times do |req|
        assert Ai::Throttles.check_and_increment_grading!(
          school: @school, actor_key: "grader:#{g + 2}", attempt_key: "attempt:#{200 + (g * 10) + req}", now: now
        ).ok?
      end
    end

    # Total for school in this minute is now 5 + 15 = 20 -> 21st from a fresh grader hits school_minute
    school_cap = Ai::Throttles.check_and_increment_grading!(
      school: @school, actor_key: "grader:99", attempt_key: "attempt:999", now: now
    )
    assert school_cap.throttled?
    assert_equal "school_minute", school_cap.scope_type
  end

  test "count-on-success daily quota supports atomic hold, idempotent commit/release, and stale-hold expiry" do
    t0 = Time.utc(2026, 12, 10, 12, 0, 0)
    expires = t0 + 1.day

    # Limit = 2 daily replies
    h1 = Ai::Throttles.hold_quota!(
      school: @school, feature_key: "study_helper", scope_key: "learner:1",
      window_key: "2026-12-10", limit: 2, expires_at: expires, hold_ttl: 60, now: t0
    )
    assert h1.ok?
    assert_equal :held, h1.status
    assert_equal 1, h1.held_count
    assert_equal 0, h1.committed_count

    h2 = Ai::Throttles.hold_quota!(
      school: @school, feature_key: "study_helper", scope_key: "learner:1",
      window_key: "2026-12-10", limit: 2, expires_at: expires, hold_ttl: 60, now: t0
    )
    assert h2.ok?
    assert_equal 2, h2.held_count

    # 3rd concurrent hold denied while 2 holds are active
    h3 = Ai::Throttles.hold_quota!(
      school: @school, feature_key: "study_helper", scope_key: "learner:1",
      window_key: "2026-12-10", limit: 2, expires_at: expires, hold_ttl: 60, now: t0 + 10
    )
    assert h3.throttled?
    assert_equal :quota_exceeded, h3.status

    # Commit h1 (idempotent)
    c1 = Ai::Throttles.commit_quota!(hold_token: h1.hold_token, now: t0 + 15)
    assert c1.ok?
    assert_equal :committed, c1.status
    assert_equal 1, c1.committed_count
    assert_equal 1, c1.held_count

    c1_dup = Ai::Throttles.commit_quota!(hold_token: h1.hold_token, now: t0 + 16)
    assert c1_dup.ok?
    assert_equal :already_committed, c1_dup.status
    assert_equal 1, c1_dup.committed_count

    # Release h2 (idempotent) -> frees slot
    r2 = Ai::Throttles.release_quota!(hold_token: h2.hold_token, now: t0 + 20)
    assert r2.ok?
    assert_equal :released, r2.status
    assert_equal 1, r2.committed_count
    assert_equal 0, r2.held_count

    r2_dup = Ai::Throttles.release_quota!(hold_token: h2.hold_token, now: t0 + 21)
    assert r2_dup.ok?
    assert_equal :already_released, r2_dup.status

    # Acquire h4 and let it expire (stale hold auto-expiry)
    h4 = Ai::Throttles.hold_quota!(
      school: @school, feature_key: "study_helper", scope_key: "learner:1",
      window_key: "2026-12-10", limit: 2, expires_at: expires, hold_ttl: 30, now: t0 + 25
    )
    assert h4.ok?
    assert_equal 1, h4.held_count

    # Before expiry: denied
    assert_equal :quota_exceeded, Ai::Throttles.hold_quota!(
      school: @school, feature_key: "study_helper", scope_key: "learner:1",
      window_key: "2026-12-10", limit: 2, expires_at: expires, hold_ttl: 30, now: t0 + 40
    ).status

    # After h4 expires (t0 + 60 > t0 + 25 + 30): stale hold auto-released and h5 succeeds!
    h5 = Ai::Throttles.hold_quota!(
      school: @school, feature_key: "study_helper", scope_key: "learner:1",
      window_key: "2026-12-10", limit: 2, expires_at: expires, hold_ttl: 30, now: t0 + 60
    )
    assert h5.ok?
    assert_equal 1, h5.committed_count
    assert_equal 1, h5.held_count
    assert_equal "released", AiThrottleHold.find_by!(hold_token: h4.hold_token).status
  end

  test "fails closed on unknown feature or missing school" do
    res = Ai::Throttles.check_and_increment!(
      school: @school, feature_key: "bad", scope_type: "actor_minute",
      scope_key: "u:1", window_key: "202612101200", limit: 5, expires_at: 1.hour.from_now
    )
    assert_equal :unknown_feature, res.status

    res_missing = Ai::Throttles.hold_quota!(
      school: nil, feature_key: "study_helper", scope_key: "u:1",
      window_key: "2026-12-10", limit: 5, expires_at: 1.day.from_now
    )
    assert_equal :missing_school, res_missing.status
  end

  test "check_and_increment_all atomically checks multiple buckets and leaves actor_minute untouched when school_minute refuses" do
    now = Time.utc(2026, 12, 10, 12, 0, 0)
    window = now.utc.beginning_of_minute.strftime("%Y%m%d%H%M")
    expires = now.utc.beginning_of_minute + 2.minutes

    # Two requests from learner:1 fill school_minute (limit 2) while actor_minute has headroom (limit 5)
    2.times do
      res = Ai::Throttles.check_and_increment_all!(
        school: @school,
        feature_key: "study_helper",
        checks: [
          { scope_type: "school_minute", scope_key: "school:#{@school.id}", window_key: window, limit: 2, expires_at: expires },
          { scope_type: "actor_minute", scope_key: "learner:1", window_key: window, limit: 5, expires_at: expires }
        ],
        now: now
      )
      assert res.ok?
    end

    # learner:1 hits school_minute cap -> denied naming school_minute, actor_minute stays at 2 (not 3)
    denied_existing = Ai::Throttles.check_and_increment_all!(
      school: @school,
      feature_key: "study_helper",
      checks: [
        { scope_type: "actor_minute", scope_key: "learner:1", window_key: window, limit: 5, expires_at: expires },
        { scope_type: "school_minute", scope_key: "school:#{@school.id}", window_key: window, limit: 2, expires_at: expires }
      ],
      now: now
    )
    assert denied_existing.throttled?
    assert_equal :throttled, denied_existing.status
    assert_equal "school_minute", denied_existing.scope_type

    learner1_bucket = AiThrottleBucket.find_by!(
      school_id: @school.id, feature_key: "study_helper", scope_type: "actor_minute", scope_key: "learner:1", window_key: window
    )
    assert_equal 2, learner1_bucket.committed_count

    # Fresh learner:2 also hits school_minute cap -> denied and learner:2 actor_minute bucket is untouched/rolled back
    denied_fresh = Ai::Throttles.check_and_increment_all!(
      school: @school,
      feature_key: "study_helper",
      checks: [
        { scope_type: "actor_minute", scope_key: "learner:2", window_key: window, limit: 5, expires_at: expires },
        { scope_type: "school_minute", scope_key: "school:#{@school.id}", window_key: window, limit: 2, expires_at: expires }
      ],
      now: now
    )
    assert denied_fresh.throttled?
    assert_equal "school_minute", denied_fresh.scope_type
    assert_nil AiThrottleBucket.find_by(
      school_id: @school.id, feature_key: "study_helper", scope_type: "actor_minute", scope_key: "learner:2", window_key: window
    )

    # Validation fail-closed cases
    assert_equal :unknown_feature, Ai::Throttles.check_and_increment_all!(school: @school, feature_key: "bad", checks: [ { scope_type: "actor_minute", scope_key: "u:1", window_key: window, limit: 1, expires_at: expires } ]).status
    assert_equal :missing_school, Ai::Throttles.check_and_increment_all!(school: nil, feature_key: "study_helper", checks: [ { scope_type: "actor_minute", scope_key: "u:1", window_key: window, limit: 1, expires_at: expires } ]).status
    assert_equal :invalid_checks, Ai::Throttles.check_and_increment_all!(school: @school, feature_key: "study_helper", checks: []).status
    assert_equal :invalid_scope_type, Ai::Throttles.check_and_increment_all!(school: @school, feature_key: "study_helper", checks: [ { scope_type: "bogus", scope_key: "u:1", window_key: window, limit: 1, expires_at: expires } ]).status
    assert_equal :invalid_limit, Ai::Throttles.check_and_increment_all!(school: @school, feature_key: "study_helper", checks: [ { scope_type: "actor_minute", scope_key: "u:1", window_key: window, limit: 0, expires_at: expires } ]).status
  end
end
