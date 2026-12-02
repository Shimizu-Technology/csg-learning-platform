# Marks many lesson videos as optional extras at once (W4-VIDLAYOUT-2), from
# a curriculum or one of its modules. Staff preview the change first: it
# lists the videos that would become optional and the lessons left alone.
#
# Rules:
# - Candidates are video and recording blocks that aren't optional yet, in
#   lessons that aren't archived. The "class_recordings" filter keeps only
#   blocks with a video link (video_url), which is how class recordings are
#   added; "all" takes every video.
# - A required lesson needs at least one required block (Lesson's
#   REQUIRED_TEACHING_CONTENT_MESSAGE). A lesson the change would leave with
#   none is skipped whole and reported, never partly changed.
# - Applying only changes blocks the staff member saw in the preview
#   (`block_ids`) that are still candidates. Each lesson is changed under its
#   authoring lock, so the guard is checked against the blocks as they are at
#   that moment, and an open lesson editor sees the lesson as changed.
class BulkOptionalExtras
  FILTERS = %w[class_recordings all].freeze
  ALL_OPTIONAL = "Every block would be optional. A required lesson needs at least one required block.".freeze

  class Skip < StandardError; end

  def initialize(curriculum:, module_id: nil, filter: "class_recordings", context: nil)
    @curriculum = curriculum
    @module_id = module_id.presence&.to_i
    @filter = FILTERS.include?(filter.to_s) ? filter.to_s : "class_recordings"
    @context = context
  end

  def preview
    changes = []
    skipped = []
    lessons.each do |lesson|
      blocks = candidates(lesson)
      next if blocks.empty?

      if breaks_guard?(lesson, blocks)
        skipped << lesson_json(lesson, blocks, reason: ALL_OPTIONAL)
      else
        changes << lesson_json(lesson, blocks)
      end
    end
    summary(changes, skipped)
  end

  # `before_lock` runs inside each lesson's transaction before the lesson is
  # locked (the caller's edit-access recheck).
  def apply!(block_ids:, before_lock: nil)
    requested = Array(block_ids).map(&:to_i).to_set
    changes = []
    skipped = []
    lessons.each do |lesson|
      next unless lesson.content_blocks.any? { |block| requested.include?(block.id) }

      begin
        changed = nil
        ApplicationRecord.transaction do
          before_lock&.call
          lesson.with_authoring_lock(check_teaching_content: true) do
            lesson.content_blocks.reload
            blocks = candidates(lesson).select { |block| requested.include?(block.id) }
            raise Skip, "Nothing to change. Someone changed these videos after the preview." if blocks.empty?
            raise Skip, ALL_OPTIONAL if breaks_guard?(lesson, blocks)

            blocks.each { |block| block.update!(metadata: block.metadata.to_h.merge("optional_extra" => true)) }
            changed = blocks
          end
        end
        changes << lesson_json(lesson, changed)
      rescue Skip => error
        skipped << lesson_json(lesson, [], reason: error.message)
      rescue ActiveRecord::RecordInvalid => error
        reason = error.record.errors.full_messages.to_sentence.presence || error.message
        skipped << lesson_json(lesson, [], reason: "Not changed: #{reason}")
      end
    end
    summary(changes, skipped)
  end

  private

  def lessons
    modules = @context ? @context.scope(@curriculum.modules) : @curriculum.modules
    modules = modules.where(id: @module_id) if @module_id
    Lesson.where(module_id: modules.select(:id), archived_at: nil)
      .joins(:curriculum_module).includes(:curriculum_module, :content_blocks)
      .order("modules.position", :position, :id)
  end

  def candidates(lesson)
    lesson.teaching_content_blocks.sort_by(&:position).select do |block|
      (block.video? || block.recording?) && !block.optional_extra? &&
        (@filter == "all" || block.video_url.present?)
    end
  end

  def breaks_guard?(lesson, blocks)
    return false unless lesson.required?

    ids = blocks.map(&:id).to_set
    lesson.teaching_content_blocks.none? { |block| !ids.include?(block.id) && !block.optional_extra? }
  end

  def lesson_json(lesson, blocks, reason: nil)
    {
      id: lesson.id,
      title: lesson.title,
      module: { id: lesson.module_id, name: lesson.curriculum_module.name },
      required: lesson.required?,
      blocks: blocks.map { |block| { id: block.id, title: block.title.presence, block_type: block.block_type } },
      reason: reason
    }.compact
  end

  def summary(changes, skipped)
    {
      filter: @filter,
      module_id: @module_id,
      video_count: changes.sum { |lesson| lesson[:blocks].length },
      lesson_count: changes.length,
      lessons: changes,
      skipped: skipped
    }.compact
  end
end
