# Shared school-boundary helpers for the files, grants, resources, recordings,
# and watch-progress controllers. Authentication resolves current_school_context
# through ApplicationController before any controller action runs.
module FileSchoolBoundary
  extend ActiveSupport::Concern

  included do
    rescue_from StorageGrant::Denied do |error|
      render json: { error: error.message, code: error.code }, status: error.status
    end
  end

  private

  def current_school_instructor?
    current_school_role == "instructor"
  end

  def current_school_student?
    current_school_role == "student"
  end

  def cohort_scope
    current_school_context ? current_school_context.cohorts : Cohort.legacy_csg
  end

  def curriculum_scope
    current_school_context ? current_school_context.scope(Curriculum) : Curriculum.all
  end

  def learner_enrollments
    current_school_context ? current_school_context.enrollments_for(current_user) : current_user.enrollments
  end

  def school_user_scope
    return User.all unless current_school_context

    User.where(id: current_school_context.memberships.select(:user_id))
  end

  def school_feature_switches_for(cohort)
    if current_school_context
      FeatureSwitches.for(cohort: cohort, school: FeatureSwitches.for_setting(current_school_setting))
    else
      FeatureSwitches.for(cohort: cohort)
    end
  end

  def require_active_school_membership!
    context = current_school_context
    return unless context

    active = context.memberships.active.joins(:user).merge(User.not_archived)
      .exists?(id: context.membership_id, user_id: current_user.id)
    raise SchoolContext::Denied unless active
  end
end
