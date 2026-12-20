class NotificationDeliveryService
  ATTENDANCE_PUSH_COPY = { title: "Attendance update", body: "Open the app to see the attendance follow-up." }.freeze

  # Push uses safe display text while the authenticated in-app notice keeps the details.
  def self.redact_attendance_push_copy(notifications)
    notifications.each { |notice| notice.assign_attributes(ATTENDANCE_PUSH_COPY) }
  end

  def self.system_notice(record, notifications)
    PushNotificationJob.perform_later(record.class.name, record.id, notifications.map(&:id)) if notifications.any?
  end

  def self.announcement_published(announcement, push: false, async: true)
    new.announcement_published(announcement, push: push, async: async)
  end

  def self.message_created(message, push: false)
    new.message_created(message, push: push)
  end

  def self.submission_created(submission, push: true, event_at: submission.created_at, school_id: nil)
    new.submission_created(submission, push: push, event_at: event_at, school_id: school_id)
  end

  def self.submission_graded(submission, push: true, event_at: submission.graded_at || Time.current, school_id: nil)
    new.submission_graded(submission, push: push, event_at: event_at, school_id: school_id)
  end

  def self.help_request_created(help_request, push: true)
    new.help_request_created(help_request, push: push)
  end

  # Acknowledged, replied to (`reply:` kept the request open) or resolved.
  # One in-app notification per learner per request, updated in place, and
  # one push per call.
  def self.help_request_changed(help_request, push: true, reply: nil)
    new.help_request_changed(help_request, push: push, reply: reply)
  end

  # The learner followed up in the thread after a staff reply.
  def self.help_request_followed_up(help_request, reply:, push: true)
    new.help_request_followed_up(help_request, reply: reply, push: push)
  end

  # Staff open the exact request with its cohort and student (L-3.7), as submissions do.
  def self.staff_help_request_path(help_request)
    RecordDestination.to_web_path(RecordDestination.build(kind: "help_request", id: help_request.id, context: { cohort_id: help_request.cohort_id, student_id: help_request.student_id }))
  end

  # Admin alerts (L-3.5). Runs from AdminAlertJob, after the record's transaction commits.
  def self.admin_alert(record, push: true)
    new.admin_alert(record, push: push)
  end

  # Use stamped ownership first. Legacy purchases fall back to their cohort
  # and legacy message reports fall back to their message. Person-only reports
  # without a school fail closed in background jobs until backfill.
  def self.admin_alert_school_id(record)
    school_id = record.try(:school_id) ||
      (record.course_purchase&.cohort&.school_id || School::CSG_ID if record.is_a?(CoursePaymentEvent)) ||
      (record.cohort&.school_id if record.is_a?(CoursePurchase)) ||
      (record.message.try(:school_id) if record.is_a?(ContentReport)) ||
      SchoolContext.current&.school_id
    SchoolContext.required(school_id, "NotificationDeliveryService.admin_alert_school_id")
  end

  def self.help_request_canceled(help_request)
    new.help_request_canceled(help_request)
  end

  def self.intervention_assigned(intervention, push: true)
    new.intervention_assigned(intervention, push: push)
  end

  def self.attendance_escalation(intervention, urgent_update: false, notify_observers: false)
    new.attendance_escalation(intervention, urgent_update: urgent_update, notify_observers: notify_observers)
  end

  def self.intervention_follow_up_due(intervention, push: true)
    new.intervention_follow_up_due(intervention, push: push)
  end

  # Review requests, reviews and comments on a file in a student's folder.
  # In-app only; one row per person per file, refreshed and marked unread.
  # The copy never holds a file title or comment text: the item is private,
  # comments can be deleted, and notifications are cached on devices. The
  # path opens the item for anyone who can still see it.
  def self.cohort_file_review_requested(file, actor:, new_version: false)
    title = new_version ? "Updated file ready for review" : "File ready for review"
    body = new_version ? "#{actor.full_name} uploaded a new version for review." : "#{actor.full_name} asked for a review."
    new.cohort_file_to_staff(file, actor: actor, title: title, body: body)
  end

  def self.cohort_file_reviewed(file, actor:)
    new.cohort_file_to_student(file, actor: actor, title: "File reviewed", body: "Your instructor reviewed a file in your folder.")
  end

  def self.cohort_file_commented(comment)
    file = comment.cohort_file
    if comment.user.student?
      return new.cohort_file_to_staff(file, actor: comment.user, title: "New file comment", body: "#{comment.user.full_name} commented on a file in their folder.")
    end

    new.cohort_file_to_student(file, actor: comment.user, title: "New file comment", body: "A new comment was added in your files.")
  end

  # Seam for PR #411 DriveNotificationDispatch: writes school-scoped file
  # notifications strictly to active members of `school_id` (excluding actor).
  def self.cohort_file_for_school(school_id:, file:, actor:, recipients:, title:, body:, path:)
    new.cohort_file_for_school(school_id: school_id, file: file, actor: actor, recipients: recipients, title: title, body: body, path: path)
  end

  ANNOUNCEMENT_BATCH_SIZE = 100
  ANNOUNCEMENT_INLINE_LIMIT = 50

  # Persist the intent in the caller's publish transaction. Only a bounded
  # small audience is written here; larger audiences run on the async adapter
  # even when ordinary jobs use inline. The tick recovers a lost async enqueue.
  def announcement_published(announcement, push: false, async: true)
    return [] unless announcement.published?
    return [] unless SchoolContext.enabled? || announcement.legacy_csg?

    ids = announcement.recipients.reorder(:id).pluck(:id)
    announcement.update_columns(fanout_requested_at: announcement.fanout_requested_at || Time.current, fanout_recipient_ids: ids)
    if ids.size > ANNOUNCEMENT_INLINE_LIMIT
      if async
        AnnouncementFanoutJob.perform_later(announcement.id)
      else
        ScheduledAnnouncementPublisher.fanout_after_commit(announcement.id)
      end
      return []
    end

    notification_ids = ids.empty? ? [] : insert_announcement_notifications(announcement, ids)
    announcement.update_columns(fanout_settled_at: Time.current, fanout_recipient_ids: [])
    PushNotificationJob.perform_later("Announcement", announcement.id, notification_ids) if push
    notification_ids
  end

  # Called only under a short announcement lock by AnnouncementFanoutJob.
  # An INSERT and its cursor commit together; retrying either side of a crash
  # cannot skip a recipient or reset an existing notification's read state.
  def announcement_batch(announcement, ids)
    insert_announcement_notifications(announcement, ids) if ids.any?
  end

  def message_created(message, push: false)
    return [] if message.deleted?

    destination = message.destination
    if SchoolContext.enabled?
      return [] if message.school_id.nil? || destination.nil? || destination.school_id != message.school_id
    end
    recipients = (SchoolContext.enabled? ? destination.recipients(context: nil) : destination.recipients).to_a
    mentioned_user_ids = mentioned_user_ids_for(message, recipients)
    channel_mention = channel_mention?(message)
    muted_scope = MessagePreference.where(target: destination, muted: true)
    muted_scope = muted_scope.where(school_id: message.school_id) if SchoolContext.enabled? && message.school_id.present?
    muted_user_ids = muted_scope
      .pluck(:user_id)
      .index_with(true)

    notifications = recipients.filter_map do |user|
      next if user.id == message.author_id
      next if UserBlock.between(message.author_id, user.id).exists?
      next if muted_user_ids.key?(user.id) && !mentioned_user_ids.include?(user.id) && !channel_mention

      message_notification_for(
        user,
        message,
        mentioned: mentioned_user_ids.include?(user.id),
        channel_mention: channel_mention
      )
    end

    notification_ids = notifications.map(&:id)
    mention_email_skip_user_ids = []
    push_not_started = nil
    if push && notifications.any?
      begin
        enqueue_message_push(message, notification_ids)
      rescue PushDeliveryNotStarted => error
        # Inline, the push ran here and its deadline left some notifications
        # unsent (their claims are released). Send the emails first, then let
        # the stage fail so the sender's replay pushes the rest.
        push_not_started = error
      end
    end
    if message.direct_message? && notifications.any?
      MessageNotificationEmailJob.perform_later(message.id, notification_ids)
      # The generic DM job owns preference checks and delivery for every DM
      # recipient, so mentioned participants must never enter the mention path.
      mention_email_skip_user_ids = mentioned_user_ids
    end
    MessageMentionEmailJob.perform_later(message.id, mentioned_user_ids, mention_email_skip_user_ids) if mentioned_user_ids.any?
    raise push_not_started if push_not_started

    notifications
  end

  def submission_created(submission, push: true, event_at: submission.created_at, school_id: nil)
    sid = SchoolContext.enabled? ? (school_id || submission.school_id) : nil
    return [] if SchoolContext.enabled? && (sid.nil? || submission.school_id != sid)

    path = staff_submission_path(submission)
    lesson = submission.content_block.lesson
    block_label = submission.content_block.title.presence || (lesson&.title.present? ? lesson.numbered_title : "an exercise")
    notifications = staff_for_cohort(submission.enrollment&.cohort, school: sid).find_each.filter_map do |staff|
      notification, claimed = submission_notification_for(
        staff,
        submission,
        actor: submission.user,
        title: "#{submission.user.full_name} submitted #{block_label}",
        body: "#{lesson.numbered_title} · Attempt #{submission.num_submissions}",
        path: path,
        event_at: event_at,
        school_id: sid
      )
      notification if claimed
    end
    enqueue_submission_push(submission, notifications) if push
    notifications
  end

  def submission_graded(submission, push: true, event_at: submission.graded_at || Time.current, school_id: nil)
    sid = SchoolContext.enabled? ? (school_id || submission.school_id) : nil
    if SchoolContext.enabled?
      return [] unless sid.present? && submission.school_id == sid && SchoolRecipients.eligible?(school: sid, user: submission.user)
    end

    reviewer = submission.grader&.full_name || "#{SchoolBranding.for_notification_school(sid).abbreviation} staff"
    lesson = submission.content_block.lesson
    block_label = submission.content_block.title.presence || (lesson&.title.present? ? lesson.numbered_title : "your exercise")
    title = if submission.grade == "R"
      "#{reviewer} requested a redo on #{block_label}"
    else
      "#{reviewer} graded #{block_label}: #{Submission.grade_label(submission.grade)}"
    end
    body = submission.feedback.presence || lesson.numbered_title
    notification, claimed = submission_notification_for(
      submission.user,
      submission,
      actor: submission.grader,
      title: title,
      body: body,
      path: LearningDestination.submission(submission),
      event_at: event_at,
      school_id: sid,
      force: sid.present?
    )
    return [] unless notification

    if push && claimed
      if sid
        PushNotificationJob.perform_later("Submission", submission.id, [ notification.id ],
          school_id: sid, grade_version: event_at.iso8601(6))
      else
        enqueue_submission_push(submission, [ notification ])
      end
    end
    [ notification ]
  end

  def help_request_created(help_request, push: true)
    sid = SchoolContext.enabled? ? help_request.school_id : nil
    return [] if SchoolContext.enabled? && sid.nil?

    notifications = staff_for_cohort(help_request.cohort, school: sid).find_each.filter_map do |staff|
      help_request_notification_for(
        staff,
        help_request,
        actor: help_request.student,
        title: help_request.urgency_urgent? ? "#{help_request.student.full_name} needs urgent help" : "#{help_request.student.full_name} asked for help",
        body: [ help_request.cohort&.name, help_request_context_label(help_request) ].compact_blank.join(" · "),
        path: self.class.staff_help_request_path(help_request),
        school_id: sid
      )
    end
    PushNotificationJob.perform_later("HelpRequest", help_request.id, notifications.map(&:id)) if push && notifications.any?
    notifications
  end

  def help_request_changed(help_request, push: true, reply: nil)
    sid = SchoolContext.enabled? ? help_request.school_id : nil
    close_staff_help_notifications(help_request, school_id: sid) if help_request.status_resolved?
    if SchoolContext.enabled?
      return [] unless sid.present? && SchoolRecipients.eligible?(school: sid, user: help_request.student)
    end

    staff_name = help_request.owner&.full_name.presence || "Your instructor"
    context_label = help_request_context_label(help_request)
    title, body = if help_request.status_resolved?
      [ "Help request resolved", "Review the response for #{context_label}" ]
    elsif reply
      [ "#{staff_name} replied to your help request", "Read the reply about #{context_label}" ]
    else
      [ "Instructor acknowledged your request", "#{staff_name} is taking a look" ]
    end
    notification = help_request_notification_for(
      help_request.student,
      help_request,
      actor: help_request.owner,
      title: title,
      body: body,
      path: LearningDestination.help_request(help_request),
      school_id: sid
    )
    return [] unless notification
    PushNotificationJob.perform_later("HelpRequest", help_request.id, [ notification.id ]) if push
    [ notification ]
  end

  # The owner hears about it while they still teach the cohort; otherwise
  # (no owner, archived, or reassigned) every current staff member on it.
  # Each one's request notification is updated in place and marked unread.
  def help_request_followed_up(help_request, reply:, push: true)
    sid = SchoolContext.enabled? ? help_request.school_id : nil
    return [] if SchoolContext.enabled? && sid.nil?

    owner = help_request.owner
    owner_ok = if SchoolContext.enabled?
      owner && SupportStaffAccess.can_teach_cohort?(owner, help_request.cohort)
    else
      owner&.staff? && owner.archived_at.nil? && owner.can_teach_cohort?(help_request.cohort)
    end
    owner = nil unless owner_ok
    recipients = (owner ? [ owner ] : staff_for_cohort(help_request.cohort, school: sid).to_a).reject { |user| user.id == help_request.student_id }
    notifications = recipients.filter_map do |staff|
      help_request_notification_for(
        staff,
        help_request,
        actor: reply.author,
        title: "#{help_request.student.full_name} followed up on their help request",
        body: [ help_request.cohort&.name, help_request_context_label(help_request) ].compact_blank.join(" · "),
        path: self.class.staff_help_request_path(help_request),
        school_id: sid
      )
    end
    PushNotificationJob.perform_later("HelpRequest", help_request.id, notifications.map(&:id)) if push && notifications.any?
    notifications
  end

  def help_request_canceled(help_request)
    sid = SchoolContext.enabled? ? help_request.school_id : nil
    close_staff_help_notifications(help_request, school_id: sid)
    scope = help_request.notifications.where(user: help_request.student)
    scope = scope.where(school_id: sid) if sid.present?
    scope.update_all(read_at: Time.current, updated_at: Time.current)
  end

  def intervention_assigned(intervention, push: true)
    return [] if intervention.trigger_type_attendance? && intervention.owner_id == intervention.enrollment.user_id
    return [] unless intervention.owner_valid?

    sid = SchoolContext.enabled? ? intervention.school_id : nil
    if SchoolContext.enabled?
      return [] unless sid.present? && SchoolRecipients.eligible?(school: sid, user: intervention.owner, roles: SchoolRecipients::STAFF_ROLES)
    end

    notification = intervention_notification_for(
      intervention,
      title: "Follow up with #{intervention.enrollment.user.full_name}",
      body: intervention.trigger_type.humanize,
      actor: intervention.created_by,
      school_id: sid
    )
    return [] unless notification
    PushNotificationJob.perform_later("Intervention", intervention.id, [ notification.id ]) if push
    [ notification ]
  end

  def attendance_escalation(intervention, urgent_update:, notify_observers:)
    enrollment = intervention.enrollment
    school_id = intervention.school_id
    recipients = SchoolRecipients.cohort_staff(cohort: enrollment.cohort, school: school_id, exclude: enrollment.user_id)
    owner_eligible = recipients.exists?(id: intervention.owner_id)
    recipients = recipients.where(id: intervention.owner_id) if urgent_update && owner_eligible
    name = AttendanceRosterNames.for([ enrollment ], school_id: (school_id if SchoolContext.enabled?)).fetch(enrollment.id)
    title = "#{intervention.severity_urgent? ? 'Urgent attendance' : 'Attendance'} follow-up for #{name}"
    body = "#{intervention.evidence_snapshot.fetch('absences')} missed classes"
    staff_notices = recipients.find_each.filter_map do |user|
      attendance_notification_for(intervention, user, title, body, "/admin/interventions/#{intervention.id}")
    end
    if notify_observers && SchoolContext.enabled?
      observers = SchoolMembership.active.observer.where(school_id: school_id).select(:user_id)
      path = "/cohorts/#{enrollment.cohort_id}/attendance/learners/#{enrollment.id}"
      User.not_archived.where(id: observers).where.not(id: enrollment.user_id).find_each do |observer|
        attendance_notification_for(intervention, observer, title, body, path)
      end
    end
    staff_notices.select! { |notice| notice.user_id == intervention.owner_id } if owner_eligible
    NotificationDeliveryService.system_notice(intervention, staff_notices)
  end

  def intervention_follow_up_due(intervention, push: true)
    return [] if intervention.trigger_type_attendance? && intervention.owner_id == intervention.enrollment.user_id
    return [] unless intervention.owner_valid?

    sid = SchoolContext.enabled? ? intervention.school_id : nil
    if SchoolContext.enabled?
      return [] unless sid.present? && SchoolRecipients.eligible?(school: sid, user: intervention.owner, roles: SchoolRecipients::STAFF_ROLES)
    end

    notification = intervention_notification_for(
      intervention,
      title: "Follow-up due for #{intervention.enrollment.user.full_name}",
      body: intervention.trigger_type.humanize,
      actor: nil,
      school_id: sid
    )
    return [] unless notification
    PushNotificationJob.perform_later("Intervention", intervention.id, [ notification.id ]) if push
    [ notification ]
  end

  # One notification per current admin (never the person who caused it). The
  # unique (notifiable, user) index makes a repeat call a no-op, and only rows
  # created by this call are pushed, so a replay never alerts anyone twice.
  def admin_alert(record, push: true)
    alert = admin_alert_content(record)
    return [] unless alert

    admins = if SchoolContext.enabled? && (record.is_a?(DataDeletionRequest) ||
        (record.is_a?(CoursePaymentEvent) && record.owner_alert?))
      User.where(id: PlatformOwner.user&.id)
    elsif SchoolContext.enabled? && record.is_a?(CoursePurchase) && record.fulfillment_needs_attention?
      school_id = record.school_id
      record.fulfillment_alert_recipients
    elsif SchoolContext.enabled?
      school_id = self.class.admin_alert_school_id(record)
      SchoolRecipients.admins(school: school_id)
    else
      LegacyCsgMembership.staff_recipients(User.not_archived, roles: :admin)
    end
    created = admins.where.not(id: alert[:actor]&.id).find_each.filter_map do |admin|
      # Its own savepoint, so a duplicate never aborts a surrounding transaction.
      Notification.transaction(requires_new: true) do
        attributes = alert.except(:actor)
        attributes = attributes.merge(school_id: school_id) if school_id
        Notification.create!(notifiable: record, user: admin, actor: alert[:actor], **attributes)
      end
    rescue ActiveRecord::RecordNotUnique
      nil
    end
    PushNotificationJob.perform_later(record.class.name, record.id, created.map(&:id)) if push && created.any?
    created
  end

  def cohort_file_to_staff(file, actor:, title:, body:)
    path = "/admin/cohorts/#{file.cohort_id}?tab=files&student=#{file.student_id}&file=#{file.id}"
    staff_for_cohort(file.cohort).where.not(id: actor.id).find_each.map do |staff|
      cohort_file_notification_for(staff, file, actor: actor, title: title, body: body, path: path)
    end
  end

  # Only a student who can act on the item now: active, not paused or ended.
  def cohort_file_to_student(file, actor:, title:, body:)
    return [] unless file.student_folder_item? && file.student_id != actor.id
    return [] unless Enrollment.active.exists?(cohort_id: file.cohort_id, user_id: file.student_id)

    [ cohort_file_notification_for(file.student, file, actor: actor, title: title, body: body, path: "/resources?cohort_id=#{file.cohort_id}&file=#{file.id}") ]
  end

  def cohort_file_for_school(school_id:, file:, actor:, recipients:, title:, body:, path:)
    return [] unless school_id

    eligible = SchoolRecipients.internal(school: school_id, users: recipients, exclude: actor)
    eligible.find_each.map do |recipient|
      cohort_file_notification_for(recipient, file, actor: actor, title: title, body: body, path: path, school_id: school_id)
    end
  end

  private

  def admin_alert_content(record)
    case record
    when ContentReport
      subject = record.message_id ? "a message from #{record.reported_user.full_name}" : record.reported_user.full_name
      {
        actor: record.reporter, notification_type: :content_report,
        title: "#{record.reporter.full_name} reported #{subject}",
        body: "Reason: #{record.reason.humanize}",
        path: RecordDestination.to_web_path(RecordDestination.build(kind: "content_report", id: record.id))
      }
    when DataDeletionRequest
      return unless record.status_pending?

      {
        actor: record.user, notification_type: :data_deletion_request,
        title: "#{record.user.full_name} asked to delete their account",
        body: "Review the request in Safety before anything is deleted.",
        path: RecordDestination.to_web_path(RecordDestination.build(kind: "deletion_request", id: record.id))
      }
    when CoursePaymentEvent
      purchase = record.course_purchase
      {
        actor: nil, notification_type: :course_purchase,
        title: purchase ? "Review course purchase ##{purchase.id}" : "Review a course payment",
        body: record.message,
        path: purchase ? "/admin/offerings/#{purchase.cohort_id}" : "/admin"
      }
    when CoursePurchase
      return unless record.status == "paid"

      if SchoolContext.enabled? && record.fulfillment_needs_attention?
        return {
          actor: nil, notification_type: :course_purchase,
          title: "Paid checkout needs attention",
          body: "Purchase ##{record.id} was paid but access could not be granted. #{record.fulfillment_instruction}",
          path: "/admin"
        }
      end

      sold = record.sold_terms
      price = record.price_cents && ActiveSupport::NumberHelper.number_to_currency(record.price_cents / 100.0)
      access = if sold[:course_delivery] == "guided" && sold[:guided_access_ends_on].present?
        "access through #{sold[:guided_access_ends_on].strftime('%b %-d, %Y')}"
      elsif sold[:access_months]
        "#{sold[:access_months]} #{"month".pluralize(sold[:access_months])} of access"
      end
      over_cap = if record.over_capacity?
        limit = record.cohort.seat_limit
        limit ? "Over capacity (#{record.cohort.seats_taken}/#{limit} seats) — review enrollment" : "Over capacity — review enrollment"
      end
      access_ended = if record.fulfilled_after_access_end?
        "Fixed access window ended before settlement — review or extend enrollment"
      end
      title = if record.over_capacity? && record.fulfilled_after_access_end?
        "Over capacity & access ended: #{record.user.full_name} bought #{record.cohort.name}"
      elsif record.over_capacity?
        "Over capacity: #{record.user.full_name} bought #{record.cohort.name}"
      elsif record.fulfilled_after_access_end?
        "Access window ended: #{record.user.full_name} bought #{record.cohort.name}"
      else
        "#{record.user.full_name} bought #{record.cohort.name}"
      end
      {
        actor: record.user, notification_type: :course_purchase,
        title: title,
        body: [ over_cap, access_ended, price, access ].compact.join(" · ").presence,
        path: RecordDestination.to_web_path(RecordDestination.build(kind: "student", id: record.user_id, context: { cohort_id: record.cohort_id }))
      }
    end
  end

  def staff_for_cohort(cohort, school: nil)
    if SchoolContext.enabled?
      sid = SchoolRecipients.school_id_for(school) || cohort&.school_id || SchoolContext.current&.school_id
      return SchoolRecipients.admins(school: sid) unless cohort

      return SchoolRecipients.cohort_staff(school: sid, cohort: cohort)
    end

    LegacyCsgMembership.cohort_staff_recipients(cohort)
  end

  def enqueue_message_push(message, notification_ids)
    return if notification_ids.empty?

    # Recovery may enqueue this job more than once after a crash. The job's
    # per-provider attempt checkpoint is the durable deduplication boundary.
    PushNotificationJob.perform_later("Message", message.id, notification_ids)
  end

  def attendance_notification_for(intervention, user, title, body, path)
    support_notification_for(intervention, user, school_id: intervention.school_id, actor: intervention.created_by,
      notification_type: :intervention, title: title, body: body, path: path, read_at: nil)
  end

  def intervention_notification_for(intervention, title:, body:, actor:, school_id: nil)
    support_notification_for(intervention, intervention.owner, school_id: school_id, actor: actor,
      notification_type: :intervention, title: title, body: body, path: "/admin/interventions/#{intervention.id}", read_at: nil)
  end

  def close_staff_help_notifications(help_request, school_id: nil)
    scope = help_request.notifications
    if SchoolContext.enabled? && school_id.present?
      scope = scope.where(school_id: school_id, user_id: SchoolRecipients.staff(school: school_id).select(:id))
    else
      scope = scope.joins(:user).merge(User.where(role: %i[instructor admin]))
    end
    scope.update_all(read_at: Time.current, updated_at: Time.current)
  end

  def cohort_file_notification_for(user, file, actor:, title:, body:, path:, school_id: nil)
    # created_at is the event's time, also when an earlier row is reused, so
    # Notification.visible_to can hide events after a learner's pause; marking
    # it read never moves it.
    now = Time.current
    attributes = { actor: actor, notification_type: :cohort_file, title: title, body: body, path: path, read_at: nil, created_at: now, updated_at: now }
    Notification.transaction(requires_new: true) do
      notification = Notification.find_or_initialize_by(notifiable: file, user: user)
      notification.school_id = school_id if notification.new_record? && SchoolContext.enabled? && school_id.present?
      notification.update!(attributes)
      notification
    end
  rescue ActiveRecord::RecordNotUnique
    existing = Notification.find_by!(notifiable: file, user: user)
    existing.update!(attributes)
    existing
  end

  def help_request_notification_for(user, help_request, actor:, title:, body:, path:, school_id: nil)
    support_notification_for(help_request, user, school_id: school_id, actor: actor,
      notification_type: :help_request, title: title, body: body, path: path, read_at: nil)
  end

  def support_notification_for(record, user, school_id:, **attributes)
    return if school_id && record.school_id != school_id

    notices = Notification.where(notifiable: record, user: user)
    Notification.transaction(requires_new: true) do
      notification = notices.lock.first
      if notification
        update_support_notification(notification, attributes, school_id: school_id)
      else
        new_attributes = school_id ? attributes.merge(school_id: school_id) : attributes
        notices.create!(new_attributes)
      end
    end
  rescue ActiveRecord::RecordNotUnique
    notification = notices.first!
    notification.with_lock { update_support_notification(notification, attributes, school_id: school_id) }
  end

  def update_support_notification(notification, attributes, school_id:)
    return if school_id && notification.school_id.present? && notification.school_id != school_id

    if school_id && notification.school_id.nil?
      Notification.where(id: notification.id, school_id: nil).update_all(school_id: school_id)
      notification.reload
    end
    notification.update!(attributes)
    notification
  end

  def submission_notification_for(user, submission, actor:, title:, body:, path:, event_at:, school_id: nil, force: false)
    notification = Notification.find_or_initialize_by(notifiable: submission, user: user)
    notification.school_id = school_id if notification.new_record? && SchoolContext.enabled? && school_id.present?
    attributes = {
      actor: actor,
      notification_type: :submission,
      title: title,
      body: body,
      path: path,
      read_at: nil
    }
    return create_submission_notification(notification, attributes) if notification.new_record?

    update_submission_notification(notification, attributes, event_at, school_id: school_id, force: force)
  rescue ActiveRecord::RecordNotUnique
    existing = Notification.find_by!(notifiable: submission, user: user)
    update_submission_notification(existing, attributes, event_at, school_id: school_id, force: force)
  end

  def create_submission_notification(notification, attributes)
    notification.assign_attributes(attributes)
    notification.save!
    [ notification, true ]
  end

  def update_submission_notification(notification, attributes, event_at, school_id:, force:)
    claimed = false
    notification.with_lock do
      if school_id
        return [ nil, false ] if notification.school_id && notification.school_id != school_id

        # This unique row may predate activation. Its submission and recipient
        # have both been resolved in this school before we claim it.
        if notification.legacy_push_retirement_reason && event_at > notification.updated_at
          notification.reopen_legacy_push!(school_id: school_id)
        elsif notification.school_id.nil?
          Notification.where(id: notification.id, school_id: nil).update_all(school_id: school_id)
          notification.reload
        end
      end
      next if !force && notification.updated_at >= event_at

      notification.update!(attributes)
      claimed = true
    end
    [ notification, claimed ]
  end

  def enqueue_submission_push(submission, notifications)
    return if notifications.empty?

    PushNotificationJob.perform_later("Submission", submission.id, notifications.map(&:id))
  end

  # One INSERT for a batch of recipients. insert_all skips model callbacks
  # and validations, so this sets what Notification#create would: the
  # timestamps and the email provenance marker (ProviderEmailProvenance's
  # before_create). Notification has no after-create callbacks or broadcasts.
  # Recipients already notified conflict on the unique index and are left
  # as they are; their ids are looked up only when that happens.
  def insert_announcement_notifications(announcement, user_ids)
    now = Time.current
    email_application = ProviderEmailProvenance.marker
    rows = user_ids.map do |user_id|
      row = {
        user_id: user_id,
        notifiable_type: "Announcement",
        notifiable_id: announcement.id,
        actor_id: announcement.author_id,
        notification_type: Notification.notification_types[:announcement],
        title: announcement.title,
        body: announcement.body,
        path: "/announcements/#{announcement.id}",
        email_application: email_application,
        created_at: now,
        updated_at: now
      }
      row[:school_id] = announcement.school_id if SchoolContext.enabled? && announcement.school_id.present?
      row
    end
    inserted = Notification.insert_all(rows, unique_by: :index_notifications_unique_source_per_user, returning: %w[id user_id], record_timestamps: false)
    ids_by_user = inserted.rows.to_h { |id, user_id| [ user_id, id ] }
    missing = user_ids - ids_by_user.keys
    ids_by_user.merge!(Notification.where(notifiable: announcement, user_id: missing).pluck(:user_id, :id).to_h) if missing.any?
    user_ids.filter_map { |user_id| ids_by_user[user_id] }
  end

  def message_notification_for(user, message, mentioned: false, channel_mention: false)
    Notification.find_or_create_by!(notifiable: message, user: user) do |notification|
      notification.school_id = message.school_id if SchoolContext.enabled? && message.school_id.present?
      notification.actor = message.author
      notification.notification_type = message.direct_message? ? :direct_message : :message
      notification.title = message_notification_title(message, mentioned: mentioned, channel_mention: channel_mention)
      notification.body = message_notification_body(message, mentioned: mentioned, channel_mention: channel_mention)
      notification.path = message.direct_message? ? "/messages/dm/#{message.direct_conversation_id}" : "/messages/#{message.channel_id}"
    end
  rescue ActiveRecord::RecordNotUnique
    Notification.find_by!(notifiable: message, user: user)
  end

  def message_notification_title(message, mentioned: false, channel_mention: false)
    return message.author.full_name if message.direct_message?
    return "#{message.author.full_name} mentioned you in ##{message.channel.name}" if mentioned
    return "#{message.author.full_name} used @everyone in ##{message.channel.name}" if channel_mention

    "#{message.author.full_name} in ##{message.channel.name}"
  end

  def staff_submission_path(submission)
    enrollment = submission.enrollment
    base_path = "/admin/submissions/#{submission.id}"
    return base_path unless enrollment

    "#{base_path}?cohort_id=#{enrollment.cohort_id}&student_id=#{submission.user_id}"
  end

  def help_request_context_label(help_request)
    label = help_request.context_label.to_s.strip
    return label if label.blank?
    return label unless help_request.context_type == "lesson" && help_request.context_id.present?

    prefix = "#{help_request.context_id} · "
    label.start_with?(prefix) ? label : "#{prefix}#{label}"
  end

  def message_notification_body(message, mentioned: false, channel_mention: false)
    body = message.body.to_s.strip
    return "Mentioned you: #{body}".truncate(180) if mentioned && body.present?
    return "@everyone: #{body}".truncate(180) if channel_mention && body.present?
    return body.truncate(180) if body.present?

    attachment_count = message.message_attachments.size
    return "Sent an attachment" if attachment_count == 1
    return "Sent #{attachment_count} attachments" if attachment_count > 1

    "Sent a message"
  end

  def channel_mention?(message)
    MessageMentions.channel_mention?(message)
  end

  def mentioned_user_ids_for(message, recipients)
    MessageMentions.user_ids_for(message, recipients)
  end
end
