module Api
  module V1
    class TranscriptionsController < ApplicationController
      self.school_access = :account

      SURFACES = %w[message thread help_request grading_feedback].freeze

      before_action :authenticate_user!
      include AuthenticatedRateLimits

      def create
        if SchoolContext.enabled?
          context = SchoolContext.resolve(user: current_user, selector: school_selector)
          setting = SchoolSetting.for_context(context)
          enabled = FeatureSwitches.for_setting(setting, context: context)["voice_dictation"]
          unless enabled
            render json: { error: "Voice dictation is off for this school.", code: "voice_dictation_disabled" }, status: :forbidden
            return
          end
        end
        unless ENV["VOICE_TRANSCRIPTION_ENABLED"] == "true"
          render json: { error: "Voice transcription is not enabled yet.", code: "voice_disabled" }, status: :service_unavailable
          return
        end
        unless SURFACES.include?(params[:surface])
          render json: { error: "surface must be one of: #{SURFACES.join(', ')}" }, status: :unprocessable_entity
          return
        end
        unless params[:cleanup] == "conservative"
          render json: { error: "cleanup must be conservative" }, status: :unprocessable_entity
          return
        end
        unless params[:audio].is_a?(ActionDispatch::Http::UploadedFile)
          render json: { error: "Choose a voice recording." }, status: :unprocessable_entity
          return
        end
        unless VoiceTranscriptionRateLimiter.allow?(current_user.id)
          response.set_header("Retry-After", VoiceTranscriptionRateLimiter::WINDOW.to_i.to_s)
          render json: { error: "Too many voice requests. Wait a few minutes and try again." }, status: :too_many_requests
          return
        end

        inspection = VoiceAudioInspection.call(params[:audio], duration_seconds: params[:duration_seconds])
        service = if context
          VoiceTranscriptionService.new(provider: OpenaiVoiceProvider.new(school: School.find_by(id: context.school_id)))
        else
          VoiceTranscriptionService.new
        end
        result = service.call(
          upload: params[:audio],
          duration_seconds: inspection.fetch(:duration_seconds),
          content_type: inspection.fetch(:content_type),
          extension: inspection.fetch(:extension)
        )
        render json: result
      rescue VoiceAudioInspection::InvalidAudio => error
        render json: { error: error.message }, status: :unprocessable_entity
      rescue VoiceTranscriptionService::NotConfigured
        render json: { error: "Voice transcription is not configured.", code: "voice_not_configured" }, status: :service_unavailable
      rescue OpenaiVoiceProvider::ProviderError => error
        render json: { error: error.message, code: "voice_provider_error" }, status: :bad_gateway
      end
    end
  end
end
