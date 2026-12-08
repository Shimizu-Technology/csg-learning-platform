# The instructor a learner's lesson pages name: the cohort's support
# instructor while they are valid, else the first instructor assigned to the
# cohort, and nobody when the learner has blocked that person. Without a
# school context, the legacy rule: the support instructor, else the first
# unarchived instructor.
module LessonInstructor
  module_function

  def for(cohort, context, learner_user_id:)
    instructor = if context
      (cohort.valid_support_instructor? ? cohort.support_instructor : nil) ||
        cohort.current_instructor_assignments(context: context).includes(:user).order(:user_id).first&.user
    else
      cohort.support_instructor || cohort.instructors.not_archived.order(:id).first
    end
    return nil unless instructor
    return nil if UserBlock.between(learner_user_id, [ instructor.id ]).exists?

    instructor
  end
end
