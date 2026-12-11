module Api
  module V1
    module StudyHelper
      # What the hint helper panel shows a learner on one exercise: whether
      # the helper is available now, the disclosure and whether they accepted
      # it, their latest conversation on the exercise, their earlier ones to
      # reopen (owner read), their limits today, and what Ask Leon prefills.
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
          thread, *earlier = learner_threads(cohort, block)
          acknowledged = StudyHelperDisclosureAck.acknowledged?(school_id: current_school_context.school_id, user_id: current_user.id)

          render json: {
            available: available,
            disclosure: ::StudyHelper::Disclosure.as_json(acknowledged: acknowledged),
            message_max: ::StudyHelper::TurnService::MESSAGE_MAX,
            thread: thread_json(thread),
            earlier_threads: earlier.map { |earlier_thread| thread_summary_json(earlier_thread) },
            limits: limits_json(cohort),
            ask_leon: ask_leon_json(cohort, block)
          }
        end
      end
    end
  end
end
