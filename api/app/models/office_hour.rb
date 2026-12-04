require "uri"

class OfficeHour < ApplicationRecord
  include LearnerWorkOwnership
  learner_work_owned_by :cohort

  DEFAULT_TIMEZONE = Rails.application.config.x.school.time_zone

  enum :recurrence, { once: 0, weekly: 1 }, prefix: true
  enum :event_kind, { office_hours: 0, live_class: 1 }, prefix: true

  belongs_to :cohort
  belongs_to :created_by, class_name: "User", optional: true
  has_one :cohort_setup_session_draft, foreign_key: :activated_event_id, dependent: :destroy, inverse_of: :activated_event

  scope :active, -> { where(active: true) }
  scope :ordered, -> { order(:starts_at) }

  validates :title, presence: true
  validates :starts_at, presence: true
  validates :ends_at, presence: true
  validates :meeting_url, presence: true
  validates :timezone, presence: true
  validate :ends_after_starts
  validate :meeting_url_is_http
  validate :timezone_is_valid
  validate :preserve_attendance_cohort, if: :will_save_change_to_cohort_id?
  validate :preserve_attendance_kind, if: :will_save_change_to_event_kind?
  validate :preserve_attendance_timezone, if: :will_save_change_to_timezone?

  before_validation :set_default_timezone

  def timezone
    return super unless new_record? && !timezone_came_from_user?

    LearningCalendar.time_zone(school_id: school_id || cohort&.school_id)
  end

  def duration_seconds
    return 0 unless starts_at && ends_at

    [ ends_at - starts_at, 0 ].max
  end

  def upcoming_occurrences(limit: 3, from: Time.current)
    return [] unless active?
    return [] unless starts_at && ends_at

    if recurrence_once?
      return [] if ends_at < from

      return [ occurrence_for(starts_at) ].first(limit)
    end

    occurrences = []
    week_offset, current_start = next_weekly_start(from)
    limit.times do |index|
      occurrences << occurrence_for(current_start)
      current_start = weekly_start_at(week_offset + index + 1)
    end
    occurrences
  end

  def each_occurrence_in(window)
    return unless active? && starts_at && ends_at

    if recurrence_once?
      yield 0, starts_at, ends_at if starts_at <= window.end && ends_at >= window.begin
      return
    end

    duration = duration_seconds.seconds
    # Seek from the earliest possible overlapping start, including long sessions.
    ordinal, start = next_weekly_start(window.begin - duration, duration: 0.seconds)
    while start <= window.end
      yield ordinal, start, start + duration
      ordinal += 1
      start = weekly_start_at(ordinal)
    end
  end

  def attendance_recorded?
    # The foreign key points to the event even if an earlier move left marks in another cohort.
    AttendanceRecord.exists?(office_hour_id: id)
  end

  def scheduled_occurrence?(time)
    return time == starts_at if recurrence_once?
    return false if time < starts_at.change(usec: 0)

    offset = ((time.in_time_zone(timezone).to_date - starts_at.in_time_zone(timezone).to_date).to_i / 7)
    weekly_start_at(offset) == time
  end

  def previous_occurrence_starts(before:, limit:, inclusive: false)
    within_bound = ->(start) { start < before || (inclusive && start == before) }
    first_start = recurrence_once? ? starts_at : weekly_start_at(0)
    return [] unless within_bound.call(first_start)
    return [ starts_at ] if recurrence_once?

    offset, start = next_weekly_start(before)
    offset -= 1 unless within_bound.call(start)
    [ offset - limit + 1, 0 ].max.upto(offset).map { |week| weekly_start_at(week) }
  end

  private

  def next_weekly_start(from, duration: duration_seconds.seconds)
    zone = Time.find_zone!(timezone)
    anchor_local = starts_at.in_time_zone(zone)
    from_local = from.in_time_zone(zone)
    week_offset = if anchor_local >= from_local
      0
    else
      [ ((from_local.to_date - anchor_local.to_date).to_i / 7).floor, 0 ].max
    end
    current_start = weekly_start_at(week_offset)

    while current_start + duration < from
      week_offset += 1
      current_start = weekly_start_at(week_offset)
    end

    [ week_offset, current_start ]
  end

  def weekly_start_at(week_offset)
    zone = Time.find_zone!(timezone)
    anchor_local = starts_at.in_time_zone(zone)
    occurrence_date = anchor_local.to_date + week_offset.weeks
    local_wall_time = Time.utc(
      occurrence_date.year,
      occurrence_date.month,
      occurrence_date.day,
      anchor_local.hour,
      anchor_local.min,
      anchor_local.sec
    )
    periods = zone.periods_for_local(local_wall_time)

    # Rails advances nonexistent spring-forward wall times through the gap.
    if periods.empty?
      return zone.local(
        local_wall_time.year,
        local_wall_time.month,
        local_wall_time.day,
        local_wall_time.hour,
        local_wall_time.min,
        local_wall_time.sec
      )
    end

    # A fall-back wall time can occur twice. Prefer the anchor's UTC offset so
    # an explicitly offset start keeps the same fold, then fall back
    # deterministically for historical transitions that are not DST-based.
    period = periods.find { |candidate| candidate.utc_total_offset == anchor_local.utc_offset } ||
      periods.find { |candidate| candidate.dst? == anchor_local.dst? } ||
      periods.last

    (local_wall_time - period.utc_total_offset).in_time_zone(zone)
  end

  def occurrence_for(start_time)
    {
      starts_at: start_time,
      ends_at: start_time + duration_seconds.seconds
    }
  end

  def set_default_timezone
    self.timezone = timezone.presence || LearningCalendar.time_zone(school_id: school_id || cohort&.school_id)
  end

  def ends_after_starts
    return if starts_at.blank? || ends_at.blank?
    return if ends_at > starts_at

    errors.add(:ends_at, "must be after the start time")
  end

  def meeting_url_is_http
    return if meeting_url.blank?

    uri = URI.parse(meeting_url)
    return if uri.is_a?(URI::HTTP) && uri.host.present?

    errors.add(:meeting_url, "must be a valid HTTP or HTTPS URL")
  rescue URI::InvalidURIError
    errors.add(:meeting_url, "must be a valid HTTP or HTTPS URL")
  end

  def preserve_attendance_cohort
    return if new_record? || !attendance_recorded?

    errors.add(:cohort_id, "cannot change for a class with attendance records")
  end

  def preserve_attendance_kind
    return if new_record? || event_kind_live_class?
    return unless attendance_recorded?

    errors.add(:event_kind, "cannot change for a class with attendance records")
  end

  def preserve_attendance_timezone
    return if new_record? || !attendance_recorded?

    errors.add(:timezone, "cannot change for a class with attendance records")
  end

  def timezone_is_valid
    return if timezone.blank?

    TZInfo::Timezone.get(timezone)
  rescue TZInfo::InvalidTimezoneIdentifier
    errors.add(:timezone, "is invalid")
  end
end
