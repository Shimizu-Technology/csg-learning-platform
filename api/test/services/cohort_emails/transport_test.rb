require "test_helper"
require "minitest/mock"
require "socket"

module CohortEmails
  class TransportTest < ActiveSupport::TestCase
    self.use_transactional_tests = false

    Attempt = Struct.new(:id, :school_id, :occurrence_id, :state, :replay_body, :dispatch_timing, :resolved_cutoff_at,
      :attempt_lease_expires_at, :replay_deadline_at, keyword_init: true)

    setup do
      @now = Time.utc(2027, 3, 15, 3, 30)
      @attempt = Attempt.new(id: 9, school_id: 3, occurrence_id: 6, state: "authorized", replay_body: %({"text":"Håfa"}\n),
        dispatch_timing: { "send_zone" => "Asia/Kolkata", "local_target_date" => "2027-03-15",
          "first_eligible_utc_at" => @now.iso8601,
          "window_rule" => { "start_minute" => 540, "end_minute" => 541, "weekdays" => %w[monday] } },
        resolved_cutoff_at: @now + 1.hour, attempt_lease_expires_at: @now + 2.minutes, replay_deadline_at: @now + 23.hours)
    end

    test "refuses to perform inside an open database transaction" do
      transport = Transport.new(url: "http://127.0.0.1:1/emails", api_key: "stub", clock: -> { @now })
      ApplicationRecord.transaction do
        assert_raises(TransactionOpenError) { transport.post!(@attempt, quiet_window: nil) }
      end
    end

    test "live guard rejects elapsed cutoff, lease, replay deadline, quiet window and sub-millisecond time" do
      transport = Transport.new(url: "http://127.0.0.1:1/emails", api_key: "stub", clock: -> { @now })
      %i[resolved_cutoff_at attempt_lease_expires_at replay_deadline_at].each do |bound|
        original = @attempt[bound]
        @attempt[bound] = @now + 0.0005
        assert_raises(Transport::NotStarted) { transport.post!(@attempt, quiet_window: nil) }
        @attempt[bound] = @now
        assert_raises(Transport::NotStarted) { transport.post!(@attempt, quiet_window: nil) }
        @attempt[bound] = original
      end

      quiet = CohortQuietWindow.new({ "days" => [ 1 ], "start_time" => "03:30", "end_time" => "04:00", "ends_next_day" => false }, "UTC")
      assert_raises(Transport::NotStarted) { transport.post!(@attempt, quiet_window: quiet) }
      @now += 60.seconds
      assert_raises(Transport::NotStarted) { transport.post!(@attempt, quiet_window: nil) }
    end

    test "floors the budget at the first local or quiet window boundary" do
      settings = { "days" => [ 1 ], "start_time" => "03:31", "end_time" => "04:00", "ends_next_day" => false }
      quiet = CohortQuietWindow.new(settings, "UTC")
      transport = Transport.new(url: "http://127.0.0.1:1/emails", api_key: "stub", clock: -> { @now })
      @now += Rational(59_998_100, 1_000_000)
      capture_timeout(transport, quiet_window: nil, expected: 1)

      @attempt.dispatch_timing.fetch("window_rule")["end_minute"] = 600
      capture_timeout(transport, quiet_window: quiet, expected: 1)
      capture_timeout(transport, quiet_window: nil, expected: 10_000)
    end

    test "pass time rejects a submillisecond start and caps the real loopback transfer" do
      unopened = Transport.new(url: "http://127.0.0.1:1/emails", api_key: "stub", clock: -> { flunk "wall clock should not be scanned" })
      assert_raises(Transport::NotStarted) { unopened.post!(@attempt, quiet_window: nil, remaining: -> { 0.0005 }) }

      with_stub do |url, socket|
        if socket
          read_request(socket)
          sleep(0.8)
        else
          transport = Transport.new(url:, api_key: "stub", clock: -> { @now })
          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          assert_raises(Transport::DeadlineExceeded) { transport.post!(@attempt, quiet_window: nil, remaining: -> { 0.1 }) }
          assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 0.75
        end
      end
    end

    test "slow TLS, trickled headers and trickled body hit a single total deadline" do
      [ :tls, :headers, :body ].each do |phase|
        with_stub do |url, socket|
          if socket
            case phase
            when :headers
              read_request(socket)
              socket.write("HTTP/1.1 200 OK\r\n")
              30.times do
                socket.write("X-Stub: tick\r\n")
                sleep(0.04)
              end
            when :body
              read_request(socket)
              socket.write("HTTP/1.1 200 OK\r\nContent-Length: 30\r\n\r\n")
              30.times do
                socket.write("x")
                sleep(0.04)
              end
            when :tls
              socket.readpartial(16_384)
              sleep(0.8)
            end
          else
            @attempt.attempt_lease_expires_at = @now + 0.25
            url = url.sub("http:", "https:") if phase == :tls
            transport = Transport.new(url:, api_key: "stub", clock: -> { @now })
            started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
            assert_raises(Transport::DeadlineExceeded, phase.to_s) { transport.post!(@attempt, quiet_window: nil) }
            assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 0.75, phase.to_s
          end
        end
      end
    end

    test "a blocked upload transmits body bytes without waiting for 100 Continue and times out before completing" do
      @attempt.replay_body = "x" * 8.megabytes
      @attempt.attempt_lease_expires_at = @now + 0.25
      client_finished = Queue.new
      observed = Queue.new

      with_stub(receive_buffer: 4096) do |url, socket|
        if socket
          headers = read_headers(socket)
          first_byte = socket.read(1)
          # Keep the small receive buffer undrained until the client hits its deadline.
          client_finished.pop
          observed << [ headers, first_byte, socket.read.bytesize + first_byte.to_s.bytesize ]
        else
          transport = Transport.new(url:, api_key: "stub", clock: -> { @now })
          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          assert_raises(Transport::DeadlineExceeded) { transport.post!(@attempt, quiet_window: nil) }
          assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 0.75
          client_finished << true

          headers, first_byte, received = Timeout.timeout(2) { observed.pop }
          assert_match(/^Content-Length: #{@attempt.replay_body.bytesize}\r$/i, headers)
          refute_match(/^Expect:/i, headers)
          assert_equal "x", first_byte
          assert_operator received, :<, @attempt.replay_body.bytesize
        end
      end
    end

    test "posts exact bytes and the stable key and does not follow redirects" do
      requests = Queue.new
      with_stub do |url, socket|
        if socket
          requests << read_request(socket)
          socket.write("HTTP/1.1 307 Temporary Redirect\r\nLocation: #{url}/unexpected\r\nContent-Length: 0\r\n\r\n")
        else
          transport = Transport.new(url:, api_key: "stub", clock: -> { @now })
          response = transport.post!(@attempt, quiet_window: nil)
          assert_equal 307, response.status
          assert_equal "", response.body
        end
      end

      headers, body = requests.pop(true)
      assert_match(/\APOST \/emails HTTP\//, headers)
      assert_match(/^Idempotency-Key: cohort-email\/s3\/o6\/d9\r$/i, headers)
      assert_equal @attempt.replay_body.b, body.b
    end

    test "an oversized response aborts and leaves acceptance uncertain" do
      with_stub do |url, socket|
        if socket
          read_request(socket)
          bytes = Transport::MAX_RESPONSE_BYTES + 1
          socket.write("HTTP/1.1 200 OK\r\nContent-Length: #{bytes}\r\n\r\n" + ("x" * bytes))
        else
          transport = Transport.new(url:, api_key: "stub", clock: -> { @now })
          assert_raises(Transport::Uncertain) { transport.post!(@attempt, quiet_window: nil) }
        end
      end
    end

    private

    def capture_timeout(transport, quiet_window:, expected:)
      easy = Ethon::Easy.new
      easy.stub(:perform, :ok) do
        easy.stub(:timeout_ms=, ->(value) { assert_equal expected, value }) do
          Ethon::Easy.stub(:new, easy) { transport.post!(@attempt, quiet_window:) }
        end
      end
    end

    def with_stub(receive_buffer: nil)
      server = TCPServer.new("127.0.0.1", 0)
      server.setsockopt(Socket::SOL_SOCKET, Socket::SO_RCVBUF, receive_buffer) if receive_buffer
      url = "http://127.0.0.1:#{server.addr[1]}/emails"
      thread = Thread.new do
        socket = server.accept
        yield url, socket
      rescue Errno::EPIPE, Errno::ECONNRESET
        # The client aborts the connection when it reaches its deadline.
      ensure
        socket&.close
      end
      yield url, nil
    ensure
      server&.close
      thread&.kill
      thread&.value
    end

    def read_request(socket)
      headers = read_headers(socket)
      body = socket.read(headers[/^Content-Length: (\d+)/i, 1].to_i)
      [ headers, body ]
    end

    def read_headers(socket)
      headers = +"".b
      headers << socket.gets until headers.end_with?("\r\n\r\n")
      headers
    end
  end
end
