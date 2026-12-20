class PushNotificationJob < ApplicationJob
  queue_as :default

  discard_on ActiveJob::DeserializationError

  attr_writer :clock

  def perform(notifiable_type, notifiable_id, notification_ids, school_id: nil, grade_version: nil, grade_intent_id: nil)
    notifiable = notifiable_type.safe_constantize&.find_by(id: notifiable_id)
    if SchoolContext.enabled?
      notifications = Notification.where(id: notification_ids, notifiable_type: notifiable_type, notifiable_id: notifiable_id)
      LegacyPushSettlement.run(notifications, apply: true)
      notifications = LegacyPushSettlement.delivery_scope(notifications)
      unless grade_version || grade_intent_id
        # Older queued jobs reference only the row ID. A later occurrence can
        # reuse that row, but it cannot make an already retired job deliverable.
        notifications = notifications.where("legacy_push_retirement_audit IS NULL OR (legacy_push_retirement_audit->>'reopened_at')::timestamptz <= ?", enqueued_at)
      end
    else
      return unless notifiable

      notifications = exclude_legacy_observers(Notification.where(id: notification_ids, notifiable: notifiable))
    end
    return unless notifiable

    if SchoolContext.enabled? && notifiable.respond_to?(:school_id) &&
        notifiable.school_id && !School.where(id: notifiable.school_id, slug: SchoolContext.active_slugs).exists?
      return
    end

    case notifiable
    when Announcement
      return unless valid_announcement_destination?(notifiable)

      unless notifiable.published?
        notifiable.with_lock do
          notifiable.update_columns(push_settled_at: Time.current) unless notifiable.published?
        end
        return
      end
      return if notifiable.fanout_requested_at && !notifiable.fanout_settled_at

      notifications = eligible_announcement_notifications(notifiable, notifications)
      # The push outbox (ScheduledAnnouncementPublisher): each recipient is
      # claimed per provider under the update's row lock before it is sent,
      # so a re-request after a crash, a retry, or two jobs at once push each
      # recipient at most once per provider.
      not_started = [
        deliver_claimed_push(WebPushNotificationService, :announcement_published, :web_push_attempted_notification_ids, notifiable, notifications),
        deliver_claimed_push(ExpoPushNotificationService, :announcement_published, :expo_push_attempted_notification_ids, notifiable, notifications)
      ].compact
      # Requests a provider never started stay unclaimed and unsettled; the
      # tick re-requests them after its grace period.
      settle_announcement_push(notifiable) if not_started.empty?
    when Message
      return if notifiable.deleted?
      if SchoolContext.enabled?
        return unless valid_message_destination?(notifiable)

        notifications = notifications.where(school_id: notifiable.school_id)
      end

      blocked_user_ids = UserBlock.related_user_ids(notifiable.author_id, notifications.pluck(:user_id))
      recipient_scope = SchoolContext.enabled? ? notifiable.destination.recipients(context: nil) : notifiable.destination.recipients
      notifications = notifications.where(user_id: recipient_scope.reorder(nil).select(:id)).where.not(user_id: blocked_user_ids)
      not_started = [
        deliver_message_push(WebPushNotificationService, :web_push_attempted_notification_ids, notifiable, notifications),
        deliver_message_push(ExpoPushNotificationService, :expo_push_attempted_notification_ids, notifiable, notifications)
      ].compact
      # Both providers have been attempted. Report the requests that never
      # started so the message's notification stage is not marked delivered:
      # the sender's replay (or recovery) runs this job again, and only the
      # released notifications are claimed and sent.
      raise not_started.first if not_started.one?
      raise PushDeliveryNotStarted.new(provider: "web_push+expo", notification_ids: not_started.flat_map(&:notification_ids)) if not_started.any?
    when LearnerNudge
      # Reminders (W9.3) use the same per-provider claim as announcements, on
      # the nudge's own outbox columns: a re-request after a crash, a retry or
      # two jobs at once push the learner at most once per provider.
      return if notifiable.push_settled_at || !notifiable.push_requested_at

      notifications = notifications.where(school_id: notifiable.school_id) if SchoolContext.enabled?
      evaluator = LearnerNudges.new(school_id: (notifiable.school_id if SchoolContext.enabled?))
      not_started = [
        deliver_nudge_push(WebPushNotificationService, :web_push_attempted_notification_ids, notifiable, notifications, evaluator),
        deliver_nudge_push(ExpoPushNotificationService, :expo_push_attempted_notification_ids, notifiable, notifications, evaluator)
      ].compact
      settle_nudge_push(notifiable) if not_started.empty?
    when PrivateMeetingBookingEvent, Enrollment
      notifications = eligible_school_notifications(notifiable, notifications)
      deliver(WebPushNotificationService, :system_notice, notifiable, notifications, notification_ids)
      deliver(ExpoPushNotificationService, :system_notice, notifiable, notifications, notification_ids)
    when Submission
      if grade_intent_id
        SubmissionGradeNotificationIntent.find_by(id: grade_intent_id)&.deliver_push!(notifiable, notification_ids)
        return
      end

      if school_id
        return unless SchoolContext.active_slugs.include?(School.where(id: school_id).pick(:slug)) &&
          notifiable.school_id == school_id && notifiable.graded_at&.iso8601(6) == grade_version &&
          notifiable.latest_attempt&.id == notifiable.id &&
          SchoolRecipients.eligible?(school: school_id, user: notifiable.user)

        notifications = notifications.where(school_id: school_id, user_id: notifiable.user_id)
      else
        notifications = eligible_school_notifications(notifiable, notifications)
      end
      # Grade feedback to the learner is an academic action addressed to one
      # person: like the grade intent's push and redo email, it is exempt
      # from the school's send hold and push budget (SendBudget, "exempt
      # mail"). Staff alerts about a new submission are not exempt.
      exempt = [ notifiable.user_id ]
      deliver(WebPushNotificationService, :submission_changed, notifiable, notifications, notification_ids, exempt_user_ids: exempt)
      deliver(ExpoPushNotificationService, :submission_changed, notifiable, notifications, notification_ids, exempt_user_ids: exempt)
    when HelpRequest
      notifications = eligible_school_notifications(notifiable, notifications)
      deliver(WebPushNotificationService, :help_request_changed, notifiable, notifications, notification_ids)
      deliver(ExpoPushNotificationService, :help_request_changed, notifiable, notifications, notification_ids)
    when Intervention
      notifications = if notifiable.trigger_type_attendance?
        enrollment = notifiable.enrollment
        staff = SchoolRecipients.cohort_staff(cohort: enrollment.cohort, school: notifiable.school_id, exclude: enrollment.user_id)
        eligible = eligible_school_notifications(notifiable, notifications).where(user_id: staff.select(:id))
        NotificationDeliveryService.redact_attendance_push_copy(eligible.to_a)
      else
        return unless notifiable.owner_valid?

        eligible_school_notifications(notifiable, notifications).where(user_id: notifiable.owner_id)
      end
      deliver(WebPushNotificationService, :intervention_changed, notifiable, notifications, notification_ids)
      deliver(ExpoPushNotificationService, :intervention_changed, notifiable, notifications, notification_ids)
    when StudyHelperFlag
      # A worrying hint helper message (StudyHelper::AlertDelivery, its only
      # caller). Only the owner's unscoped alert, claimed per provider on the
      # flag, like an announcement's push outbox. A push shows on a lock
      # screen, so its copy names no learner, course or kind of alert
      # (WorryingAlert.push_copy); the school's push budget and spam hold
      # don't apply to the owner.
      owner = PlatformOwner.user
      return unless owner && notifiable.worrying?

      notifications = notifications.where(user_id: owner.id, school_id: nil, notification_type: :study_helper_alert)
      copy = StudyHelper::WorryingAlert.push_copy(notifiable)
      return unless copy

      exempt = [ owner.id ]
      deliver_claimed_push(WebPushNotificationService, :study_helper_alert, :web_push_attempted_notification_ids, notifiable, notifications,
        exempt_user_ids: exempt, copy: copy)
      deliver_claimed_push(ExpoPushNotificationService, :study_helper_alert, :expo_push_attempted_notification_ids, notifiable, notifications,
        exempt_user_ids: exempt, copy: copy)
    when ContentReport, DataDeletionRequest, CoursePurchase, CoursePaymentEvent
      # Only people who are still admins when the push goes out.
      if SchoolContext.enabled? && (notifiable.is_a?(DataDeletionRequest) ||
        (notifiable.is_a?(CoursePaymentEvent) && notifiable.owner_alert?))
        owner = PlatformOwner.user
        return unless owner

        notifications = notifications.where(user_id: owner.id, school_id: nil)
      elsif SchoolContext.enabled? && notifiable.is_a?(CoursePurchase) && notifiable.fulfillment_needs_attention?
        notifications = notifications.where(school_id: notifiable.school_id, user_id: notifiable.fulfillment_alert_recipients.select(:id))
      elsif SchoolContext.enabled?
        school_id = NotificationDeliveryService.admin_alert_school_id(notifiable)
        return unless school_id

        admin_ids = SchoolRecipients.admins(school: school_id).select(:id)
        notifications = notifications.where(school_id: school_id, user_id: admin_ids)
      else
        notifications = notifications.where(user_id: User.not_archived.admin.select(:id))
      end
      deliver(WebPushNotificationService, :admin_alert, notifiable, notifications, notification_ids)
      deliver(ExpoPushNotificationService, :admin_alert, notifiable, notifications, notification_ids)
    end
  end

  private

  def exclude_legacy_observers(notifications)
    return notifications if SchoolContext.enabled?

    notifications.where.not(user_id: SchoolRecipients.legacy_observer_ids)
  end

  def eligible_school_notifications(record, notifications)
    return notifications unless SchoolContext.enabled?

    school_id = record.school_id
    return notifications.none unless school_id

    recipients = SchoolRecipients.school_wide(school: school_id, all_members: true)
    notifications.where(school_id: school_id, user_id: recipients.select(:id))
  end

  def deliver_message_push(service, attempted_attribute, message, notifications)
    deliver_claimed_push(service, :message_created, attempted_attribute, message, notifications)
  end

  def deliver_nudge_push(service, attempted_attribute, nudge, notifications, evaluator)
    deliver_claimed_push(service, :system_notice, attempted_attribute, nudge, notifications) do
      now = nudge_now
      next false if nudge.push_settled_at || LearnerNudges.delivery_quiet?(nudge, now)

      candidate = evaluator.current_candidate(nudge, now: now) unless LearnerNudges.delivery_expired?(nudge, now)
      if candidate
        candidate unless LearnerNudges.delivery_quiet?(nudge, nudge_now)
      else
        nudge.update_columns(push_settled_at: now)
        false
      end
    end
  end

  def nudge_now = @clock ? @clock.call : Time.current

  def valid_announcement_destination?(announcement)
    return announcement.legacy_csg? unless SchoolContext.enabled?

    return false if announcement.school_id.nil?
    return true unless announcement.cohort_id.present?

    announcement.cohort&.school_id == announcement.school_id
  end

  def valid_message_destination?(message)
    return false if message.school_id.nil?

    destination = message.destination
    destination.present? && destination.school_id == message.school_id
  end

  def eligible_announcement_notifications(announcement, scope = Notification.where(notifiable: announcement))
    return scope.none unless valid_announcement_destination?(announcement)
    scope = LegacyPushSettlement.delivery_scope(scope).where(school_id: announcement.school_id) if SchoolContext.enabled?
    scope.where(notifiable: announcement, user_id: announcement.recipients.reorder(nil).select(:id))
  end

  # Marks an update's push done once every eligible notification it has is
  # claimed by both providers. Other recipients' claims may still be in flight
  # in another job; that job settles it when it finishes.
  def settle_announcement_push(announcement)
    announcement.with_lock do
      next if announcement.push_settled_at || (announcement.fanout_requested_at && !announcement.fanout_settled_at)

      scope = Notification.where(notifiable: announcement)
      next if SchoolContext.enabled? && LegacyPushSettlement.unsettled(scope).exists?

      ids = eligible_announcement_notifications(announcement, scope).pluck(:id)
      claimed = %i[web_push_attempted_notification_ids expo_push_attempted_notification_ids].all? do |attribute|
        (ids - Array(announcement.public_send(attribute)).map(&:to_i)).empty?
      end
      announcement.update_columns(push_settled_at: Time.current) if claimed
    end
  end

  # Settled once both providers have claimed the reminder's notification.
  def settle_nudge_push(nudge)
    nudge.with_lock do
      next if nudge.push_settled_at

      scope = Notification.where(notifiable: nudge)
      next if SchoolContext.enabled? && LegacyPushSettlement.unsettled(scope).exists?

      scope = LegacyPushSettlement.delivery_scope(scope).where(school_id: nudge.school_id) if SchoolContext.enabled?
      ids = exclude_legacy_observers(scope).pluck(:id)
      claimed = %i[web_push_attempted_notification_ids expo_push_attempted_notification_ids].all? do |attribute|
        (ids - Array(nudge.public_send(attribute)).map(&:to_i)).empty?
      end
      nudge.update_columns(push_settled_at: nudge_now) if claimed
    end
  end

  # exempt_user_ids: recipients the push gate never holds back. copy: title,
  # body and path for the outbound push only (the stored row keeps its own).
  def deliver_claimed_push(service, method, attempted_attribute, record, notifications, exempt_user_ids: nil, copy: nil)
    requested_ids = notifications.pluck(:id)
    candidate = nil
    # This is an at-most-once provider-attempt boundary. Providers can raise
    # after partial external delivery and expose no transactional idempotency
    # key, so releasing the claim here could notify the same recipient twice.
    # The one exception is a notification whose requests the provider never
    # started (PushDeliveryNotStarted), released below.
    claimed_ids = record.with_lock do
      next [] if record.is_a?(Announcement) && !record.published?
      next [] if record.is_a?(Message) && record.deleted?

      attempted_ids = Array(record.public_send(attempted_attribute)).map(&:to_i)
      next_ids = requested_ids - attempted_ids
      next [] if next_ids.empty?
      if block_given?
        candidate = yield
        next [] unless candidate
      end

      record.update_columns(attempted_attribute => (attempted_ids + next_ids).uniq)
      next_ids
    end
    return if claimed_ids.empty?

    begin
      delivery = Notification.where(id: claimed_ids)
      if candidate
        # Refresh relative dates and lesson details in the outbound copy. The
        # in-app history keeps the text that was recorded when it was sent.
        delivery = delivery.to_a
        delivery.each do |notice|
          notice.assign_attributes(title: candidate.title, body: candidate.body, path: candidate.path)
        end
        if LearnerNudges.delivery_quiet?(record, nudge_now)
          raise PushDeliveryNotStarted.new(provider: service.name, notification_ids: claimed_ids)
        end
      elsif copy
        delivery = delivery.to_a
        delivery.each { |notice| notice.assign_attributes(title: copy.title, body: copy.body, path: copy.path) }
      end

      delivery = push_gate.filter(delivery, exempt_user_ids: exempt_user_ids)
      service.public_send(method, record, delivery) if delivery
    rescue PushDeliveryNotStarted => not_started
      # The provider's deadline passed before any request for these
      # notifications started, so nothing reached their devices. Releasing
      # the claim lets the next attempt send them; requests that started stay
      # claimed, which keeps the at-most-once boundary above.
      released_ids = not_started.notification_ids & claimed_ids
      release_push_claims(record, attempted_attribute, released_ids)
      return PushDeliveryNotStarted.new(provider: not_started.provider, notification_ids: released_ids) if released_ids.any?
    rescue StandardError => e
      log_provider_failure(service, record, claimed_ids, e)
    end
    nil
  end

  def release_push_claims(record, attempted_attribute, notification_ids)
    return if notification_ids.empty?

    record.with_lock do
      attempted_ids = Array(record.public_send(attempted_attribute)).map(&:to_i)
      changes = { attempted_attribute => attempted_ids - notification_ids }
      # Another job may have settled the update's push while this one was
      # sending (every recipient was claimed then). Unsettle it under the same
      # lock, so the tick re-requests the released recipients (#299 re-check).
      changes[:push_settled_at] = nil if record.is_a?(Announcement) || record.is_a?(LearnerNudge)
      # A worrying alert another run settled meanwhile (delivered, or failed
      # by a tick that overtook this run's lease) is owed this push again:
      # back to pending and due now.
      if record.is_a?(StudyHelperFlag) && %w[delivered failed].include?(record.alert_state)
        changes.merge!(alert_state: "pending", alert_settled_at: nil, alert_next_attempt_at: Time.current)
      end
      record.update_columns(changes)
    end
    Rails.logger.warn(
      "[PushNotificationJob] provider_not_started_released attribute=#{attempted_attribute} " \
      "#{record.class.name.underscore}_id=#{record.id} notification_ids=#{notification_ids.join(',')}"
    )
  end

  def deliver(service, method, notifiable, notifications, notification_ids, exempt_user_ids: nil)
    notifications = push_gate.filter(notifications, exempt_user_ids: exempt_user_ids)
    service.public_send(method, notifiable, notifications) if notifications
  rescue StandardError => e
    # Other notifiables have no per-provider claim to release, so requests a
    # deadline left unstarted are logged here and not retried.
    log_provider_failure(service, notifiable, notification_ids, e)
  end

  # Per job run: both providers share one budget decision per notification.
  def push_gate
    @push_gate ||= PushSendGate.new
  end

  # The provider services count the failures they handle themselves (error
  # responses, timeouts, network errors), including the attempt behind a
  # PushDeliveryNotStarted, so the job counts only what a service raised.
  def log_provider_failure(service, notifiable, notification_ids, e)
    unless e.is_a?(PushDeliveryNotStarted)
      DeliverySignals.failure!(notifiable.try(:school_id) || (School::CSG_ID unless SchoolContext.enabled?), :push, detail: service.name)
    end
    Rails.logger.error(
      "[PushNotificationJob] provider_attempt_failed provider=#{service.name} " \
      "notifiable_type=#{notifiable.class.name} notifiable_id=#{notifiable.id} " \
      "notification_ids=#{notification_ids.join(',')} error=#{e.class}: #{e.message}"
    )
  end
end
