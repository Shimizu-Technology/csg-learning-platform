module Api
  module V1
    class PublicRecordingsController < ApplicationController
      # No account context. A live grant is required, even for a media range.
      before_action :limit_address!
      before_action :load_share!
      rescue_from ActiveSupport::MessageEncryptor::InvalidMessage, StorageGrant::Denied, with: :unavailable

      def resolve
        session = RecordingShare.cipher.encrypt_and_sign([ @share.revision, Time.current.to_f ],
          purpose: "play", expires_in: 1.hour)
        if @recording.uploaded?
          authorize_upload!
          ticket = RecordingShare.cipher.encrypt_and_sign([ @share.id, @share.revision ], purpose: "media", expires_in: 5.minutes)
          render json: { session_token: session, media: "/api/v1/public_recording/media?token=#{ticket}" }
        else
          render json: { session_token: session, youtube: @youtube }
        end
      end

      def play
        return head :no_content if request.user_agent.to_s.match?(/bot|crawler|spider|preview|slurp/i) ||
          %w[Purpose Sec-Purpose].any? { |key| request.headers[key].to_s.include?("prefetch") }

        ticket = request.request_parameters["session_token"]
        return unavailable unless ticket.is_a?(String) && ticket.bytesize.between?(1, 1024)

        revision, issued = RecordingShare.cipher.decrypt_and_verify(ticket, purpose: "play")
        return unavailable unless revision == @share.revision
        return render(json: { error: "Too early" }, status: :unprocessable_entity) if Time.current.to_f - issued < [ @recording.duration_seconds || 5, 5 ].min

        return render(json: { error: "Invalid play" }, status: :bad_request) unless RecordingPlay.report(@recording, params[:play_id])

        head :no_content
      end

      def media
        authorize_upload!
        size = @recording.file_size
        ranges = Rack::Utils.get_byte_ranges(request.headers["Range"], size)
        if request.headers["Range"] && ranges&.one? != true
          response.headers["Content-Range"] = "bytes */#{size}"
          return head :range_not_satisfiable
        end

        range = ranges&.first || (0...size)
        first = range.first
        last = range.exclude_end? ? range.end - 1 : range.end
        response.headers["Accept-Ranges"] = "bytes"
        response.headers["Content-Length"] = (last - first + 1).to_s
        response.headers["Content-Range"] = "bytes #{first}-#{last}/#{size}" if ranges
        response.headers["X-Content-Type-Options"] = "nosniff"
        response.content_type = @recording.content_type
        self.status = ranges ? 206 : 200
        key = @recording.s3_key
        self.response_body = request.head? ? [] : Enumerator.new do |output|
          S3Service.stream_range(key, first, last) { |chunk| output << chunk }
        end
      end

      private

      def authorize_upload!
        raise StorageGrant::Denied unless @recording.uploaded? && VIDEO_MIME_PATTERN.match?(@recording.content_type.to_s)

        StorageGrant.authorize_read!(context: @context, record: @recording, s3_key: @recording.s3_key,
          purpose: "recording_stream", require_actor: false)
      end

      def unavailable
        render json: { error: "Recording unavailable" }, status: :not_found
      end

      def limit_address!
        response.headers["Cache-Control"] = "private, no-store"
        response.headers["Referrer-Policy"] = "no-referrer"
        key = Rails.application.key_generator.generate_key("recording-limit-#{Date.current}", 32)
        peer = request.get_header("REMOTE_ADDR")
        return render_rate_limit(1.minute) if peer.blank?

        proxies = Rails.application.config.action_dispatch.trusted_proxies || ActionDispatch::RemoteIp::TRUSTED_PROXIES
        address = proxies.any? { |proxy| proxy === peer } ? request.remote_ip : peer
        @address = OpenSSL::HMAC.hexdigest("SHA256", key, address.to_s)
        throttle(@address, { "resolve" => 60, "play" => 30, "media" => 600 }.fetch(action_name))
      end

      def throttle(key, limit)
        count = ApiRateLimits::STORE.increment("recording:#{action_name}:#{key}", 1, expires_in: 1.minute)
        render_rate_limit(1.minute) if count.to_i > limit
      end

      def requested_share
        if action_name == "media"
          id, revision = RecordingShare.cipher.decrypt_and_verify(request.env["recording.ticket"].to_s, purpose: "media")
          RecordingShare.find_by(id: id, revision: revision) if id && revision
        else
          token = request.request_parameters["token"]
          RecordingShare.find_by(token_digest: Digest::SHA256.hexdigest(token)) if token.is_a?(String) && token.match?(/\A[\w-]{43}\z/)
        end
      end

      def load_share!
        @share = requested_share
        return unavailable unless @share&.token_digest

        media = action_name == "media"
        throttle(media ? "#{@share.id}:#{@address}" : @share.id, media ? 240 : 300)
        return if performed?

        @recording = @share.recording
        return unavailable unless @recording

        cohort = @recording.cohort
        school_id = @share.school_id
        return unavailable unless cohort && @recording.published? && @recording.school_id == school_id && cohort.school_id == school_id &&
          RecordingShare.enabled?(cohort, SchoolSetting.find_by(school_id: school_id))
        @context = SchoolContext.new(user_id: nil, school_id: school_id, school_slug: School.find(school_id).slug,
          membership_id: nil, state: nil, role: nil)
        return unavailable unless @context.cohorts.exists?(id: cohort.id)

        @youtube = RecordingShare.youtube_id(@recording)
        unavailable unless @recording.uploaded? || @youtube
      end
    end
  end
end
