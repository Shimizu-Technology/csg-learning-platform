# Sets or clears the owner-set mark that names a course's final project for
# the study helper checks (Curriculum#study_helper_final_project_blocks). The
# caller checks PlatformOwner.granted_to?. Marking a block clears the mark on
# every other block in its curriculum, archived and draft lessons included, so
# a course has at most one. Each changed block writes
# study_helper.final_project_marked from its model callback.
#
# Locks follow Curriculum.lock_for_content!: the curriculum FOR UPDATE (so two
# marks, or a mark and a package import, can't both win), then the blocks in
# ascending id. The lesson isn't touched: the mark isn't lesson content and the
# block editor never sends it, so an open editor's next save keeps it.
class StudyHelperFinalProjectMark
  def initialize(block)
    @block = block
  end

  # Returns the ids of the other blocks whose mark was cleared.
  def call(marked:)
    curriculum_id = @block.lesson.curriculum_module.curriculum_id
    ApplicationRecord.transaction do
      Curriculum.lock_for_content!(curriculum_id, "FOR UPDATE")
      marked_ids = ContentBlock.study_helper_final_project_in(curriculum_id).pluck(:id)
      blocks = ContentBlock.where(id: (marked_ids + [ @block.id ]).uniq).order(:id).lock.to_a
      block = blocks.find { |item| item.id == @block.id }
      cleared = marked ? blocks.reject { |item| item.id == @block.id || !item.study_helper_final_project } : []
      cleared.each { |item| item.update!(study_helper_final_project: false) }
      block.update!(study_helper_final_project: marked)
      @block.reload
      cleared.map(&:id)
    end
  end
end
