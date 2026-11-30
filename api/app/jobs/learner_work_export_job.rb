class LearnerWorkExportJob < ApplicationJob
  # The single-service deployment runs ordinary jobs inline. Keep ZIP and
  # storage I/O off the request thread there, and use Solid Queue where enabled.
  if Rails.env.production? && Rails.application.config.active_job.queue_adapter == :inline
    self.queue_adapter = ActiveJob::QueueAdapters::AsyncAdapter.new(max_threads: 1)
  end

  self.log_arguments = false

  def perform(user_id, school_id, scoped, reference)
    return unless reference.match?(LearnerWorkExport::REFERENCE)
    return if !scoped && school_id != School::CSG_ID
    return cancel_pending(user_id, school_id, reference) unless SchoolContext.enabled? == scoped

    user = User.not_archived.find_by(id: user_id)
    return cancel_pending(user_id, school_id, reference) unless user

    context = if scoped
      school = School.find_by(id: school_id)
      return cancel_pending(user_id, school_id, reference) unless school

      SchoolContext.resolve(user: user, selector: school.slug)
    end

    export = nil
    SchoolContext::Request.set(context: context) do
      export = LearnerWorkExport.new(user: user, context: context)
      next unless export.claim!(reference)
      raise LearnerWorkExport::Unavailable unless S3Service.configured?

      export.store!(reference)
      export.publish!(reference: reference, success: true)
      Rails.logger.info("[LearnerWorkExport] ready school_id=#{school_id}")
    end
  rescue SchoolContext::Denied
    cancel_pending(user_id, school_id, reference)
    Rails.logger.info("[LearnerWorkExport] denied school_id=#{school_id}")
  rescue StandardError => error
    # Storage exception messages can contain paths or other request details.
    Rails.logger.warn("[LearnerWorkExport] failed school_id=#{school_id} error=#{error.class.name}")
    if export
      export.publish!(reference: reference, success: false)
    else
      cancel_pending(user_id, school_id, reference)
    end
  end

  private

  def cancel_pending(user_id, school_id, reference)
    pending_path = "#{LearnerWorkExport::PENDING_PREFIX}#{reference}"
    Notification.system.where(user_id: user_id, school_id: school_id, notifiable_type: "School", notifiable_id: school_id,
      path: [ pending_path, "#{pending_path}/processing" ]).update_all(
        path: LearnerWorkExport::CANCELLED_PATH, title: LearnerWorkExport::FAILED_TITLE, updated_at: Time.current)
    nil
  end
end
