class SubmissionCriterionResult < ApplicationRecord
  include LearnerWorkOwnership
  learner_work_owned_by :submission, rubric: true

  enum :rating, { exceeds: 0, meets: 1, developing: 2, redo: 3 }, validate: true

  belongs_to :submission
  belongs_to :rubric_criterion, class_name: "RubricCriterion", foreign_key: :rubric_criterion_id,
             inverse_of: :submission_criterion_results

  validates :rubric_criterion_id, uniqueness: { scope: :submission_id }
  validate :criterion_matches_submission_rubric

  private

  def criterion_matches_submission_rubric
    expected_rubric_id = if SchoolContext.enabled?
      submission&.rubric_id || submission&.content_block&.rubric_id
    else
      submission&.content_block&.rubric_id
    end
    same_rubric = expected_rubric_id.present? && expected_rubric_id == rubric_criterion&.rubric_id
    if SchoolContext.enabled? && submission&.school_id.present?
      same_rubric &&= rubric_criterion&.school_id == submission.school_id &&
        rubric_criterion&.curriculum_id == submission.curriculum_id
    end
    return if same_rubric

    errors.add(:rubric_criterion, "must belong to the submission rubric")
  end
end
