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
