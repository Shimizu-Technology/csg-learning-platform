module Api
  module V1
    module StudyHelper
      # What the hint helper panel shows a learner on one exercise: whether
      # the helper is available now, the disclosure and whether they accepted
      # it, and their latest conversation on the exercise (owner read).
      class PanelController < ApplicationController
        self.school_access = :required

        before_action :authenticate_user!
        include AuthenticatedRateLimits
        include AiFoundationBoundary
        include LearnerPanel
        before_action :require_active_school_context!
        before_action :require_learner!

        # GET /api/v1/study_helper/panel?cohort_id=&content_block_id=
        def show
          cohort = panel_cohort
          block = panel_block
          return render_unavailable unless cohort && block

          available = ::StudyHelper::Availability.check(user: current_user, context: current_school_context, cohort: cohort, block: block).available?
          thread = ::StudyHelper::ConversationAccess.owner_scope(current_user, current_school_context)
            .where(cohort_id: cohort.id, content_block_id: block.id).order(last_message_at: :desc, id: :desc).first
          acknowledged = StudyHelperDisclosureAck.acknowledged?(school_id: current_school_context.school_id, user_id: current_user.id)

          render json: {
            available: available,
            disclosure: ::StudyHelper::Disclosure.as_json(acknowledged: acknowledged),
            message_max: ::StudyHelper::TurnService::MESSAGE_MAX,
            thread: thread_json(thread)
          }
        end
      end
    end
  end
end
