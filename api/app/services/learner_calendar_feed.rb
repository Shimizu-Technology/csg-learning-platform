class LearnerCalendarFeed < PrivateCalendarFeed
  def initialize(access, enrollments, at:)
    super(access, at: at)
    @access = access
    @enrollments = enrollments
  end

  private

  def each_event(&block)
    CalendarDeadlineFeed.new(@access, @enrollments, window: @window, school_features: @school_features).each_event(&block)
    each_teaching_event(@enrollments.map(&:cohort), &block)
    each_meeting(&block)
  end

  def each_meeting
    eligible = meeting_enrollments
    return if eligible.empty?

    # Match the learner Meetings boundary and bind the booking to both its
    # holder and their current enrollment in the same cohort.
    bookings = @context.scope(PrivateMeetingBooking).confirmed.where(student_id: @context.user_id)
      .where([ :enrollment_id, :cohort_id ] => eligible.map { |enrollment| [ enrollment.id, enrollment.cohort_id ] })
      .where(starts_at: ..@window.end, ends_at: @window.begin..)
    bookings.select(:id, :cohort_id, :starts_at, :ends_at, :updated_at).find_each do |booking|
      yield Event.new(uid: uid("booking", booking.id), starts_at: booking.starts_at, ends_at: booking.ends_at,
        changed_at: booking.updated_at, title: "1:1 Meeting",
        url: destination("/meetings?cohort_id=#{booking.cohort_id}&booking_id=#{booking.id}"))
    end
  end

  def meeting_enrollments
    # The snapshot already establishes an active learner membership and readable
    # enrollments in the selected school. Apply the Meetings scheduling gates
    # and resolve every candidate host's teaching access in bulk.
    candidates = @enrollments.select do |enrollment|
      enrollment.active? && PrivateMeetingScheduler.cohort_open_for_scheduling?(enrollment.cohort) &&
        features(enrollment.cohort)["private_meetings"]
    end
    cohorts = candidates.to_h { |enrollment| [ enrollment.cohort_id, enrollment.cohort ] }
    configs = @context.scope(PrivateMeetingConfig).where(cohort_id: cohorts.keys, enabled: true).includes(:instructor).to_a
    hosts = SupportStaffAccess.school_teaching_eligibility(configs.map { |config| [ config.instructor, cohorts.fetch(config.cohort_id) ] })
    eligible_cohorts = configs.select { |config| hosts[[ config.instructor_id, config.cohort_id ]] }.map(&:cohort_id).to_set
    candidates.select { |enrollment| eligible_cohorts.include?(enrollment.cohort_id) }
  end

  def schedule_path(cohort_id)
    "/dashboard?cohort_id=#{cohort_id}"
  end
end
