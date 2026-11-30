# Durable school-bound notification intent persisted in the same transaction as
# a scoped submission grade, keyed by the saved grade version (graded_at).
# Dequeue/recovery rechecks recipient eligibility through SchoolRecipients and
# delivers at most once per saved grade version.
class SubmissionGradeNotificationIntent < ApplicationRecord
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
  end

  def self.deliver!(intent_id)
    intent = find_by(id: intent_id)
    return :missing unless intent

    outcome = nil
    intent.with_lock do
      return :already_settled unless intent.status == "pending"

      submission = intent.submission
      if submission.nil? || submission.school_id != intent.school_id || submission.graded_at&.iso8601(6) != intent.grade_version
        intent.update!(status: "superseded", dispatched_at: Time.current)
        return :superseded
      end

      unless SchoolRecipients.eligible?(school: intent.school_id, user: submission.user)
        intent.update!(status: "ineligible", dispatched_at: Time.current)
        return :ineligible
      end

      NotificationDeliveryService.submission_graded(
        submission,
        event_at: submission.graded_at,
        school_id: intent.school_id
      )
      if intent.redo_email?
        NotificationEmailService.send_redo_notification(
          user: submission.user,
          submission: submission,
          feedback: submission.feedback
        )
      end
      intent.update!(status: "sent", attempts: intent.attempts + 1, dispatched_at: Time.current, last_error: nil)
      outcome = :sent
    end
    outcome
  rescue StandardError => error
    if intent&.persisted?
      intent.reload
      intent.update_columns(attempts: intent.attempts + 1, last_error: "#{error.class}: #{error.message}", updated_at: Time.current)
    end
    raise
  end

  def self.recover_pending!(school_id: nil, limit: 100)
    scope = pending.order(:created_at, :id).limit(limit)
    scope = scope.where(school_id: school_id) if school_id
    scope.pluck(:id).map { |id| [ id, deliver!(id) ] }
  end
end
