# Keep opaque media credentials out of Rails request logging.
class RecordingMediaIngress
  def initialize(app)
    @app = app
  end

  def call(env)
    if env["PATH_INFO"].to_s.squeeze("/").start_with?("/api/v1/public_recording")
      if env["PATH_INFO"] == "/api/v1/public_recording/media"
        env["recording.ticket"] = env["QUERY_STRING"].to_s[/\Atoken=([\w-]{1,1024})\z/, 1]
      end
      env["QUERY_STRING"] = ""
      %w[REQUEST_URI RAW_URI ORIGINAL_FULLPATH REQUEST_PATH].each do |key|
        env[key] = env[key].split("?", 2).first if env[key]
      end
      # Rails normally writes the visitor address on the request start line.
      return Rails.logger.silence(Logger::WARN) { @app.call(env) }
    end
    @app.call(env)
  end
end

Rails.application.config.middleware.insert_before 0, RecordingMediaIngress
