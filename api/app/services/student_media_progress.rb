# Media totals shared by the web and native staff profile. Lesson completion
# follows LearnerProgress; class recordings keep their existing watch credit.
class StudentMediaProgress
  def initialize(enrollment:, progress:)
    @enrollment = enrollment
    @progress = progress
  end

  def self.lesson_video_blocks(progress, context: nil)
    blocks = progress.lessons.flat_map(&:content_blocks).select { |block| %w[video recording].include?(block.block_type) && block.s3_video_key.present? }
    return blocks unless context

    curriculum_id = progress.enrollment.curriculum_id
    blocks.select { |block| context.owns?(block) && block.curriculum_id == curriculum_id }
  end

  def call(context: nil)
    recordings = Recording.student_visible.where(cohort_id: @enrollment.cohort_id)
    recordings = context.scope(recordings) if context
    videos = self.class.lesson_video_blocks(@progress, context: context)
    watch_scope = context ? context.scope(WatchProgress) : WatchProgress
    completed_recordings = watch_scope.where(user_id: @enrollment.user_id, recording_id: recordings.select(:id), completed: true).count
    {
      recordings_completed: completed_recordings,
      recordings_total: recordings.count,
      lesson_videos_completed: videos.count { |block| @progress.block_state(block) == LearnerProgress::BlockState::COMPLETE },
      lesson_videos_total: videos.size,
      videos_completed: completed_recordings + videos.count { |block| @progress.block_state(block) == LearnerProgress::BlockState::COMPLETE }
    }
  end
end
