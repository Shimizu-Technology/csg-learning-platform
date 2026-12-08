module Api
  module V1
    module StudyHelper
      # Staff read hint helper conversations (spec "Staff visibility", design
      # note G6): the per-cohort list with flag filters, one conversation with
      # every turn, and Copy transcript. School admins read every cohort at
      # the school, instructors the cohorts they're assigned to; learners,
      # observers and other schools' staff never do. A conversation outside
      # the viewer's reach is a 404 whether or not it exists, so ids can't be
      # probed. Opening a conversation and copying its transcript each write
      # one conversation_read audit event before anything is returned, so in
      # maintenance, which allows no writes, they are refused (503).
      class ConversationsController < ApplicationController
        PER_PAGE = 25
        MAX_PAGE = 10_000
        FILTERS = [ "flagged", *::StudyHelper::ConversationView::FLAG_KINDS ].freeze

        self.school_access = :required

        before_action :authenticate_user!
        include AuthenticatedRateLimits
        include AiFoundationBoundary
        before_action :require_active_school_context!
        before_action :require_conversation_staff!
        before_action :refuse_logged_read_in_maintenance!, only: [ :show, :transcript ]

        # GET /api/v1/study_helper/conversations?cohort_id=&flag=&page=
        def index
          cohort_id = parse_positive_integer(params[:cohort_id])
          cohort = cohort_id && current_school_context.cohorts.find_by(id: cohort_id)
          raise ActiveRecord::RecordNotFound unless cohort && current_user.can_teach_cohort?(cohort, context: current_school_context)

          filter = scalar_param(:flag)
          if filter && !FILTERS.include?(filter)
            return render json: { error: "Unknown filter", code: "invalid_filter" }, status: :unprocessable_entity
          end
          page = params.key?(:page) ? parse_positive_integer(params[:page]) : 1
          return render json: { error: "Unknown page", code: "invalid_page" }, status: :unprocessable_entity unless page && page <= MAX_PAGE

          readable = ::StudyHelper::ConversationAccess.staff_scope(current_user, current_school_context).where(cohort_id: cohort.id)
          scope = filtered(readable, filter)
          threads = scope.includes(:user, content_block: :lesson).order(last_message_at: :desc, id: :desc)
            .offset((page - 1) * PER_PAGE).limit(PER_PAGE).to_a

          render json: {
            conversations: ::StudyHelper::ConversationView.list_rows(threads),
            page: page,
            per_page: PER_PAGE,
            total_count: scope.count,
            filter_counts: filter_counts(readable)
          }
        end

        # GET /api/v1/study_helper/conversations/:id
        def show
          thread = readable_thread
          ::StudyHelper::ConversationAccess.log_read!(viewer: current_user, thread: thread, access_path: "thread")
          render json: { conversation: ::StudyHelper::ConversationView.staff_json(thread) }
        end

        # GET /api/v1/study_helper/conversations/:id/transcript
        def transcript
          thread = readable_thread
          ::StudyHelper::ConversationAccess.log_read!(viewer: current_user, thread: thread, access_path: "transcript_copy")
          render json: { transcript: ::StudyHelper::ConversationView.transcript(thread, time_zone: current_school.time_zone) }
        end

        private

        # Opening a conversation or copying its transcript writes its audit
        # event, and maintenance allows no writes, so these reads wait for it
        # to end rather than run unlogged.
        def refuse_logged_read_in_maintenance!
          render_maintenance_mode if maintenance_read_only_request?
        end

        def require_conversation_staff!
          context = current_school_context
          render_forbidden("Staff access required") unless context.staff? && context.for_user?(current_user)
        end

        def readable_thread
          id = parse_positive_integer(params[:id])
          thread = id && ::StudyHelper::ConversationAccess.staff_scope(current_user, current_school_context).find_by(id: id)
          raise ActiveRecord::RecordNotFound unless thread

          ActiveRecord::Associations::Preloader.new(records: [ thread ], associations: [ :user, :cohort, { content_block: :lesson } ]).call
          thread
        end

        def filtered(scope, filter)
          return scope unless filter

          flags = StudyHelperFlag.live.where(school_id: current_school_context.school_id)
          flags = flags.where(kind: filter) unless filter == "flagged"
          scope.where(id: flags.select(:thread_id))
        end

        # How many of the cohort's conversations each filter shows: two
        # queries, whatever the cohort's size.
        def filter_counts(readable)
          by_kind = StudyHelperFlag.live.where(school_id: current_school_context.school_id, thread_id: readable.select(:id))
            .group(:kind).distinct.count(:thread_id)
          flagged = readable.where(id: StudyHelperFlag.live.where(school_id: current_school_context.school_id).select(:thread_id)).count
          { flagged: flagged, **::StudyHelper::ConversationView::FLAG_KINDS.to_h { |kind| [ kind.to_sym, by_kind.fetch(kind, 0) ] } }
        end
      end
    end
  end
end
