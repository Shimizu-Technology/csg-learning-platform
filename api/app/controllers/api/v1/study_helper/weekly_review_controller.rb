module Api
  module V1
    module StudyHelper
      # The platform owner's weekly review of hint helper conversations (spec
      # story 53, "Weekly review"): this week's sample and the review counts
      # per week, Sample 10, the Problem backlog, marking a sampled
      # conversation Fine or Problem with a short note, and opening it or
      # copying its transcript. The owner reviews every school without a
      # membership there. Anyone else gets a 404 whatever the id, like the
      # owner's alert route; an observer is stopped earlier by the observer
      # boundary (403).
      #
      # Opening a sampled conversation and copying its transcript each write
      # one conversation_read event (weekly_review, transcript_copy) before
      # anything is returned. Marking writes one review_marked event with the
      # conversation id and verdict, never the note. The owner is exempt from
      # maintenance; the logged reads keep the alert route's defensive check.
      class WeeklyReviewController < ApplicationController
        PER_PAGE = 25
        MAX_PAGE = 10_000
        # Tab, newline and carriage return are the only control characters a
        # note may hold.
        NOTE_CONTROL = /[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/

        self.school_access = :account

        before_action :authenticate_user!
        include AuthenticatedRateLimits
        include AiFoundationBoundary
        before_action { response.headers["Cache-Control"] = "private, no-store" }
        before_action :require_owner!
        before_action(only: %i[conversation transcript]) { render_maintenance_mode if maintenance_read_only_request? }

        # GET /api/v1/study_helper/review
        def show
          render json: { review: review_json }
        end

        # GET /api/v1/study_helper/review/usage
        def usage
          render json: { schools: ::StudyHelper::OwnerUsage.schools }
        end

        # POST /api/v1/study_helper/review/sample
        def sample
          added = ::StudyHelper::WeeklyReview.sample!(reviewer: current_user)
          render json: { added: added, review: review_json }
        end

        # GET /api/v1/study_helper/review/problems?page=
        def problems
          page = params.key?(:page) ? parse_positive_integer(params[:page]) : 1
          return render json: { error: "Unknown page", code: "invalid_page" }, status: :unprocessable_entity unless page && page <= MAX_PAGE

          now = Time.current
          scope = StudyHelperReviewMark.problems.live(now).where(thread_id: StudyHelperThread.live(now).select(:id))
          marks = scope.order(marked_at: :desc, id: :desc).offset((page - 1) * PER_PAGE).limit(PER_PAGE).includes(:thread).to_a
          render json: {
            marks: ::StudyHelper::WeeklyReview.rows(marks, now: now),
            page: page,
            per_page: PER_PAGE,
            total_count: scope.count
          }
        end

        # PUT /api/v1/study_helper/review/marks/:id { verdict, note }
        def mark
          verdict = params[:verdict]
          unless verdict.is_a?(String) && StudyHelperReviewMark::VERDICTS.include?(verdict)
            return render json: { error: "verdict must be fine or problem", code: "invalid_verdict" }, status: :unprocessable_entity
          end

          note = clean_note(params[:note])
          if note == :invalid
            return render json: {
              error: "note must be text of at most #{StudyHelperReviewMark::NOTE_LIMIT} characters",
              code: "invalid_note"
            }, status: :unprocessable_entity
          end

          saved = ::StudyHelper::WeeklyReview.mark!(review_mark, reviewer: current_user, verdict: verdict, note: note)
          render json: { mark: ::StudyHelper::WeeklyReview.rows([ saved ]).first }
        end

        # GET /api/v1/study_helper/review/marks/:id/conversation
        # The conversation and its mark, so the owner reads and marks in one place.
        def conversation
          mark = review_mark
          thread = review_thread(mark)
          ::StudyHelper::ConversationAccess.log_read!(viewer: current_user, thread: thread, access_path: "weekly_review")
          render json: {
            conversation: ::StudyHelper::ConversationView.staff_json(thread),
            mark: ::StudyHelper::WeeklyReview.rows([ mark ]).first,
            exercise_ref: ::StudyHelper::PilotEvalCase.exercise_ref(thread.content_block),
            course_key: ::StudyHelper::PilotEvalCase.course_key(thread.content_block)
          }
        end

        # GET /api/v1/study_helper/review/marks/:id/transcript
        def transcript
          thread = review_thread
          ::StudyHelper::ConversationAccess.log_read!(viewer: current_user, thread: thread, access_path: "transcript_copy")
          render json: { transcript: ::StudyHelper::ConversationView.transcript(thread, time_zone: thread.school.time_zone) }
        end

        # POST /api/v1/study_helper/review/marks/:id/eval_case { category, turns }
        # Builds a synthetic candidate evaluation case from a Problem mark
        # without storing anything or writing an audit row.
        def eval_case
          mark = review_mark
          review_thread(mark)
          result = ::StudyHelper::PilotEvalCase.build(
            mark: mark,
            category: params[:category],
            turns: params[:turns]
          )
          if result.ok?
            render json: { eval_case: result.eval_case, yaml: result.yaml }
          else
            body = { error: result.error, code: result.code }
            body[:refusals] = result.refusals if result.refusals.any?
            render json: body, status: :unprocessable_entity
          end
        end

        private

        def require_owner!
          render json: { error: "Not found" }, status: :not_found unless PlatformOwner.granted_to?(current_user)
        end

        def review_json
          now = Time.current
          marks = ::StudyHelper::WeeklyReview.current_marks(::StudyHelper::WeeklyReview.school_weeks(now), now: now)
            .order(:created_at, :id).includes(:thread).to_a
          {
            sample_size: ::StudyHelper::WeeklyReview::SAMPLE_SIZE,
            sample: ::StudyHelper::WeeklyReview.rows(marks, now: now),
            weeks: ::StudyHelper::WeeklyReview.week_counts(now: now)
          }
        end

        def review_mark
          mark = ::StudyHelper::ConversationAccess.owner_review_mark(current_user, parse_positive_integer(params[:id]))
          raise ActiveRecord::RecordNotFound unless mark

          mark
        end

        def review_thread(mark = review_mark)
          thread = mark.thread
          raise ActiveRecord::RecordNotFound unless thread

          ActiveRecord::Associations::Preloader.new(records: [ thread ], associations: [ :user, :cohort, :school, { content_block: :lesson } ]).call
          thread
        end

        # The note as stored: stripped, line endings as \n, nil when blank.
        # :invalid when it isn't a string, is too long or holds a control
        # character other than tab or a line break.
        def clean_note(value)
          return nil if value.nil?
          return :invalid unless value.is_a?(String)

          note = value.encode("UTF-8").unicode_normalize(:nfc).gsub(/\r\n?/, "\n").strip
          return :invalid if note.match?(NOTE_CONTROL) || note.length > StudyHelperReviewMark::NOTE_LIMIT

          note.presence
        rescue EncodingError, ArgumentError
          :invalid
        end
      end
    end
  end
end
