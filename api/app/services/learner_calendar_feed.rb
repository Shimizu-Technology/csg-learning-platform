class LearnerCalendarFeed
  Event = Data.define(:uid, :starts_at, :ends_at, :changed_at, :title, :url)
  LIMIT = 1_000

  def initialize(access, enrollments, at:)
    @access = access
    @context = access.context
    @enrollments = enrollments
    @at = at.utc
    @window = (@at - 30.days)..(@at + 366.days)
  end

  def events
    SchoolContext::Request.set(context: @context) do
      # Each entitlement snapshot must read the current by-school setting.
      setting = SchoolSetting.find_by(school_id: @context.school_id)
      @school_features = FeatureSwitches.for_setting(setting, school_id: @context.school_id, school_slug: @context.school_slug)
      @cohort_features = {}
      enum_for(:each_event).min_by(LIMIT) { |event| priority(event) }
    end
  end

  private

  def each_event(&block)
    CalendarDeadlineFeed.new(@access, @enrollments, window: @window, school_features: @school_features).each_event(&block)
    each_teaching_event(&block)
    each_meeting(&block)
  end

  def each_teaching_event
    cohort_ids = @enrollments.filter_map do |enrollment|
      enrollment.cohort_id if features(enrollment.cohort)["office_hours"]
    end
    sessions = @context.scope(OfficeHour).active.where(cohort_id: cohort_ids, starts_at: ..@window.end)
    sessions.where(recurrence: :weekly).or(sessions.where(ends_at: @window.begin..))
      .select(:id, :cohort_id, :active, :recurrence, :starts_at, :ends_at, :timezone, :title, :updated_at).find_each do |session|
      url = destination("/dashboard?cohort_id=#{session.cohort_id}")
      session.each_occurrence_in(@window) do |ordinal, starts_at, ends_at|
        yield Event.new(uid: uid("session", session.id, ordinal), starts_at: starts_at, ends_at: ends_at,
          changed_at: session.updated_at, title: session.title, url: url)
      end
    end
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

  def features(cohort)
    @cohort_features[cohort.id] ||= FeatureSwitches.for(cohort: cohort, school: @school_features)
  end

  def priority(event)
    if event.starts_at <= @at && event.ends_at && event.ends_at > @at
      [ 0, -event.starts_at.to_f, event.uid ]
    elsif event.starts_at >= @at
      [ 1, event.starts_at.to_f, event.uid ]
    else
      [ 2, -(event.ends_at || event.starts_at).to_f, event.uid ]
    end
  end

  def uid(kind, id, ordinal = nil)
    lineage = [ "calendar-#{kind}", @context.school_id, id, ordinal ].compact.join(":")
    digest = OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, lineage)
    "#{digest}@learning-calendar"
  end

  def destination(path)
    FrontendUrlResolver.safe_deep_link(SchoolBranding.notification_path(path, @context.school_slug))
  end
end
