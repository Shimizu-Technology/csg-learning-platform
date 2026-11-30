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

      if school_id
        return unless submission.school_id == school_id &&
          SchoolContext.active_slugs.include?(School.where(id: school_id).pick(:slug))

        NotificationDeliveryService.submission_created(submission, event_at: occurred_at, school_id: school_id)
      elsif !SchoolContext.enabled?
        NotificationDeliveryService.submission_created(submission, event_at: occurred_at)
      end
    when "graded"
      return if SchoolContext.enabled? || !same_instant?(submission.graded_at, occurred_at)

      NotificationDeliveryService.submission_graded(submission, event_at: occurred_at)
    else
      raise ArgumentError, "Unsupported submission notification event: #{event}"
    end
  end

  private

  def same_instant?(recorded_at, event_at)
    recorded_at&.iso8601(6) == event_at.iso8601(6)
  end
end
