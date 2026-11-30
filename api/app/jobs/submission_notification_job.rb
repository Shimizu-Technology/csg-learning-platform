class SubmissionNotificationJob < ApplicationJob
  queue_as :default

  discard_on ActiveRecord::RecordNotFound

  def perform(event, submission_id, event_at, school_id: nil, intent_id: nil)
    if event.to_s == "graded" && intent_id.present?
      SubmissionGradeNotificationIntent.deliver!(intent_id)
      return
    end

    submission = Submission.find(submission_id)
    occurred_at = Time.iso8601(event_at)

    case event.to_s
    when "created"
      return if submission.grade.present? || !same_instant?(submission.created_at, occurred_at)

      if SchoolContext.enabled?
        sid = school_id || submission.school_id
        return unless sid.present? && submission.school_id == sid

        NotificationDeliveryService.submission_created(submission, event_at: occurred_at, school_id: sid)
      else
        NotificationDeliveryService.submission_created(submission, event_at: occurred_at)
      end
    when "graded"
      return unless same_instant?(submission.graded_at, occurred_at)

      if SchoolContext.enabled?
        sid = school_id || submission.school_id
        return unless sid.present? && submission.school_id == sid

        intent = SubmissionGradeNotificationIntent.find_by(
          school_id: sid,
          submission_id: submission.id,
          grade_version: occurred_at.iso8601(6)
        )
        if intent
          SubmissionGradeNotificationIntent.deliver!(intent.id)
        elsif SchoolRecipients.eligible?(school: sid, user: submission.user)
          NotificationDeliveryService.submission_graded(submission, event_at: occurred_at, school_id: sid)
        end
      else
        NotificationDeliveryService.submission_graded(submission, event_at: occurred_at)
      end
    else
      raise ArgumentError, "Unsupported submission notification event: #{event}"
    end
  end

  private

  def same_instant?(recorded_at, event_at)
    recorded_at&.iso8601(6) == event_at.iso8601(6)
  end
end
