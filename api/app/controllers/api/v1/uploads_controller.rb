module Api
  module V1
    # Best-effort cleanup for objects that landed in S3 but never got
    # associated with a DB row (e.g. presign + PUT succeeded but the
    # subsequent createRecording / updateContentBlock failed). The frontend
    # calls this from its upload-error path so we don't leak orphaned
    # objects in the bucket.
    class UploadsController < ApplicationController
      include FileSchoolBoundary
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_staff!
      include LessonEditAuthorization

      before_action :authorize_curriculum_upload!

      ALLOWED_PREFIXES = [ "recordings/", "content_videos/" ].freeze
      MAX_MULTIPART_PARTS = 10_000

      # DELETE /api/v1/uploads/abandon
      def abandon
        key = params[:s3_key].to_s
        return head :bad_request if key.blank?

        # Constrain to our managed namespaces so a forged payload can't be
        # used to delete arbitrary objects from the bucket.
        unless S3ObjectCleanup.managed_key?(key)
          render json: { error: "Invalid s3_key" }, status: :bad_request
          return
        end

        if current_school_context
          StorageGrant.cancel!(
            context: current_school_context,
            actor: current_user,
            s3_key: key,
            purposes: S3ObjectGrant::VIDEO_UPLOAD_PURPOSES,
            allow_admin: true,
            allow_missing_parent: current_school_admin?,
            enqueue_deletion: true,
            deletion_reason: "upload_abandon"
          ) { |grant| authorize_grant_parent!(grant, allow_missing_for_admin: true) }
          return if performed?

          # Delete from S3 strictly after committing state="cancelled" and the
          # PendingS3Deletion row, outside any grant row lock.
          status = S3ObjectCleanup.delete_unreferenced(key, school_id: current_school_context.school_id)
          case status
          when :deleted
            PendingS3Deletion.where(key: key, school_id: current_school_context.school_id).delete_all
          when :failed
            render json: { error: "Could not delete uploaded object. Please try again." }, status: :bad_gateway
            return
          when :rejected
            raise StorageGrant::Denied.new("Object cleanup is not allowed for this school", code: "storage_cleanup_denied")
          when :referenced
            render json: { error: "S3 key is still referenced by a row" }, status: :conflict
            return
          end
        else
          # Refuse if the key is still referenced by a live row — that's not an
          # orphan, that's the canonical attachment for some recording or
          # content block, and silently deleting it would break playback.
          if Recording.exists?(s3_key: key) || ContentBlock.exists?(s3_video_key: key)
            render json: { error: "S3 key is still referenced by a row" }, status: :unprocessable_entity
            return
          end

          S3ObjectCleanup.delete_if_unreferenced(key)
        end
        head :no_content
      end

      # POST /api/v1/uploads/multipart/initiate
      def multipart_initiate
        return render_s3_unavailable unless S3Service.configured?

        content_type = validated_video_content_type(params[:content_type] || "video/mp4")
        return if content_type.nil?
        return unless validate_multipart_file_size!
        key, purpose, parent = build_multipart_target
        return if performed?

        multipart_nonce = SecureRandom.hex(32) if current_school_context
        options = multipart_nonce ? { metadata: { StorageGrant::MULTIPART_NONCE_KEY => multipart_nonce } } : {}
        upload_id = S3Service.create_multipart_upload(key, content_type, **options)
        begin
          StorageGrant.issue!(context: current_school_context, actor: current_user, s3_key: key,
            purpose: purpose, parent: parent, expires_at: Time.current + S3Service::MULTIPART_PRESIGN_EXPIRY,
            content_type: content_type, max_size: params[:file_size].to_i, multipart_upload_id: upload_id, multipart_nonce: multipart_nonce)
        rescue StandardError
          aborted = S3Service.abort_multipart_upload(key, upload_id)
          if current_school_context && !aborted && !S3Service.abort_multipart_upload(key, upload_id)
            Rails.logger.error("[UploadsController] Failed to abort untracked multipart upload key=#{key} upload_id=#{upload_id}")
          end
          raise
        end
        render json: { s3_key: key, upload_id: upload_id }
      rescue Aws::S3::Errors::ServiceError => e
        render_s3_error(e, "start multipart upload")
      end

      # POST /api/v1/uploads/multipart/part_url
      def multipart_part_url
        return render_s3_unavailable unless S3Service.configured?
        return unless validate_multipart_key!
        part_number = params[:part_number].to_i
        unless part_number.between?(1, MAX_MULTIPART_PARTS)
          render json: { error: "part_number must be between 1 and #{MAX_MULTIPART_PARTS}" }, status: :unprocessable_entity
          return
        end

        upload_id = params[:upload_id].to_s
        if upload_id.blank?
          render json: { error: "upload_id is required" }, status: :bad_request
          return
        end

        if current_school_context
          grant = StorageGrant.verify!(context: current_school_context, actor: current_user, s3_key: params[:s3_key],
            purposes: S3ObjectGrant::MULTIPART_PURPOSES, multipart_upload_id: upload_id)
          return unless authorize_grant_parent!(grant)
        end

        render json: {
          upload_url: S3Service.generate_presigned_upload_part_url(params[:s3_key], upload_id, part_number)
        }
      rescue Aws::S3::Errors::ServiceError => e
        render_s3_error(e, "prepare upload part")
      end

      # POST /api/v1/uploads/multipart/complete
      def multipart_complete
        return render_s3_unavailable unless S3Service.configured?
        return unless validate_multipart_key!
        upload_id = params[:upload_id].to_s
        parts = normalize_multipart_parts(params[:parts])

        if upload_id.blank? || parts.empty?
          render json: { error: "upload_id and parts are required" }, status: :bad_request
          return
        end

        invalid_part = parts.find { |part| !part[:part_number].between?(1, MAX_MULTIPART_PARTS) }
        if invalid_part
          render json: { error: "part_number must be between 1 and #{MAX_MULTIPART_PARTS}" }, status: :unprocessable_entity
          return
        end

        if current_school_context
          grant = StorageGrant.verify!(context: current_school_context, actor: current_user, s3_key: params[:s3_key],
            purposes: S3ObjectGrant::MULTIPART_PURPOSES, multipart_upload_id: upload_id,
            allow_states: %w[issued completing uploaded completed cancelled aborted], check_expiry: false)
          return unless authorize_grant_parent!(grant)

          StorageGrant.complete_multipart!(context: current_school_context, actor: current_user,
            s3_key: params[:s3_key], multipart_upload_id: upload_id, parts: parts) do
            S3Service.complete_multipart_upload(params[:s3_key], upload_id, parts)
          end
        else
          S3Service.complete_multipart_upload(params[:s3_key], upload_id, parts)
        end
        head :no_content
      rescue Aws::S3::Errors::ServiceError => e
        render_s3_error(e, "complete multipart upload")
      end

      # DELETE /api/v1/uploads/multipart/abort
      def multipart_abort
        return render_s3_unavailable unless S3Service.configured?
        return unless validate_multipart_key!
        upload_id = params[:upload_id].to_s
        if upload_id.blank?
          render json: { error: "upload_id is required" }, status: :bad_request
          return
        end

        if current_school_context
          StorageGrant.cancel!(
            context: current_school_context,
            actor: current_user,
            s3_key: params[:s3_key],
            purposes: S3ObjectGrant::MULTIPART_PURPOSES,
            multipart_upload_id: upload_id,
            allow_admin: true,
            allow_missing_parent: current_school_admin?,
            enqueue_deletion: false
          ) { |grant| authorize_grant_parent!(grant, allow_missing_for_admin: true) }
          return if performed?
        end

        if S3Service.abort_multipart_upload(params[:s3_key], upload_id)
          StorageGrant.mark_aborted!(context: current_school_context, s3_key: params[:s3_key]) if current_school_context
          head :no_content
        else
          render json: { error: "Could not abort multipart upload. Please try again." }, status: :bad_gateway
        end
      end

      private

      def authorize_curriculum_upload!
        if action_name == "multipart_initiate"
          # Lesson media: admins and instructors with lesson editing access.
          return require_lesson_media_upload_access! if params[:cohort_id].blank?

          @upload_cohort = cohort_scope.find(params[:cohort_id])
          require_cohort_access!(@upload_cohort, teacher: true)
        elsif !current_school_context
          key = params[:s3_key].to_s
          return require_lesson_media_upload_access! if key.start_with?("content_videos/")

          cohort_id = key.match(%r{\Arecordings/cohort_(\d+)/})&.captures&.first
          require_cohort_access!(Cohort.find(cohort_id), teacher: true) if cohort_id
        end
      end

      def authorize_grant_parent!(grant, allow_missing_for_admin: false)
        parent = StorageGrant.live_parent(grant)
        if parent.nil?
          return true if allow_missing_for_admin && current_school_admin?

          raise StorageGrant::Denied.new("Storage grant target is no longer available", code: "storage_grant_parent_missing")
        end

        case parent
        when Cohort
          require_cohort_access!(parent, teacher: true)
        when Lesson
          require_lesson_edit_access!(parent.curriculum_module.curriculum)
          !performed?
        when ContentBlock
          require_lesson_edit_access!(parent.lesson.curriculum_module.curriculum)
          !performed?
        else
          true
        end
      end

      def render_s3_unavailable
        render json: { error: "S3 not configured" }, status: :service_unavailable
      end

      def validate_multipart_key!
        key = params[:s3_key].to_s
        if key.blank?
          render json: { error: "s3_key is required" }, status: :bad_request
          return false
        end

        unless ALLOWED_PREFIXES.any? { |prefix| key.start_with?(prefix) }
          render json: { error: "Invalid s3_key" }, status: :bad_request
          return false
        end

        true
      end

      def build_multipart_target
        filename = params[:filename]
        safe_name = filename.to_s.gsub(/[^a-zA-Z0-9._-]/, "_")
        safe_name = "video.mp4" if safe_name.blank?
        timestamp = Time.current.strftime("%Y%m%d%H%M%S")

        if params[:cohort_id].present?
          cohort = @upload_cohort || cohort_scope.find(params[:cohort_id])
          return [ "recordings/cohort_#{cohort.id}/#{timestamp}_#{SecureRandom.hex(4)}_#{safe_name}", "recording_multipart_upload", cohort ]
        end

        if params[:content_block_id].present?
          content_block = (current_school_context ? current_school_context.scope(ContentBlock) : ContentBlock).find(params[:content_block_id])
          if current_school_context
            require_lesson_edit_access!(content_block.lesson.curriculum_module.curriculum)
            return nil if performed?
          end
          return [ "content_videos/block_#{content_block.id}/#{timestamp}_#{SecureRandom.hex(4)}_#{safe_name}", "content_video_multipart_upload", content_block ]
        end

        if current_school_context
          if params[:lesson_id].blank?
            render json: { error: "lesson_id is required for a new lesson video upload" }, status: :unprocessable_entity
            return nil
          end

          lesson = current_school_context.scope(Lesson).find(params[:lesson_id])
          require_lesson_edit_access!(lesson.curriculum_module.curriculum)
          return nil if performed?

          return [ "content_videos/#{SecureRandom.uuid}/#{safe_name}", "lesson_video_new_multipart", lesson ]
        end

        [ "content_videos/#{SecureRandom.uuid}/#{safe_name}", "lesson_video_new_multipart", nil ]
      rescue ActiveRecord::RecordNotFound
        render json: { error: "Upload target not found" }, status: :not_found
        nil
      end

      def validate_multipart_file_size!
        file_size = params[:file_size].to_i
        if file_size <= 0
          render json: { error: "file_size is required" }, status: :bad_request
          return false
        end

        if file_size > S3Service::MAX_UPLOAD_SIZE
          render json: { error: "file_size must be 5 GB or smaller" }, status: :unprocessable_entity
          return false
        end

        true
      end

      def render_s3_error(error, action)
        Rails.logger.error("[UploadsController] Failed to #{action}: #{error.class} #{error.message}")
        render json: { error: "Could not #{action}. Please try again." }, status: :bad_gateway
      end

      def normalize_multipart_parts(raw_parts)
        Array(raw_parts).filter_map do |raw_part|
          part = raw_part.respond_to?(:to_unsafe_h) ? raw_part.to_unsafe_h : raw_part.to_h
          part_number = part["part_number"] || part[:part_number]
          etag = part["etag"] || part[:etag]
          next if part_number.blank? || etag.blank?

          { part_number: part_number.to_i, etag: etag.to_s }
        rescue NoMethodError
          nil
        end
      end
    end
  end
end
