require "ethon"

module CohortEmails
  class Transport
    MAX_SECONDS = 10
    MAX_RESPONSE_BYTES = 64 * 1024
    Response = Data.define(:status, :body, :headers)

    class NotStarted < StandardError; end
    class DefinitelyUnsent < StandardError; end
    class Uncertain < StandardError; end
    class DeadlineExceeded < Uncertain; end

    def self.require_committed_transaction!
      return unless ApplicationRecord.connection_pool.active_connection?&.transaction_open?

      raise TransactionOpenError, "Cohort email transport requires a committed attempt"
    end

    def initialize(url:, api_key:, clock: -> { Time.current }, live_clock: clock)
      endpoint = URI.parse(url)
      loopback_stub = Rails.env.test? && endpoint.is_a?(URI::HTTP) && endpoint.host == "127.0.0.1"
      raise ArgumentError, "Cohort email transport requires HTTPS" unless endpoint.is_a?(URI::HTTPS) || loopback_stub
      if (Ethon::Curl.version_info[:features] & Ethon::Curl::VERSION_ASYNCHDNS).zero?
        raise ArgumentError, "Cohort email transport requires asynchronous DNS in libcurl"
      end

      @url, @api_key, @clock, @live_clock = url, api_key, clock, live_clock
    end

    def post!(delivery, quiet_window:, remaining: nil)
      self.class.require_committed_transaction!
      raise NotStarted unless delivery.state == "authorized" && delivery.replay_body.present?
      raise NotStarted if remaining && (remaining.call * 1000).floor < 1

      easy = Ethon::Easy.new(url: @url, post: true, postfields: delivery.replay_body, nosignal: true,
        ssl_verifypeer: true, ssl_verifyhost: 2, http_version: :httpv1_1, followlocation: false, fresh_connect: true, forbid_reuse: true)
      easy.headers = {
        "Authorization" => "Bearer #{@api_key}",
        "Content-Type" => "application/json",
        # Suppress curl's automatic 100-continue handshake for large HTTP/1.1 uploads.
        "Expect" => "",
        "Idempotency-Key" => "cohort-email/s#{delivery.school_id}/o#{delivery.occurrence_id}/d#{delivery.id}"
      }
      response_body = +"".b
      easy.on_body do |chunk|
        if response_body.bytesize + chunk.bytesize > MAX_RESPONSE_BYTES
          :abort
        else
          response_body << chunk
        end
      end

      timeout = timeout_ms(delivery, quiet_window)
      timeout = [ timeout, (remaining.call * 1000).floor ].min if remaining
      raise NotStarted if timeout < 1

      easy.timeout_ms = timeout
      result = easy.perform
      raise DeadlineExceeded if result == :operation_timedout
      raise DefinitelyUnsent if %i[couldnt_resolve_host couldnt_connect].include?(result)
      raise Uncertain unless result == :ok

      Response.new(status: easy.response_code, body: response_body, headers: easy.response_headers)
    ensure
      easy&.cleanup
    end

    private

    def timeout_ms(delivery, quiet_window)
      live_start = @live_clock.call
      schedule_start = @clock.call
      live_bounds = [ delivery.attempt_lease_expires_at, delivery.replay_deadline_at ]
      cutoff = delivery.resolved_cutoff_at
      raise NotStarted if live_bounds.any?(&:nil?) || cutoff.nil?

      window_open = ->(instant) { WindowCalculator.eligible_at?(delivery, instant:, quiet_window:) }
      raise NotStarted unless window_open.call(schedule_start)

      live_ceiling = [ live_start + MAX_SECONDS, *live_bounds ].min
      max_duration = [ live_ceiling.to_r - live_start.to_r, cutoff.to_r - schedule_start.to_r ].min
      raise NotStarted if max_duration <= 0

      schedule_deadline = schedule_start + max_duration
      # Send and quiet window boundaries (including IANA offset changes) have
      # whole-second precision. Find the first closure within the HTTP budget.
      (schedule_start.to_i + 1...schedule_deadline.to_r.ceil).each do |second|
        boundary = Time.at(second).utc
        next if window_open.call(boundary)

        schedule_deadline = boundary
        break
      end
      live_now = @live_clock.call
      schedule_now = @clock.call
      raise NotStarted if live_now < live_start || schedule_now < schedule_start

      remaining_live = live_ceiling.to_r - live_now.to_r
      remaining_schedule = schedule_deadline.to_r - schedule_now.to_r
      ([ remaining_live, remaining_schedule ].min * 1000).floor
    end
  end
end
