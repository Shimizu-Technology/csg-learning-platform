module Api
  module V1
    # Bulk "Optional extra" for lesson videos (W4-VIDLAYOUT-2), from a
    # curriculum or one module: GET previews the change, POST applies it.
    # Staff who may edit the curriculum's lessons only (LessonEditAccess, the
    # lesson editor's rule), rechecked inside each lesson's write. See
    # BulkOptionalExtras for which videos change and the required-block guard.
    class OptionalExtrasController < ApplicationController
      include CurriculumSchoolBoundary
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      after_action :no_store_staff_response!
      include LessonEditAuthorization
      before_action :require_staff!
      before_action :set_curriculum
      before_action -> { require_lesson_edit_access!(@curriculum) }

      # GET /api/v1/curricula/:curricula_id/optional_extras?module_id=&filter=
      def show
        render json: { optional_extras: bulk.preview }
      end

      # POST /api/v1/curricula/:curricula_id/optional_extras
      def create
        block_ids = params.require(:block_ids)
        unless block_ids.is_a?(Array) && block_ids.all? { |id| id.is_a?(Integer) || (id.is_a?(String) && id.match?(/\A\d+\z/)) }
          return render json: { error: "Choose the videos from the preview." }, status: :unprocessable_entity
        end
        if block_ids.length > BulkOptionalExtras::MAX_VIDEOS
          return render json: { error: BulkOptionalExtras::TOO_MANY, code: "too_many_videos" }, status: :unprocessable_entity
        end

        result = bulk.apply!(block_ids: block_ids, before_lock: -> { recheck_lesson_edit_access!(@curriculum) })
        render json: { optional_extras: result }
      end

      private

      def set_curriculum
        @curriculum = curriculum_scope.find(params[:curricula_id])
        module_id = params[:module_id].presence
        raise ActiveRecord::RecordNotFound if module_id && !module_scope.where(curriculum_id: @curriculum.id).exists?(id: module_id)
      end

      def bulk
        BulkOptionalExtras.new(curriculum: @curriculum, module_id: params[:module_id], filter: params[:filter], context: current_school_context)
      end
    end
  end
end
