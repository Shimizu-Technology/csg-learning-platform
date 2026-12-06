require "test_helper"

class StudyHelper::LimitsConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup

  setup do
    @threads = []
    @school = School.create!(slug: "sh-limits-race-#{SecureRandom.hex(4)}", name: "Study Helper Limits Race", time_zone: "Pacific/Guam")
    @curriculum = Curriculum.create!(name: "Limits Race Curriculum", school_id: @school.id)
    @cohort = Cohort.create!(name: "Limits Race Test Cohort", curriculum: @curriculum, school_id: @school.id, start_date: Date.current, status: :active)
    @learner = User.create!(clerk_id: "sh_race_#{SecureRandom.hex(4)}", email: "sh-race-#{SecureRandom.hex(4)}@example.test", role: :student)
    StudyHelperTestCohort.create!(school: @school, cohort: @cohort, daily_limit_override: 6)
  end

  teardown do
    finish_test_threads(@threads)
    if @school
      AiThrottleHold.where(school_id: @school.id).delete_all
      AiThrottleBucket.where(school_id: @school.id).delete_all
      @cohort&.destroy!
      @curriculum&.destroy!
      SchoolAuditEvent.where(school_id: @school.id).delete_all
      @school.destroy!
    end
    @learner&.destroy!
  end

  test "concurrent sends for the last message at the overridden limit admit one" do
    now = Time.utc(2026, 12, 10, 2, 0, 0)
    5.times do
      hold = StudyHelper::Limits.hold_daily!(school: @school, user: @learner, cohort: @cohort, hold_ttl: 95.seconds, now: now)
      Ai::Throttles.commit_quota!(hold_token: hold.hold_token, now: now)
    end

    barrier = Queue.new
    results = Queue.new
    4.times do
      @threads << Thread.new do
        ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
          barrier.pop
          res = StudyHelper::Limits.hold_daily!(school: @school, user: @learner, cohort: @cohort, hold_ttl: 95.seconds, now: now)
          results << res.status
        end
      rescue Exception => e # rubocop:disable Lint/RescueException
        results << e
      end
    end
    4.times { barrier << true }
    outcomes = Timeout.timeout(30) { 4.times.map { results.pop } }
    errors = outcomes.grep(Exception)
    raise errors.first if errors.any?

    statuses = outcomes

    assert_equal 1, statuses.count(:held)
    assert_equal 3, statuses.count(:quota_exceeded)
  end
end
