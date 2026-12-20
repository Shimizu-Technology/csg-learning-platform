module Api
  module V1
    class ContentBlocksController < ApplicationController
      include CurriculumSchoolBoundary
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      after_action :no_store_staff_response!, only: [ :index, :show, :create, :update, :generic_video_presign, :video_presign, :study_helper_final_project, :course_review_work ]
      before_action :require_staff!, except: [ :video_stream, :video_progress ]
      before_action :require_student!, only: [ :video_progress ]
      include LessonEditAuthorization
      before_action :set_lesson, only: [ :index, :create ]
      before_action :set_content_block, only: [ :show, :update, :destroy, :video_presign, :video_stream, :video_progress, :study_helper_final_project, :course_review_work ]
      before_action :require_study_helper_owner!, only: [ :study_helper_final_project ]
      # Admins, or instructors with editing access for every cohort using the
      # lesson's curriculum (LessonEditAccess). Writes re-check in their
      # transaction before the lesson lock.
      before_action -> { require_lesson_edit_access!(edited_lesson.curriculum_module.curriculum) }, only: [ :create, :update, :destroy, :video_presign, :course_review_work ]
      before_action :require_lesson_media_upload_access!, only: [ :generic_video_presign ]
      before_action :authorize_video_access!, only: [ :video_stream ]
      before_action :authorize_video_progress!, only: [ :video_progress ]

      # GET /api/v1/lessons/:lesson_id/content_blocks
      def index
        blocks = scoped_lesson_blocks(@lesson)
        render json: { content_blocks: blocks.map { |cb| block_json(cb) } }
      end

      # GET /api/v1/content_blocks/:id
      def show
        render json: { content_block: block_json(@content_block) }
      end

      # POST /api/v1/lessons/:lesson_id/content_blocks
      def create
        block = @lesson.content_blocks.new(block_params)
        stamp_s3_video_upload_metadata(block) if block.s3_video_key.present?
        saved = ApplicationRecord.transaction do
          block.verified_s3_video_key = verify_new_video_key!(block.s3_video_key, current: nil)
          recheck_lesson_edit_access!(@lesson.curriculum_module.curriculum)
          @lesson.with_authoring_lock(check_teaching_content: true) do
            block.save || raise(ActiveRecord::Rollback)
            lesson_video_grants(@lesson).consume!(block.s3_video_key, block: block)
            true
          end
        end
        return if performed?

        if saved
          render json: { content_block: block_json(block) }, status: :created
        else
          render json: { errors: block.errors.full_messages }, status: :unprocessable_entity
        end
      rescue ActiveRecord::RecordInvalid => error
        render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
      end

      # PATCH /api/v1/content_blocks/:id
      #
      # Replacing a video (hosted upload or link) that students have progress
      # on resets that progress, so it's refused with 422 unless the request
      # sends confirm_watch_reset=true. Installed mobile builds can't ask for
      # that confirmation; they show the refusal, which points to the web
      # editor. Old watch credit is never carried over to new media.
      def update
        old_s3_key = @content_block.s3_video_key

        ApplicationRecord.transaction do
          # Storage is checked before the lesson or block is locked.
          key = block_params[:s3_video_key]
          verified_key = verify_new_video_key!(key, current: @content_block.s3_video_key, block: @content_block)
          recheck_lesson_edit_access!(edited_lesson.curriculum_module.curriculum)
          @content_block.lesson.with_authoring_lock(check_teaching_content: true) do
            @content_block.reload(lock: SchoolContext.enabled? && key.present? && "FOR NO KEY UPDATE")
            old_s3_key = @content_block.s3_video_key
            @content_block.assign_attributes(block_params)
            @content_block.confirm_watch_reset = confirm_watch_reset?
            @content_block.verified_s3_video_key = verified_key

            if @content_block.s3_video_key != old_s3_key
              # The locked authoritative duration belongs to the old file. Clear
              # it so the next first reporter relocks it for the new one.
              if old_s3_key.present? && !block_params.key?(:s3_video_duration_seconds)
                @content_block.s3_video_duration_seconds = nil
              end
              if @content_block.s3_video_key.present?
                stamp_s3_video_upload_metadata(@content_block)
              else
                @content_block.s3_video_uploaded_by = nil
                @content_block.s3_video_uploaded_at = nil
              end
            end

            unless @content_block.save
              render json: { errors: @content_block.errors.full_messages }, status: :unprocessable_entity
              raise ActiveRecord::Rollback
            end
            if @content_block.s3_video_key != old_s3_key
              lesson_video_grants(@content_block.lesson).consume!(@content_block.s3_video_key, block: @content_block)
            end
          end
        end
        return if performed?

        # S3 cleanup is intentionally outside the transaction: rolling back a
        # successful object delete is not possible, and a failed delete should
        # not block the DB update.
        if old_s3_key.present? && @content_block.s3_video_key != old_s3_key
          S3ObjectCleanup.delete_if_unreferenced(old_s3_key, **(SchoolContext.enabled? ? { school_id: current_school_context.school_id } : {}))
        end
        render json: { content_block: block_json(@content_block) }
      rescue ActiveRecord::RecordInvalid => error
        render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
      end

      # DELETE /api/v1/content_blocks/:id
      def destroy
        ApplicationRecord.transaction do
          recheck_lesson_edit_access!(edited_lesson.curriculum_module.curriculum)
          @content_block.lesson.with_authoring_lock(check_teaching_content: true) { @content_block.destroy! }
        end
        head :no_content
      rescue ActiveRecord::RecordNotDestroyed, ActiveRecord::RecordInvalid => error
        render json: { error: error.record.errors.full_messages.to_sentence.presence || "Failed to delete content block" }, status: :unprocessable_entity
      end

      # POST /api/v1/video_presign — generic presign (staff only, no content block needed)
      def generic_video_presign
        unless S3Service.configured?
          render json: { error: "S3 not configured" }, status: :service_unavailable
          return
        end

        content_type = validated_video_content_type(params[:content_type] || "video/mp4")
        return if content_type.nil?

        filename = params[:filename]
        safe_name = filename.to_s.gsub(/[^a-zA-Z0-9._-]/, "_")
        s3_key = "content_videos/#{SecureRandom.uuid}/#{safe_name}"

        presigned = presign_video_upload(s3_key: s3_key, content_type: content_type)
        return if performed?

        render json: {
          upload_url: presigned.url,
          fields: presigned.fields,
          s3_key: s3_key
        }.merge(SchoolContext.enabled? ? { complete_upload: true } : {})
      end

      # PATCH /api/v1/content_blocks/:id/study_helper_final_project
      #
      # Owner-only: marks or unmarks the block as its course's final project
      # for the study helper checks. Marking clears any other mark in the
      # course; cleared_block_ids names those blocks.
      def study_helper_final_project
        marked = params[:marked]
        unless [ true, false ].include?(marked)
          return render json: { errors: [ "marked must be true or false" ] }, status: :unprocessable_entity
        end

        cleared = StudyHelperFinalProjectMark.new(@content_block).call(marked: marked)
        render json: {
          content_block: { id: @content_block.id, study_helper_final_project: @content_block.study_helper_final_project },
          cleared_block_ids: cleared
        }
      rescue ActiveRecord::RecordInvalid => error
        render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
      end

      # PATCH /api/v1/content_blocks/:id/course_review_work
      #
      # Staff with lesson editing access: marks, moves, or clears the one block
      # a course's review covers. Marking a second block in the curriculum
      # returns 409 naming the currently marked block unless move: true is sent
      # with replace_block_id naming that block.
      def course_review_work
        marked = params[:marked]
        unless [ true, false ].include?(marked)
          return render json: { errors: [ "marked must be true or false" ] }, status: :unprocessable_entity
        end
        move = params.key?(:move) ? params[:move] : false
        unless [ true, false ].include?(move)
          return render json: { errors: [ "move must be true or false" ] }, status: :unprocessable_entity
        end
        replacing = params[:replace_block_id]
        unless replacing.nil? && !params.key?(:replace_block_id) || replacing.is_a?(Integer)
          return render json: { errors: [ "replace_block_id must be a block id" ] }, status: :unprocessable_entity
        end

        curriculum = @content_block.lesson.curriculum_module.curriculum
        cleared = CourseReviewWorkMark.new(
          @content_block,
          before_lock: -> { recheck_lesson_edit_access!(curriculum) }
        ).call(marked: marked, move: move, replacing: replacing)
        render json: {
          content_block: { id: @content_block.id, course_review_work: @content_block.course_review_work },
          cleared_block_ids: cleared
        }
      rescue CourseReviewWorkMark::Conflict => error
        render json: {
          error: error.message,
          code: "course_review_work_already_marked",
          current_block: CourseReviewWorkMark::Conflict.block_payload(error.current_block)
        }, status: :conflict
      rescue ActiveRecord::RecordInvalid => error
        render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
      end

      # POST /api/v1/content_blocks/:id/video_presign
      def video_presign
        unless S3Service.configured?
          render json: { error: "S3 not configured" }, status: :service_unavailable
          return
        end

        content_type = validated_video_content_type(params[:content_type] || "video/mp4")
        return if content_type.nil?

        filename = params[:filename]
        timestamp = Time.current.strftime("%Y%m%d%H%M%S")
        safe_name = filename.to_s.gsub(/[^a-zA-Z0-9._-]/, "_")
        suffix = SchoolContext.enabled? ? "#{SecureRandom.hex(4)}_#{safe_name}" : safe_name
        s3_key = "content_videos/block_#{@content_block.id}/#{timestamp}_#{suffix}"

        presigned = presign_video_upload(s3_key: s3_key, content_type: content_type, content_block: @content_block)

        render json: {
          upload_url: presigned.url,
          fields: presigned.fields,
          s3_key: s3_key
        }.merge(SchoolContext.enabled? ? { complete_upload: true } : {})
      end

      # POST /api/v1/video_upload_complete
      def video_upload_complete
        return head :not_found unless SchoolContext.enabled?

        key = params.require(:s3_key).to_s
        grant = StorageGrant.verify!(context: current_school_context, actor: current_user, s3_key: key,
          purposes: S3ObjectGrant::SINGLE_PART_EDITOR_PURPOSES, allow_states: %w[issued uploaded])
        parent = StorageGrant.live_parent(grant)
        raise StorageGrant::Denied.new("Storage grant target is no longer available", code: "storage_grant_parent_missing") unless parent

        lesson = parent.is_a?(ContentBlock) ? parent.lesson : parent
        return unless require_lesson_edit_access!(lesson.curriculum_module.curriculum).can_edit?

        StorageGrant.complete_editor_upload!(context: current_school_context, actor: current_user, s3_key: key, parent: parent)
        head :no_content
      end

      # GET /api/v1/content_blocks/:id/video_stream
      def video_stream
        return observer_video_stream if current_school_observer?

        unless @content_block.s3_video_key.present?
          render json: { error: "No video uploaded" }, status: :not_found
          return
        end

        return if !SchoolContext.enabled? && !video_storage_configured?

        version = requested_video_version
        if params[:version_id].present? && version.nil?
          render json: { error: "Video version not found" }, status: :not_found
          return
        end

        target_key = version ? version["s3_video_key"] : @content_block.s3_video_key
        return if SchoolContext.enabled? && !video_storage_configured?

        expiry = video_stream_expiry_for(@learning_read_enrollment)
        return unless expiry

        expires_at = expiry.seconds.from_now
        url = presign_video_stream(
          s3_key: target_key,
          expires_in: expiry,
          content_block: @content_block
        )
        progress = current_user.progresses.find_by(enrollment: @learning_read_enrollment, content_block: @content_block) unless current_school_staff?

        sources = LessonVideoSections.new(@content_block).sources
        source = version ? sources.dig("versions", version["id"]) : sources["default"]
        render json: {
          stream_url: url,
          **(source ? { video_source: source } : {}),
          expires_at: expires_at.iso8601,
          video_progress: progress ? {
            last_position: progress.video_last_position,
            total_watched: progress.video_total_watched,
            duration: progress.video_duration,
            status: progress.status
          } : nil
        }
      end

      # PATCH /api/v1/content_blocks/:id/video_progress
      def video_progress
        with_learning_write_guard(@learning_write_enrollment, prelock_completion_actors: []) do |prelocked|
          unless @learning_write_enrollment.active?
            return render_forbidden("Not enrolled in this curriculum")
          end

          previous_media = ContentBlock.playable_media(@content_block.s3_video_key, @content_block.video_url)
          reported_duration = params[:duration_seconds].to_i
          source = params[:video_source]
          # The one-time duration write must go before the learner lock. A
          # conditional update cannot stamp a replaced asset or overwrite the
          # first reporter. Skip a busy row and let a later ping try again.
          stamped = establish_video_duration(reported_duration, source)
          @content_block.reload(lock: "FOR KEY SHARE")
          current_lesson = @content_block.reload_lesson
          if current_lesson.archived? || !current_lesson.published?
            render_forbidden("Lesson is not available")
            raise ActiveRecord::Rollback if stamped
            return
          end
          sections = LessonVideoSections.new(@content_block)
          if previous_media != ContentBlock.playable_media(@content_block.s3_video_key, @content_block.video_url) ||
              (params.key?(:video_source) && !sections.includes_source?(source))
            render json: { error: "The recording source changed. Reload before saving progress.", code: "video_source_changed" }, status: :conflict
            raise ActiveRecord::Rollback if stamped
            return
          end

          hosted = @content_block.s3_video_key.present?
          unless hosted || sections.sources.present?
            return render json: { error: "Content block has no video to track" }, status: :unprocessable_entity
          end
          if params.key?(:completed_section_ranges) && !scoped_recheck_content_block_write!(@content_block, @learning_write_enrollment, block_locked: true)
            raise ActiveRecord::Rollback if stamped
            return
          end

          duration = hosted ? @content_block.s3_video_duration_seconds : reported_duration.clamp(0, 28_800)
          progress = current_user.progresses.find_or_initialize_by(enrollment: @learning_write_enrollment, content_block: @content_block)
          section_result = apply_video_progress(progress, duration, sections, source)
          if progress.save
            record_video_activity!(progress, prelocked:)
            render_video_progress(progress, sections, section_result)
          else
            render json: { errors: progress.errors.full_messages }, status: :unprocessable_entity
          end
        end
      end

      private

      def establish_video_duration(duration, source)
        block = @content_block
        return false unless block.s3_video_key.present? && block.s3_video_duration_seconds.nil? && block.video_versions.empty? && duration.positive?
        return false if params.key?(:video_source) && !LessonVideoSections.new(block).includes_source?(source)

        eligible = content_block_scope.where(id: block.id, s3_video_key: block.s3_video_key, s3_video_duration_seconds: nil)
          .where("metadata->'video_versions' IS NULL OR metadata->'video_versions' IN ('[]'::jsonb, 'null'::jsonb)")
        eligible.where(id: eligible.select(:id).lock("FOR NO KEY UPDATE SKIP LOCKED"))
          .update_all(s3_video_duration_seconds: duration).positive?
      end

      def record_video_activity!(progress, prelocked:)
        CourseCompletion.evaluate!(progress.enrollment, locked: true, prelocked:) if progress.saved_change_to_status? && progress.completed?
        event_type = if progress.saved_change_to_status? && progress.completed?
          "video_completed"
        elsif progress.saved_change_to_video_total_watched? &&
            progress.video_total_watched_before_last_save.to_i.zero? && progress.video_total_watched.to_i.positive?
          "video_started"
        end
        return unless event_type

        ActivityEvent.record!(event_type: event_type, actor: current_user,
          cohort: @learning_write_enrollment&.cohort, record: @content_block,
          evidence: "player_reported")
      end

      def apply_video_progress(progress, authoritative_duration, sections, source)
        progress.video_duration = authoritative_duration if authoritative_duration.present?
        new_position = params[:last_position_seconds].to_i
        if authoritative_duration&.positive?
          new_position = [ new_position, authoritative_duration ].min
        end
        progress.video_last_position = [ new_position, 0 ].max

        progress.video_total_watched = WatchCredit.apply(progress,
          stored: progress.video_total_watched, reported: params[:total_watched_seconds], version: params[:watch_credit_version], duration: authoritative_duration)

        result = sections.record(progress, source: source, reported: params[:completed_section_ranges],
          reported_total: params[:total_watched_seconds].to_i, duration: authoritative_duration)

        return result if @content_block.evidence_controls_completion?(@learning_write_enrollment)

        # Installed clients without section reporting keep their whole-video path.
        whole_video = (!source || !sections.core?) && authoritative_duration&.positive? &&
          progress.video_total_watched >= (authoritative_duration * 0.9)
        if whole_video || sections.core_complete?(progress, duration: authoritative_duration)
          progress.status = :completed unless progress.completed?
        elsif progress.not_started?
          progress.status = :in_progress
        end
        result
      end

      def render_video_progress(progress, sections, section_result)
        render json: {
          video_progress: {
            content_block_id: progress.content_block_id,
            last_position: progress.video_last_position,
            total_watched: progress.video_total_watched,
            duration: progress.video_duration,
            status: progress.status,
            completed: progress.completed?,
            completed_video_sections: sections.completed(progress),
            **section_result
          }
        }
      end

      def set_lesson
        @lesson = lesson_scope.find(params[:lesson_id])
      end

      def require_study_helper_owner!
        return if PlatformOwner.granted_to?(current_user) && !current_school_context&.observer?

        render_forbidden("Platform owner access required")
      end

      def edited_lesson
        @lesson || @content_block.lesson
      end

      def set_content_block
        # A learner's video stream and progress follow a cohort copy's
        # redirect (MovedContent); staff edits act on the id they name.
        id = %w[video_stream video_progress].include?(action_name) ? scoped_moved_content_id("ContentBlock", params[:id]) : params[:id]
        @content_block = content_block_scope.find(id)
      end

      def requested_video_version
        return @content_block.video_versions.first if params[:version_id].blank?

        @content_block.video_versions.find { |item| item["id"] == params[:version_id] }
      end

      def observer_video_stream
        raise ActiveRecord::RecordNotFound unless @content_block.s3_video_key.present?

        version = requested_video_version
        raise ActiveRecord::RecordNotFound if params[:version_id].present? && version.nil?
        return unless video_storage_configured?

        expiry = video_stream_expiry_for(nil)
        url = StorageGrant.presign_read!(context: current_school_context, actor: current_user, record: @content_block,
          s3_key: version ? version.fetch("s3_video_key") : @content_block.s3_video_key,
          purpose: "content_video_stream", expires_in: expiry)
        record_observer_access!(@observer_video_cohort, kind: "lesson_video_stream", row_count: 1)
        render json: { stream_url: url, expires_at: expiry.seconds.from_now.iso8601, video_progress: nil }
      end

      def authorize_video_access!
        if current_school_observer?
          lesson = @content_block.lesson
          raise ActiveRecord::RecordNotFound unless current_school_context.owns?(lesson) && lesson.published? && !lesson.archived? &&
            lesson.curriculum_id == @content_block.curriculum_id

          cohorts = school_cohorts.where(curriculum_id: lesson.curriculum_id)
          cohorts = cohorts.where(id: params[:cohort_id]) if params[:cohort_id].present?
          @observer_video_cohort = cohorts.order(:id).first!
          return
        end

        if current_school_staff?
          return
        end

        lesson = @content_block.lesson
        scope = if current_school_context
          current_school_context.enrollments_for(current_user)
            .joins(:cohort)
            .where(cohorts: { school_id: current_school_context.school_id, curriculum_id: lesson.curriculum_module.curriculum_id })
        else
          current_user.enrollments.joins(:cohort)
            .where(cohorts: { curriculum_id: lesson.curriculum_module.curriculum_id })
        end
        scope = if params[:cohort_id].present?
          scope.with_read_access.where(cohort_id: params[:cohort_id])
        else
          scope.active
        end
        @learning_read_enrollment = scope.order(enrolled_at: :desc, id: :desc).first
        unless @learning_read_enrollment
          render_forbidden("Not enrolled in this curriculum")
          return
        end
        assignment = @learning_read_enrollment.teaching_assignment_scope(ModuleAssignment, context: current_school_context).find_by(module_id: lesson.module_id)
        lesson_assignment = @learning_read_enrollment.teaching_assignment_scope(LessonAssignment, context: current_school_context).find_by(lesson_id: lesson.id)
        unless LessonReadAccess.readable?(@learning_read_enrollment, lesson, assignment, lesson_assignment)
          render_forbidden("Lesson is not available")
        end
      end

      # Looser gate for the player's polling save: starting playback already
      # passed `authorize_video_access!` via `video_stream`, but a lesson can
      # be locked again mid-watch (admin removes the assignment, unlock window
      # passes, etc.). Blocking the periodic progress save in that case would
      # silently drop the student's last position and watched-seconds — there's
      # no security gain (they're not gaining new access, just persisting where
      # they got to). So we only require active enrollment in the curriculum
      # here, not module/lesson availability.
      def authorize_video_progress!
        lesson = @content_block.lesson
        if lesson.archived? || !lesson.published?
          return render_forbidden("Lesson is not available")
        end

        @learning_write_enrollment = scoped_active_enrollment_for_lesson(lesson)
        return if @learning_write_enrollment

        # Moved to the cohort's own copy after the request resolved the block.
        scoped_raise_if_content_moved!("ContentBlock", @content_block.id)
        render_forbidden("Not enrolled in this curriculum")
      end

      def presign_video_upload(s3_key:, content_type:, content_block: nil)
        if SchoolContext.enabled?
          return render(json: { error: "lesson_id is required" }, status: :unprocessable_entity) unless content_block || params[:lesson_id].present?

          parent = content_block || lesson_scope.find(params[:lesson_id])
          return if !content_block && !require_lesson_edit_access!(parent.curriculum_module.curriculum).can_edit?

          StorageGrant.issue!(context: current_school_context, actor: current_user, s3_key: s3_key,
            purpose: content_block ? "content_video_upload" : "lesson_video_new", parent: parent,
            expires_at: S3Service::PRESIGN_EXPIRY.seconds.from_now, content_type: content_type, max_size: S3Service::MAX_UPLOAD_SIZE)
        end
        S3Service.generate_presigned_post(s3_key, content_type)
      end

      def presign_video_stream(s3_key:, expires_in:, content_block:)
        StorageGrant.presign_read!(context: current_school_context, actor: current_user, record: content_block,
          s3_key: s3_key, purpose: "content_video_stream", expires_in: expires_in)
      end

      def block_params
        params.permit(:block_type, :position, :title, :body, :video_url, :solution, :filename, :submission_type,
                       :study_helper_setting, :metadata, :s3_video_key, :s3_video_content_type, :s3_video_size,
                       :s3_video_duration_seconds, submission_config: {})
      end

      def block_json(cb)
        {
          id: cb.id,
          lesson_id: cb.lesson_id,
          block_type: cb.block_type,
          position: cb.position,
          title: cb.title,
          body: cb.body,
          video_url: cb.video_url,
          solution: cb.solution,
          filename: cb.filename,
          effective_submission_type: cb.effective_submission_type,
          submission_type: cb.effective_submission_type,
          submission_type_explicit: cb.submission_type,
          submission_config: cb.submission_config || {},
          **(cb.exercise_like? ? { study_helper_setting: cb.study_helper_setting } : {}),
          **(cb.exercise_like? || cb.study_helper_final_project ? { study_helper_final_project: cb.study_helper_final_project } : {}),
          **(cb.exercise_like? || cb.course_review_work ? { course_review_work: cb.course_review_work } : {}),
          metadata: cb.metadata,
          s3_video_key: cb.s3_video_key,
          s3_video_content_type: cb.s3_video_content_type,
          s3_video_size: cb.s3_video_size,
          # Surface the authoritative server-side duration so the editor can show
          # it without round-tripping through video_stream / video_progress.
          s3_video_duration_seconds: cb.s3_video_duration_seconds,
          s3_video_uploaded_at: cb.s3_video_uploaded_at,
          s3_video_uploaded_by: cb.s3_video_uploaded_by&.full_name
        }
      end

      def confirm_watch_reset?
        ActiveModel::Type::Boolean.new.cast(params[:confirm_watch_reset]) == true
      end

      # Checks a new hosted video in storage before any row is locked; returns
      # the key for ContentBlock#verified_s3_video_key. Runs inside the saving
      # transaction (S3ObjectCleanup.verify_attachment). On a problem it
      # renders 422 and rolls the transaction back.
      def verify_new_video_key!(key, current:, block: nil)
        key = key.presence
        return nil if key.nil? || key == current

        lesson_video_grants(block&.lesson || @lesson).verify!(key, block: block)

        problem = S3ObjectCleanup.verify_attachment(key)
        return key unless problem

        render json: { errors: [ "S3 video key #{problem}" ] }, status: :unprocessable_entity
        raise ActiveRecord::Rollback
      end

      def video_storage_configured?
        return true if S3Service.configured?

        render json: { error: "S3 not configured" }, status: :service_unavailable
        false
      end

      def stamp_s3_video_upload_metadata(block)
        block.s3_video_uploaded_by = current_user
        block.s3_video_uploaded_at = Time.current
      end
    end
  end
end
