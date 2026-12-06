Rails.application.config.middleware.insert_before 0, Rack::Cors do
  allow do
    allowed = ENV.fetch("ALLOWED_ORIGINS", ENV.fetch("FRONTEND_URL", "http://localhost:5173"))
    origins allowed.split(",").map(&:strip)

    resource "*",
      headers: :any,
      methods: [ :get, :post, :put, :patch, :delete, :options, :head ],
      # Lets the web app read download filenames, maintenance headers, and AI grading metadata cross-origin.
      expose: [
        "Content-Disposition",
        "Retry-After",
        "X-Maintenance-Mode",
        "X-AI-Grading-Reason",
        "X-AI-Grading-Reset-At",
        "X-AI-Grading-Throttle-Scope",
        "X-AI-Grading-Attribution",
        "X-AI-Grading-Attribution-Reason"
      ],
      credentials: true
  end
end
