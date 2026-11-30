# A grade transaction records one intent per school, submission and grade
# version. The in-app notification and push dispatch precede optional email.
class SubmissionGradeNotificationIntent < ApplicationRecord
  class DeliveryFailed < StandardError; end

  DRAIN_LIMIT = 100
  DRAIN_BUDGET_SECONDS = 60
  EMAIL_BACKOFF = [ 5.minutes, 30.minutes, 2.hours ].freeze
  MAX_EMAIL_ATTEMPTS = EMAIL_BACKOFF.size + 1
  EMAIL_LEASE = 2.minutes

  belongs_to :school
  belongs_to :submission
  belongs_to :recipient, class_name: "User"

  validates :grade_version, presence: true, uniqueness: { scope: %i[school_id submission_id] }

  scope :pending, -> { where(status: "pending") }
  scope :email_due, ->(now) { where(status: "sent", email_status: "pending", email_available_at: ..now) }

  def self.record_for_grade!(submission:, redo_email:)
    grade_version = submission.graded_at.iso8601(6)
    older = where(school_id: submission.school_id, submission_id: submission.id).where.not(grade_version: grade_version)
    older.pending.update_all(status: "superseded", updated_at: Time.current)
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
    ActiveRecord.after_all_transactions_commit { intent.deliver_email!(now) }
    outcome
  end

  def self.drain_pending!(now:, metrics:, monotonic: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
    return unless SchoolContext.enabled?

    deadline = monotonic.call + DRAIN_BUDGET_SECONDS
    within_budget = -> { monotonic.call < deadline }
    active = where(school_id: School.where(slug: SchoolContext.active_slugs).select(:id))
    # Commit notices and request their pushes before doing any email I/O.
    drain_stage(active.pending.order(:updated_at, :id), metrics, within_budget) do |intent|
      metrics[:sent] += 1 if intent.deliver_notification!(now) == :sent
    end
    drain_stage(active.email_due(now).order(:email_attempts, :email_available_at, :id), metrics, within_budget) do |intent|
      ActiveRecord.after_all_transactions_commit { intent.deliver_email!(now) if within_budget.call }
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

      notifications = NotificationDeliveryService.submission_graded(current, event_at: current.graded_at, school_id: school_id)
      raise DeliveryFailed, "Grade notification was not persisted" if notifications.blank?

      update!(status: "sent", attempts: attempts + 1, dispatched_at: now, last_error: nil,
        email_available_at: email_status == "pending" ? now : nil)
      :sent
    end
  rescue StandardError => error
    self.class.pending.where(id: id).update_all([ "attempts = attempts + 1, last_error = ?, updated_at = ?", error.class.name, now ])
    raise
  end

  def deliver_email!(now)
    claim = with_submission_lock do |current|
      claim_time = [ now, Time.current ].max
      next unless status == "sent" && email_status == "pending" && email_available_at <= claim_time && active_school?

      if delivery_denial(current)
        update!(email_status: "skipped", email_available_at: nil)
        next
      end
      if email_attempts >= MAX_EMAIL_ATTEMPTS
        update!(email_status: "failed", email_available_at: nil, email_error: "retry_limit")
        next
      end

      update!(email_attempts: email_attempts + 1, email_available_at: claim_time + EMAIL_LEASE)
      [ email_attempts, current, current.user, school ]
    end
    return unless claim

    attempt, current, user, brand_school = claim
    retry_after = nil
    outcome = NotificationEmailService.send_scoped_redo_notification(
      user: user, submission: current, school: brand_school,
      idempotency_key: "submission-grade/#{school_id}/#{submission_id}/#{grade_version}"
    ) { |delay| retry_after = delay }
    completed_at = [ now, Time.current ].max
    if outcome == :transient && attempt < MAX_EMAIL_ATTEMPTS
      retry_at = completed_at + [ EMAIL_BACKOFF.fetch(attempt - 1).to_i, retry_after ].compact.max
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
