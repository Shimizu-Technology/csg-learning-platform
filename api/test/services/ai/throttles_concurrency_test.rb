require "test_helper"

class Ai::ThrottlesConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup

  setup do
    @threads = []
    @school = School.create!(slug: "ai-throttle-race-#{SecureRandom.hex(4)}", name: "AI Throttle Race", time_zone: "Pacific/Guam")
  end

  teardown do
    finish_test_threads(@threads)
    if @school
      AiThrottleHold.where(school_id: @school.id).delete_all
      AiThrottleBucket.where(school_id: @school.id).delete_all
      SchoolAuditEvent.where(school_id: @school.id).delete_all
      @school.destroy!
    end
  end

  test "concurrent check_and_increment and hold_quota calls cannot exceed bucket limit" do
    now = Time.utc(2026, 12, 10, 12, 0, 0)
    barrier = Queue.new
    results = Queue.new

    4.times do
      @threads << Thread.new do
        ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
          barrier.pop
          res = Ai::Throttles.check_and_increment!(
            school: @school,
            feature_key: "grading",
            scope_type: "actor_minute",
            scope_key: "grader:race",
            window_key: "202612101200",
            limit: 2,
            expires_at: now + 2.minutes,
            now: now
          )
          results << res.status
        end
      end
    end
    4.times { barrier << true }
    burst_statuses = 4.times.map { results.pop }

    assert_equal 2, burst_statuses.count(:allowed)
    assert_equal 2, burst_statuses.count(:throttled)

    4.times do
      @threads << Thread.new do
        ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
          barrier.pop
          res = Ai::Throttles.hold_quota!(
            school: @school,
            feature_key: "study_helper",
            scope_key: "learner:race",
            window_key: "2026-12-10",
            limit: 2,
            expires_at: now + 1.day,
            hold_ttl: 5.minutes,
            now: now
          )
          results << res.status
        end
      end
    end
    4.times { barrier << true }
    quota_statuses = 4.times.map { results.pop }

    assert_equal 2, quota_statuses.count(:held)
    assert_equal 2, quota_statuses.count(:quota_exceeded)
  end
end
