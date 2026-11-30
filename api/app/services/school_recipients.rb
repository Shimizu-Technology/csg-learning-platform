# Single recipient & notification dispatch seam for grading, learner work,
# support, and private meeting alerts (Hafa Wave 2, slice 4 -> slice 6).
#
# With ACTIVE_SCHOOL_SLUGS empty (flag off), every call delegates directly to
# today's NotificationDeliveryService / SubmissionNotificationJob /
# NotificationEmailService with zero extra queries and byte-identical behavior.
#
# With ACTIVE_SCHOOL_SLUGS enabled (flag on), recipients are resolved strictly
# within the owning school's active memberships and routed through slice 6's
# school-scoped delivery hook when available (never fanning out to global
# users.role = admin across schools).
module SchoolRecipients
  module_function

  # School-scoped staff recipients for a cohort (active school admins + active
  # school instructors assigned to the cohort in the same school).
  # TODO(hafa-w2-pr6): replace with slice 6's canonical SchoolRecipients implementation.
  def for(cohort:, role: :staff, context: SchoolContext.current)
    unless SchoolContext.enabled?
      return LegacyCsgMembership.cohort_staff_recipients(cohort) if role == :staff
      return LegacyCsgMembership.staff_recipients(User.not_archived, roles: :admin) if role == :admin

      return User.none
    end

    school_id = context&.school_id || cohort&.school_id
    return User.none unless school_id

    case role
    when :admin
      admin_ids = SchoolMembership.active.where(school_id: school_id, role: "admin").select(:user_id)
      User.not_archived.where(id: admin_ids)
    when :staff
      return User.none unless cohort && cohort.school_id == school_id

      admin_ids = SchoolMembership.active.where(school_id: school_id, role: "admin").select(:user_id)
      assigned_instructor_ids = SchoolMembership.active
        .where(school_id: school_id, role: "instructor")
        .where(user_id: CohortInstructorAssignment.where(school_id: school_id, cohort_id: cohort.id).select(:user_id))
        .select(:user_id)
      User.not_archived.where(id: admin_ids).or(User.not_archived.where(id: assigned_instructor_ids))
    else
      User.none
    end
  end

  def for_help_request_follow_up(help_request, context: SchoolContext.current)
    cohort = help_request.cohort
    unless SchoolContext.enabled?
      owner = help_request.owner
      owner = nil unless owner&.staff? && owner.archived_at.nil? && owner.can_teach_cohort?(cohort)
      return (owner ? [ owner ] : LegacyCsgMembership.cohort_staff_recipients(cohort).to_a)
        .reject { |user| user.id == help_request.student_id }
    end

    school_id = context&.school_id || help_request.school_id || cohort&.school_id
    return [] unless school_id && help_request.school_id == school_id

    owner = help_request.owner
    if owner && SupportStaffAccess.can_teach_cohort?(owner, cohort)
      owner.id == help_request.student_id ? [] : [ owner ]
    else
      self.for(cohort: cohort, role: :staff, context: context).where.not(id: help_request.student_id).to_a
    end
  end

  def notify_submission_created(submission, context: SchoolContext.current)
    unless SchoolContext.enabled?
      SubmissionNotificationJob.perform_later("created", submission.id, submission.created_at.iso8601(6))
      return
    end

    recipients = self.for(cohort: submission.enrollment&.cohort, role: :staff, context: context)
    # TODO(hafa-w2-pr6): route through slice 6's school-bound SubmissionNotificationJob envelope.
    if NotificationDeliveryService.respond_to?(:submission_created_for_school)
      NotificationDeliveryService.submission_created_for_school(
        school_id: submission.school_id,
        submission: submission,
        recipients: recipients,
        event_at: submission.created_at
      )
    end
  end

  def notify_submission_graded(submission, redo_email: false, context: SchoolContext.current)
    unless SchoolContext.enabled?
      if redo_email
        NotificationEmailService.send_redo_notification(user: submission.user, submission: submission, feedback: submission.feedback)
      end
      SubmissionNotificationJob.perform_later("graded", submission.id, submission.graded_at.iso8601(6))
      return
    end

    school_id = context&.school_id || submission.school_id
    return unless school_id && submission.school_id == school_id
    return unless SupportStaffAccess.student_in_school?(submission.user, school_id: school_id)

    # TODO(hafa-w2-pr6): route through slice 6's school-bound notification and redo email delivery contract.
    if NotificationDeliveryService.respond_to?(:submission_graded_for_school)
      NotificationDeliveryService.submission_graded_for_school(
        school_id: school_id,
        submission: submission,
        recipient: submission.user,
        redo_email: redo_email,
        event_at: submission.graded_at
      )
    end
  end

  def notify_help_request_created(help_request, context: SchoolContext.current)
    unless SchoolContext.enabled?
      NotificationDeliveryService.help_request_created(help_request)
      return
    end

    recipients = self.for(cohort: help_request.cohort, role: :staff, context: context)
    # TODO(hafa-w2-pr6): route through slice 6's school-scoped NotificationDeliveryService.help_request_created_for_school.
    if NotificationDeliveryService.respond_to?(:help_request_created_for_school)
      NotificationDeliveryService.help_request_created_for_school(
        school_id: help_request.school_id,
        help_request: help_request,
        recipients: recipients
      )
    end
  end

  def notify_help_request_changed(help_request, reply: nil, context: SchoolContext.current)
    unless SchoolContext.enabled?
      NotificationDeliveryService.help_request_changed(help_request, reply: reply)
      return
    end

    school_id = context&.school_id || help_request.school_id
    return unless school_id && help_request.school_id == school_id

    # TODO(hafa-w2-pr6): route through slice 6's school-scoped NotificationDeliveryService.help_request_changed_for_school.
    if NotificationDeliveryService.respond_to?(:help_request_changed_for_school)
      NotificationDeliveryService.help_request_changed_for_school(
        school_id: school_id,
        help_request: help_request,
        recipient: help_request.student,
        reply: reply
      )
    end
  end

  def notify_help_request_followed_up(help_request, reply:, context: SchoolContext.current)
    unless SchoolContext.enabled?
      NotificationDeliveryService.help_request_followed_up(help_request, reply: reply)
      return
    end

    recipients = for_help_request_follow_up(help_request, context: context)
    # TODO(hafa-w2-pr6): route through slice 6's school-scoped NotificationDeliveryService.help_request_followed_up_for_school.
    if NotificationDeliveryService.respond_to?(:help_request_followed_up_for_school)
      NotificationDeliveryService.help_request_followed_up_for_school(
        school_id: help_request.school_id,
        help_request: help_request,
        reply: reply,
        recipients: recipients
      )
    end
  end

  def notify_help_request_canceled(help_request, context: SchoolContext.current)
    unless SchoolContext.enabled?
      NotificationDeliveryService.help_request_canceled(help_request)
      return
    end

    school_id = context&.school_id || help_request.school_id
    return unless school_id && help_request.school_id == school_id

    # TODO(hafa-w2-pr6): route through slice 6's school-scoped NotificationDeliveryService.help_request_canceled_for_school.
    if NotificationDeliveryService.respond_to?(:help_request_canceled_for_school)
      NotificationDeliveryService.help_request_canceled_for_school(
        school_id: school_id,
        help_request: help_request
      )
    end
  end

  def notify_intervention_assigned(intervention, context: SchoolContext.current)
    unless SchoolContext.enabled?
      NotificationDeliveryService.intervention_assigned(intervention)
      return
    end

    school_id = context&.school_id || intervention.school_id
    return unless school_id && intervention.school_id == school_id && intervention.owner_valid?

    # TODO(hafa-w2-pr6): route through slice 6's school-scoped NotificationDeliveryService.intervention_assigned_for_school.
    if NotificationDeliveryService.respond_to?(:intervention_assigned_for_school)
      NotificationDeliveryService.intervention_assigned_for_school(
        school_id: school_id,
        intervention: intervention,
        recipient: intervention.owner
      )
    end
  end

  def notify_private_meeting_event(event, booking:, actor:, action:, context: SchoolContext.current)
    unless SchoolContext.enabled?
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
      NotificationDeliveryService.system_notice(event, notifications)
      return
    end

    school_id = context&.school_id || booking.school_id
    return unless school_id && booking.school_id == school_id

    recipients = [ booking.student, booking.instructor ].uniq.reject { |recipient| recipient.id == actor.id }
      .select { |recipient| SchoolMembership.active.where(school_id: school_id, user_id: recipient.id).exists? }
    # TODO(hafa-w2-pr6): route through slice 6's school-scoped NotificationDeliveryService.private_meeting_event_for_school.
    if NotificationDeliveryService.respond_to?(:private_meeting_event_for_school)
      NotificationDeliveryService.private_meeting_event_for_school(
        school_id: school_id,
        event: event,
        booking: booking,
        actor: actor,
        action: action,
        recipients: recipients
      )
    end
  end
end
