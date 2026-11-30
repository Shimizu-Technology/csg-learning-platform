# Seam for Drive review, new-version, and comment notifications.
#
# Flag-off (ACTIVE_SCHOOL_SLUGS empty): delegates directly to the existing
# NotificationDeliveryService methods so CSG production stays byte-identical.
#
# Flag-on (SchoolContext.enabled?): computes school-scoped recipients only
# within the file's owning school (never global User.admin), and routes through
# Wave 2 slice 6's school recipient contract once available. Until slice 6
# adds NotificationDeliveryService.cohort_file_for_school, scoped delivery is
# deferred safely instead of writing untagged notifications or leaking across
# schools.
class DriveNotificationDispatch
  class << self
    def ensure_activation_ready!
      return unless SchoolContext.enabled?
      return if NotificationDeliveryService.respond_to?(:cohort_file_for_school)

      raise "ACTIVE_SCHOOL_SLUGS requires scoped Drive notifications. Clear it until cohort_file_for_school is available."
    end

    def review_requested(file, actor:, new_version: false, context: SchoolContext.current)
      unless SchoolContext.enabled?
        return NotificationDeliveryService.cohort_file_review_requested(file, actor: actor, new_version: new_version)
      end

      return [] unless valid_scoped_event?(file, actor: actor, context: context)

      recipients = staff_recipients_for(file, actor: actor, context: context)
      title = new_version ? "Updated file ready for review" : "File ready for review"
      body = new_version ? "#{actor.full_name} uploaded a new version for review." : "#{actor.full_name} asked for a review."
      path = "/admin/cohorts/#{file.cohort_id}?tab=files&student=#{file.student_id}&file=#{file.id}"
      dispatch_scoped(file: file, actor: actor, recipients: recipients, title: title, body: body, path: path, context: context)
    end

    def reviewed(file, actor:, context: SchoolContext.current)
      unless SchoolContext.enabled?
        return NotificationDeliveryService.cohort_file_reviewed(file, actor: actor)
      end

      return [] unless valid_scoped_event?(file, actor: actor, context: context)

      recipients = student_recipient_for(file, actor: actor, context: context)
      path = "/resources?cohort_id=#{file.cohort_id}&file=#{file.id}"
      dispatch_scoped(file: file, actor: actor, recipients: recipients, title: "File reviewed",
        body: "Your instructor reviewed a file in your folder.", path: path, context: context)
    end

    def commented(comment, context: SchoolContext.current)
      unless SchoolContext.enabled?
        return NotificationDeliveryService.cohort_file_commented(comment)
      end

      file = comment.cohort_file
      actor = comment.user
      return [] unless valid_scoped_event?(file, actor: actor, context: context)

      if context.student?
        recipients = staff_recipients_for(file, actor: actor, context: context)
        path = "/admin/cohorts/#{file.cohort_id}?tab=files&student=#{file.student_id}&file=#{file.id}"
        dispatch_scoped(file: file, actor: actor, recipients: recipients, title: "New file comment",
          body: "#{actor.full_name} commented on a file in their folder.", path: path, context: context)
      else
        recipients = student_recipient_for(file, actor: actor, context: context)
        path = "/resources?cohort_id=#{file.cohort_id}&file=#{file.id}"
        dispatch_scoped(file: file, actor: actor, recipients: recipients, title: "New file comment",
          body: "A new comment was added in your files.", path: path, context: context)
      end
    end

    # Active admins in this school plus active instructors assigned to the file's
    # cohort in this school, excluding the actor.
    def staff_recipients_for(file, actor:, context:)
      return User.none unless valid_scoped_event?(file, actor: actor, context: context)

      admin_ids = context.memberships.active.admin.select(:user_id)
      instructor_ids = context.scope(CohortInstructorAssignment)
        .where(cohort_id: file.cohort_id)
        .where(user_id: context.memberships.active.instructor.select(:user_id))
        .select(:user_id)

      User.not_archived
        .where(id: admin_ids)
        .or(User.not_archived.where(id: instructor_ids))
        .where.not(id: actor.id)
    end

    # Active enrolled folder owner with an active membership in this school,
    # excluding the actor.
    def student_recipient_for(file, actor:, context:)
      return User.none unless valid_scoped_event?(file, actor: actor, context: context)
      return User.none unless file.student_folder_item? && file.student_id != actor.id
      return User.none unless Enrollment.for_school(context: context).active.exists?(cohort_id: file.cohort_id, user_id: file.student_id)
      return User.none unless context.memberships.active.exists?(user_id: file.student_id)

      User.not_archived.where(id: file.student_id)
    end

    private

    def valid_scoped_event?(file, actor:, context:)
      context.present? && file.present? && context.owns?(file) && context.for_user?(actor)
    end

    def dispatch_scoped(file:, actor:, recipients:, title:, body:, path:, context:)
      # TODO(hafa-w2-pr6): Wire NotificationDeliveryService.cohort_file_for_school
      # once slice 6 adds notifications.school_id and the school recipient contract.
      if NotificationDeliveryService.respond_to?(:cohort_file_for_school)
        return NotificationDeliveryService.cohort_file_for_school(
          school_id: context.school_id, file: file, actor: actor,
          recipients: recipients, title: title, body: body, path: path
        )
      end

      Rails.logger.info("[DriveNotificationDispatch] deferred_until_slice6 school_id=#{context.school_id} file_id=#{file.id}")
      []
    end
  end
end
