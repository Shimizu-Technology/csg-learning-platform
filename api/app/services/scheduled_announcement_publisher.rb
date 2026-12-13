# Posts scheduled updates whose time has come (U-3.6), and re-requests pushes
# that a crash left undelivered (the push outbox). The hourly `scheduled:tick`
# calls it, so an update goes out at the first tick at or after its
# `scheduled_for`: on the hour it was scheduled for, or within the following
# hour if the tick runs late or the time wasn't on the hour.
#
# Each update is posted exactly as `PATCH status=published` posts a draft,
# and is idempotent the same way: under the announcement's row lock it checks
# that the row is still a scheduled draft that is due, so a second tick, a
# rerun, or a "Post now" racing the tick finds it already posted and does
# nothing. The tick's advisory lock keeps ticks from overlapping as well.
# Each publication records a fan-out intent. Small audiences are written in
# the posting transaction; larger ones are written in bounded job transactions.
# Push waits until fan-out settles and is deferred until all locks commit.
#
# Cohort email ("Also email", CohortEmails::UpdateEmail). With the school's
# cohort email on and a stored confirmation on the update, the post takes the
# email locks first (school, setting, people, cohort, then the update) and
# queues the confirmed email in the same transaction. The email depends only
# on the confirmation; the in-app post keeps its own checks below. Provider
# calls happen later, in the cohort email task, outside this transaction and
# the tick's lock. Without a confirmation, or with the school's switch off,
# posting runs exactly as before.
#
# The push outbox. Posting with push sets `push_requested_at` in the same
# UPDATE that posts, so the intent is durable the moment the post is. The job
# claims each recipient per provider under the row lock before sending and
# sets `push_settled_at` when both providers have claimed everyone. If the
# process dies between the commit and the push (or part-way through it), the
# intent stays unsettled; after PUSH_GRACE this re-requests it, and the job
# sends only to recipients no provider claim covers yet. That holds for
# updates posted from a request too, not only scheduled ones. A push still
# unsettled after PUSH_MAX_AGE is settled without sending: a day-old alert
# would be noise.
#
# Before posting it checks that whoever scheduled the update can still post
# to its audience (an instructor still teaching the cohort, or an admin). If
# not, the update returns to drafts with a reason and an author notification.
#
# It drains everything due in batches of BATCH_SIZE until nothing is left or
# the time budget runs out. Running out raises BacklogRemaining, so the tick
# records the task as failed, leaves its hourly checkpoint where it was, and
# the next run (even within the same hour) carries on.
class ScheduledAnnouncementPublisher
  BATCH_SIZE = 100
  TIME_BUDGET = 300 # seconds per run
  PUSH_GRACE = 5.minutes
  PUSH_MAX_AGE = 24.hours
  FANOUT_RETRY_BACKOFF = 1.hour

  class PublishFailed < StandardError; end
  class BacklogRemaining < StandardError; end
  # The update changed between the email locks and its row lock.
  class EmailLocksStale < StandardError; end

  EMAIL_ATTEMPTS = 3

  def self.due(now)
    scope = Announcement.available_to_delivery.scheduled.where(scheduled_for: ..now)
    SchoolContext.enabled? ? scope.where(school_id: School.where(slug: SchoolContext.active_slugs).select(:id)) : scope
  end

  def self.push_due(now)
    Announcement.available_to_delivery.push_pending.where("fanout_requested_at IS NULL OR fanout_settled_at IS NOT NULL OR push_requested_at < ?", now - PUSH_MAX_AGE).where(push_requested_at: ..(now - PUSH_GRACE))
  end

  def self.fanout_due(now)
    Announcement.available_to_delivery.fanout_pending.where(fanout_requested_at: ..(now - PUSH_GRACE))
  end

  # Isolate each after-commit recovery: a poisoned intent must not cancel
  # later callbacks. Retry after an hour, but expire its push independently.
  def self.fanout_after_commit(id, now: Time.current, logger: Rails.logger)
    ActiveRecord.after_all_transactions_commit do
      AnnouncementFanoutJob.perform_now(id)
    rescue StandardError, NotImplementedError => error
      begin
        Announcement.available_to_delivery.where(id: id, fanout_settled_at: nil).update_all(
          fanout_requested_at: now + FANOUT_RETRY_BACKOFF - PUSH_GRACE)
      rescue StandardError => backoff_error
        logger.error("[ScheduledAnnouncementPublisher] announcement_id=#{id} backoff_failed=#{backoff_error.class}: #{backoff_error.message}")
      end
      logger.error("[ScheduledAnnouncementPublisher] announcement_id=#{id} fanout_failed=#{error.class}: #{error.message}")
    end
  end

  def self.preview(now)
    scope = due(now)
    count = if SchoolContext.enabled?
      scope.includes(:cohort).count { |announcement| !quiet?(announcement, now) }
    else
      scope.count
    end
    { would_publish: count, would_requeue_push: push_due(now).count, would_requeue_fanout: fanout_due(now).count }
  end

  def self.quiet?(announcement, now)
    announcement.cohort? && announcement.cohort&.quiet_window&.quiet?(now)
  end

  def initialize(logger: Rails.logger, batch_size: BATCH_SIZE, time_budget: TIME_BUDGET)
    @logger, @batch_size, @time_budget = logger, batch_size, time_budget
  end

  # metrics: claimed (due updates found), sent (posted), failed (raised and
  # rolled back; still scheduled, so the next run retries), refused (the
  # scheduler can no longer post there; now an unscheduled draft),
  # push_requeued and push_expired (the outbox).
  def call(now:, metrics: {})
    %i[claimed sent failed refused push_requeued push_expired fanout_requeued].each { |key| metrics[key] ||= 0 }
    @started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    skipped_ids = []
    drained = drain(self.class.due(now).order(:scheduled_for, :id)) do |relation|
      relation.where.not(id: skipped_ids).limit(@batch_size).pluck(:id).each do |id|
        case publish(id, now)
        when :published then metrics[:claimed] += 1; metrics[:sent] += 1
        when :deferred then skipped_ids << id
        when :refused then metrics[:claimed] += 1; metrics[:refused] += 1
        end
      rescue StandardError => error
        skipped_ids << id
        metrics[:claimed] += 1
        metrics[:failed] += 1
        @logger.error("[ScheduledAnnouncementPublisher] announcement_id=#{id} error=#{error.class}: #{error.message}")
      end
    end
    # A requested job may only run once the tick's lock commits, so this run
    # skips the updates it has already requested.
    fanout_ids = []
    drained &&= drain(self.class.fanout_due(now).order(:id)) do |relation|
      relation.where.not(id: fanout_ids).limit(@batch_size).pluck(:id).each do |id|
        fanout_ids << id
        metrics[:fanout_requeued] += 1
        # Perform after the tick commits its outer lock, on the durable cron
        # process rather than its async thread pool (which exits with the CLI).
        self.class.fanout_after_commit(id, now: now, logger: @logger)
      end
    end
    requested_ids = []
    drained &&= drain(self.class.push_due(now).order(:push_requested_at, :id)) do |relation|
      relation.where.not(id: requested_ids).limit(@batch_size).pluck(:id, :push_requested_at).each do |id, requested_at|
        requested_ids << id
        requeue_push(id, requested_at, now, metrics)
      end
    end
    raise PublishFailed, "#{metrics[:failed]} scheduled update(s) failed to post" if metrics[:failed].positive?
    raise BacklogRemaining, "time budget spent with work still due; the next run continues" unless drained

    metrics
  end

  private

  # Runs batches until one comes back short (nothing left after it), or the
  # budget is spent. True when everything was drained.
  def drain(relation)
    loop do
      found = yield(relation)
      return true if found.size < @batch_size
      return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) - @started > @time_budget
    end
  end

  # Posts without the email locks first. An update with a stored email
  # confirmation in a school whose cohort email is on posts again with them.
  def publish(id, now)
    email = false
    attempts = 0
    begin
      post(id, now, email:)
    rescue CohortEmails::UpdateEmail::Retry, EmailLocksStale
      attempts += 1
      raise if attempts >= EMAIL_ATTEMPTS

      email = true
      retry
    end
  end

  def post(id, now, email:)
    Announcement.transaction do
      update_email = email_locks!(id, now) if email
      announcement = Announcement.available_to_delivery.lock.find_by(id: id)
      next :gone unless announcement&.scheduled? && announcement.scheduled_for <= now

      if update_email
        raise EmailLocksStale unless update_email.covers?(announcement)
      elsif CohortEmails::UpdateEmail.storage_ready? &&
          CohortEmails::UpdateEmail.publication_candidate?(announcement.cohort_email_options) &&
          CohortEmails::UpdateEmail.enabled_for?(email_context(announcement))
        raise CohortEmails::UpdateEmail::Retry
      end

      next :deferred if self.class.quiet?(announcement, now)

      scheduler = announcement.scheduled_by
      context = nil
      if SchoolContext.enabled?
        slug = School.where(id: announcement.school_id, slug: SchoolContext.active_slugs).pick(:slug)
        next :gone unless slug

        context = scheduler_context(scheduler, slug)
      end

      unless scheduler && announcement.editable_by?(scheduler, context: context) && announcement.postable_by?(scheduler, context: context)
        reason = announcement.cohort? ? "Not sent: the scheduler no longer teaches #{announcement.cohort.name}." : "Not sent: the scheduler no longer has access to this audience."
        next refuse(announcement, reason, "scheduler can no longer post to its audience")
      end

      # The school's daily announcement budget and spam hold (W5-SEND-BUDGET).
      budget = SendBudget.consume(announcement.school_id || (School::CSG_ID unless SchoolContext.enabled?), :announcements, now: now, charge_on: :commit)
      next refuse(announcement, "Not sent: sending is paused for this school.", "sending paused (#{budget.hold&.reason})") unless budget.allowed?

      if update_email
        update_email.lock_cohort_rows!(announcement.cohort) # L7, L8
        update_email.prepare_publication!(announcement)
      end
      # The push intent commits in the same UPDATE as the post (the outbox).
      announcement.update!(status: :published, push_requested_at: (Time.current if announcement.scheduled_send_push))
      queue_update_email(update_email, announcement) if update_email
      NotificationDeliveryService.announcement_published(announcement, push: announcement.scheduled_send_push, async: false)
      :published
    end
  end

  # Returns a scheduled update to its author's drafts with the reason, and
  # tells the author.
  def refuse(announcement, reason, log_reason)
    announcement.update!(scheduled_for: nil, scheduled_by: nil, scheduled_send_push: false, schedule_failure: reason)
    notice = Notification.find_or_initialize_by(user_id: announcement.author_id, notifiable: announcement)
    notice.school_id = announcement.school_id if SchoolContext.enabled? && notice.new_record?
    notice.update!(notification_type: :system, read_at: nil,
      title: reason, body: announcement.title, path: "/announcements?scope=manage&status=draft")
    @logger.warn("[ScheduledAnnouncementPublisher] announcement_id=#{announcement.id} unscheduled: #{log_reason}")
    :refused
  end

  # The email locks, before the update's own row lock (L1-L6). Returns nil
  # when there's nothing to lock.
  def email_locks!(id, now)
    return unless CohortEmails::UpdateEmail.storage_ready?

    announcement = Announcement.available_to_delivery.find_by(id: id)
    return unless announcement&.scheduled? && CohortEmails::UpdateEmail.publication_candidate?(announcement.cohort_email_options)

    context = email_context(announcement)
    return unless context

    email = CohortEmails::UpdateEmail.new(context:, actor: nil, clock: -> { now })
    cohort = context.cohorts.find_by(id: announcement.cohort_id) if announcement.cohort? && announcement.cohort_id
    email.lock_prefix!(announcement, cohort_ids: [ announcement.cohort_id ], recipient_cohort: cohort)
    email
  end

  # The school, for the email's own checks. The email never acts as the scheduler.
  def email_context(announcement)
    return unless SchoolContext.enabled? && announcement.school_id

    slug = School.where(id: announcement.school_id, slug: SchoolContext.active_slugs).pick(:slug)
    slug && SchoolContext.new(user_id: nil, school_id: announcement.school_id, school_slug: slug, membership_id: nil,
      state: "active", role: nil)
  end

  # In a savepoint: an occasion with nobody to email is rolled back and the
  # update posts in-app only.
  def queue_update_email(email, announcement)
    Announcement.transaction(requires_new: true) { email.commit!(announcement) }
  rescue CohortEmails::ScheduleApprover::Conflict => error
    email.abandon!(announcement, error.code)
    @logger.warn("[ScheduledAnnouncementPublisher] announcement_id=#{announcement.id} email_not_queued=#{error.code}")
  rescue CohortEmails::RecipientKey::InvalidConfiguration => error
    email.abandon!(announcement, "recipient_key_unavailable")
    @logger.error("[ScheduledAnnouncementPublisher] announcement_id=#{announcement.id} email_not_queued=recipient_key_unavailable error=#{error.message}")
  end

  def scheduler_context(scheduler, slug)
    SchoolContext.resolve(user: scheduler, selector: slug)
  rescue SchoolContext::Denied
    nil
  end

  # Re-requests an unsettled push, or settles one too old to be worth sending.
  # The job claims recipients itself, so a request racing a job still running
  # can't push anyone twice.
  def requeue_push(id, requested_at, now, metrics)
    if requested_at < now - PUSH_MAX_AGE
      Announcement.available_to_delivery.where(id: id, push_settled_at: nil).update_all(push_settled_at: now)
      metrics[:push_expired] += 1
      @logger.warn("[ScheduledAnnouncementPublisher] announcement_id=#{id} push_expired requested_at=#{requested_at.iso8601}")
      return
    end

    PushNotificationJob.perform_later("Announcement", id, Notification.where(notifiable_type: "Announcement", notifiable_id: id).pluck(:id))
    metrics[:push_requeued] += 1
  end
end
