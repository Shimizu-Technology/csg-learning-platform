# Shared by the cohort and teaching-spine endpoints. Authentication resolves
# the context through ApplicationController before any of these lookups.
module CohortSchoolBoundary
  private

  def cohort_scope
    current_school_context ? current_school_context.cohorts : Cohort.all
  end

  def enrollment_scope
    current_school_context ? Enrollment.roster_for_school(context: current_school_context) : Enrollment.all
  end

  def school_users(role)
    memberships = current_school_context.memberships.active.where(role: role)
    User.not_archived.where(id: memberships.select(:user_id))
  end

  # Serialize roster/grant changes with SchoolDirectory's membership changes.
  # The school row comes before user, cohort and enrollment locks.
  def with_school_admin_write(legacy_transaction: false, &block)
    context = current_school_context
    unless context
      return ApplicationRecord.transaction(&block) if legacy_transaction

      return yield
    end

    School.find(context.school_id).with_lock("FOR NO KEY UPDATE") do
      actor = context.memberships.active.admin.joins(:user).merge(User.not_archived)
      raise SchoolContext::Denied unless actor.exists?(id: context.membership_id, user_id: current_user.id)

      yield
    end
  end

  def scoped_assignment_target(enrollment, model, id, association)
    # Redirects are cohort-derived. Require the original and the final target
    # to be school-owned, and the final target to be on this cohort's curriculum.
    current_school_context.scope(model).find(id)
    resolved = MovedContent.id_for(current_user, model.name, id, cohort_id: enrollment.cohort_id)
    enrollment.cohort.public_send(association, context: current_school_context).find(resolved).id
  end

  def require_owned_teaching_record!(record)
    return unless current_school_context && record&.persisted?
    return if current_school_context.owns?(record)

    raise ActiveRecord::RecordNotFound
  end

  def require_school_provider_binding!
    return unless current_school_context

    raise SchoolContext::Denied.new("School integration is unavailable", code: "school_integration_unavailable")
  end
end
