module StudyHelper
  # The platform owner's monthly spend and daily message count view for the
  # hint helper across every school (p3.03, #723). Read-only, never writes,
  # returns no learner identity and no message text.
  #
  # Covers every school that has a study_helper budget, spend in its current
  # school-local billing month, or learner-sent messages in its last 14
  # school-local days (today included). Counts learner-sent messages saved on
  # turns the helper answered or recorded for staff (turns with no model reply
  # store no message, so limit refusals, screen blocks, and provider failures
  # aren't counted; helper replies are excluded; test cohorts are included).
  #
  # Aggregates in a fixed set of four queries regardless of school or day count.
  module OwnerUsage
    FEATURE_KEY = TurnEnvelope::FEATURE_KEY
    WINDOW_DAYS = 14

    SchoolWindow = Data.define(:school, :billing_month, :reset_at, :dates, :window_start)

    module_function

    def schools(now: Time.current)
      all_schools = School.select(:id, :name, :time_zone).order(:id).to_a
      return [] if all_schools.empty?

      windows = all_schools.map { |school| build_window(school, now) }
      budgets = AiFeatureBudget.where(feature_key: FEATURE_KEY).index_by(&:school_id)
      ledgers = AiSpendLedger
        .where(feature_key: FEATURE_KEY, billing_month: windows.map(&:billing_month).uniq)
        .index_by { |row| [ row.school_id, row.billing_month ] }
      message_counts = daily_learner_message_counts(windows, now)

      windows.filter_map do |window|
        school = window.school
        budget = budgets[school.id]
        ledger = ledgers[[ school.id, window.billing_month ]]

        monthly_limit = budget&.monthly_limit_microdollars
        settled = ledger&.settled_microdollars || 0
        held = ledger&.held_microdollars || 0
        committed = ledger ? ledger.committed_microdollars : 0
        remaining = monthly_limit ? [ monthly_limit - committed, 0 ].max : nil

        messages_per_day = window.dates.map do |date_str|
          { date: date_str, count: message_counts.fetch([ school.id, date_str ], 0) }
        end

        next unless budget.present? || committed.positive? || messages_per_day.any? { |day| day[:count].positive? }

        {
          school: { id: school.id, name: school.name },
          billing_month: window.billing_month,
          time_zone: school.time_zone,
          reset_date: window.reset_at.to_date.iso8601,
          reset_at: window.reset_at.iso8601,
          monthly_limit_microdollars: monthly_limit,
          warning_threshold_bps: budget&.warning_threshold_bps,
          settled_microdollars: settled,
          held_microdollars: held,
          committed_microdollars: committed,
          remaining_microdollars: remaining,
          budget_reached: Limits.budget_reached_for?(budget: budget, ledger: ledger),
          dispatch_paused: budget&.dispatch_paused || false,
          messages_per_day: messages_per_day
        }
      end
    end

    def build_window(school, now)
      today = Date.iso8601(Limits.day_window(school: school, now: now))
      first_day = today - (WINDOW_DAYS - 1)
      SchoolWindow.new(
        school: school,
        billing_month: Ai::SpendLedger.billing_month_for(school, at: now),
        reset_at: Ai::SpendLedger.next_billing_month_reset_at(school, at: now),
        dates: (first_day..today).map(&:iso8601),
        window_start: first_day.in_time_zone(school.time_zone)
      )
    end

    def daily_learner_message_counts(windows, now)
      earliest_start = windows.map(&:window_start).min - 1.hour
      local_date_sql = "((study_helper_messages.created_at AT TIME ZONE 'UTC') AT TIME ZONE schools.time_zone)::date"

      StudyHelperMessage
        .joins(:school)
        .where(role: "student", created_at: earliest_start..now)
        .group("study_helper_messages.school_id", Arel.sql(local_date_sql))
        .pluck("study_helper_messages.school_id", Arel.sql(local_date_sql), Arel.sql("COUNT(*)"))
        .each_with_object({}) do |(school_id, local_date, count), counts|
          date_str = local_date.is_a?(Date) ? local_date.iso8601 : local_date.to_s
          counts[[ school_id, date_str ]] = count.to_i
        end
    end
  end
end
