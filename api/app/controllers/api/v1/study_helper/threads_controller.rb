module Api
  module V1
    module StudyHelper
      # A learner rereads one of their own hint helper conversations: an
      # earlier question on the exercise (owner read). Only the messages the
      # learner saw are returned.
      class ThreadsController < ApplicationController
        self.school_access = :required

        before_action :authenticate_user!
        include AuthenticatedRateLimits
        include AiFoundationBoundary
        include LearnerPanel
        before_action :require_active_school_context!
        before_action :require_learner!

        # GET /api/v1/study_helper/threads/:id
        def show
          id = parse_positive_integer(params[:id])
          thread = id && ::StudyHelper::ConversationAccess.owner_scope(current_user, current_school_context).find_by(id: id)
          return render json: { error: "That conversation isn't available.", code: "thread_not_found" }, status: :not_found unless thread

          render json: { thread: thread_json(thread) }
        end
      end
    end
  end
end
