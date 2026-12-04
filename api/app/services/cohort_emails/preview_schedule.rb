module CohortEmails
  class PreviewSchedule
    def initialize(cohort, sessions:, school_features:, now:)
      @cohort = cohort
      @sessions = sessions
      @school_features = school_features
      @now = now
    end

    def summary
      classes = @sessions.select(&:event_kind_live_class?).filter_map do |session|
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

    # Skip-date publishing is deployed independently of cohort email.
    def published_breaks
      return [] unless @school_features["learning_skip_dates"] && defined?(LearningSkipDate) && LearningSkipDate.table_exists?

      today = @now.in_time_zone(LearningCalendar.time_zone(school_id: @cohort.school_id)).to_date
      starts_on = [ today, @cohort.start_date ].compact.max
      dates = LearningSkipDate.for_school(@cohort.school_id).where(cohort_id: [ nil, @cohort.id ], skip_on: starts_on..)
      dates = dates.where(skip_on: ..@cohort.end_date) if @cohort.end_date
      dates.ordered.pluck(:skip_on, :label).map do |date, label|
        "No class on #{date.strftime('%A, %B %-d, %Y')}#{": #{label}" if label.present?}"
      end.uniq
    end
  end
end
