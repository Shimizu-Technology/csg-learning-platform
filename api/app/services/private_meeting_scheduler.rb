class PrivateMeetingScheduler
  class InvalidRequest < StandardError; end
  class Conflict < StandardError; end

  BUFFER = 15.minutes

  # This is a display hint only. book! repeats the checks under the instructor
  # lock so a stale page cannot claim a time that was taken meanwhile.
  def self.student_can_book_week?(bookings:, week:, max_student_changes:)
    weekly = bookings.select { |booking| booking.week_number == week }
    return false if weekly.any?(&:confirmed?)

    latest = weekly.max_by { |booking| [ booking.created_at, booking.id ] }
    return true unless latest&.canceled?

    cancellation = latest.private_meeting_booking_events
      .select { |event| event.action == "canceled" }
      .max_by(&:id)
    return true if cancellation&.actor&.staff?

    weekly.map(&:student_change_count).max.to_i < max_student_changes
  end

  def self.cohort_open_for_scheduling?(cohort)
    cohort.present? && (cohort.upcoming? || cohort.active?)
  end

  def self.eligible?(enrollment, features: nil)
    return false unless enrollment&.active?

    cohort = enrollment.cohort
    return false unless cohort_open_for_scheduling?(cohort)

    switches = features || FeatureSwitches.for(cohort: cohort)
    switches["private_meetings"] == true && cohort.private_meeting_config&.enabled? == true
  end

  def self.learner_can_cancel?(enrollment)
    return false unless enrollment
    return false if enrollment.dropped?
    return false if enrollment.access_expires_at.present? && enrollment.access_expires_at <= Time.current

    enrollment.active? || enrollment.paused? || enrollment.completed?
  end

  def self.book!(student:, slot:)
    config = slot.private_meeting_config
    enrollment = student.enrollments.active.find_by(cohort_id: config.cohort_id)
    raise InvalidRequest, "Private meetings are not available for this class" unless eligible?(enrollment)

    booking = nil
    config.instructor.with_lock do
      slot.reload.lock!
      week = validate_slot!(slot, config)
      raise Conflict, "This time was just booked. Choose another slot." if slot.booked?
      if PrivateMeetingBooking.confirmed.exists?(enrollment_id: enrollment.id, week_number: week)
        raise Conflict, "You already have a meeting for this course week"
      end

      prior_bookings = PrivateMeetingBooking.where(enrollment_id: enrollment.id, week_number: week)
      past_changes = prior_bookings.maximum(:student_change_count).to_i
      latest_booking = prior_bookings.order(:created_at, :id).last
      latest_cancellation = latest_booking&.private_meeting_booking_events&.where(action: "canceled")&.order(:id)&.last
      learner_rebooking = latest_booking&.canceled? && !latest_cancellation&.actor&.staff?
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
      event!(booking, student, "booked")
    end
    booking
  end

  def self.reschedule!(booking:, slot:, actor:)
    require_manager_or_student!(booking, actor)
    config = slot.private_meeting_config
    raise InvalidRequest, "Choose a time from the same class" unless config.cohort_id == booking.cohort_id

    config.instructor.with_lock do
      booking.reload.lock!
      slot.reload.lock!
      raise Conflict, "This meeting was canceled" unless booking.confirmed?
      week = validate_slot!(slot, config, allow_cutoff: actor.staff?)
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
      event!(booking, actor, "rescheduled", previous_starts_at: old_start.iso8601)
    end
    booking
  end

  def self.cancel!(booking:, actor:)
    require_manager_or_student!(booking, actor, allow_ineligible_cancel: true)
    config = booking.cohort.private_meeting_config || booking.private_meeting_slot.private_meeting_config
    config.instructor.with_lock do
      booking.reload.lock!
      raise Conflict, "This meeting was already canceled" unless booking.confirmed?
      validate_student_cutoff!(booking, config) if actor.id == booking.student_id

      booking.update!(status: :canceled)
      event!(booking, actor, "canceled")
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

  def self.require_manager_or_student!(booking, actor, allow_ineligible_cancel: false)
    if actor.id == booking.student_id
      allowed = allow_ineligible_cancel ? learner_can_cancel?(booking.enrollment) : eligible?(booking.enrollment)
      raise InvalidRequest, "Private meetings are not available for this class" unless allowed
      return
    end
    return if actor.admin? || actor.id == booking.instructor_id

    raise InvalidRequest, "You cannot change this meeting"
  end

  def self.event!(booking, actor, action, details = {})
    event = booking.private_meeting_booking_events.create!(actor: actor, action: action, details: details)
    notifications = [ booking.student, booking.instructor ].uniq.reject { |recipient| recipient.id == actor.id }.map do |recipient|
      Notification.create!(
        user: recipient,
        actor: actor,
        notifiable: event,
        notification_type: :system,
        title: "Private meeting #{action.tr('_', ' ')}",
        body: "#{booking.starts_at.in_time_zone(LearningCalendar::TIMEZONE).strftime("%b %-d at %-I:%M %p")} #{SchoolTime.label(TZInfo::Timezone.get(LearningCalendar::TIMEZONE), at: booking.starts_at)}",
        path: "#{recipient.id == booking.student_id ? "/meetings" : "/admin/meetings"}?cohort_id=#{booking.cohort_id}&booking_id=#{booking.id}&week=#{booking.week_number}"
      )
    end
    # ApplicationJob already defers delivery until the transaction commits.
    NotificationDeliveryService.system_notice(event, notifications)
    event
  end

  private_class_method :validate_student_change!, :validate_student_cutoff!, :require_manager_or_student!
end
