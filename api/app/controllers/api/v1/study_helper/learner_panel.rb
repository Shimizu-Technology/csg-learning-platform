module Api
  module V1
    module StudyHelper
      # Shared by the learner's study helper endpoints: the cohort and block
      # a request names, found only inside the learner's school.
      module LearnerPanel
        extend ActiveSupport::Concern

        private

        def require_learner!
          context = current_school_context
          return if context.student? && context.for_user?(current_user)

          render json: { error: "The hint helper is only for learners.", code: "not_learner" }, status: :forbidden
        end

        def panel_cohort
          id = parse_positive_integer(params[:cohort_id])
          id && current_school_context.cohorts.find_by(id: id)
        end

        def panel_block
          id = parse_positive_integer(params[:content_block_id])
          id && ContentBlock.find_by(id: id, school_id: current_school_context.school_id)
        end

        def thread_json(thread)
          return nil unless thread

          { id: thread.id, messages: ::StudyHelper::ConversationAccess.learner_messages(thread) }
        end

        def render_unavailable
          render json: { error: "The hint helper isn't available for this exercise.", code: "unavailable" }, status: :forbidden
        end
      end
    end
  end
end
