module Api
  module V1
    class LearnerWorkExportsController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :prepare_export

      def create
        if (reference = @export.request!)
          LearnerWorkExportJob.perform_later(current_user.id, @export.school_id, SchoolContext.enabled?, reference)
          Rails.logger.info("[LearnerWorkExport] requested school_id=#{@export.school_id}")
        end
        render json: { status: "queued" }, status: :accepted
      end

      def show
        render json: { download_url: @export.download_url, pending: !!@export.pending? }
      rescue Aws::S3::Errors::ServiceError
        render json: { error: "Could not check your archive. Try again." }, status: :service_unavailable
      end

      private

      def prepare_export
        response.headers["Cache-Control"] = "no-store"
        return render_forbidden("Learner access is required to export work") unless current_school_role == "student"

        @export = LearnerWorkExport.new(user: current_user, context: current_school_context)
        unless @export.available?
          return render json: { error: "No course work is available to export." }, status: :forbidden
        end

        unless S3Service.configured?
          render json: { error: "Work downloads are temporarily unavailable." }, status: :service_unavailable
        end
      end
    end
  end
end
