# Shared by the cohort and teaching-spine endpoints. Authentication resolves
# the context through ApplicationController before any of these lookups.
module CohortSchoolBoundary
  private

  def cohort_scope
    current_school_context ? current_school_context.cohorts : Cohort.legacy_csg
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

    with_school_membership_lock("admin", &block)
  end

  def with_school_teaching_write(enrollment, &block)
    context = current_school_context
    return with_learning_write_guard(enrollment, &block) unless context

    with_school_membership_lock(context.role) do
      with_learning_write_guard(enrollment) do
        raise ActiveRecord::RecordNotFound unless enrollment_scope.exists?(enrollment.id)
        raise SchoolContext::Denied unless current_user.can_teach_cohort?(enrollment.cohort, context: context)

        yield
      end
    end
  end

  def with_school_membership_lock(role)
    context = current_school_context
    school = School.find(context.school_id)
    school.with_lock("FOR NO KEY UPDATE") do
      actor = context.memberships.active.where(role: role).joins(:user).merge(User.not_archived)
      raise SchoolContext::Denied unless actor.exists?(id: context.membership_id, user_id: current_user.id)

      yield school
    end
  end

  def render_teaching_membership_violation(error)
    constraint = error.cause&.result&.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME) if error.cause.is_a?(PG::ForeignKeyViolation)
    if constraint == "fk_cohorts_checkout_test_membership"
      return render json: { errors: [ "The test student is no longer a member of this school. Reload settings and choose another." ] }, status: :unprocessable_entity
    end
    raise error unless %w[
      fk_cohorts_support_instructor_membership
      fk_cohort_instructor_assignments_edit_granted_by_membership
      fk_cohort_module_submission_windows_created_by_membership
      fk_cohort_module_submission_windows_updated_by_membership
    ].include?(constraint)

    render json: { errors: [ "This change requires school membership for the staff involved." ] }, status: :unprocessable_entity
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
