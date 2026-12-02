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
#   (`block_ids`) that are still candidates, in one transaction: the caller's
#   edit-access recheck first, then every target lesson locked in ascending
#   id order, then each lesson's blocks updated in ascending id order
#   (ContentBlock's deadlock-avoidance rule). After the locks, each lesson is
#   checked again: archived or moved since the preview, nothing left to
#   change, or the guard would break all skip that lesson with a reason. A
#   lesson whose blocks fail validation is rolled back to its savepoint and
#   skipped. Changed lessons are touched, so an open lesson editor sees them
#   as changed. The transaction sets SET LOCAL lock_timeout and
#   statement_timeout (transaction-scoped, safe behind PgBouncer's
#   transaction pooling), so a collision with other writers (deadlock, lock
#   wait or a slow statement) saves nothing and answers `busy` with every
#   lesson reported as skipped.
# - At most MAX_VIDEOS videos per request, which bounds the lessons locked. Requested videos that are
#   no longer in this curriculum are only counted (`unavailable_video_count`),
#   so nothing about another curriculum is shown.
class BulkOptionalExtras
  FILTERS = %w[class_recordings all].freeze
  ALL_OPTIONAL = "Every block would be optional. A required lesson needs at least one required block.".freeze
  NOTHING_LEFT = "Nothing to change. Someone changed these videos after the preview.".freeze
  ARCHIVED = "This lesson was archived after the preview.".freeze
  MOVED = "This lesson moved to another module after the preview.".freeze
  BUSY = "Someone else is editing these lessons. Nothing was changed. Try again.".freeze
  MAX_VIDEOS = 300
  TOO_MANY = "That's more than #{MAX_VIDEOS} videos at once. Choose one module at a time.".freeze

  class_attribute :lock_timeout, instance_accessor: false, default: "5s"
  class_attribute :statement_timeout, instance_accessor: false, default: "20s"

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

  # `before_lock` runs inside the transaction before any lesson is locked (the
  # caller's edit-access recheck); if it raises, nothing is saved.
  def apply!(block_ids:, before_lock: nil)
    requested = Array(block_ids).map(&:to_i).to_set
    changes = []
    skipped = []
    unavailable = 0
    raise ArgumentError, TOO_MANY if requested.size > MAX_VIDEOS

    ApplicationRecord.transaction do
      set_timeouts!
      before_lock&.call
      locked = targets(requested).lock("FOR NO KEY UPDATE").to_a
      unavailable = unavailable_count(requested, locked)
      locked.each do |lesson|
        blocks, reason = recheck(lesson, requested)
        if reason
          skipped << lesson_json(lesson, [], reason: reason)
          next
        end
        begin
          ApplicationRecord.transaction(requires_new: true) do
            lesson.with_authoring_lock(check_teaching_content: true) do
              blocks.each { |block| block.update!(metadata: block.metadata.to_h.merge("optional_extra" => true)) }
            end
          end
          changes << lesson_json(lesson, blocks)
        rescue ActiveRecord::RecordInvalid => error
          reason = error.record.errors.full_messages.to_sentence.presence || error.message
          skipped << lesson_json(lesson, [], reason: "Not changed: #{reason}")
        rescue ActiveRecord::RecordNotFound
          skipped << lesson_json(lesson, [], reason: NOTHING_LEFT)
        end
      end
    end
    summary(changes, skipped, unavailable: unavailable)
  rescue ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout, ActiveRecord::QueryCanceled
    busy_summary(requested)
  end

  private

  # The busy answer's reads get the same timeouts; if they time out too, answer
  # busy without the per-lesson list rather than waiting without a limit.
  def busy_summary(requested)
    ApplicationRecord.transaction do
      set_timeouts!
      lessons = targets(requested).to_a
      summary([], lessons.map { |lesson| lesson_json(lesson, [], reason: BUSY) }, unavailable: unavailable_count(requested, lessons)).merge(busy: true)
    end
  rescue ActiveRecord::LockWaitTimeout, ActiveRecord::QueryCanceled
    summary([], []).merge(busy: true)
  end

  # Transaction-scoped, so they end with the transaction (PgBouncer-safe).
  def set_timeouts!
    connection = ApplicationRecord.connection
    connection.execute("SET LOCAL lock_timeout = #{connection.quote(self.class.lock_timeout)}")
    connection.execute("SET LOCAL statement_timeout = #{connection.quote(self.class.statement_timeout)}")
  end

  def block_scope
    @context ? @context.scope(ContentBlock) : ContentBlock
  end

  def unavailable_count(requested, lessons)
    requested.size - block_scope.where(id: requested.to_a, lesson_id: lessons.map(&:id)).count
  end

  def modules
    scope = @context ? @context.scope(@curriculum.modules) : @curriculum.modules
    @module_id ? scope.where(id: @module_id) : scope
  end

  def lesson_scope
    @context ? @context.scope(Lesson) : Lesson
  end

  def lessons
    lesson_scope.where(module_id: modules.select(:id), archived_at: nil)
      .joins(:curriculum_module).includes(:curriculum_module, :content_blocks)
      .order("modules.position", :position, :id)
  end

  # Lessons anywhere in this curriculum holding a requested block, in
  # ascending id order for locking. Archived ones and ones moved out of the
  # chosen module are included so the recheck can say why they were left alone.
  def targets(requested)
    curriculum_modules = @context ? @context.scope(@curriculum.modules) : @curriculum.modules
    lesson_scope.where(module_id: curriculum_modules.select(:id), id: block_scope.where(id: requested.to_a).select(:lesson_id))
      .includes(:curriculum_module).order(:id)
  end

  # Under the lesson lock: the requested blocks still to change, or why not.
  def recheck(lesson, requested)
    return [ [], ARCHIVED ] if lesson.archived?
    return [ [], MOVED ] if @module_id && lesson.module_id != @module_id

    lesson.content_blocks.reload
    blocks = candidates(lesson).select { |block| requested.include?(block.id) }.sort_by(&:id)
    return [ [], NOTHING_LEFT ] if blocks.empty?
    return [ [], ALL_OPTIONAL ] if breaks_guard?(lesson, blocks)

    [ blocks, nil ]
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
      blocks: blocks.map { |block| { id: block.id, title: block.title.presence, block_type: block.block_type }.compact },
      reason: reason
    }.compact
  end

  def summary(changes, skipped, unavailable: nil)
    {
      filter: @filter,
      module_id: @module_id,
      video_count: changes.sum { |lesson| lesson[:blocks].length },
      lesson_count: changes.length,
      lessons: changes,
      skipped: skipped,
      unavailable_video_count: unavailable&.positive? ? unavailable : nil,
      max_video_count: MAX_VIDEOS
    }.compact
  end
end
