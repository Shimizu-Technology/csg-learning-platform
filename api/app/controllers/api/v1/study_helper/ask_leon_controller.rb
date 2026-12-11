module Api
  module V1
    module StudyHelper
      # Still stuck? Ask Leon from the hint helper panel, for cohorts with the
      # Support queue (StudyHelper::AskLeon). A learner's send creates a help
      # request on the exercise, or adds a follow-up to their open or
      # acknowledged one, and links the conversation they were in. Learners
      # only: staff and observers are refused, and a thread that isn't the
      # learner's own conversation on the exercise is a 404 whether or not it
      # exists. A retried send (same client_request_id) answers with what the
      # first one saved, replayed: true.
      class AskLeonController < ApplicationController
        self.school_access = :required

        before_action :authenticate_user!
        include AuthenticatedRateLimits
        include AiFoundationBoundary
        include GradingSupportSchoolBoundary
        include LearnerPanel
        before_action :require_active_school_context!
        before_action :require_learner!

        MESSAGE_MAX = 2_000

        # POST /api/v1/study_helper/ask_leon
        # { cohort_id, content_block_id, client_request_id, message, thread_id? }
        def create
          cohort_id = parse_positive_integer(params[:cohort_id])
          block_id = parse_positive_integer(params[:content_block_id])
          thread_id = parse_positive_integer(params[:thread_id])
          message = params[:message].is_a?(String) ? params[:message].strip : ""
          client_request_id = params[:client_request_id]
          if !cohort_id || !block_id || (!params[:thread_id].nil? && !thread_id) ||
              !client_request_id.is_a?(String) || !HelpRequestReply::CLIENT_REQUEST_ID.match?(client_request_id)
            return render json: { error: "Send a message to your instructor.", code: "invalid_request" }, status: :unprocessable_entity
          end
          return render json: { error: "Write a message before sending it.", code: "invalid_request" }, status: :unprocessable_entity if message.empty?
          if message.length > MESSAGE_MAX
            return render json: { error: "Keep your message under #{MESSAGE_MAX.to_fs(:delimited)} characters.", code: "message_too_long" }, status: :unprocessable_entity
          end

          result = ::StudyHelper::AskLeon.call(
            user: current_user, context: current_school_context, cohort_id: cohort_id, block_id: block_id,
            thread_id: thread_id, message: message, client_request_id: client_request_id
          )
          request = school_help_requests.includes(:cohort, :student, :owner, replies: :author).find(result.help_request.id)
          render json: { help_request: HelpRequestSerializer.as_json(request), outcome: result.outcome, replayed: result.replayed }, status: :created
        rescue ::StudyHelper::AskLeon::ThreadNotFound
          render json: { error: "That conversation isn't available.", code: "thread_not_found" }, status: :not_found
        rescue ::StudyHelper::AskLeon::Refused => error
          render json: { error: error.message, code: error.code }, status: :forbidden
        rescue ActiveRecord::RecordInvalid => error
          render json: { error: error.record.errors.full_messages.to_sentence, code: "invalid_request" }, status: :unprocessable_entity
        end
      end
    end
  end
end
