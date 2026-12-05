# Handle the credential before Rails can capture any version of the URL.
class CalendarFeedIngress
  FEED_PATH = "/api/v1/calendar/feed.ics".freeze
  FEED_ROOT = FEED_PATH.delete_suffix(".ics").freeze
  MANAGEMENT_PATH = "/api/v1/calendar_subscription".freeze
  COHORT_MANAGEMENT_PATH = %r{\A/api/v1/cohorts/[^/]+/calendar_subscription}.freeze
  DIGEST_KEY = "calendar_feed.digest".freeze
  TOKEN_QUERY = /\Atoken=([A-Za-z0-9_-]{42}[AEIMQUYcgkosw048])\z/
  PRIVATE_HEADERS = {
    "cache-control" => "private, no-store",
    "referrer-policy" => "no-referrer",
    "x-content-type-options" => "nosniff"
  }.freeze

  def initialize(app, ip_spoofing_check, trusted_proxies)
    @app = app
    @feed = ActionDispatch::RemoteIp.new(method(:read_feed), ip_spoofing_check, trusted_proxies)
  end

  def call(env)
    path = env["PATH_INFO"].to_s.squeeze("/").delete_suffix("/")
    feed_path = path.start_with?(FEED_ROOT)
    return @app.call(env) unless feed_path || path.start_with?(MANAGEMENT_PATH) || COHORT_MANAGEMENT_PATH.match?(path)

    # There are no public validators for these responses, including HEAD.
    env.delete("HTTP_IF_NONE_MATCH")
    env.delete("HTTP_IF_MODIFIED_SINCE")
    scrub_feed_query(env) if feed_path && path != FEED_PATH
    status, headers, body = path == FEED_PATH ? @feed.call(env) : @app.call(env)
    [ status, headers.except("etag", "last-modified").merge(PRIVATE_HEADERS), body ]
  end

  private

  def scrub_feed_query(env)
    env["QUERY_STRING"] = ""
    %w[REQUEST_URI RAW_URI ORIGINAL_FULLPATH REQUEST_PATH].each do |name|
      env[name] = env[name].split("?", 2).first if env[name]
    end
  end

  def read_feed(env)
    query = env["QUERY_STRING"]
    scrub_feed_query(env)

    ip = trusted_ip(env)
    return throttle(env, :calendar_feed_ip) unless ip
    return throttle(env, :calendar_feed_ip) if ApiRateLimits.rate_limit_exceeded?(:calendar_feed_ip, key: ip)

    if (token = query&.[](TOKEN_QUERY, 1))
      digest = Digest::SHA256.hexdigest(token)
      return throttle(env, :calendar_feed_digest) if ApiRateLimits.rate_limit_exceeded?(:calendar_feed_digest, key: digest)

      env[DIGEST_KEY] = digest
    end

    @app.call(env)
  end

  def trusted_ip(env)
    peer = env["REMOTE_ADDR"]
    return if peer.blank?
    return peer unless @feed.proxies.any? { |proxy| proxy === peer }

    ActionDispatch::Request.new(env).remote_ip
  rescue ActionDispatch::RemoteIp::IpSpoofAttackError, IPAddr::InvalidAddressError
    nil
  end

  def throttle(env, bucket)
    window = ApiRateLimits::PUBLIC.fetch(bucket).fetch(:within).to_i
    body = JSON.generate(error: "Too many requests", retry_after: window)
    headers = { "content-type" => "application/json; charset=utf-8", "retry-after" => window.to_s,
      "content-length" => body.bytesize.to_s }
    [ 429, headers, env["REQUEST_METHOD"] == "HEAD" ? [] : [ body ] ]
  end
end
