# Sets, moves, or clears the staff-set mark that names the one piece of work
# a course's review covers (Cohort#course_review_work_block). The caller
# authorizes lesson editing (LessonEditAccess) both before the transaction and
# inside it via `before_lock`.
#
# At most one block in a curriculum can carry the mark, across published, draft,
# and archived lessons. Marking a second block raises Conflict naming the
# currently marked block unless `move: true` is passed explicitly; moving clears
# the previous mark before saving the new one. Each changed block writes
# `course_review.work_marked` from its model callback.
#
# Locks follow Curriculum.lock_for_content!: the curriculum FOR UPDATE, then
# `before_lock` (which rechecks instructor grants FOR SHARE), then the blocks in
# ascending id. The lesson isn't touched: the mark isn't lesson content and the
# block editor never sends it, so an open editor's next save keeps it.
class CourseReviewWorkMark
  class Conflict < StandardError
    attr_reader :current_block

    def initialize(current_block)
      @current_block = current_block
      super(self.class.message_for(current_block))
    end

    def self.block_payload(block)
      {
        id: block.id,
        title: block.display_title(fallback: "Exercise"),
        lesson_id: block.lesson_id,
        lesson_title: block.lesson.title
      }
    end

    def self.message_for(block)
      lesson_title = block.lesson.title
      location = block.title.present? ? "\"#{block.title}\" in \"#{lesson_title}\"" : "\"#{lesson_title}\""
      "#{location} is already marked as this course's reviewed work. Move the mark here to replace it."
    end
  end

  # The database keeps one mark per curriculum. Content outside this school's
  # ownership can hold it: refuse without naming work the staff member can't see.
  class HiddenConflict < StandardError
    def initialize
      super("Another block in this course is already marked, and it isn't part of this school's content. Ask an administrator to check the course's content.")
    end
  end

  def initialize(block, before_lock: nil)
    @block = block
    @before_lock = before_lock
  end

  # Returns the ids of the other blocks whose mark was cleared.
  def call(marked:, move: false)
    curriculum_id = @block.lesson.curriculum_module.curriculum_id
    ApplicationRecord.transaction do
      Curriculum.lock_for_content!(curriculum_id, "FOR UPDATE")
      @before_lock&.call
      marked_ids = ContentBlock.course_review_work_in(curriculum_id).pluck(:id)
      blocks = ContentBlock.where(id: (marked_ids + [ @block.id ]).uniq).includes(:lesson).order(:id).lock.to_a
      block = blocks.find { |item| item.id == @block.id }
      raise ActiveRecord::RecordNotFound, "This block was deleted" unless block

      others = blocks.select { |item| item.id != @block.id && item.course_review_work }

      if marked && others.any? && !move
        raise Conflict.new(others.first)
      end

      cleared = marked ? others : []
      cleared.each { |item| item.update!(course_review_work: false) }
      block.update!(course_review_work: marked)
      @block.reload
      cleared.map(&:id)
    end
  rescue ActiveRecord::RecordNotUnique
    raise HiddenConflict
  end
end
