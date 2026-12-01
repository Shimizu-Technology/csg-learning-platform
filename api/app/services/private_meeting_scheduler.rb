class PrivateMeetingScheduler
  class InvalidRequest < StandardError; end
  class Conflict < StandardError; end

  BUFFER = 15.minutes

  # This is a display hint only. book! repeats the checks under the instructor
  # lock so a stale page cannot claim a time that was taken meanwhile.
  def self.student_can_book_week?(bookings:, week:, max_student_changes:, school_id: nil)
    weekly = bookings.select { |booking| booking.week_number == week }
    return false if weekly.any?(&:confirmed?)

    latest = weekly.max_by { |booking| [ booking.created_at, booking.id ] }
    return true unless latest&.canceled?

    cancellation = latest.private_meeting_booking_events
      .select { |event| event.action == "canceled" }
      .max_by(&:id)
    if cancellation&.actor
      actor_staff = SchoolContext.enabled? ? SupportStaffAccess.staff_in_school?(cancellation.actor, school_id: school_id || latest.school_id) : cancellation.actor.staff?
      return true if actor_staff
    end

    weekly.map(&:student_change_count).max.to_i < max_student_changes
  end

  def self.cohort_open_for_scheduling?(cohort)
    cohort.present? && (cohort.upcoming? || cohort.active?)
  end

  def self.host_eligible?(config, school_id: nil)
    return false unless config&.instructor.present?
    return true unless SchoolContext.enabled?

    resolved_school_id = school_id || config.school_id || config.cohort&.school_id
    return false unless resolved_school_id.present? && config.school_id == resolved_school_id && config.cohort&.school_id == resolved_school_id

    SupportStaffAccess.can_teach_cohort?(config.instructor, config.cohort)
  end

  def self.eligible?(enrollment, features: nil, context: SchoolContext.current)
    return false unless enrollment&.active?

    cohort = enrollment.cohort
    return false unless cohort_open_for_scheduling?(cohort)

    config = cohort.private_meeting_config
    if SchoolContext.enabled?
      school_id = context&.school_id || cohort.school_id
      return false unless school_id && enrollment.school_id == school_id && config&.school_id == school_id
      return false unless host_eligible?(config, school_id: school_id)
      return false unless SchoolRecipients.eligible?(school: school_id, user: enrollment.user, cohort: cohort)
    end

    school_defaults = if features.nil? && SchoolContext.enabled?
      FeatureSwitches.for_setting(SchoolSetting.for_context(context))
    end
    switches = features || FeatureSwitches.for(cohort: cohort, school: school_defaults)
    switches["private_meetings"] == true && config&.enabled? == true
  end

  def self.learner_can_cancel?(enrollment)
    return false unless enrollment
    return false if enrollment.dropped?
    return false if enrollment.access_expires_at.present? && enrollment.access_expires_at <= Time.current

    enrollment.active? || enrollment.paused? || enrollment.completed?
  end

  def self.book!(student:, slot:, context: SchoolContext.current)
    scoped = SchoolContext.enabled?
    config = slot.private_meeting_config
    if scoped
      raise SchoolContext::Denied unless context&.for_user?(student) && context.owns?(slot) && context.owns?(config) && context.owns?(config.cohort)
    end
    enrollment_scope = scoped ? context.enrollments_for(student) : student.enrollments
    enrollment = enrollment_scope.active.find_by(cohort_id: config.cohort_id)
    raise InvalidRequest, "Private meetings are not available for this class" unless eligible?(enrollment, context: context)

    booking_scope = scoped ? context.scope(PrivateMeetingBooking) : PrivateMeetingBooking.all
    booking = nil
    host = config.instructor
    host.with_lock do
      slot.reload.lock!
      if scoped
        config.reload
        enrollment.reload
        raise Conflict, "This time is no longer available" unless context.owns?(slot) && context.owns?(config) &&
          slot.cohort_id == config.cohort_id && slot.instructor_id == host.id && config.instructor_id == host.id
        raise InvalidRequest, "Private meetings are not available for this class" unless eligible?(enrollment, context: context)
      end
      week = validate_slot!(slot, config)
      raise Conflict, "This time was just booked. Choose another slot." if slot.booked?
      if booking_scope.confirmed.exists?(enrollment_id: enrollment.id, week_number: week)
        raise Conflict, "You already have a meeting for this course week"
      end

      prior_bookings = booking_scope.where(enrollment_id: enrollment.id, week_number: week)
      past_changes = prior_bookings.maximum(:student_change_count).to_i
      latest_booking = prior_bookings.order(:created_at, :id).last
      latest_cancellation = latest_booking&.private_meeting_booking_events&.where(action: "canceled")&.order(:id)&.last
      canceled_by_staff = if latest_cancellation&.actor
        scoped ? SupportStaffAccess.staff_in_school?(latest_cancellation.actor, school_id: config.school_id) : latest_cancellation.actor.staff?
      else
        false
      end
      learner_rebooking = latest_booking&.canceled? && !canceled_by_staff
      if learner_rebooking && past_changes >= config.max_student_changes
        raise InvalidRequest, "You have used your learner-requested schedule change; message your instructor"
      end
      booking = PrivateMeetingBooking.create!(
        private_meeting_slot: slot,
        enrollment: enrollment,
        cohort: config.cohort,
        instructor: config.instructor,
        student: student,
        week_number: week,
        starts_at: slot.starts_at,
        ends_at: slot.ends_at,
        student_change_count: past_changes + (learner_rebooking ? 1 : 0)
      )
      event!(booking, student, "booked", {}, context: context)
    end
    booking
  end

  def self.reschedule!(booking:, slot:, actor:, context: SchoolContext.current)
    scoped = SchoolContext.enabled?
    require_manager_or_student!(booking, actor, context: context)
    config = slot.private_meeting_config
    if scoped
      raise SchoolContext::Denied unless context&.for_user?(actor) && context.owns?(booking) && context.owns?(slot) && context.owns?(config)
    end
    raise InvalidRequest, "Choose a time from the same class" unless config.cohort_id == booking.cohort_id

    actor_is_staff = scoped ? context.staff? : actor.staff?
    host = config.instructor
    host.with_lock do
      booking.reload.lock!
      slot.reload.lock!
      raise Conflict, "This meeting was canceled" unless booking.confirmed?
      if scoped
        config.reload
        enrollment = booking.enrollment&.reload
        raise Conflict, "This time is no longer available" unless context.owns?(booking) && context.owns?(slot) && context.owns?(config) &&
          booking.cohort_id == config.cohort_id && slot.cohort_id == config.cohort_id &&
          slot.instructor_id == host.id && config.instructor_id == host.id
        raise InvalidRequest, "Private meetings are not available for this class" unless host_eligible?(config, school_id: context.school_id)
        raise InvalidRequest, "Private meetings are not available for this class" unless enrollment&.active? && enrollment.school_id == context.school_id && SchoolRecipients.eligible?(school: context.school_id, user: booking.student, cohort: config.cohort)
        if actor.id != booking.student_id && !context.admin?
          raise InvalidRequest, "You cannot change this meeting" unless actor.id == booking.instructor_id && SupportStaffAccess.can_teach_cohort?(actor, booking.cohort)
        end
      end
      week = validate_slot!(slot, config, allow_cutoff: actor_is_staff)
      raise InvalidRequest, "Choose a time in the same course week" unless week == booking.week_number
      raise Conflict, "This time was just booked. Choose another slot." if slot.booked?
      if actor.id == booking.student_id
        validate_student_change!(booking, config)
      end

      old_start = booking.starts_at
      booking.update!(
        private_meeting_slot: slot,
        instructor: config.instructor,
        starts_at: slot.starts_at,
        ends_at: slot.ends_at,
        student_change_count: booking.student_change_count + (actor.id == booking.student_id ? 1 : 0)
      )
      event!(booking, actor, "rescheduled", { previous_starts_at: old_start.iso8601 }, context: context)
    end
    booking
  end

  def self.cancel!(booking:, actor:, context: SchoolContext.current)
    require_manager_or_student!(booking, actor, allow_ineligible_cancel: true, context: context)
    config = booking.cohort.private_meeting_config || booking.private_meeting_slot.private_meeting_config
    config.instructor.with_lock do
      booking.reload.lock!
      raise Conflict, "This meeting was already canceled" unless booking.confirmed?
      validate_student_cutoff!(booking, config) if actor.id == booking.student_id

      booking.update!(status: :canceled)
      event!(booking, actor, "canceled", {}, context: context)
    end
    booking
  end

  def self.validate_slot!(slot, config, allow_cutoff: false)
    raise InvalidRequest, "Private meetings are closed for this class" unless cohort_open_for_scheduling?(config.cohort)
    raise Conflict, "This time is no longer available" unless slot.active? && config.enabled?
    if !allow_cutoff && slot.starts_at < Time.current + config.reschedule_cutoff_hours.hours
      raise InvalidRequest, "This time has already passed the booking cutoff"
    end
    raise InvalidRequest, "This time has already passed" unless slot.starts_at > Time.current

    config.week_for(slot.starts_at) || raise(InvalidRequest, "This time is outside the course")
  end

  def self.validate_student_change!(booking, config)
    if booking.student_change_count >= config.max_student_changes
      raise InvalidRequest, "You have used your learner-requested schedule change; message your instructor"
    end
    validate_student_cutoff!(booking, config)
  end

  def self.validate_student_cutoff!(booking, config)
    if booking.starts_at < Time.current + config.reschedule_cutoff_hours.hours
      raise InvalidRequest, "Changes close #{config.reschedule_cutoff_hours} hours before the meeting; message your instructor"
    end
  end

  def self.require_manager_or_student!(booking, actor, allow_ineligible_cancel: false, context: SchoolContext.current)
    scoped = SchoolContext.enabled?
    if scoped
      raise SchoolContext::Denied unless context&.for_user?(actor) && context.owns?(booking)
    end
    if actor.id == booking.student_id
      allowed = allow_ineligible_cancel ? learner_can_cancel?(booking.enrollment) : eligible?(booking.enrollment, context: context)
      raise InvalidRequest, "Private meetings are not available for this class" unless allowed
      return
    end
    if scoped
      return if context.admin? || (actor.id == booking.instructor_id && SupportStaffAccess.can_teach_cohort?(actor, booking.cohort))
    else
      return if actor.admin? || actor.id == booking.instructor_id
    end

    raise InvalidRequest, "You cannot change this meeting"
  end

  def self.event!(booking, actor, action, details = {}, context: SchoolContext.current)
    event = booking.private_meeting_booking_events.create!(actor: actor, action: action, details: details)
    scoped = SchoolContext.enabled?
    school_id = scoped ? (SchoolRecipients.school_id_for(context) || booking.school_id) : nil
    recipients = if scoped
      SchoolRecipients.internal(school: school_id, users: [ booking.student, booking.instructor ], exclude: actor).to_a
    else
      [ booking.student, booking.instructor ].uniq.reject { |recipient| recipient.id == actor.id }
    end
    meeting_zone = scoped ? booking.private_meeting_slot.private_meeting_config.timezone : LearningCalendar.time_zone(school_id: nil)
    notifications = recipients.map do |recipient|
      attrs = {
        user: recipient,
        actor: actor,
        notifiable: event,
        notification_type: :system,
        title: "Private meeting #{action.tr('_', ' ')}",
        body: SchoolTime.format_for_viewer(booking.starts_at, recipient: recipient, class_zone: meeting_zone, legacy_label: !SchoolContext.enabled? || booking.school_id == School::CSG_ID),
        path: "#{recipient.id == booking.student_id ? "/meetings" : "/admin/meetings"}?cohort_id=#{booking.cohort_id}&booking_id=#{booking.id}&week=#{booking.week_number}"
      }
      attrs[:school_id] = school_id if scoped && school_id.present?
      Notification.create!(attrs)
    end
    # ApplicationJob already defers delivery until the transaction commits.
    NotificationDeliveryService.system_notice(event, notifications)
    event
  end

  private_class_method :validate_student_change!, :validate_student_cutoff!, :require_manager_or_student!
end
