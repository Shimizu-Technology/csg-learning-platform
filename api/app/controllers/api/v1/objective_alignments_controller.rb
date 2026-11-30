module Api
  module V1
    class ObjectiveAlignmentsController < ApplicationController
      include CurriculumSchoolBoundary
      self.school_access = :required

      MAX_ALIGNMENTS = 50

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      after_action :no_store_staff_response!
      include LessonEditAuthorization
      before_action :require_staff!
      before_action :set_lesson
      before_action -> { require_lesson_edit_access!(@lesson.curriculum_module.curriculum) }

      def update
        requested = alignment_params
        if requested.length > MAX_ALIGNMENTS
          render json: { errors: [ "A lesson can have at most #{MAX_ALIGNMENTS} objective alignments" ] }, status: :unprocessable_entity
          return
        end

        ApplicationRecord.transaction do
          recheck_lesson_edit_access!(@lesson.curriculum_module.curriculum)
          @lesson.with_authoring_lock do
            @lesson.objective_alignments.destroy_all
            requested.each_with_index do |alignment, position|
              objective = if current_school_context
                learning_objective_scope.where(curriculum_id: @lesson.curriculum_id).lock("FOR SHARE").find(alignment[:learning_objective_id])
              else
                learning_objective_scope.find(alignment.fetch(:learning_objective_id))
              end
              content_block = alignment[:content_block_id].present? ? scoped_lesson_blocks(@lesson).find(alignment[:content_block_id]) : nil
              @lesson.objective_alignments.create!(
                learning_objective: objective,
                lesson: @lesson,
                content_block: content_block,
                position: position
              )
            end
          end
        end

        render json: { objectives: objective_json }
      rescue ActiveRecord::RecordNotFound => error
        raise if current_school_context

        render json: { errors: [ error.message ] }, status: :unprocessable_entity
      rescue ActiveRecord::RecordInvalid, KeyError => error
        render json: { errors: [ error.message ] }, status: :unprocessable_entity
      end

      private

      def set_lesson
        @lesson = lesson_scope.find(params[:lesson_id])
      end

      def alignment_params
        raw = params[:alignments]
        return [] if raw.blank?

        params.require(:alignments).map { |alignment| alignment.permit(:learning_objective_id, :content_block_id).to_h.symbolize_keys }
      end

      def objective_json
        @lesson.objective_alignments.includes(:learning_objective, :content_block).ordered.map do |alignment|
          objective = alignment.learning_objective
          {
            alignment_id: alignment.id,
            id: objective.id,
            code: objective.code,
            title: objective.title,
            description: objective.description,
            success_criteria: objective.success_criteria,
            active: objective.active,
            content_block_id: alignment.content_block_id,
            content_block_title: alignment.content_block&.title
          }
        end
      end
    end
  end
end
