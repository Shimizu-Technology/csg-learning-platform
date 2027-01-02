module Api
  module V1
    class PublicRecordingsController < ApplicationController
      before_action :limit_address!
      before_action :load_share!
      rescue_from StorageGrant::Denied, with: :unavailable

      def resolve
        return render json: { youtube: @youtube } if @youtube
        return unavailable unless S3Service.configured? && VIDEO_MIME_PATTERN.match?(@recording.content_type.to_s)

        url = StorageGrant.presign_read!(context: @context, record: @recording, s3_key: @recording.s3_key,
          purpose: "recording_stream", require_actor: false, expires_in: 5.minutes.to_i,
          response_content_type: @recording.content_type)
        render json: { media: url }
      end

      def play
        return head :no_content if request.user_agent.to_s.match?(/bot|crawler|spider|preview|slurp/i) ||
          %w[Purpose Sec-Purpose].any? { |key| request.headers[key].to_s.include?("prefetch") }
        return render(json: { error: "Invalid play" }, status: :bad_request) unless RecordingPlay.report(@recording, params[:play_id])

        head :no_content
      end

      private

      def unavailable
        render json: { error: "Recording unavailable" }, status: :not_found
      end

      def limit_address!
        response.headers["Cache-Control"] = "private, no-store"
        response.headers["Referrer-Policy"] = "no-referrer"
        response.headers["X-Robots-Tag"] = "noindex"
        key = Rails.application.key_generator.generate_key("recording-limit-#{Date.current}", 32)
        address = OpenSSL::HMAC.hexdigest("SHA256", key, request.remote_ip.to_s)
        throttle(address, action_name == "play" ? 30 : 60)
      end

      def throttle(key, limit)
        count = ApiRateLimits::STORE.increment("recording:#{action_name}:#{key}", 1, expires_in: 1.minute)
        render_rate_limit(1.minute) if count.to_i > limit
      end

      def load_share!
        token = request.request_parameters["token"]
        return unavailable unless token.is_a?(String) && token.match?(/\A[\w-]{43}\z/)

        share = RecordingShare.find_by(token_digest: Digest::SHA256.hexdigest(token))
        return unavailable unless share

        throttle(share.id, 300)
        return if performed?

        @recording = share.recording
        return unavailable unless @recording&.published? && @recording.school_id == share.school_id

        cohort = @recording.cohort
        slug = @recording.school&.slug
        return unavailable unless cohort && cohort.school_id == share.school_id &&
          RecordingShare.enabled?(cohort, SchoolSetting.find_by(school_id: share.school_id), slug)

        @context = SchoolContext.new(user_id: nil, school_id: share.school_id, school_slug: slug,
          membership_id: nil, state: nil, role: nil)
        return unavailable unless @context.cohorts.exists?(id: cohort.id)

        @youtube = RecordingShare.youtube_id(@recording)
        unavailable unless @recording.uploaded? || @youtube
      end
    end
  end
end
