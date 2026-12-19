module StudyHelper
  # Study helper message limits over the foundation's Ai::Throttles store.
  #
  # The daily allowance is count-on-success: the turn takes a hold at
  # admission and commits it (Ai::Throttles.commit_quota!) only when a reply
  # or the fallback is durably saved, or releases it (release_quota!) on every
  # other exit. A quota release never touches a spend claim. Burst limits are
  # counted at admission, before any provider call.
  module Limits
    FEATURE_KEY = "study_helper".freeze
    DAILY_SCOPE_TYPE = "actor_daily_quota".freeze
    DAILY_LIMIT = 30
    ACTOR_MINUTE_LIMIT = 6
    SCHOOL_MINUTE_LIMIT = 30
    # The panel shows the count once this many messages or fewer are left.
    FEW_LEFT = 5
    # A daily hold outlives its turn's deadline by this much, so only a turn
    # that crashed leaves one behind, and the learner's next send releases it.
    HOLD_GRACE = 30.seconds

    # The learner's day at the effective limit, read without taking a hold.
    Daily = Data.define(:limit, :remaining, :resets_at)

    module_function

    # 30, or the cohort's test-cohort override. Only a test cohort row can
    # carry an override, so every other cohort gets the default.
    def daily_limit_for(cohort)
      StudyHelperTestCohort.where(school_id: cohort.school_id, cohort_id: cohort.id)
        .pick(:daily_limit_override) || DAILY_LIMIT
    end

    # The school-local date a hold taken at `now` belongs to.
    def day_window(school:, now: Time.current)
      now.in_time_zone(school.time_zone).to_date.iso8601
    end

    # The next school-local midnight, the reset time shown to the learner.
    # Never the bucket's expires_at, which is a day later by design.
    def resets_at(school:, now: Time.current)
      (now.in_time_zone(school.time_zone).to_date + 1).in_time_zone(school.time_zone)
    end

    # Takes one daily hold at the cohort's effective limit. Joins the caller's
    # transaction (lock order bucket -> hold). The bucket outlives the day by
    # one more day so the hourly prune can't delete it under a hold taken just
    # before midnight. The returned reset_at is the learner-facing reset, not
    # that retention expiry.
    def hold_daily!(school:, user:, cohort:, hold_ttl:, now: Time.current)
      reset_at = resets_at(school: school, now: now)
      result = Ai::Throttles.hold_quota!(
        school: school,
        feature_key: FEATURE_KEY,
        scope_type: DAILY_SCOPE_TYPE,
        scope_key: user.id.to_s,
        window_key: day_window(school: school, now: now),
        limit: daily_limit_for(cohort),
        expires_at: reset_at + 1.day,
        hold_ttl: hold_ttl,
        now: now
      )
      result.reset_at ? result.with(reset_at: reset_at) : result
    end

    # What is left of today's messages: the effective limit less every
    # committed message and every hold still live. A hold past its expiry is
    # a crashed turn's and no longer counts.
    def daily_status(school:, user:, cohort:, now: Time.current)
      limit = daily_limit_for(cohort)
      bucket = AiThrottleBucket.find_by(
        school_id: school.id, feature_key: FEATURE_KEY, scope_type: DAILY_SCOPE_TYPE,
        scope_key: user.id.to_s, window_key: day_window(school: school, now: now)
      )
      used = bucket ? bucket.committed_count + AiThrottleHold.where(bucket_id: bucket.id, status: "held").where("expires_at > ?", now).count : 0
      Daily.new(limit: limit, remaining: [ limit - used, 0 ].max, resets_at: resets_at(school: school, now: now))
    end

    # Whether the school's month has no room left for a turn's envelope, read
    # without reserving. The reservation itself is the check that counts.
    def budget_reached?(school:, now: Time.current)
      budget = AiFeatureBudget.for_school_feature(school.id, FEATURE_KEY).first
      return false unless budget

      ledger = AiSpendLedger.find_by(school_id: school.id, feature_key: FEATURE_KEY, billing_month: Ai::SpendLedger.billing_month_for(school, at: now))
      budget_reached_for?(budget: budget, ledger: ledger)
    end

    # Same stopping-point rule over already-loaded budget and ledger rows,
    # shared by Limits.budget_reached? and OwnerUsage.schools.
    def budget_reached_for?(budget:, ledger:)
      return false unless budget

      spent = ledger ? ledger.committed_microdollars : 0
      spent + (2 * TurnEnvelope.allocation_microdollars) > budget.monthly_limit_microdollars
    rescue Ai::PricingUnavailableError
      false
    end

    # The first day of the school's next month, when a stopped budget opens.
    def budget_resumes_on(school:, now: Time.current)
      Ai::SpendLedger.next_billing_month_reset_at(school, at: now).to_date
    end

    # Counts the learner and school minute buckets together; either refusal
    # rolls back both increments.
    def check_burst!(school:, user:, now: Time.current)
      minute_start = now.utc.beginning_of_minute
      window_key = minute_start.strftime("%Y%m%d%H%M")
      expires_at = minute_start + 3.minutes

      Ai::Throttles.check_and_increment_all!(
        school: school,
        feature_key: FEATURE_KEY,
        checks: [
          { scope_type: "actor_minute", scope_key: user.id.to_s, window_key: window_key, limit: ACTOR_MINUTE_LIMIT, expires_at: expires_at },
          { scope_type: "school_minute", scope_key: school.id.to_s, window_key: window_key, limit: SCHOOL_MINUTE_LIMIT, expires_at: expires_at }
        ],
        now: now
      )
    end
  end
end
