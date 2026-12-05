class StaffCalendarFeed < PrivateCalendarFeed
  def initialize(access, cohort, at:)
    super(access, at: at)
    @cohort = cohort
  end

  private

  def each_event(&block)
    each_deadline(&block)
    each_teaching_event([ @cohort ], &block)
    each_meeting(&block)
  end

  def each_deadline
    windows = @context.scope(CohortModuleSubmissionWindow)
      .where(cohort_id: @cohort.id, curriculum_id: @cohort.curriculum_id, submissions_close_at: @window)
      .includes(:curriculum_module)
    url = destination(schedule_path(@cohort.id))
    windows.find_each do |window|
      mod = window.curriculum_module
      yield Event.new(uid: uid("shared-deadline", window.id), starts_at: window.submissions_close_at,
        ends_at: nil, changed_at: [ window.updated_at, mod.updated_at ].max,
        title: "#{mod.name} · Week #{window.week_number} submissions due", url: url)
    end
  end

  def each_meeting
    return unless features(@cohort)["private_meetings"]

    # Match the staff Meetings list. Instructors see only their own hosted
    # bookings, while school admins can read all bookings for this cohort.
    configs = @context.scope(PrivateMeetingConfig).where(cohort_id: @cohort.id)
    bookings = @context.scope(PrivateMeetingBooking).confirmed.where(cohort_id: configs.select(:cohort_id))
      .where(starts_at: ..@window.end, ends_at: @window.begin..)
    unless @context.admin?
      bookings = bookings.where(cohort_id: configs.where(instructor_id: @context.user_id).select(:cohort_id),
        instructor_id: @context.user_id)
    end

    url = destination(schedule_path(@cohort.id))
    bookings.select(:id, :starts_at, :ends_at, :updated_at).find_each do |booking|
      yield Event.new(uid: uid("booking", booking.id), starts_at: booking.starts_at, ends_at: booking.ends_at,
        changed_at: booking.updated_at, title: "1:1 Meeting", url: url)
    end
  end

  def schedule_path(cohort_id)
    "/admin/cohorts/#{cohort_id}?tab=schedule"
  end
end
