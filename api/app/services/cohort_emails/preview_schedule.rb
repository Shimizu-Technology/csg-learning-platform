module CohortEmails
  class PreviewSchedule
    def initialize(cohort, sessions:, school_features:, now:)
      @cohort = cohort
      @sessions = sessions.select(&:event_kind_live_class?)
      @school_features = school_features
      @now = now
    end

    def approved_inputs
      [ @sessions.map { |session| session.attributes.slice("starts_at", "ends_at", "recurrence", "timezone") }, break_dates ]
    end

    def summary
      classes = @sessions.filter_map do |session|
        next unless session.upcoming_occurrences(limit: 1, from: @now).any?

        starts = session.starts_at.in_time_zone(session.timezone)
        ends = session.ends_at.in_time_zone(session.timezone)
        days = session.recurrence_weekly? ? "Every #{starts.strftime('%A')}" : starts.strftime("%A, %B %-d, %Y")
        "#{days}, #{starts.strftime('%-I:%M %p')}–#{ends.strftime('%-I:%M %p')} (#{session.timezone})"
      end
      return if classes.empty?

      (classes.uniq + published_breaks).join("\n")
    end

    private

    def published_breaks
      today = @now.in_time_zone(LearningCalendar.time_zone(school_id: @cohort.school_id)).to_date
      break_dates.filter_map do |date, label|
        next if date < today

        "No class on #{date.strftime('%A, %B %-d, %Y')}#{": #{label}" if label.present?}"
      end.uniq
    end

    # Keep the approved dependency independent of the day on which it renders.
    def break_dates
      @break_dates ||= begin
        if @school_features["learning_skip_dates"] && defined?(LearningSkipDate) && LearningSkipDate.table_exists?
          dates = LearningSkipDate.for_school(@cohort.school_id).where(cohort_id: [ nil, @cohort.id ])
          dates = dates.where(skip_on: @cohort.start_date..) if @cohort.start_date
          dates = dates.where(skip_on: ..@cohort.end_date) if @cohort.end_date
          dates.ordered.pluck(:skip_on, :label)
        else
          []
        end
      end
    end
  end
end
