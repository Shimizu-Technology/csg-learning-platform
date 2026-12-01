# Hosted video uploads can target an existing block or the lesson that will
# contain a new block. Consumption runs in the transaction that saves the block.
class LessonVideoGrants
  BLOCK_PURPOSES = %w[content_video_upload content_video_multipart_upload].freeze
  PURPOSES = (BLOCK_PURPOSES + S3ObjectGrant::NEW_LESSON_VIDEO_PURPOSES).freeze

  def initialize(context:, actor:, lesson:)
    @context = context
    @actor = actor
    @lesson = lesson
  end

  def verify!(key, block: nil)
    return unless SchoolContext.enabled? && key.present?

    grant = StorageGrant.verify!(context: @context, actor: @actor, s3_key: key,
      purposes: PURPOSES, allow_states: %w[issued uploaded completed])
    parent = S3ObjectGrant::NEW_LESSON_VIDEO_PURPOSES.include?(grant.purpose) && !grant.completed? ? @lesson : block
    unless parent && grant.matches_parent?(parent)
      raise StorageGrant::Denied.new("Storage grant target mismatch", code: "storage_grant_parent_mismatch")
    end
  end

  def consume!(key, block:)
    return unless SchoolContext.enabled? && key.present?

    StorageGrant.consume!(context: @context, actor: @actor, s3_key: key,
      purposes: PURPOSES, parent: block, allow_completed: true)
  end
end
