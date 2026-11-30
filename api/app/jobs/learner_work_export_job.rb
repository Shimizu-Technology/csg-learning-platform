class LearnerWorkExportJob < ApplicationJob
  # The single-service deployment runs ordinary jobs inline. Keep ZIP and
  # storage I/O off the request thread there, and use Solid Queue where enabled.
  self.queue_adapter = :async if Rails.env.production? && Rails.application.config.active_job.queue_adapter == :inline

  self.log_arguments = false

  def perform(user_id, school_id, scoped, reference)
    return unless SchoolContext.enabled? == scoped && S3Service.configured?

    user = User.not_archived.find_by(id: user_id)
    return unless user

    context = if scoped
      school = School.find_by(id: school_id)
      return unless school

      SchoolContext.resolve(user: user, selector: school.slug)
    end
    return unless scoped || school_id == School::CSG_ID

    SchoolContext::Request.set(context: context) do
      export = LearnerWorkExport.new(user: user, context: context)
      next unless export.claim!(reference)
      export.store!(reference)
      export.publish!(reference: reference, success: true)
      Rails.logger.info("[LearnerWorkExport] ready school_id=#{school_id}")
    rescue LearnerWorkExport::Unavailable, StorageGrant::Denied, Aws::S3::Errors::ServiceError => error
      # Storage exception messages can contain paths or other request details.
      Rails.logger.warn("[LearnerWorkExport] failed school_id=#{school_id} error=#{error.class.name}")
      export&.publish!(reference: reference, success: false)
    end
  rescue SchoolContext::Denied
    Rails.logger.info("[LearnerWorkExport] denied school_id=#{school_id}")
  end
end
