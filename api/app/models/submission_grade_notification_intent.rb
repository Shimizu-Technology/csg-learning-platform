# Durable school-bound notification intent persisted in the same transaction as
# a scoped submission grade, keyed by the saved grade version (graded_at).
# Dequeue/recovery rechecks recipient eligibility through SchoolRecipients and
# delivers at most once per saved grade version.
class SubmissionGradeNotificationIntent < ApplicationRecord
  class DeliveryFailed < StandardError; end

  DRAIN_LIMIT = 100
  STATUSES = %w[pending sent superseded ineligible].freeze

  belongs_to :school
  belongs_to :submission
  belongs_to :recipient, class_name: "User"

  validates :grade_version, presence: true, uniqueness: { scope: %i[school_id submission_id] }
  validates :status, inclusion: { in: STATUSES }
  validates :attempts, numericality: { only_integer: true, greater_than_or_equal_to: 0 }

  scope :pending, -> { where(status: "pending") }

  def self.record_for_grade!(submission:, redo_email:)
    grade_version = submission.graded_at.iso8601(6)
    pending.where(school_id: submission.school_id, submission_id: submission.id)
      .where.not(grade_version: grade_version)
      .update_all(status: "superseded", updated_at: Time.current)

    find_or_create_by!(
      school_id: submission.school_id,
      submission_id: submission.id,
      grade_version: grade_version
    ) do |intent|
      intent.recipient_id = submission.user_id
      intent.redo_email = redo_email
      intent.status = "pending"
    end
  end

  def self.enqueue!(intent)
    return unless intent&.status == "pending"

    SubmissionNotificationJob.perform_later(
      "graded",
      intent.submission_id,
      intent.grade_version,
      school_id: intent.school_id,
      intent_id: intent.id
    )
  rescue StandardError, NotImplementedError => error
    # A dispatch failure must never make the client retry an already saved grade.
    Rails.error.report(error, handled: true, context: { intent_id: intent.id })
  end

  def self.deliver!(intent_id)
    return :inactive unless SchoolContext.enabled?

    intent = find_by(id: intent_id)
    return :missing unless intent

    # The grade writer already holds the submission lock when superseding
    # intents. Take the same locks in that order, so a regrade cannot overtake
    # delivery and two workers cannot deliver the same intent.
    submission = intent.submission
    return :missing unless submission

    submission.with_lock do
      intent.lock!
      return :already_settled unless intent.status == "pending"
      return :inactive unless SchoolContext.active_slugs.include?(intent.school.slug)

      unless submission.school_id == intent.school_id && submission.user_id == intent.recipient_id &&
          submission.graded_at&.iso8601(6) == intent.grade_version && submission.latest_attempt&.id == submission.id
        intent.update!(status: "superseded", dispatched_at: Time.current)
        return :superseded
      end

      unless SchoolRecipients.eligible?(school: intent.school_id, user: submission.user)
        intent.update!(status: "ineligible", dispatched_at: Time.current)
        return :ineligible
      end

      notifications = NotificationDeliveryService.submission_graded(
        submission,
        event_at: submission.graded_at,
        school_id: intent.school_id
      )
      raise DeliveryFailed, "Grade notification was not persisted" if notifications.blank?

      if intent.redo_email? && !NotificationEmailService.send_redo_notification(
        user: submission.user,
        submission: submission,
        feedback: submission.feedback,
        school: intent.school,
        idempotency_key: "submission-grade/#{intent.school_id}/#{intent.submission_id}/#{intent.grade_version}"
      )
        raise DeliveryFailed, "Redo email was not accepted"
      end

      intent.update!(status: "sent", attempts: intent.attempts + 1, dispatched_at: Time.current, last_error: nil)
      :sent
    end
  rescue StandardError => error
    pending.where(id: intent_id).update_all([ "attempts = attempts + 1, last_error = ?, updated_at = ?", error.class.name, Time.current ])
    raise
  end

  def self.drain_pending!(metrics:)
    return unless SchoolContext.enabled?

    active_school_ids = School.where(slug: SchoolContext.active_slugs).select(:id)
    pending.where(school_id: active_school_ids).order(:updated_at, :id).limit(DRAIN_LIMIT).pluck(:id).each do |id|
      metrics[:claimed] += 1
      metrics[:sent] += 1 if deliver!(id) == :sent
    rescue StandardError => error
      metrics[:failed] += 1
      Rails.error.report(error, handled: true, context: { intent_id: id })
    end
  end
end
