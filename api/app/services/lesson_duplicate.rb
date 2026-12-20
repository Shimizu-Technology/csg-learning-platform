# Duplicates a lesson within its module (T-12, W5 PR 5.3 part 2).
#
# Block identity rules: every block of the copy is a new row (with its own
# retrieval check and objective alignments), so no learner data is copied
# or shared. Progress, submissions, watch credit and quiz attempts stay on
# the original. Rubrics and learning objectives are curriculum-level and are
# referenced, not copied. A hosted video is shared by key; S3ObjectCleanup
# only deletes an object once no block references it.
#
# The copy starts archived, on the same day just after the original, so
# learners don't see a second identical lesson until an admin edits and
# restores it.
#
# Locks, after every hosted video key is checked in storage and in the order
# Curriculum.lock_for_content! documents: the curriculum FOR SHARE (a move,
# which takes it FOR UPDATE, finishes first or waits), then the lesson's
# module FOR NO KEY UPDATE (the copy is inserted there), then the original lesson
# FOR SHARE (authors' saves wait, learners don't).
#
# Video keys are verified (and their transaction-scoped advisory locks taken)
# before any row lock. An author can still replace a video between that check
# and the lesson lock. Validating the new key would then take its advisory
# lock after the lesson lock, the reverse of an editor that already holds the
# key and is waiting for the lesson, so the two would deadlock. Instead, any
# key found under the row locks that wasn't verified rolls the attempt back,
# releasing every lock, and the whole duplicate starts again from the storage
# checks (at most MAX_ATTEMPTS times).
class LessonDuplicate
  COPY_SUFFIX = " (copy)".freeze
  MAX_ATTEMPTS = 3

  # Raised inside the transaction to roll an attempt back; never escapes.
  class MediaChanged < StandardError; end

  def initialize(lesson:, user:, context: SchoolContext.current)
    @lesson = lesson
    @user = user
    @scoped = SchoolContext.enabled?
    @context = context if @scoped && context&.for_user?(user)
  end

  def duplicate!
    raise SchoolContext::Denied if @scoped && !(@context && @context.owns?(@lesson))

    attempts = 0
    begin
      attempts += 1
      duplicate_once!
    rescue MediaChanged
      retry if attempts < MAX_ATTEMPTS
      raise ActiveRecord::RecordInvalid.new(invalid_lesson("This lesson's videos kept changing while it was being copied. Try again."))
    end
  end

  private

  def duplicate_once!
    ApplicationRecord.transaction do
      # Sorted so two transactions verifying the same keys take their
      # advisory locks in the same order.
      verified = current_video_keys.to_h do |key|
        problem = S3ObjectCleanup.verify_attachment(key)
        raise ActiveRecord::RecordInvalid.new(invalid_lesson("A hosted video in this lesson #{problem}")) if problem

        [ key, true ]
      end
      curriculum_scope = @scoped ? @context.scope(Curriculum) : Curriculum
      module_scope = @scoped ? @context.scope(CurriculumModule) : CurriculumModule
      lesson_scope = @scoped ? @context.scope(Lesson) : Lesson

      curriculum_scope.where(id: @lesson.curriculum_module.curriculum_id).lock("FOR SHARE").pick(:id) ||
        raise(ActiveRecord::RecordNotFound.new("Couldn't find Curriculum", "Curriculum", "id", @lesson.curriculum_module.curriculum_id))
      # Moves stay inside the curriculum and hold its lock, so the module read
      # after it is the one the lesson is in until this commits.
      module_id = lesson_scope.where(id: @lesson.id).pick(:module_id) || raise(ActiveRecord::RecordNotFound.new("Couldn't find Lesson", "Lesson", "id", @lesson.id))
      module_scope.where(id: module_id).lock("FOR NO KEY UPDATE").pick(:id)
      lesson_scope.where(id: @lesson.id).lock("FOR SHARE").pick(:id)
      @lesson.reload
      if @scoped
        blocks = @lesson.content_blocks
        if AuthoringContentClone.incomplete_tree_ownership?(
          source: @lesson.curriculum_module.curriculum, module_ids: [ module_id ], lesson_ids: [ @lesson.id ], block_ids: blocks.ids
        )
          raise ActiveRecord::RecordInvalid.new(invalid_lesson("Source curriculum ownership is incomplete and cannot be cloned until backfill finishes"))
        end
      end
      # Never validate an unverified key here: that would take its advisory
      # lock while holding the lesson.
      raise MediaChanged if @lesson.content_blocks.any? { |block| block_video_keys(block).any? { |key| !verified[key] } }

      S3ObjectCleanup.authorize_video_copy!(@lesson.content_blocks, context: @context, verified_keys: verified) if @scoped

      copy = @lesson.curriculum_module.all_lessons.create!(
        title: copy_title,
        lesson_type: @lesson.lesson_type,
        video_layout: @lesson.video_layout,
        release_day: @lesson.release_day,
        position: @lesson.position,
        required: @lesson.required,
        requires_submission: @lesson.requires_submission,
        archived_at: Time.current
      )
      block_ids = {}
      blocks = @scoped ? @context.scope(@lesson.content_blocks) : @lesson.content_blocks
      blocks.includes(:knowledge_check, :exercise_check_policies).each do |block|
        new_block = copy.content_blocks.new(
          # A duplicated lesson never copies course-wide marks.
          block.attributes.except("id", "lesson_id", "created_at", "updated_at", "s3_video_uploaded_by_id", "s3_video_uploaded_at", "study_helper_final_project", "course_review_work")
        )
        if block.s3_video_key.present?
          new_block.verified_s3_video_key = block.s3_video_key
          new_block.s3_video_uploaded_by_id = block.s3_video_uploaded_by_id
          new_block.s3_video_uploaded_at = block.s3_video_uploaded_at
        end
        new_block.verified_video_version_keys = verified.keys
        new_block.save!
        if (check = block.knowledge_check) && (!@scoped || @context.owns?(check))
          new_block.create_knowledge_check!(check.attributes.except("id", "content_block_id", "created_at", "updated_at"))
        end
        block.exercise_check_policies.sort_by(&:version).each do |policy|
          next if @scoped && !@context.owns?(policy)

          new_block.exercise_check_policies.create!(
            policy.attributes.except("id", "content_block_id", "created_at", "updated_at")
          )
        end
        block_ids[block.id] = new_block.id
      end
      copy.content_blocks.each do |block|
        body = LessonVideoMarkers.remap(block.body, block_ids)
        block.update!(body: body) if body != block.body
      end
      alignments = @scoped ? @context.scope(@lesson.objective_alignments) : @lesson.objective_alignments
      alignments.order(:position, :id).each do |alignment|
        copy.objective_alignments.create!(
          learning_objective_id: alignment.learning_objective_id,
          content_block_id: alignment.content_block_id && block_ids.fetch(alignment.content_block_id),
          position: alignment.position
        )
      end
      copy.ensure_required_teaching_content!
      copy
    end
  end

  # Read from the database, not the (possibly preloaded) association, so a
  # retry sees the video that replaced the one it couldn't use.
  def current_video_keys
    ApplicationRecord.uncached do
      scope = @scoped ? @context.scope(ContentBlock) : ContentBlock
      blocks = scope.where(lesson_id: @lesson.id)
      if @scoped
        blocks = blocks.to_a
        S3ObjectCleanup.authorize_video_copy!(blocks, context: @context)
      else
        blocks = blocks.select(:s3_video_key, :metadata)
      end
      blocks.flat_map { |block| block_video_keys(block) }.uniq.sort
    end
  end

  def block_video_keys(block)
    ([ block.s3_video_key ] + block.video_version_keys).compact_blank
  end

  def copy_title
    limit = Lesson.columns_hash["title"].limit
    title = "#{@lesson.title}#{COPY_SUFFIX}"
    limit ? title.first(limit) : title
  end

  def invalid_lesson(message)
    @lesson.errors.add(:base, message)
    @lesson
  end
end
