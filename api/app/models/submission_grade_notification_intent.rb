# A grade transaction records one intent per school, submission and grade
# version. The in-app notification and push dispatch precede optional email.
class SubmissionGradeNotificationIntent < ApplicationRecord
  class DeliveryFailed < StandardError; end

  DRAIN_LIMIT = 100
  DRAIN_BUDGET_SECONDS = 60
  EMAIL_DEADLINE_SECONDS = 45
  NOTICE_BUDGET_SECONDS = 15
  PUSH_REQUEST_GRACE = 5.minutes
  PUSH_REPLAY_WINDOW = 24.hours
  MAX_PUSH_ATTEMPTS = 6
  EMAIL_REPLAY_WINDOW = 23.hours
  EMAIL_BACKOFF = [ 5.minutes, 30.minutes, 2.hours ].freeze
  MAX_EMAIL_ATTEMPTS = EMAIL_BACKOFF.size + 1
  EMAIL_LEASE = 2.minutes

  belongs_to :school
  belongs_to :submission
  belongs_to :recipient, class_name: "User"

  validates :grade_version, presence: true, uniqueness: { scope: %i[school_id submission_id] }

  scope :pending, -> { where(status: "pending") }
  scope :push_due, ->(now) { where(status: "sent", push_available_at: ..now) }
  scope :email_due, ->(now) { where(status: "sent", email_status: "pending", email_available_at: ..now) }

  def self.record_for_grade!(submission:, redo_email:)
    grade_version = submission.graded_at.iso8601(6)
    older = where(school_id: submission.school_id, submission_id: submission.id).where.not(grade_version: grade_version)
    older.pending.update_all(status: "superseded", updated_at: Time.current)
    older.where.not(push_available_at: nil).update_all(push_available_at: nil, updated_at: Time.current)
    older.where(email_status: "pending").update_all(email_status: "skipped", email_available_at: nil, updated_at: Time.current)

    find_or_create_by!(school_id: submission.school_id, submission_id: submission.id, grade_version: grade_version) do |intent|
      intent.recipient_id = submission.user_id
      intent.email_status = "pending" if redo_email
    end
  end

  def self.enqueue!(intent)
    return unless intent&.status == "pending"

    SubmissionNotificationJob.perform_later(
      "graded", intent.submission_id, intent.grade_version, school_id: intent.school_id, intent_id: intent.id
    )
  rescue StandardError, NotImplementedError => error
    # The drain retries independently of the grade request after enqueue fails.
    Rails.error.report(error, handled: true, context: { intent_id: intent.id })
  end

  def self.deliver!(intent_id, now: Time.current)
    return :inactive unless SchoolContext.enabled?

    intent = find_by(id: intent_id)
    return :missing unless intent

    outcome = intent.deliver_notification!(now)
    ActiveRecord.after_all_transactions_commit do
      intent.request_push!(now)
      intent.deliver_email!(now)
    end
    outcome
  end

  def self.drain_pending!(now:, metrics:, monotonic: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
    return unless SchoolContext.enabled?

    started = monotonic.call
    notice_budget = -> { monotonic.call < started + NOTICE_BUDGET_SECONDS }
    email_budget = -> { monotonic.call < started + EMAIL_DEADLINE_SECONDS }
    within_budget = -> { monotonic.call < started + DRAIN_BUDGET_SECONDS }
    active = where(school_id: School.where(slug: SchoolContext.active_slugs).select(:id))
    drain_stage(active.pending.order(:updated_at, :id), metrics, notice_budget) do |intent|
      metrics[:sent] += 1 if intent.deliver_notification!(now) == :sent
    end
    # Email gets its own time after the notice stage, before push I/O can use it.
    drain_stage(active.email_due(now).order(:email_attempts, :email_available_at, :id), metrics, email_budget) do |intent|
      ActiveRecord.after_all_transactions_commit { intent.deliver_email!(now) if email_budget.call }
    end
    drain_stage(active.push_due(now).order(:push_available_at, :id), metrics, within_budget) do |intent|
      ActiveRecord.after_all_transactions_commit { intent.request_push!(now) if within_budget.call }
    end
  end

  def self.drain_stage(scope, metrics, within_budget)
    return unless within_budget.call

    scope.limit(DRAIN_LIMIT).to_a.each do |intent|
      break unless within_budget.call

      metrics[:claimed] += 1
      yield intent
    rescue StandardError => error
      metrics[:failed] += 1
      Rails.error.report(error, handled: true, context: { intent_id: intent.id })
    end
  end
  private_class_method :drain_stage

  def deliver_notification!(now)
    with_submission_lock do |current|
      next :already_settled unless status == "pending"
      next :inactive unless active_school?

      denial = delivery_denial(current)
      if denial
        update!(status: denial, dispatched_at: now,
          email_status: email_status == "pending" ? "skipped" : email_status)
        next denial.to_sym
      end

      notice = NotificationDeliveryService.submission_graded(
        current, push: false, event_at: current.graded_at, school_id: school_id
      ).first
      raise DeliveryFailed, "Grade notification was not persisted" unless notice

      update!(status: "sent", attempts: attempts + 1, dispatched_at: now, last_error: nil,
        notification_id: notice.id, push_available_at: now,
        email_available_at: email_status == "pending" ? now : nil)
      :sent
    end
  rescue StandardError => error
    self.class.pending.where(id: id).update_all([ "attempts = attempts + 1, last_error = ?, updated_at = ?", error.class.name, now ])
    raise
  end

  def request_push!(now)
    notice_id = with_lock do
      next unless status == "sent" && push_available_at && push_available_at <= now && active_school?

      expires_at = dispatched_at + PUSH_REPLAY_WINDOW
      failure = if now >= expires_at
        "retry_window_expired"
      elsif push_attempts >= MAX_PUSH_ATTEMPTS
        "retry_limit"
      end
      if failure
        update!(push_available_at: nil, push_error: failure)
        next
      end

      update!(push_attempts: push_attempts + 1, push_available_at: [ now + PUSH_REQUEST_GRACE, expires_at ].min)
      notification_id
    end
    return unless notice_id

    PushNotificationJob.perform_later("Submission", submission_id, [ notice_id ], grade_intent_id: id)
  rescue StandardError, NotImplementedError => error
    Rails.error.report(error, handled: true, context: { intent_id: id })
  end

  def deliver_push!(submission, notification_ids)
    return unless submission.id == submission_id && notification_ids == [ notification_id ]

    deliver_provider_push(WebPushNotificationService, :web_push_attempted_at)
    deliver_provider_push(ExpoPushNotificationService, :expo_push_attempted_at)
    self.class.where(id: id).where.not(web_push_attempted_at: nil).where.not(expo_push_attempted_at: nil)
      .update_all(push_available_at: nil)
  end

  def deliver_email!(now)
    claim = with_submission_lock do |current|
      claim_time = [ now, Time.current ].max
      next unless status == "sent" && email_status == "pending" && email_available_at <= claim_time && active_school?

      if delivery_denial(current)
        update!(email_status: "skipped", email_available_at: nil)
        next
      end
      if email_first_attempted_at && claim_time >= email_first_attempted_at + EMAIL_REPLAY_WINDOW
        update!(email_status: "failed", email_available_at: nil, email_error: "idempotency_window_expired")
        next
      end
      if email_attempts >= MAX_EMAIL_ATTEMPTS
        update!(email_status: "failed", email_available_at: nil, email_error: "retry_limit")
        next
      end

      first_attempt = email_first_attempted_at || claim_time
      expires_at = first_attempt + EMAIL_REPLAY_WINDOW
      update!(email_attempts: email_attempts + 1, email_first_attempted_at: first_attempt,
        email_available_at: [ claim_time + EMAIL_LEASE, expires_at ].min)
      [ email_attempts, current, current.user, school, expires_at ]
    end
    return unless claim

    attempt, current, user, brand_school, expires_at = claim
    retry_after = nil
    outcome = NotificationEmailService.send_scoped_redo_notification(
      user: user, submission: current, school: brand_school,
      idempotency_key: "submission-grade/#{school_id}/#{submission_id}/#{grade_version}"
    ) { |hint| retry_after = hint }
    completed_at = [ now, Time.current ].max
    if outcome == :transient && attempt < MAX_EMAIL_ATTEMPTS
      # A delay starts at completion. An HTTP-date already names the retry instant.
      provider_retry_at = retry_after.is_a?(Integer) ? completed_at + retry_after : retry_after
      retry_at = [ completed_at + EMAIL_BACKOFF.fetch(attempt - 1), provider_retry_at ].compact.max
      if retry_at >= expires_at
        retry_at = nil
        outcome = :idempotency_window_expired
      end
    end
    state = if retry_at
      "pending"
    elsif outcome == :sent
      "sent"
    else
      "failed"
    end
    # An expired lease or a newer grade can overtake this attempt.
    self.class.where(id: id, email_status: "pending", email_attempts: attempt).update_all(
      email_status: state, email_available_at: retry_at, email_error: outcome == :sent ? nil : outcome.to_s, updated_at: completed_at
    )
  end

  private

  def deliver_provider_push(service, attempted_at)
    claimed_at = Time.current.floor(6)
    claim = with_submission_lock do |current|
      next unless push_available_at && active_school? && !self[attempted_at]

      if claimed_at >= dispatched_at + PUSH_REPLAY_WINDOW
        update!(push_available_at: nil, push_error: "retry_window_expired")
        next
      end

      notice = Notification.find_by(id: notification_id, notifiable: current, school_id: school_id, user_id: recipient_id)
      if !notice || notice.legacy_push_retirement_reason || delivery_denial(current)
        update!(push_available_at: nil)
        next
      end

      # Match the announcement push outbox: retry only when no request started.
      # Once a provider starts, it can have delivered before reporting an error.
      update!(attempted_at => claimed_at)
      [ current, notice ]
    end
    return unless claim

    current, notice = claim
    service.submission_changed(current, [ notice ])
  rescue PushDeliveryNotStarted
    with_submission_lock do |current|
      next unless self[attempted_at] == claimed_at && push_error.nil? && !delivery_denial(current)

      # A duplicate job may have settled both claims while this call ran.
      next_retry = [ Time.current + PUSH_REQUEST_GRACE, dispatched_at + PUSH_REPLAY_WINDOW ].min
      update!(attempted_at => nil, push_available_at: push_available_at || next_retry)
    end
  rescue StandardError => error
    Rails.error.report(error, handled: true, context: { intent_id: id, provider: service.name })
  end

  def with_submission_lock
    current = submission
    return unless current

    # Match the grade writer's lock order when checking version and claiming work.
    current.with_lock do
      lock!
      yield current
    end
  end

  def active_school?
    SchoolContext.active_slugs.include?(school.slug)
  end

  def delivery_denial(current)
    unless current.school_id == school_id && current.user_id == recipient_id &&
        current.graded_at&.iso8601(6) == grade_version && current.latest_attempt&.id == current.id
      return "superseded"
    end
    "ineligible" unless SchoolRecipients.eligible?(school: school_id, user: current.user)
  end
end
