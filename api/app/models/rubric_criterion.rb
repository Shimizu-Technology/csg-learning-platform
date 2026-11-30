class RubricCriterion < ApplicationRecord
  include CurriculumOwnership

  self.table_name = "rubric_criteria"

  belongs_to :rubric
  curriculum_owned_by :rubric
  belongs_to :learning_objective, optional: true
  has_many :submission_criterion_results, inverse_of: :rubric_criterion, dependent: :restrict_with_error

  validates :title, presence: true, length: { maximum: 160 }
  validates :description, presence: true, length: { maximum: 1_500 }
  validates :position, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validate :objective_matches_curriculum
  validate :changes_preserve_recorded_results, on: :update

  scope :ordered, -> { order(:position, :id) }

  private

  def objective_matches_curriculum
    return if learning_objective.nil?

    same_curriculum = learning_objective.curriculum_id == rubric&.curriculum_id
    same_school = school_id.nil? || learning_objective.school_id == school_id
    return if same_curriculum && same_school

    errors.add(:learning_objective, "must belong to the rubric curriculum")
  end

  def changes_preserve_recorded_results
    return unless has_changes_to_save? && submission_criterion_results.exists?

    errors.add(:base, "Criterion cannot be changed after feedback has been recorded")
  end
end
