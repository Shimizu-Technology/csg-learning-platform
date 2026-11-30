class ObjectiveAlignment < ApplicationRecord
  include CurriculumOwnership

  belongs_to :learning_objective
  belongs_to :lesson
  curriculum_owned_by :lesson
  belongs_to :content_block, optional: true

  validates :position, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :learning_objective_id, uniqueness: { scope: :content_block_id }, if: :content_block_id?
  validates :learning_objective_id, uniqueness: { scope: :lesson_id }, unless: :content_block_id?
  validate :target_matches_objective_curriculum
  validate :content_block_belongs_to_lesson

  scope :ordered, -> { order(:position, :id) }

  private

  def target_matches_objective_curriculum
    return unless learning_objective && lesson

    same_curriculum = learning_objective.curriculum_id == lesson.curriculum_module.curriculum_id
    same_school = school_id.nil? || learning_objective.school_id == school_id
    return if same_curriculum && same_school

    errors.add(:learning_objective, "must belong to the target lesson curriculum")
  end

  def content_block_belongs_to_lesson
    return unless content_block && lesson

    same_lesson = content_block.lesson_id == lesson_id
    same_school = school_id.nil? || content_block.school_id == school_id
    return if same_lesson && same_school

    errors.add(:content_block, "must belong to the target lesson")
  end
end
