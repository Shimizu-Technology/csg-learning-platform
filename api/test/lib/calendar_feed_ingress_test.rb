require "test_helper"

class CalendarFeedIngressTest < ActiveSupport::TestCase
  test "calendar path variants strip conditional headers and feed credentials before reaching the app" do
    received = nil
    app = lambda do |env|
      received = env
      [ 404, { "etag" => '"old"', "last-modified" => Time.current.httpdate }, [] ]
    end
    ingress = CalendarFeedIngress.new(app, true, [ IPAddr.new("127.0.0.1") ])
    feed = CalendarFeedIngress::FEED_PATH
    management = CalendarFeedIngress::MANAGEMENT_PATH
    feed_paths = [ "#{feed}.json", "#{feed}/extra", feed.sub(".ics", ".json"), feed.sub(".ics", "%2Eics") ]
    paths = feed_paths + [ "#{management}.json", "#{management}/rotate.json", "#{management}%2Ejson" ]

    paths.each do |path|
      env = rack_env(path)
      _status, headers, = ingress.call(env)

      assert_equal CalendarFeedIngress::PRIVATE_HEADERS, headers
      refute received.key?("HTTP_IF_NONE_MATCH")
      refute received.key?("HTTP_IF_MODIFIED_SINCE")
      refute received.key?(CalendarFeedIngress::DIGEST_KEY)
      if feed_paths.include?(path)
        assert_equal "", received["QUERY_STRING"]
        %w[REQUEST_URI RAW_URI ORIGINAL_FULLPATH REQUEST_PATH].each { |key| assert_equal path, received[key] }
      end
    end
  end

  test "missing, blank and invalid peers are throttled before feed lookup" do
    app = ->(_env) { flunk "Invalid peers must not reach the application" }
    ingress = CalendarFeedIngress.new(app, true, [ IPAddr.new("127.0.0.1") ])

    [ nil, "", " ", "invalid" ].each do |peer|
      env = rack_env(CalendarFeedIngress::FEED_PATH)
      env["REMOTE_ADDR"] = peer
      env["HTTP_X_FORWARDED_FOR"] = "198.51.100.1"
      status, headers, = ingress.call(env)

      assert_equal 429, status
      assert_equal CalendarFeedIngress::PRIVATE_HEADERS, headers.slice(*CalendarFeedIngress::PRIVATE_HEADERS.keys)
      refute env.key?(CalendarFeedIngress::DIGEST_KEY)
    end
  end

  private

  def rack_env(path)
    query = "token=#{SecureRandom.urlsafe_base64(32)}"
    env = Rack::MockRequest.env_for("#{path}?#{query}")
    %w[REQUEST_URI RAW_URI ORIGINAL_FULLPATH REQUEST_PATH].each { |key| env[key] = "#{path}?#{query}" }
    env.merge("HTTP_IF_NONE_MATCH" => "*", "HTTP_IF_MODIFIED_SINCE" => 1.day.from_now.httpdate)
  end
end
