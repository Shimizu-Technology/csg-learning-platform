module Api
  module V1
    module StudyHelper
      # The platform owner opens the conversation behind a worrying-message
      # alert (design note G5) at any school, without a membership there: the
      # alert's in-app row, push and email link here by the flag's id. Read
      # only, and logged like any staff read (conversation_read, access path
      # alert_link or transcript_copy). The route takes a worrying flag's id,
      # never a thread's, and serves no one but the owner: anyone else gets a
      # 404 whatever the id, and ordinary staff keep reading through the
      # school-scoped conversations endpoints.
      class AlertConversationsController < ApplicationController
        self.school_access = :account

        before_action :authenticate_user!
        include AuthenticatedRateLimits
        include AiFoundationBoundary
        before_action { response.headers["Cache-Control"] = "private, no-store" }
        # Each read writes its audit event, and maintenance allows no writes.
        # The owner, the only caller, is exempt from maintenance, so this is a
        # defensive check that never fires today, and the route documents no
        # 503; it keeps a read from going unlogged if that ever changes.
        before_action { render_maintenance_mode if maintenance_read_only_request? }

        # GET /api/v1/study_helper/alert_conversations/:flag_id
        def show
          thread = alert_thread
          ::StudyHelper::ConversationAccess.log_read!(viewer: current_user, thread: thread, access_path: "alert_link")
          render json: { conversation: ::StudyHelper::ConversationView.staff_json(thread) }
        end

        # GET /api/v1/study_helper/alert_conversations/:flag_id/transcript
        def transcript
          thread = alert_thread
          ::StudyHelper::ConversationAccess.log_read!(viewer: current_user, thread: thread, access_path: "transcript_copy")
          render json: { transcript: ::StudyHelper::ConversationView.transcript(thread, time_zone: thread.school.time_zone) }
        end

        private

        def alert_thread
          thread = ::StudyHelper::ConversationAccess.owner_alert_thread(current_user, parse_positive_integer(params[:flag_id]))
          raise ActiveRecord::RecordNotFound unless thread

          ActiveRecord::Associations::Preloader.new(records: [ thread ], associations: [ :user, :cohort, :school, { content_block: :lesson } ]).call
          thread
        end
      end
    end
  end
end
