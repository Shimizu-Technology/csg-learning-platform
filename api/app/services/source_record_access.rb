# Who may open a submission, help request or follow-up plan while schools are
# active: the rule behind GET /api/v1/submissions/:id, /help_requests/:id and
# /interventions/:id, shared with message source cards (MessageSource) so a
# card shows a record exactly when its detail page would open.
#
# The record itself must belong to the viewer's school (an unowned legacy row
# never passes through a school-owned association). Cohort access comes in as
# `cohorts`, the record's cohort ids this context can open, decided for many
# viewers at once by `cohort_ids`; `features` are the school's feature
# defaults. Neither predicate queries for a loaded record, so a page of cards
# or a broadcast decides every viewer in a fixed number of queries.
module SourceRecordAccess
  module_function

  # user id => Set of the ids among `cohort_ids` each staff or observer
  # context can open (SchoolContext#accessible_cohorts, which is what
  # User#can_teach_cohort? and StaffCohortScope#visible_cohorts decide for
  # staff): admins and observers every cohort the school owns, instructors the
  # ones they're assigned to. Learners open no cohort here. `contexts` (user id
  # => SchoolContext) are all for one school. At most two queries.
  def cohort_ids(contexts, cohort_ids)
    readers = contexts.select { |_user_id, context| context&.staff? || context&.observer? }
    cohort_ids = cohort_ids.compact.uniq
    return {} if readers.empty? || cohort_ids.empty?

    school = readers.each_value.first
    owned = school.cohorts.where(id: cohort_ids).pluck(:id).to_set
    instructor_ids = readers.select { |_user_id, context| context.instructor? }.keys
    assigned = if owned.any? && instructor_ids.any?
      school.scope(CohortInstructorAssignment).where(user_id: instructor_ids, cohort_id: owned.to_a)
        .pluck(:user_id, :cohort_id)
        .group_by(&:first).transform_values { |rows| rows.map(&:last).to_set }
    else
      {}
    end
    readers.to_h { |user_id, context| [ user_id, context.instructor? ? assigned.fetch(user_id, Set.new) : owned ] }
  end

  # The school's feature defaults, as require_feature! reads them.
  def features(context)
    FeatureSwitches.for_setting(SchoolSetting.for_context(context))
  end

  # SubmissionsController#authorize_submission_read!. Reads the submission's
  # enrollment (with its cohort) and, for observers, its block and lesson.
  def submission?(submission, user:, context:, cohorts:)
    return false unless context&.for_user?(user) && context.owns?(submission)

    enrollment = submission.enrollment
    if context.observer?
      lesson = submission.content_block&.lesson
      return enrollment.present? && context.owns?(enrollment) && cohorts.include?(enrollment.cohort_id) &&
        context.owns?(submission.content_block) && context.owns?(lesson) && !lesson.archived? && lesson.published? &&
        lesson.curriculum_id == enrollment.cohort&.curriculum_id
    end
    return true if submission.user_id == user.id

    context.staff? && enrollment.present? && context.owns?(enrollment) && cohorts.include?(enrollment.cohort_id)
  end

  # HelpRequestsController#show: staff see requests in the cohorts they can
  # open, and nothing else, not even a request they once made as a learner;
  # anyone else sees only their own, behind the cohort's help_requests switch.
  def help_request?(help_request, user:, context:, cohorts:, features:)
    return false unless context&.for_user?(user) && context.owns?(help_request) && context.owns?(help_request.cohort)
    return cohorts.include?(help_request.cohort_id) if context.staff?

    help_request.student_id == user.id && FeatureSwitches.for(cohort: help_request.cohort, school: features)["help_requests"] == true
  end

  # InterventionsController#show (staff only).
  def intervention?(intervention, user:, context:, cohorts:)
    enrollment = intervention.enrollment
    context&.for_user?(user) && context.staff? && context.owns?(intervention) &&
      enrollment&.school_id == context.school_id && cohorts.include?(enrollment.cohort_id)
  end

  # StudyHelper::ConversationAccess: staff read conversations in the cohorts
  # they can teach; the learner who owns a learner-visible thread reads it
  # when not an observer; observers never read one, even their own. Expired
  # conversations read as unavailable to everyone.
  def study_helper_thread?(thread, user:, context:, cohorts:, now: Time.current)
    return false unless context&.for_user?(user) && context.owns?(thread) && context.owns?(thread.cohort)
    return false unless thread.metadata_expires_at && thread.metadata_expires_at > now
    return false if context.observer?
    return cohorts.include?(thread.cohort_id) if context.staff?

    thread.user_id == user.id && thread.learner_visible?
  end

  # The detail endpoints' lookups: the same rules as relations.
  def help_requests(context:, user:)
    scope = context.scope(HelpRequest)
    context.staff? ? scope.where(cohort_id: context.accessible_cohorts(user).select(:id)) : scope.where(student_id: user.id)
  end

  def interventions(context:, user:)
    context.scope(Intervention).joins(:enrollment)
      .where(enrollments: { school_id: context.school_id, cohort_id: context.accessible_cohorts(user).select(:id) })
  end
end
