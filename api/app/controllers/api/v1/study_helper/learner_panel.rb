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

        # One of the learner's own cohorts at this school: a cohort they aren't
        # enrolled in reads as missing.
        def panel_cohort
          id = parse_positive_integer(params[:cohort_id])
          id && current_school_context.cohorts.where(id: current_school_context.enrollments_for(current_user).select(:cohort_id)).find_by(id: id)
        end

        def panel_block
          id = parse_positive_integer(params[:content_block_id])
          id && ContentBlock.find_by(id: id, school_id: current_school_context.school_id)
        end

        def thread_json(thread)
          return nil unless thread

          {
            id: thread.id, messages: ::StudyHelper::ConversationAccess.learner_messages(thread),
            at_handoff: thread.ladder_step == ::StudyHelper::Ladder::HAND_OFF
          }
        end

        # What Ask Leon prefills and whether a send follows up: the exercise's
        # name as the Support queue labels it, and the learner's open or
        # acknowledged request on it, if any. Only when the learner could ask
        # about this block now (HelpRequestContext: enrolled with guided help,
        # an exercise on the cohort's course that the lesson page lets them
        # read), so no other block's title is ever returned. Nil otherwise.
        def ask_leon_json(cohort, block)
          resolved = HelpRequestContext.resolve!(student: current_user, cohort_id: cohort.id, context_type: "exercise",
            context_id: block.id, context: current_school_context)
          request = HelpRequest.active_queue.where(
            school_id: current_school_context.school_id, student_id: current_user.id, cohort_id: resolved.cohort.id,
            context_type: "exercise", context_source: "primary", context_id: resolved.context_id
          ).pick(:id)
          { exercise_label: resolved.label, open_help_request_id: request }
        rescue HelpRequestContext::InvalidContext
          nil
        end

        # The learner's conversations on one exercise, newest first: the
        # latest is the panel's thread, the rest are earlier questions they
        # can open and reread.
        def learner_threads(cohort, block)
          ::StudyHelper::ConversationAccess.owner_scope(current_user, current_school_context)
            .where(cohort_id: cohort.id, content_block_id: block.id).order(last_message_at: :desc, id: :desc).to_a
        end

        def thread_summary_json(thread)
          { id: thread.id, started_at: thread.created_at.iso8601, last_message_at: thread.last_message_at.iso8601, message_count: thread.message_count }
        end

        # The learner's messages left today, any limit or stop reached, and
        # the support line that goes with it (StudyHelper::LimitState).
        def limits_json(cohort, turn_status: nil)
          ::StudyHelper::LimitState.as_json(user: current_user, context: current_school_context, cohort: cohort, turn_status: turn_status)
        end

        def render_unavailable
          render json: { error: "The hint helper isn't available for this exercise.", code: "unavailable" }, status: :forbidden
        end
      end
    end
  end
end
