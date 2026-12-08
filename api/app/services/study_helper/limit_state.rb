module StudyHelper
  # What the panel says about the learner's limits: the messages left today
  # at the cohort's effective limit, when they reset (the next school-local
  # midnight), whether the daily limit or the school's monthly stop has been
  # reached and when the helper is back, and the support line for the
  # learner's enrollment. It carries no amounts: a learner never sees money.
  #
  # A turn that ended limit_reached or budget_stop reports that state. Any
  # other turn, and the panel, report what a read finds now.
  module LimitState
    OPEN = "open".freeze
    DAILY_LIMIT = "daily_limit".freeze
    BUDGET_STOP = "budget_stop".freeze

    module_function

    def as_json(user:, context:, cohort:, turn_status: nil, now: Time.current)
      school = School.find(context.school_id)
      daily = Limits.daily_status(school: school, user: user, cohort: cohort, now: now)
      state = case turn_status
      when "limit_reached" then DAILY_LIMIT
      when "budget_stop" then BUDGET_STOP
      else
        if daily.remaining.zero? then DAILY_LIMIT
        elsif Limits.budget_reached?(school: school, now: now) then BUDGET_STOP
        else OPEN
        end
      end
      {
        state: state,
        daily_limit: daily.limit,
        remaining_today: state == DAILY_LIMIT ? 0 : daily.remaining,
        resets_at: daily.resets_at.iso8601,
        resumes_on: state == BUDGET_STOP ? Limits.budget_resumes_on(school: school, now: now).iso8601 : nil,
        support: SupportLine.for(user: user, context: context, cohort: cohort, now: now).as_json
      }
    end
  end
end
