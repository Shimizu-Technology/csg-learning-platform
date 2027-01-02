module Api
  module V1
    class RecordingSharesController < ApplicationController
      include FileSchoolBoundary
      self.school_access = :required
      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_staff!, except: :play
      before_action :require_student!, only: :play

      def show
        with_recording { render json: payload }
      end

      def update
        with_recording(write: true) do
          operation = params[:operation]
          expected = @share.token_digest ? %w[replace revoke] : %w[enable]
          if params[:revision] != revision || !expected.include?(operation)
            render json: { error: "Sharing changed. Reload this recording." }, status: :conflict
          elsif operation != "revoke" && (!eligible? || params[:confirmed] != true)
            render json: { error: "Check permission and publish a supported recording first." }, status: :unprocessable_entity
          else
            @share.change_link!(operation)
            render json: payload
          end
        end
      end

      def play
        with_recording do
          enrollment = learner_enrollments.with_read_access.find_by(cohort_id: @recording.cohort_id)
          return render_forbidden("Access denied") unless eligible? && enrollment&.recording_available_for_read?(@recording)

          if RecordingPlay.report(@recording, params[:play_id], student: current_user)
            head :no_content
          else
            render json: { error: "Invalid play" }, status: :bad_request
          end
        end
      end

      private

      def with_recording(write: false)
        response.headers["Cache-Control"] = "private, no-store"
        context = current_school_context
        return render(json: { error: "Not found" }, status: :not_found) unless context

        Recording.transaction do
          setting = SchoolSetting.where(school_id: context.school_id).lock(write ? "FOR SHARE" : false).first
          cohort = context.cohorts.lock(write ? "FOR SHARE" : false).find(params[:cohort_id])
          return render(json: { error: "Not found" }, status: :not_found) unless RecordingShare.enabled?(cohort, setting, context.school_slug)
          @policy_version = [ setting.updated_at, cohort.updated_at ].map { |time| time.iso8601(6) }
          require_active_school_membership!
          return render_forbidden("Access denied") unless action_name == "play" || current_user.can_teach_cohort?(cohort, context: context)

          @recording = context.scope(cohort.recordings).lock(write ? "FOR NO KEY UPDATE" : false).find(params[:recording_id])
          @share = RecordingShare.find_or_initialize_by(school_id: context.school_id, recording: @recording)
          yield
        end
      rescue ActiveRecord::RecordNotFound
        render json: { error: "Not found" }, status: :not_found
      end

      def eligible?
        @recording.published? && (@recording.uploaded? || RecordingShare.youtube_id(@recording).present?)
      end

      def revision
        Digest::SHA256.hexdigest([ @recording.id, @recording.updated_at.iso8601(6), @share.revision, *@policy_version ].join("/"))
      end

      def payload
        { revision: revision, token: @share.token, eligible: eligible?,
          stats: RecordingPlay.summary(@recording, current_school_context, params[:after].to_s.to_i) }
      end
    end
  end
end
