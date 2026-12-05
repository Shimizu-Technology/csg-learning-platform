class PrivateCalendarRefresh
  def self.call(digest)
    CalendarSubscription.uncached do
      link = CalendarSubscription.active.find_by(token_digest: digest)
      new(link).body if link
    end
  end

  def initialize(link)
    @link = link
    @at = Time.current
  end

  def body
    access, versions, events = snapshot
    return unless access

    serialized = CalendarIcalendar.serialize(events)
    # Authorization may change during projection. Check it again on the primary
    # after serialization, including changes that only affect individual items.
    current, current_versions, current_events = snapshot
    return unless current&.context == access.context && current_versions == versions && current_events == events
    return unless entitled?(enrollment_versions: versions)&.context == access.context

    serialized
  end

  private

  def snapshot
    # Each set of batched source reads shares one PostgreSQL snapshot. The
    # second read takes a new snapshot after writing the calendar body.
    CalendarSubscription.with_connection do |connection|
      return read_snapshot if connection.transaction_open?

      CalendarSubscription.transaction(isolation: :repeatable_read) { read_snapshot }
    end
  end

  def read_snapshot
    access = entitled?
    return unless access

    if @link.cohort_id
      cohort = access.context.cohorts.find_by(id: @link.cohort_id)
      return unless cohort

      return [ access, nil, StaffCalendarFeed.new(access, cohort, at: @at).events ]
    end

    enrollments = access.enrollments.order(:id).to_a
    return if enrollments.empty?

    versions = enrollments.map { |row| [ row.id, row.status, row.curriculum_id, row.updated_at ] }
    [ access, versions, LearnerCalendarFeed.new(access, enrollments, at: @at).events ]
  end

  def entitled?(enrollment_versions: nil)
    CalendarSubscriptionAccess.find(user_id: @link.user_id, school_id: @link.school_id,
      cohort_id: @link.cohort_id, subscription: @link, enrollment_versions: enrollment_versions)
  end
end
