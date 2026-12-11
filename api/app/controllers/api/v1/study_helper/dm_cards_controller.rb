module Api
  module V1
    module StudyHelper
      # Staff open a conversation attached as a direct message's source card
      # by Ask Leon (design note G6, G7), and copy its transcript. The message
      # must be in a direct conversation the viewer can see and the
      # conversation one they may read (ConversationAccess.dm_card_thread);
      # anything else, an expired or purged conversation included, is a 404,
      # so ids can't be probed. Each read writes its conversation_read event
      # first (access path dm_card, or transcript_copy), so in maintenance,
      # which allows no writes, reads are refused (503).
      class DmCardsController < ApplicationController
        self.school_access = :required

        before_action :authenticate_user!
        include AuthenticatedRateLimits
        include AiFoundationBoundary
        before_action :require_active_school_context!
        before_action :require_conversation_staff!
        before_action { render_maintenance_mode if maintenance_read_only_request? }

        # GET /api/v1/study_helper/dm_cards/:id
        def show
          thread = card_thread
          ::StudyHelper::ConversationAccess.log_read!(viewer: current_user, thread: thread, access_path: "dm_card")
          render json: { conversation: ::StudyHelper::ConversationView.staff_json(thread) }
        end

        # GET /api/v1/study_helper/dm_cards/:id/transcript
        def transcript
          thread = card_thread
          ::StudyHelper::ConversationAccess.log_read!(viewer: current_user, thread: thread, access_path: "transcript_copy")
          render json: { transcript: ::StudyHelper::ConversationView.transcript(thread, time_zone: current_school.time_zone) }
        end

        private

        def require_conversation_staff!
          context = current_school_context
          render_forbidden("Staff access required") unless context.staff? && context.for_user?(current_user)
        end

        def card_thread
          thread = ::StudyHelper::ConversationAccess.dm_card_thread(current_user, current_school_context, parse_positive_integer(params[:id]))
          raise ActiveRecord::RecordNotFound unless thread

          ActiveRecord::Associations::Preloader.new(records: [ thread ], associations: [ :user, :cohort, { content_block: :lesson } ]).call
          thread
        end
      end
    end
  end
end
