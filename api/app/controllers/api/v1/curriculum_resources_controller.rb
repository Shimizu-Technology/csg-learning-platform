module Api
  module V1
    class CurriculumResourcesController < ApplicationController
      include FileSchoolBoundary
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :set_curriculum
      before_action :authorize_curriculum!
      before_action :require_admin!, only: [ :create, :complete, :destroy ]
      around_action :with_draft_lock, only: [ :create, :complete ]

      def index
        resources = curriculum_resources_scope
        resources = resources.ready.select { |resource| @read_enrollments.any? { |enrollment| enrollment.resource_available_for_read?(resource) } } unless current_school_staff?
        render json: { resources: resources.sort_by(&:id).map(&:resource_json) }
      end

      def create
        return storage_unavailable unless S3Service.configured?
        unless params[:file_size].is_a?(Integer)
          render json: { error: "file_size must be a whole byte count" }, status: :unprocessable_entity
          return
        end

        filename = params[:filename].to_s.gsub(/[^a-zA-Z0-9._-]/, "_")
        token = SecureRandom.uuid
        resource = @curriculum.curriculum_resources.new(
          school_id: current_school_context&.school_id,
          title: params[:title], filename: filename, file_size: params[:file_size],
          s3_key: "course_resources/curriculum_#{@curriculum.id}/#{token}/#{filename}",
          upload_key: "course_resource_uploads/curriculum_#{@curriculum.id}/#{token}/#{filename}",
          upload_expires_at: Time.current + S3Service::PRESIGN_EXPIRY
        )
        resource.save!
        StorageGrant.issue!(context: current_school_context, actor: current_user, s3_key: resource.upload_key,
          purpose: "curriculum_resource_upload", parent: resource, expires_at: resource.upload_expires_at,
          content_type: "application/zip", max_size: resource.file_size)
        post = S3Service.generate_presigned_post(resource.upload_key, "application/zip", max_size: resource.file_size)
        render json: { resource: resource.resource_json, upload_url: post.url, fields: post.fields }, status: :created
      rescue ActiveRecord::RecordInvalid => error
        render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
      rescue Aws::S3::Errors::ServiceError => error
        storage_error(error)
      end

      def complete
        return storage_unavailable unless S3Service.configured?

        resource = curriculum_resources_scope.find(params[:id])
        resource.with_lock do
          if resource.ready?
            StorageGrant.consume!(context: current_school_context, actor: current_user, s3_key: resource.upload_key,
              purposes: "curriculum_resource_upload", parent: resource, allow_completed: true)
            render json: { resource: resource.resource_json }
            return
          end
          if resource.upload_expires_at <= Time.current
            render json: { error: "Upload expired; start a new upload" }, status: :unprocessable_entity
            return
          end
          StorageGrant.verify!(context: current_school_context, actor: current_user, s3_key: resource.upload_key,
            purposes: "curriculum_resource_upload", parent: resource)
          metadata = S3Service.object_metadata(resource.upload_key)
          unless metadata && metadata[:content_type] == "application/zip" && metadata[:content_length] == resource.file_size
            render json: { error: "Uploaded ZIP is missing or does not match its declared size and type" }, status: :unprocessable_entity
            return
          end
          # The still-valid upload POST can only overwrite staging, never a published ZIP.
          S3Service.copy_object(resource.upload_key, resource.s3_key, etag: metadata.fetch(:etag))
          StorageGrant.consume!(context: current_school_context, actor: current_user, s3_key: resource.upload_key,
            purposes: "curriculum_resource_upload", parent: resource)
          resource.update!(ready: true)
        end
        # The draft lock's transaction is still open here. Delete the staging
        # upload only once `ready` commits: after a rollback, the retry needs
        # the staging object to find the upload again.
        ActiveRecord.after_all_transactions_commit { delete_staging_upload(resource) }
        render json: { resource: resource.resource_json }
      rescue Aws::S3::Errors::ServiceError => error
        storage_error(error)
      end

      def download
        return storage_unavailable unless S3Service.configured?

        resource = curriculum_resources_scope.ready.find(params[:id])
        if current_school_student?
          @enrollment = @read_enrollments.find { |enrollment| enrollment.resource_available_for_read?(resource) }
          return render_forbidden("Course file was not available before your pause") unless @enrollment
        end
        expiry = CurriculumResource::DOWNLOAD_EXPIRY
        if @enrollment&.access_expires_at
          expiry = [ expiry, (@enrollment.access_expires_at - Time.current).floor ].min
          return render_forbidden("Course access has expired") unless expiry.positive?
        end
        response.headers["Cache-Control"] = "no-store"
        url = StorageGrant.presign_read!(context: current_school_context, actor: current_user, record: resource,
          s3_key: resource.s3_key, purpose: "curriculum_resource_read", expires_in: expiry)
        render json: { url: url, expires_in: expiry }
      rescue Aws::S3::Errors::ServiceError => error
        storage_error(error)
      end

      def destroy
        return storage_unavailable unless S3Service.configured?

        resource = curriculum_resources_scope.find(params[:id])
        resource.with_lock do
          if resource.ready?
            render json: { error: "Published course files cannot be abandoned" }, status: :unprocessable_entity
            return
          end
          StorageGrant.authorize_cleanup!(context: current_school_context, actor: current_user, s3_key: resource.upload_key, record: resource)
          StorageGrant.authorize_cleanup!(context: current_school_context, actor: current_user, s3_key: resource.s3_key, record: resource)
          unless S3Service.delete_object(resource.upload_key) && S3Service.delete_object(resource.s3_key)
            render json: { error: "Could not clean the pending upload; try again" }, status: :bad_gateway
            return
          end
          if current_school_context
            StorageGrant.abort!(context: current_school_context, actor: current_user, s3_key: resource.upload_key,
              purposes: "curriculum_resource_upload", allow_admin: true) if S3ObjectGrant.exists?(school_id: current_school_context.school_id, s3_key: resource.upload_key)
          end
          resource.destroy!
        end
        head :no_content
      end

      private

      def curriculum_resources_scope
        current_school_context ? current_school_context.scope(@curriculum.curriculum_resources) : @curriculum.curriculum_resources
      end

      def set_curriculum
        @curriculum = curriculum_scope.find(params[:curricula_id])
      end

      def authorize_curriculum!
        allowed = if current_school_admin?
          true
        elsif current_school_instructor?
          current_user.accessible_cohorts(context: current_school_context).exists?(curriculum_id: @curriculum.id)
        else
          @read_enrollments = learner_enrollments.with_read_access.joins(:cohort)
            .where(cohorts: { curriculum_id: @curriculum.id }).order(Arel.sql("access_expires_at DESC NULLS FIRST")).to_a
          @read_enrollments.any?
        end
        render_forbidden("No current access to this curriculum") unless allowed
      end

      def delete_staging_upload(resource)
        if SchoolContext.enabled? && resource.school_id
          return if StorageGrant.deletion_allowed_for_school?(resource.upload_key, school_id: resource.school_id) && S3Service.delete_object(resource.upload_key)
        elsif S3Service.delete_object(resource.upload_key)
          return
        end

        Rails.logger.warn("[CurriculumResources] staging_cleanup_failed resource_id=#{resource.id}")
      end

      def with_draft_lock
        @curriculum.with_lock do
          require_active_school_membership!
          if @curriculum.draft?
            yield
          else
            render json: { error: "Upload resources to a draft curriculum" }, status: :unprocessable_entity
          end
        end
      end

      def storage_unavailable
        render json: { error: "Course file storage is unavailable" }, status: :service_unavailable
      end

      def storage_error(error)
        Rails.logger.error("[CurriculumResources] #{error.class}")
        render json: { error: "Course file storage could not complete the request" }, status: :bad_gateway
      end
    end
  end
end
