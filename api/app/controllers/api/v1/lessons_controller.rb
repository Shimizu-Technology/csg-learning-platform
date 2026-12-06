module Api
  module V1
    class LessonsController < ApplicationController
      include CurriculumSchoolBoundary
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      after_action :no_store_staff_lesson_response!
      include LessonSerialization
      include LessonEditAuthorization
      # Lesson structure (create, settings, archive, restore, delete) stays
      # admin-only. Installed mobile builds' editor save follows the same
      # editing access as the web block editor (LessonEditAccess).
      before_action :require_admin!, except: [ :index, :show, :update_editor ]
      # One require_staff! declaration: a second one would replace this one.
      before_action :require_staff!, only: [ :index, :update_editor ]
      before_action :set_module, only: [ :index, :create, :create_exercise ]
      before_action :set_lesson, only: [ :show, :update, :update_editor, :archive, :restore, :destroy, :move, :duplicate ]
      before_action -> { require_lesson_edit_access!(@lesson.curriculum_module.curriculum) }, only: [ :update_editor ]
      before_action :authorize_lesson_read!, only: [ :show ]

      # GET /api/v1/modules/:module_id/lessons
      def index
        lessons = if current_school_staff?
          @module.all_lessons.includes(:curriculum_module, :content_blocks)
        else
          @module.lessons.includes(:curriculum_module, :content_blocks)
        end
        lessons = current_school_context.scope(lessons).where(curriculum_id: @module.curriculum_id) if current_school_context
        render json: {
          lessons: lessons.map { |l| lesson_json(l) }
        }
      end

      # GET /api/v1/lessons/:id
      def show
        # Include user progress if student or staff previewing one student's enrollment
        progress_map = {}
        submission_map = {}
        knowledge_check_attempt_map = {}
        learner_enrollment = current_school_student? ? @lesson_enrollment : @preview_enrollment
        learner_user = current_school_student? ? current_user : @preview_student
        preview_learner_progress = nil
        preview_available = true

        if @preview_enrollment
          feature_school = current_school_context ? FeatureSwitches.for_setting(current_school_setting) : nil
          preview_learner_progress = LearnerProgress.new(@preview_enrollment, school_features: feature_school)
          assigned_lesson = preview_learner_progress.lessons.find { |item| item.id == @lesson.id }
          has_read_access = @preview_enrollment.status.in?(%w[active paused completed]) &&
            (@preview_enrollment.access_expires_at.nil? || @preview_enrollment.access_expires_at > Time.current)
          preview_available = has_read_access && assigned_lesson.present? && preview_learner_progress.available?(assigned_lesson)
        end

        if learner_enrollment && learner_user && preview_available
          block_ids = scoped_lesson_blocks(@lesson).pluck(:id)
          progress_scope = current_school_context ? current_school_context.scope(Progress) : Progress.all
          progress_map = progress_scope
            .where(user_id: learner_user.id, enrollment_id: learner_enrollment.id, content_block_id: block_ids)
            .index_by(&:content_block_id)

          submission_scope = current_school_context ? current_school_context.scope(Submission) : Submission.all
          submission_map = submission_scope
            .where(user_id: learner_user.id, enrollment_id: learner_enrollment.id, content_block_id: block_ids)
            .order(Submission::LATEST_FIRST)
            .group_by(&:content_block_id)

          check_scope = current_school_context ? current_school_context.scope(KnowledgeCheck).where(curriculum_id: @lesson.curriculum_id) : KnowledgeCheck.all
          check_ids = check_scope.where(content_block_id: block_ids).pluck(:id)
          attempt_scope = current_school_context ? current_school_context.scope(KnowledgeCheckAttempt) : KnowledgeCheckAttempt.all
          knowledge_check_attempt_map = attempt_scope
            .where(user_id: learner_user.id, enrollment_id: learner_enrollment.id, knowledge_check_id: check_ids)
            .order(created_at: :desc)
            .group_by(&:knowledge_check_id)
            .transform_values { |attempts| { attempt: attempts.first, count: attempts.length } }
        end

        json = lesson_json(
          @lesson,
          include_content: true,
          progress_map: progress_map,
          submission_map: submission_map,
          knowledge_check_attempt_map: knowledge_check_attempt_map,
          student_preview: student_preview_request?,
          preview_cohort: @preview_cohort,
          preview_enrollment: @preview_enrollment,
          learner_progress: preview_learner_progress,
          preview_available: preview_available
        )
        if learner_enrollment&.active? && preview_available && json.dig(:capabilities, :features, "github_app") == true
          github_blocks = json[:content_blocks].select do |block|
            %w[exercise code_challenge].include?(block[:block_type]) && block[:submission_type] == "prework_github_sync"
          end
          if github_blocks.any?
            json[:github_repository_status] = GithubLessonStatus.for(
              enrollment: learner_enrollment, lesson: @lesson, blocks: github_blocks, submissions: submission_map
            )
          end
        end
        json[:moved_from] = moved_from_json if @lesson.id.to_s != params[:id].to_s
        render json: { lesson: json }
      end

      # POST /api/v1/modules/:module_id/lessons
      def create
        lesson = @module.all_lessons.new(lesson_params)
        if lesson.save
          render json: { lesson: lesson_json(lesson) }, status: :created
        else
          render json: { errors: lesson.errors.full_messages }, status: :unprocessable_entity
        end
      end

      # POST /api/v1/modules/:module_id/exercises
      def create_exercise
        if SchoolContext.enabled? && params[:s3_video_key].present?
          raise StorageGrant::Denied.new("Create the exercise before uploading its video", code: "storage_grant_parent_missing")
        end

        # Keep the exercise-creation path aligned with the rest of the S3 video
        # entry points: if staff attach an S3-backed intro/demo video while
        # creating the exercise, validate the stored MIME metadata before it
        # reaches the DB rather than accepting arbitrary strings.
        s3_video_content_type = if params[:s3_video_content_type].present?
          validated_video_content_type(params[:s3_video_content_type])
        end
        return if performed?

        s3_video_key = params[:s3_video_key].presence

        ApplicationRecord.transaction do
          # Lock order (Curriculum.lock_for_content!): verify and take the
          # hosted video key's transaction-scoped advisory lock before inserting
          # the lesson (whose before_create takes CurriculumModule FOR NO KEY
          # UPDATE), matching LessonDuplicate, ContentBlocksController, and
          # LessonBlockEditor.
          verified_video_key = if s3_video_key.present?
            problem = S3ObjectCleanup.verify_attachment(s3_video_key, context: current_school_context)
            if problem
              render json: { errors: [ "S3 video key #{problem}" ] }, status: :unprocessable_entity
              raise ActiveRecord::Rollback
            end
            s3_video_key
          end

          position = @module.all_lessons.where(archived_at: nil, release_day: params[:release_day].to_i).maximum(:position).to_i + 1
          submission_type = normalized_submission_type_for_create
          requires_submission = submission_type != "manual_complete"

          @lesson = @module.all_lessons.create!(
            title: params[:title],
            lesson_type: :exercise,
            position: position,
            release_day: params[:release_day].to_i,
            required: params.key?(:required) ? ActiveModel::Type::Boolean.new.cast(params[:required]) : true,
            published: params.key?(:published) ? ActiveModel::Type::Boolean.new.cast(params[:published]) : true,
            requires_submission: requires_submission
          )

          block_pos = 0

          # Reserve the video block while a direct-to-S3 upload is still in
          # flight. The browser can create the exercise before the upload
          # finishes, then attach the resulting key to this stable row.
          if params[:video_url].present? || s3_video_key.present? || pending_video_upload?
            block_pos += 1
            @lesson.content_blocks.create!(
              block_type: :video,
              position: block_pos,
              title: params[:title],
              video_url: params[:video_url].presence,
              s3_video_key: s3_video_key,
              verified_s3_video_key: verified_video_key,
              s3_video_content_type: s3_video_content_type,
              s3_video_size: params[:s3_video_size].presence,
              s3_video_uploaded_by: s3_video_key.present? ? current_user : nil,
              s3_video_uploaded_at: s3_video_key.present? ? Time.current : nil
            )
          end

          if params[:instructions].present? || params[:filename].present?
            block_pos += 1
            @lesson.content_blocks.create!(
              block_type: :exercise,
              position: block_pos,
              title: params[:title],
              body: params[:instructions],
              solution: params[:solution],
              filename: params[:filename],
              submission_type: submission_type,
              submission_config: submission_config_param
            )
          end

          @lesson.ensure_required_teaching_content!

          # The upload coordinator needs the reserved video's id immediately;
          # omitting content_blocks leaves a completed S3 object waiting with
          # no database target and keeps the unload warning active forever.
          render json: { lesson: lesson_json(@lesson, include_content: true) }, status: :created
        end
      rescue ActiveRecord::RecordInvalid => e
        render json: { errors: e.record.errors.full_messages }, status: :unprocessable_entity
      end

      # PATCH /api/v1/lessons/:id
      def update
        @lesson.with_lock do
          require_current_resource_version!(@lesson)
          @lesson.update!(lesson_params)
        end
        render json: { lesson: lesson_json(@lesson, include_content: true) }
      rescue ActiveRecord::StaleObjectError
        render_stale_resource("Lesson")
      rescue ActiveRecord::RecordInvalid => error
        render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
      end

      # PATCH /api/v1/lessons/:id/archive
      def archive
        @lesson.with_lock do
          require_current_resource_version!(@lesson)
          @lesson.archive!
        end
        render json: { lesson: lesson_json(@lesson, include_content: true) }
      rescue ActiveRecord::StaleObjectError
        render_stale_resource("Lesson")
      rescue ActiveRecord::RecordInvalid => error
        render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
      end

      # PATCH /api/v1/lessons/:id/restore
      def restore
        @lesson.with_lock do
          require_current_resource_version!(@lesson)
          @lesson.restore!
        end
        render json: { lesson: lesson_json(@lesson, include_content: true) }
      rescue ActiveRecord::StaleObjectError
        render_stale_resource("Lesson")
      rescue ActiveRecord::RecordInvalid => error
        render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
      end

      # PATCH /api/v1/lessons/:id/editor
      # Saves the exercise editor as one unit so lesson fields, content blocks,
      # and objective alignments cannot drift apart on a partial request failure.
      # Replacing a video that students have progress on is refused with 422
      # unless editor.video.confirm_watch_reset is true, and then resets that
      # progress (see ContentBlocksController#update). Installed mobile builds
      # never send it, so they show the refusal instead of carrying old watch
      # credit over to the new video.
      def update_editor
        old_s3_key = nil
        new_s3_key = nil
        return unless prepare_editor_video_metadata!

        ApplicationRecord.transaction do
          # Storage is checked before the lesson or any block is locked.
          @editor_verified_video_key = verify_editor_video_key!
          recheck_lesson_edit_access!(@lesson.curriculum_module.curriculum)
          @lesson.with_authoring_lock(check_teaching_content: true) do
            require_current_editor_version!
            lock_editor_blocks!
            preserves_flag = requires_submission_change_blocked?
            before_alignments = @lesson.objective_alignments.order(:position, :id).pluck(:learning_objective_id, :content_block_id)
            @lesson.update!(editor_lesson_params(preserve_requires_submission: preserves_flag))
            old_s3_key, new_s3_key, video_changed = update_editor_video!
            exercise_changed = update_editor_exercise!
            removed_check_block_id, check_changed = update_editor_retrieval_check!
            replace_editor_objective_alignments!(removed_check_block_id: removed_check_block_id)
            alignments_changed = editor_params.key?(:alignments) &&
              before_alignments != @lesson.objective_alignments.order(:position, :id).pluck(:learning_objective_id, :content_block_id)

            if preserves_flag && !other_editor_changes?(
              lesson_changed: @lesson.saved_changes.except("updated_at").any?,
              video_changed: video_changed,
              exercise_changed: exercise_changed,
              check_changed: check_changed,
              alignments_changed: alignments_changed
            )
              @lesson.errors.add(
                :requires_submission,
                "cannot be changed through /editor while an exercise inherits the legacy lesson flag; use PATCH /api/v1/lessons/:id or set an explicit submission_type on each exercise"
              )
              raise ActiveRecord::RecordInvalid, @lesson
            end
          end
        end

        if old_s3_key.present? && old_s3_key != new_s3_key
          S3ObjectCleanup.delete_if_unreferenced(old_s3_key, **(SchoolContext.enabled? ? { school_id: current_school_context.school_id } : {}))
        end

        @lesson.reload
        render json: { lesson: lesson_json(@lesson, include_content: true) }
      rescue ActiveRecord::StaleObjectError
        render json: {
          error: "Lesson changed after this editor was opened. Reload the latest version before saving.",
          code: "stale_editor"
        }, status: :conflict
      rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotDestroyed => error
        render json: { errors: error.record.errors.full_messages.presence || [ error.message ] }, status: :unprocessable_entity
      rescue ActiveRecord::RecordNotFound => error
        raise if current_school_context

        render json: { errors: [ error.message ] }, status: :unprocessable_entity
      rescue KeyError, ArgumentError => error
        render json: { errors: [ error.message ] }, status: :unprocessable_entity
      end

      # POST /api/v1/lessons/:id/move
      # Moves the lesson to a day (and place in that day) of any module in its
      # curriculum, keeping its id so learner data stays attached
      # (LessonMove). dry_run: true returns the same checks and the learner
      # access impact without saving; expected_impact sends back the impact
      # the person confirmed, and the move is refused if it no longer holds.
      def move
        move = LessonMove.new(
          lesson: @lesson,
          module_id: params.require(:module_id),
          release_day: params.require(:release_day),
          position: params.require(:position),
          base_updated_at: params[:base_updated_at],
          expected_impact: expected_move_impact,
          context: current_school_context
        )
        if ActiveModel::Type::Boolean.new.cast(params[:dry_run])
          render json: { impact: move.preview }
        else
          impact = move.move!
          render json: { lesson: lesson_json(lesson_scope.includes(content_blocks: { knowledge_check: [ :learning_objective, :attempts ] }).find(@lesson.id), include_content: true), impact: impact }
        end
      rescue LessonMove::Stale
        render json: { error: "Lesson changed after you opened it. Reload it before moving.", code: "stale_editor" }, status: :conflict
      rescue LessonMove::ImpactChanged => error
        render json: { error: error.message, code: "impact_changed", impact: error.impact }, status: :unprocessable_entity
      rescue LessonMove::Invalid => error
        render json: { error: error.message, code: error.code }, status: :unprocessable_entity
      rescue ActiveRecord::RecordInvalid => error
        render json: { error: error.record.errors.full_messages.to_sentence, code: "invalid" }, status: :unprocessable_entity
      rescue ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout
        render json: { error: "Students were saving work in this lesson at the same moment, so it didn't move. Try again.", code: "retry" }, status: :unprocessable_entity
      end

      # POST /api/v1/lessons/:id/duplicate
      # Copies the lesson and its blocks as new rows, archived, right after
      # the original (LessonDuplicate). No learner data is copied.
      def duplicate
        copy = LessonDuplicate.new(lesson: @lesson, user: current_user, context: current_school_context).duplicate!
        render json: { lesson: lesson_json(lesson_scope.includes(content_blocks: { knowledge_check: [ :learning_objective, :attempts ] }).find(copy.id), include_content: true) }, status: :created
      rescue ActiveRecord::RecordInvalid => error
        render json: { error: error.record.errors.full_messages.to_sentence, code: "invalid" }, status: :unprocessable_entity
      end

      # DELETE /api/v1/lessons/:id
      def destroy
        @lesson.with_authoring_lock { @lesson.destroy! }
        head :no_content
      rescue ActiveRecord::RecordNotDestroyed => error
        render json: { errors: error.record.errors.full_messages.presence || [ "Student evidence prevents deletion" ] }, status: :unprocessable_entity
      end

      private

      def expected_move_impact
        value = params[:expected_impact]
        value.is_a?(ActionController::Parameters) ? value.permit(*LessonMove::CONFIRMED_IMPACT).to_h : value.presence
      end

      def set_module
        @module = module_scope.find(params[:module_id])
      end

      def set_lesson
        # Reading a lesson follows a cohort copy's redirect (MovedContent), so
        # links and installed apps holding the shared lesson's id open the
        # cohort's copy. Writes never do: they act on the id they name.
        id = action_name == "show" ? scoped_moved_content_id("Lesson", params[:id]) : params[:id]
        @lesson = lesson_scope.includes(content_blocks: { knowledge_check: [ :learning_objective, :attempts ] }).find(id)
      rescue ActiveRecord::RecordNotFound
        raise unless current_school_context && action_name == "duplicate"

        render json: { error: "This lesson is unavailable to duplicate in the selected school.", code: "duplicate_unavailable" }, status: :not_found
      end

      def lesson_params
        params.permit(:title, :lesson_type, :position, :release_day, :required, :requires_submission, :published)
      end

      def pending_video_upload?
        ActiveModel::Type::Boolean.new.cast(params[:video_upload_pending])
      end

      def editor_params
        raw = params.require(:editor)
        VideoSegmentSet.validate_authoring_shape!(raw[:video]) if raw[:video].is_a?(ActionController::Parameters)
        raw.permit(
          :title,
          :required,
          :requires_submission,
          :base_updated_at,
          video: [ :id, :title, :video_url, :confirm_watch_reset, :s3_video_key, :s3_video_content_type, :s3_video_size, { video_segments: [ :label, :start_seconds, :end_seconds, :required ] } ],
          exercise: [ :id, :title, :body, :solution, :filename, :submission_type, :study_helper_setting, :rubric_id, { submission_config: {} } ],
          retrieval_check: [ :enabled, :content_block_id, :title, :prompt, :correct_option, :explanation, :learning_objective_id, { options: [] } ],
          alignments: [ :learning_objective_id, :content_block_id ]
        )
      end

      def editor_lesson_params(preserve_requires_submission: false)
        permitted = editor_params.slice(:title, :required, :requires_submission)
        preserve_requires_submission ? permitted.except(:requires_submission) : permitted
      end

      def requires_submission_change_blocked?
        return false unless editor_params.key?(:requires_submission)

        requested = ActiveModel::Type::Boolean.new.cast(editor_params[:requires_submission])
        return false if requested == @lesson.requires_submission

        preserves_implicit_legacy_sibling?
      end

      def preserves_implicit_legacy_sibling?
        implicit = @lesson.content_blocks.select { |block| block.exercise_like? && block.submission_type.nil? }
        return false if implicit.empty?

        exercise_payload = editor_params[:exercise]
        edited_id = exercise_payload&.[](:id).presence&.to_i
        # An exercise payload without an id creates a new block rather than
        # editing an existing one, so every existing implicit exercise is a sibling.
        return true if exercise_payload.present? && edited_id.nil?
        return true if edited_id && implicit.any? { |block| block.id != edited_id }
        return true if implicit.size > 1

        @lesson.primary_assignment_block&.submission_type.present?
      end

      def other_editor_changes?(lesson_changed:, video_changed:, exercise_changed:, check_changed:, alignments_changed:)
        lesson_changed || video_changed || exercise_changed || check_changed || alignments_changed
      end

      def require_current_editor_version!
        base_updated_at = editor_params[:base_updated_at].presence
        unless base_updated_at
          raise ActiveRecord::StaleObjectError.new(@lesson, "update")
        end

        parsed_version = Time.iso8601(base_updated_at)
        return if parsed_version == @lesson.updated_at

        raise ActiveRecord::StaleObjectError.new(@lesson, "update")
      rescue ArgumentError
        raise ActiveRecord::StaleObjectError.new(@lesson, "update")
      end

      def update_editor_video!
        payload = editor_params[:video]
        return [ nil, nil, false ] if payload.blank?

        block = if payload[:id].present?
          scoped_lesson_blocks(@lesson).where(block_type: %i[video recording]).find(payload[:id])
        else
          if payload[:video_url].blank? && payload[:s3_video_key].blank?
            raise ArgumentError, "Add a video before saving recording sections" if payload[:video_segments].present?

            return [ nil, nil, false ]
          end

          @lesson.content_blocks.new(block_type: :video, position: next_editor_block_position)
        end

        old_s3_key = block.s3_video_key
        attributes = payload.slice(:title, :video_url)
        if payload.key?(:s3_video_key) && payload[:s3_video_key] != old_s3_key
          attributes[:s3_video_key] = payload[:s3_video_key]
          attributes[:s3_video_content_type] = payload[:s3_video_key].present? ? @editor_video_content_type : nil
          attributes[:s3_video_size] = payload[:s3_video_key].present? ? @editor_video_size : nil
        end
        block.assign_attributes(attributes)
        block.confirm_watch_reset = ActiveModel::Type::Boolean.new.cast(payload[:confirm_watch_reset]) == true
        block.verified_s3_video_key = @editor_verified_video_key

        if block.s3_video_key != old_s3_key
          block.s3_video_duration_seconds = nil
          if block.s3_video_key.present?
            block.s3_video_uploaded_by = current_user
            block.s3_video_uploaded_at = Time.current
          else
            block.s3_video_uploaded_by = nil
            block.s3_video_uploaded_at = nil
          end
        end
        block.author_video_sections(payload[:video_segments]) if payload.key?(:video_segments)
        # A confirmed replacement resets watch progress in ContentBlock.
        block.save!
        if old_s3_key != block.s3_video_key
          lesson_video_grants(@lesson).consume!(block.s3_video_key, block: block)
        end

        [ old_s3_key, block.s3_video_key, block.previously_new_record? || block.saved_changes.except("updated_at").any? ]
      end

      def prepare_editor_video_metadata!
        payload = editor_params[:video]
        return true if payload.blank?

        @editor_video_content_type = nil
        @editor_video_size = nil
        return true unless editor_video_key_changes?(payload)
        return true if payload[:s3_video_key].blank?

        if payload[:s3_video_content_type].blank? || payload[:s3_video_size].blank?
          render json: { error: "Hosted video uploads require s3_video_content_type and s3_video_size" }, status: :unprocessable_entity
          return false
        end
        if payload[:s3_video_content_type].present?
          @editor_video_content_type = validated_video_content_type(payload[:s3_video_content_type])
          return false if performed?
        end
        @editor_video_size = Integer(payload[:s3_video_size].to_s, 10, exception: false)
        if @editor_video_size.nil?
          render json: { error: "s3_video_size must be a whole number" }, status: :unprocessable_entity
          return false
        end
        unless @editor_video_size.between?(1, S3Service::MAX_UPLOAD_SIZE)
          render json: { error: "s3_video_size must be between 1 byte and 5 GB" }, status: :unprocessable_entity
          return false
        end

        true
      end

      # Locks the blocks this save writes in one ascending id pass, the order
      # every block lock follows. The video (when its media changes) and a
      # retrieval check being removed are locked against learner writes;
      # the rest only against other authors (ContentBlock.lock_for_authoring!).
      def lock_editor_blocks!
        blocks = @lesson.content_blocks.to_a
        ids = []
        exclusive = []
        if (video = editor_params[:video]).present? && video[:id].present?
          block = blocks.find { |candidate| candidate.id == video[:id].to_i }
          if block
            ids << block.id
            key = video.key?(:s3_video_key) ? video[:s3_video_key].presence : block.s3_video_key
            url = video.key?(:video_url) ? video[:video_url] : block.video_url
            before = ContentBlock.playable_media(block.s3_video_key, block.video_url)
            exclusive << block.id if before.present? && before != ContentBlock.playable_media(key, url)
          end
        end
        ids << editor_params[:exercise][:id].to_i if editor_params[:exercise].present? && editor_params[:exercise][:id].present?
        if (check = editor_params[:retrieval_check]).present?
          check_block = if check[:content_block_id].present?
            blocks.find { |candidate| candidate.id == check[:content_block_id].to_i }
          else
            blocks.find { |candidate| candidate.checkpoint? && candidate.knowledge_check.present? }
          end
          if check_block
            ids << check_block.id
            exclusive << check_block.id unless ActiveModel::Type::Boolean.new.cast(check[:enabled])
          end
        end
        ContentBlock.lock_for_authoring!(ids & blocks.map(&:id), exclusive: exclusive)
      end

      # Checks the new hosted video in storage before any row is locked.
      def verify_editor_video_key!
        payload = editor_params[:video]
        return nil unless payload.present? && payload[:s3_video_key].present? && editor_video_key_changes?(payload)

        if SchoolContext.enabled?
          block = scoped_lesson_blocks(@lesson).find(payload[:id]) if payload[:id].present?
          lesson_video_grants(@lesson).verify!(payload[:s3_video_key], block: block)
        end

        problem = S3ObjectCleanup.verify_attachment(payload[:s3_video_key])
        raise ArgumentError, "S3 video key #{problem}" if problem

        payload[:s3_video_key]
      end

      def editor_video_key_changes?(payload)
        return false unless payload.key?(:s3_video_key)
        return payload[:s3_video_key].present? if payload[:id].blank?

        block = scoped_lesson_blocks(@lesson).where(block_type: %i[video recording]).find_by(id: payload[:id])
        raise ActiveRecord::RecordNotFound if current_school_context && block.nil?

        block.nil? || block.s3_video_key != payload[:s3_video_key]
      end

      def update_editor_exercise!
        payload = editor_params[:exercise]
        return false if payload.blank?

        block = if payload[:id].present?
          scoped_lesson_blocks(@lesson).where(block_type: %i[exercise code_challenge]).find(payload[:id])
        else
          return false if payload[:body].blank? && payload[:filename].blank?

          @lesson.content_blocks.new(block_type: :exercise, position: next_editor_block_position)
        end
        attributes = payload.except(:id)
        if current_school_context && attributes.key?(:rubric_id)
          rubric_id = attributes[:rubric_id].presence
          attributes = attributes.merge(
            rubric_id: rubric_id ? rubric_scope.where(curriculum_id: @lesson.curriculum_id).lock("FOR SHARE").find(rubric_id).id : nil
          )
        end
        block.update!(attributes)
        block.previously_new_record? || block.saved_changes.except("updated_at").any?
      end

      def update_editor_retrieval_check!
        payload = editor_params[:retrieval_check]
        return [ nil, false ] if payload.blank?

        block = if payload[:content_block_id].present?
          scoped_lesson_blocks(@lesson).where(block_type: :checkpoint).find(payload[:content_block_id])
        else
          scoped_lesson_blocks(@lesson).find { |candidate| candidate.checkpoint? && candidate.knowledge_check.present? }
        end

        unless ActiveModel::Type::Boolean.new.cast(payload[:enabled])
          removed_block_id = block&.id
          block&.destroy!
          return [ removed_block_id, removed_block_id.present? ]
        end

        created = block.nil?
        block ||= @lesson.content_blocks.create!(
          block_type: :checkpoint,
          position: next_editor_block_position,
          title: payload[:title].presence || "Quick check"
        )
        block.update!(title: payload[:title].presence || "Quick check")
        objective_id = payload[:learning_objective_id].presence
        if current_school_context && objective_id
          objective_id = learning_objective_scope.where(curriculum_id: @lesson.curriculum_id).lock("FOR SHARE").find(objective_id).id
        end
        check = block.knowledge_check || block.build_knowledge_check
        check_created = check.new_record?
        check.update!(
          prompt: payload[:prompt],
          options: Array(payload[:options]).map(&:strip),
          correct_option: payload[:correct_option],
          explanation: payload[:explanation],
          learning_objective_id: objective_id
        )
        changed = created || block.saved_changes.except("updated_at").any? ||
          check_created || check.saved_changes.except("updated_at").any?
        [ nil, changed ]
      end

      def replace_editor_objective_alignments!(removed_check_block_id: nil)
        requested = editor_params[:alignments] || []
        if requested.length > ObjectiveAlignmentsController::MAX_ALIGNMENTS
          @lesson.errors.add(:objectives, "can have at most #{ObjectiveAlignmentsController::MAX_ALIGNMENTS} alignments")
          raise ActiveRecord::RecordInvalid, @lesson
        end

        @lesson.objective_alignments.destroy_all
        requested.each_with_index do |alignment, position|
          objective = if current_school_context
            learning_objective_scope.where(curriculum_id: @lesson.curriculum_id).lock("FOR SHARE").find(alignment[:learning_objective_id])
          else
            learning_objective_scope.find(alignment.fetch(:learning_objective_id))
          end
          content_block_id = alignment[:content_block_id].presence
          content_block = content_block_id && content_block_id.to_i != removed_check_block_id ? scoped_lesson_blocks(@lesson).find(content_block_id) : nil
          @lesson.objective_alignments.create!(
            learning_objective: objective,
            content_block: content_block,
            position: position
          )
        end
      end

      def next_editor_block_position
        @lesson.content_blocks.maximum(:position).to_i + 1
      end

      # The request named a lesson from before "Make a copy for this cohort"
      # (MovedContent): say so, with the block ids that changed, so clients
      # can replace the old id in their URL and #block- link.
      def moved_from_json
        block_ids = scoped_lesson_blocks(@lesson).map(&:id)
        redirects = if current_school_context
          current_school_context.scope(ContentRedirect)
            .where(destination_curriculum_id: @lesson.curriculum_id, record_type: "ContentBlock", new_content_block_id: block_ids)
        else
          ContentRedirect.where(record_type: "ContentBlock", new_id: block_ids)
        end
        moved = redirects.pluck(:old_id, :new_id)
        { lesson_id: params[:id].to_i, block_ids: moved.to_h { |old_id, new_id| [ old_id.to_s, new_id ] } }
      end

      def authorize_lesson_read!
        if current_school_observer?
          cohorts = school_cohorts.where(curriculum_id: @lesson.curriculum_id)
          cohorts = cohorts.where(id: params[:cohort_id]) if params[:cohort_id].present?
          raise ActiveRecord::RecordNotFound unless @lesson.published? && !@lesson.archived? && cohorts.exists?

          return
        end
        if current_school_staff?
          authorize_student_preview_cohort! if student_preview_request?
          return
        end

        access = LessonReadAccess.check(current_user, @lesson, cohort_id: params[:cohort_id], context: current_school_context)
        unless access.allowed?
          render_forbidden(access.error)
          return
        end

        @lesson_enrollment = access.enrollment
        @lesson_enrollment.record_first_course_open! unless maintenance_read_only_request?
      end

      def authorize_student_preview_cohort!
        curriculum_id = @lesson.curriculum_id || @lesson.curriculum_module.curriculum_id
        cohort = school_cohorts.where(curriculum_id: curriculum_id).find(params[:cohort_id])
        unless cohort_scope.visible?(cohort.id)
          render_forbidden("Cannot access this cohort")
          return
        end

        @preview_cohort = cohort
        return if params[:student_id].blank?

        enrollments = current_school_context ? cohort.roster(context: current_school_context) : cohort.enrollments
        enrollment = enrollments.includes(
          :user,
          :module_assignments,
          :lesson_assignments,
          :learner_extensions,
          :learning_plan
        ).find_by(user_id: params[:student_id])
        raise ActiveRecord::RecordNotFound unless enrollment

        @preview_enrollment = enrollment
        @preview_student = enrollment.user
      end

      def normalized_submission_type_for_create
        requested = params[:submission_type].to_s.presence
        return requested if ContentBlock.submission_types.key?(requested)

        ActiveModel::Type::Boolean.new.cast(params[:requires_submission]) ? "text_submission" : "manual_complete"
      end

      def submission_config_param
        return {} unless params[:submission_config].is_a?(ActionController::Parameters)

        params[:submission_config].to_unsafe_h
      end

      def student_preview_request?
        return false unless current_school_staff? && params[:view].to_s == "student"

        SchoolContext.enabled? || params[:student_id].present?
      end

      def no_store_staff_lesson_response!
        return if action_name == "show" && student_preview_request? && @preview_enrollment.nil?

        no_store_staff_response!
      end
    end
  end
end
