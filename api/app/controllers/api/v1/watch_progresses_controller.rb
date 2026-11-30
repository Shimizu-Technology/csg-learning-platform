module Api
  module V1
    class WatchProgressesController < ApplicationController
      include FileSchoolBoundary
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_student!, only: [ :update ]

      # PATCH /api/v1/watch_progress
      def update
        recording = recording_scope.find(params[:recording_id])
        require_feature!("recordings", recording.cohort)
        return if performed?
        enrollment = learner_enrollments.active.find_by(cohort: recording.cohort)

        unless enrollment && recording.published?
          render_forbidden("Recording is not available")
          return
        end

        # find_or_initialize_by + save is not atomic: two concurrent first-ever
        # pings (the player kicks one off on play and another on its first
        # interval tick before the first one persists) both see no row, both
        # build a new one, and the second save raises ActiveRecord::RecordNotUnique
        # against index_watch_progresses_on_user_id_and_recording_id, surfacing
        # as an unrescued 500. Retry once after looking the row back up so the
        # second ping merges with the first.
        with_learning_write_guard(enrollment) do
          progress = upsert_watch_progress(recording)

          if progress.save
            record_watch_activity!(progress, recording, enrollment)
            render json: {
              watch_progress: {
                recording_id: progress.recording_id,
                last_position_seconds: progress.last_position_seconds,
                total_watched_seconds: progress.total_watched_seconds,
                progress_percentage: progress.progress_percentage,
                completed: progress.completed,
                last_watched_at: progress.last_watched_at
              }
            }
          else
            render json: { errors: progress.errors.full_messages }, status: :unprocessable_entity
          end
        end
      rescue ActiveRecord::RecordNotUnique
        with_learning_write_guard(enrollment) do
          progress = upsert_watch_progress(recording, force_existing: true)
          if progress.save
            record_watch_activity!(progress, recording, enrollment)
            render json: {
              watch_progress: {
                recording_id: progress.recording_id,
                last_position_seconds: progress.last_position_seconds,
                total_watched_seconds: progress.total_watched_seconds,
                progress_percentage: progress.progress_percentage,
                completed: progress.completed,
                last_watched_at: progress.last_watched_at
              }
            }
          else
            render json: { errors: progress.errors.full_messages }, status: :unprocessable_entity
          end
        end
      end

      # GET /api/v1/watch_progress/student/:user_id
      def student_progress
        require_staff!
        return if performed?

        user = school_user_scope.find(params[:user_id])
        user_enrollments = current_school_context ? Enrollment.for_school(context: current_school_context).where(user_id: user.id) : user.enrollments
        progresses = (current_school_context ? current_school_context.scope(user.watch_progresses) : user.watch_progresses).includes(recording: :cohort)

        # Without an explicit cohort, preserve the active-enrollment behavior.
        # A cohort-scoped staff workspace may also inspect historical enrollments.
        cohort_ids = if params[:cohort_id].present?
          cohort_scope.find(params[:cohort_id]) if current_school_context
          user_enrollments.where(cohort_id: params[:cohort_id]).pluck(:cohort_id)
        else
          user_enrollments.where(status: :active).pluck(:cohort_id)
        end
        cohort_ids &= staff_cohort_scope.visible_cohorts.pluck(:id)
        if params[:cohort_id].present? && cohort_ids.empty?
          render json: { error: "Student is not enrolled in this cohort" }, status: :not_found
          return
        end
        progresses = progresses.where(recordings: { cohort_id: cohort_ids })
        all_recordings = recording_scope.student_visible.where(cohort_id: cohort_ids).includes(:cohort).order(:cohort_id, :position)
        progress_by_recording = progresses.index_by(&:recording_id)

        render json: {
          watch_progresses: all_recordings.map { |r|
            wp = progress_by_recording[r.id]
            {
              recording_id: r.id,
              recording_title: r.title,
              cohort_id: r.cohort_id,
              cohort_name: r.cohort.name,
              last_position_seconds: wp&.last_position_seconds || 0,
              total_watched_seconds: wp&.total_watched_seconds || 0,
              duration_seconds: wp&.duration_seconds || r.duration_seconds,
              progress_percentage: wp&.progress_percentage || 0,
              completed: wp&.completed || false,
              last_watched_at: wp&.last_watched_at
            }
          }
        }
      end

      # GET /api/v1/watch_progress/student/:user_id/lesson_videos
      # Per-student progress for in-lesson S3 video blocks across the curricula
      # they're actively enrolled in.
      def student_lesson_video_progress
        require_staff!
        return if performed?

        user = school_user_scope.find(params[:user_id])
        user_enrollments = current_school_context ? Enrollment.for_school(context: current_school_context).where(user_id: user.id) : user.enrollments
        enrollments = if params[:cohort_id].present?
          cohort_scope.find(params[:cohort_id]) if current_school_context
          user_enrollments.where(cohort_id: params[:cohort_id]).where(cohort_id: staff_cohort_scope.visible_cohorts.select(:id)).includes(:cohort)
        else
          user_enrollments.where(status: :active, cohort_id: staff_cohort_scope.visible_cohorts.select(:id)).includes(:cohort)
        end.to_a
        if params[:cohort_id].present? && enrollments.empty?
          render json: { error: "Student is not enrolled in this cohort" }, status: :not_found
          return
        end
        learners = LearnerProgress.for_all(enrollments)
        rows = enrollments.flat_map do |enrollment|
          StudentMediaProgress.lesson_video_blocks(learners.fetch(enrollment.id), context: current_school_context).map do |block|
            [ block, block.lesson.curriculum_module, block.lesson, enrollment.cohort ]
          end
        end

        block_ids = rows.map { |cb, _m, _l, _c| cb.id }
        progress_by_block = user.progresses.where(enrollment_id: enrollments.map(&:id), content_block_id: block_ids)
          .index_by { |progress| [ progress.enrollment_id, progress.content_block_id ] }

        render json: {
          lesson_videos: rows.map { |cb, mod, lesson, cohort|
            enrollment = enrollments.find { |item| item.cohort_id == cohort.id }
            p = progress_by_block[[ enrollment.id, cb.id ]]
            duration = cb.s3_video_duration_seconds
            pct = if duration&.positive? && p&.video_total_watched
              [ (p.video_total_watched.to_f / duration * 100).round(1), 100.0 ].min
            else
              0
            end
            {
              content_block_id: cb.id,
              title: cb.title.presence || lesson.title,
              lesson_title: lesson.title,
              module_title: mod.name,
              cohort_id: cohort.id,
              cohort_name: cohort.name,
              duration_seconds: duration,
              last_position_seconds: p&.video_last_position || 0,
              total_watched_seconds: p&.video_total_watched || 0,
              progress_percentage: pct,
              completed: learners.fetch(enrollment.id).block_state(cb) == LearnerProgress::BlockState::COMPLETE,
              completed_at: p&.completed_at,
              # For video progresses, updated_at advances on every player ping,
              # so it's the most accurate "last touched" signal we have.
              last_watched_at: p&.updated_at
            }
          }
        }
      end

      # GET /api/v1/cohorts/:cohort_id/watch_progress
      def cohort_progress
        require_staff!
        return if performed?

        cohort = cohort_scope.find(params[:cohort_id])
        return unless require_cohort_access!(cohort, teacher: true)
        recordings = (current_school_context ? current_school_context.scope(cohort.recordings) : cohort.recordings).ordered
        enrollments = current_school_context ? cohort.roster(context: current_school_context).active.includes(:user) : cohort.enrollments.active.joins(:user).includes(:user).merge(User.not_archived)

        watch_base = current_school_context ? current_school_context.scope(WatchProgress) : WatchProgress
        progress_data = watch_base
          .where(recording: recordings, user: enrollments.map(&:user))
          .index_by { |wp| [ wp.user_id, wp.recording_id ] }

        render json: {
          recordings: recordings.map { |r| { id: r.id, title: r.title, duration_seconds: r.duration_seconds } },
          students: enrollments.map { |e|
            {
              user_id: e.user_id,
              full_name: e.user.full_name,
              recordings: recordings.map { |r|
                wp = progress_data[[ e.user_id, r.id ]]
                {
                  recording_id: r.id,
                  progress_percentage: wp&.progress_percentage || 0,
                  completed: wp&.completed || false,
                  total_watched_seconds: wp&.total_watched_seconds || 0
                }
              }
            }
          }
        }
      end

      # GET /api/v1/cohorts/:cohort_id/lesson_video_progress
      # Per-student watch matrix for in-lesson S3 videos (content blocks of type
      # video or recording with an s3_video_key) across the cohort's curriculum.
      def cohort_lesson_video_progress
        require_staff!
        return if performed?

        cohort = cohort_scope.find(params[:cohort_id])
        return unless require_cohort_access!(cohort, teacher: true)
        enrollments = current_school_context ? cohort.roster(context: current_school_context).active.includes(:user) : cohort.enrollments.active.joins(:user).includes(:user).merge(User.not_archived)

        # Query only the ordered S3-backed video blocks for this cohort's
        # curriculum. The previous implementation eager-loaded the entire
        # curriculum tree and filtered in Ruby, which pulls a lot of irrelevant
        # non-video content into memory on larger cohorts.
        block_scope = ContentBlock
          .joins(lesson: :curriculum_module)
          .includes(lesson: :curriculum_module)
          .where(modules: { curriculum_id: cohort.curriculum_id }, block_type: %w[video recording])
          .where.not(s3_video_key: [ nil, "" ])
        if current_school_context
          block_scope = current_school_context.scope(block_scope)
            .where(curriculum_id: cohort.curriculum_id, lesson_id: cohort.teaching_lessons(context: current_school_context).select(:id))
        end
        video_blocks = block_scope
          .order("modules.position ASC, lessons.position ASC, content_blocks.position ASC")
          .map { |cb| [ cb, cb.lesson.curriculum_module, cb.lesson ] }

        block_ids = video_blocks.map { |cb, _m, _l| cb.id }
        progress_data = Progress
          .where(content_block_id: block_ids, enrollment_id: enrollments.map(&:id))
          .index_by { |p| [ p.user_id, p.content_block_id ] }

        render json: {
          videos: video_blocks.map { |cb, m, l|
            {
              id: cb.id,
              title: cb.title.presence || l.title,
              lesson_title: l.title,
              module_title: m.name,
              duration_seconds: cb.s3_video_duration_seconds
            }
          },
          students: enrollments.map { |e|
            {
              user_id: e.user_id,
              full_name: e.user.full_name,
              videos: video_blocks.map { |cb, _m, _l|
                p = progress_data[[ e.user_id, cb.id ]]
                duration = cb.s3_video_duration_seconds
                pct = if duration&.positive? && p&.video_total_watched
                  [ (p.video_total_watched.to_f / duration * 100).round(1), 100.0 ].min
                else
                  0
                end
                {
                  content_block_id: cb.id,
                  progress_percentage: pct,
                  completed: p&.status == "completed",
                  total_watched_seconds: p&.video_total_watched || 0
                }
              }
            }
          }
        }
      end

      private

      def recording_scope
        return Recording.all unless current_school_context

        current_school_context.scope(Recording).where(cohort_id: current_school_context.cohorts.select(:id))
      end

      def record_watch_activity!(progress, recording, enrollment)
        event_type = if progress.saved_change_to_completed? && progress.completed?
          "recording_completed"
        elsif progress.saved_change_to_total_watched_seconds? &&
            progress.total_watched_seconds_before_last_save.to_i.zero? && progress.total_watched_seconds.positive?
          "recording_started"
        end
        return unless event_type

        ActivityEvent.record!(event_type: event_type, actor: current_user,
          cohort: enrollment.cohort, record: recording, evidence: "player_reported")
      end

      # Build the WatchProgress row to save and apply the param-derived fields
      # (capped last_position, capped total_watched, last_watched_at). Used by both the
      # initial save attempt and the post-RecordNotUnique retry. Pass
      # force_existing: true after a uniqueness collision to skip the build path
      # and reload the row the racing request just inserted.
      def upsert_watch_progress(recording, force_existing: false)
        progress = if force_existing
          current_user.watch_progresses.find_by!(recording: recording)
        else
          current_user.watch_progresses.find_or_initialize_by(recording: recording)
        end
        progress.school_id ||= current_school_context.school_id if current_school_context

        progress.duration_seconds = recording.duration_for_playback(params[:duration_seconds])
        new_position = params[:last_position_seconds].to_i
        if progress.duration_seconds&.positive?
          new_position = [ new_position, progress.duration_seconds ].min
        end
        progress.last_position_seconds = [ new_position, 0 ].max

        progress.total_watched_seconds = WatchCredit.apply(progress,
          stored: progress.total_watched_seconds, reported: params[:total_watched_seconds], version: params[:watch_credit_version], duration: progress.duration_seconds)
        progress.last_watched_at = Time.current
        progress
      end

      def staff_cohort_scope
        @staff_cohort_scope ||= StaffCohortScope.new(current_user, context: current_school_context)
      end
    end
  end
end
