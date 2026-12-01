Rails.application.config.middleware.insert_before 0, Rack::Cors do
  allow do
    allowed = ENV.fetch("ALLOWED_ORIGINS", ENV.fetch("FRONTEND_URL", "http://localhost:5173"))
    origins allowed.split(",").map(&:strip)

    resource "*",
      headers: :any,
      methods: [ :get, :post, :put, :patch, :delete, :options, :head ],
      # Lets the web app read download filenames and maintenance headers cross-origin.
      expose: [ "Content-Disposition", "Retry-After", "X-Maintenance-Mode" ],
      credentials: true
  end
end
