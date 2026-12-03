class AttendanceSchedule
  PAGE_SIZE = 30

  def self.occurrence_json(event, starts_at)
    { office_hour_id: event.id, title: event.title, starts_at: starts_at.utc.iso8601(6),
      class_date: starts_at.in_time_zone(event.timezone).to_date }
  end

  def initialize(cohort)
    @cohort = cohort
  end

  def history(before: 15.minutes.from_now)
    events = @cohort.office_hours.where(school_id: @cohort.school_id, event_kind: :live_class).index_by(&:id)
    rows = events.values.select(&:active?).flat_map do |event|
      event.previous_occurrence_starts(before: before, limit: PAGE_SIZE + 1).map { |starts_at| [ event.id, starts_at ] }
    end
    records = AttendanceRecord.for_cohort(@cohort).where(office_hour_id: events.keys)
      .where("occurrence_starts_at < ?", before).distinct.order(occurrence_starts_at: :desc)
    recorded = records.limit(PAGE_SIZE + 1).pluck(:office_hour_id, :occurrence_starts_at)
    more_recorded = recorded.size > PAGE_SIZE
    if more_recorded
      recorded = records.where("occurrence_starts_at >= ?", recorded.last.last).pluck(:office_hour_id, :occurrence_starts_at)
    end
    rows = (rows + recorded).uniq.sort_by { |id, starts_at| [ -starts_at.to_f, id ] }
    page = rows.first(PAGE_SIZE)
    if rows.length > PAGE_SIZE
      cutoff = page.last.last
      page = rows.take_while { |_, start| start >= cutoff }
    end
    cutoff = page.last&.last
    has_older = rows.length > page.length || (more_recorded && records.where("occurrence_starts_at < ?", cutoff).exists?)
    recorded = recorded.to_set
    { occurrences: page.map do |id, starts_at|
        self.class.occurrence_json(events.fetch(id), starts_at).merge(recorded: recorded.include?([ id, starts_at ]))
      end,
      before: (cutoff.iso8601(6) if has_older) }
  end
end
