module Api
  module V1
    module StudyHelper
      # A learner sends one message to the hint helper and gets the whole
      # checked reply back in the response (never streamed). Every outcome
      # after the turn exists answers 200 with the turn's status, so the panel
      # shows it; refusals before that answer 4xx with a code. A panel whose
      # send lost its answer (a dropped connection, a reload mid-turn) reads
      # the turn back by its client_request_id.
      class TurnsController < ApplicationController
        self.school_access = :required

        before_action :authenticate_user!
        include AuthenticatedRateLimits
        include AiFoundationBoundary
        include LearnerPanel
        before_action :require_active_school_context!
        before_action :require_learner!

        REFUSALS = {
          "invalid_request" => "Send a message to the hint helper.",
          "message_too_long" => "That message is too long. Keep it under #{::StudyHelper::TurnService::MESSAGE_MAX} characters.",
          "code_too_long" => "That code is too long for the helper. Keep it under #{::StudyHelper::StudentCode::CODE_MAX} characters.",
          "disclosure_required" => "Read and accept the hint helper notice first.",
          "thread_not_found" => "That conversation isn't available.",
          "turn_conflict" => "That message was already sent with different text. Send it again.",
          "turn_not_found" => "That message wasn't received. Send it again.",
          "unavailable" => "The hint helper isn't available for this exercise."
        }.freeze
        THREAD_STATUSES = %w[completed worrying].freeze

        # POST /api/v1/study_helper/turns
        # { cohort_id, content_block_id, client_request_id, message, thread_id?,
        #   code?: { source: "paste" | "handoff", files: [{ path, content }], run: { at, status, output } | null } }
        def create
          cohort = panel_cohort
          block = panel_block
          return render_unavailable unless cohort && block

          # Omitting the key or sending null starts a new thread; any other
          # value must be a positive integer (false, "" and 0 are refused).
          thread_id = parse_positive_integer(params[:thread_id])
          return render_refusal("invalid_request", :unprocessable_entity) if !params[:thread_id].nil? && thread_id.nil?

          result = ::StudyHelper::TurnService.call(
            user: current_user, context: current_school_context, cohort: cohort, block: block,
            client_request_id: params[:client_request_id], message: params[:message].is_a?(String) ? params[:message] : nil,
            code: request.request_parameters["code"], thread_id: thread_id
          )
          return render_refusal(result.error, result.http_status) if result.error

          render json: turn_json(result.turn, result.screen_found, result.observed_at, cohort)
        end

        # GET /api/v1/study_helper/turns/:client_request_id
        # The learner's own turn at this school, read only. Not found when the
        # request never made a turn, or a purge deleted it. Expiry is judged at
        # a time taken before the read: a turn read as running can only commit
        # before its deadline, so it never reads as interrupted once saved.
        def show
          now = Time.current
          turn = StudyHelperTurn.find_by(school_id: current_school_context.school_id, user_id: current_user.id, client_request_id: params[:client_request_id].to_s)
          return render_refusal("turn_not_found", :not_found) unless turn && turn.metadata_expires_at > now

          # Past its deadline, wait for a commit still saving the reply.
          turn = turn.settled_for_read(now)
          return render_refusal("turn_not_found", :not_found) unless turn

          render json: turn_json(turn, ::StudyHelper::TurnService.screen_found(turn), now, turn.cohort)
        end

        private

        def render_refusal(code, status)
          render json: { error: REFUSALS.fetch(code), code: code }, status: status
        end

        # deadline_at is the server's deadline for the turn; deadline_ms is the
        # time left until it when the turn was read, which a client measures
        # on its own clock. limits are read after the turn ended, so a reply
        # that used the day's last message already reports the daily limit.
        # A completed turn brings its thread with the reply, and a worrying
        # one with the fixed text. A worrying turn also carries the fixed
        # text itself (fixed_text), which shows even when no conversation
        # could be kept.
        def turn_json(turn, screen_found, now, cohort)
          thread = THREAD_STATUSES.include?(turn.status) ? ::StudyHelper::ConversationAccess.owner_scope(current_user, current_school_context).find_by(id: turn.thread_id) : nil
          {
            turn: {
              client_request_id: turn.client_request_id, status: turn.learner_status(now),
              deadline_at: turn.deadline_at.iso8601(3), deadline_ms: [ ((turn.deadline_at - now) * 1000).ceil, 0 ].max
            },
            screen_found: screen_found,
            thread: thread_json(thread),
            fixed_text: turn.status == "worrying" ? ::StudyHelper::WorryingText.text : nil,
            limits: limits_json(cohort, turn_status: turn.learner_status(now))
          }
        end
      end
    end
  end
end
