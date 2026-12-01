require "base64"
require "openssl"

class ResendMailWebhookEndpoint
  MAX_BYTES = 64.kilobytes
  TOLERANCE = 5.minutes

  def call(env)
    request = ActionDispatch::Request.new(env)
    if ENV.fetch("RATE_LIMIT_PUBLIC_BUCKETS", "on") != "off" &&
        ApiRateLimits.rate_limit_exceeded?(:resend_webhooks, key: request.remote_ip)
      within = ApiRateLimits::PUBLIC.fetch(:resend_webhooks).fetch(:within).to_i
      return [ 429, { "retry-after" => within.to_s }, [] ]
    end

    input = request.body
    input.rewind if input.respond_to?(:rewind)
    body = input&.read(MAX_BYTES + 1).to_s
    return response(413) if body.bytesize > MAX_BYTES

    id = env["HTTP_SVIX_ID"].to_s
    timestamp = env["HTTP_SVIX_TIMESTAMP"].to_s
    return response(401) unless verified?(id, timestamp, env["HTTP_SVIX_SIGNATURE"].to_s, body)

    event = JSON.parse(body)
    return response(400) unless event.is_a?(Hash)

    kind = event["type"]
    return response(400) unless %w[email.bounced email.complained].include?(kind)

    data = event["data"]
    return response(400) unless data.is_a?(Hash)

    provider_id = data["email_id"]
    recipients = data["to"]
    return response(400) unless valid_identifier?(provider_id) && recipients.is_a?(Array) &&
      recipients.one? && recipients.first.is_a?(String) && recipients.first.strip.present?

    bounce = data["bounce"]
    suppress = kind == "email.complained" || (bounce.is_a?(Hash) && bounce["type"] == "Permanent")
    if MaintenanceMode.enabled?
      # Resend delivers through Svix, which automatically retries 503 responses
      # on an exponential backoff schedule over ~10 hours (re-signing each retry).
      state = MaintenanceMode.current
      payload = state.response_payload
      Rails.logger.info("[MaintenanceMode] resend_webhook_deferred kind=#{kind} status=503")
      return [
        503,
        {
          "content-type" => "application/json; charset=utf-8",
          "cache-control" => "no-store",
          "retry-after" => payload[:retry_after].to_s
        },
        [ JSON.generate(payload) ]
      ]
    end

    inserted = ResendMailEvent.insert_all([ {
      webhook_id: id, provider_id: provider_id, recipient_digest: SchoolMailDelivery.recipient_digest(recipients.first),
      kind: kind, suppress: suppress
    } ], unique_by: :webhook_id, returning: %w[id])
    evaluate_reputation(inserted.rows.first.first, provider_id) if inserted.rows.any?
    response(204)
  rescue JSON::ParserError
    response(400)
  rescue ActiveRecord::ActiveRecordError => error
    Rails.logger.error("[ResendWebhooks] storage_error class=#{error.class.name}")
    response(503)
  end

  private

  # A new bounce or complaint can trip the sending school's spam hold
  # (SendBudget). The event is already stored. When its accepted send is not
  # recorded yet, or the check fails, it stays unchecked and the hourly tick
  # evaluates it (SendBudget.reconcile_reputation_events!); the webhook is
  # acknowledged either way.
  def evaluate_reputation(event_id, provider_id)
    school_id = SchoolMailDelivery.where(provider_id: provider_id).pick(:school_id)
    return unless school_id

    SendBudget.evaluate_mail_reputation(school_id)
    ResendMailEvent.where(id: event_id).update_all(reputation_checked_at: Time.current)
  rescue ActiveRecord::ActiveRecordError => error
    Rails.logger.error("[ResendWebhooks] reputation_check_failed class=#{error.class.name}")
  end

  def verified?(id, timestamp, signatures, body)
    secret = ENV["RESEND_WEBHOOK_SECRET"].to_s
    return false unless secret.start_with?("whsec_") && valid_identifier?(id) && timestamp.match?(/\A\d{1,12}\z/)
    return false if (Time.now.to_i - timestamp.to_i).abs > TOLERANCE

    key = Base64.strict_decode64(secret.delete_prefix("whsec_"))
    return false if key.empty?

    expected = Base64.strict_encode64(OpenSSL::HMAC.digest("SHA256", key, "#{id}.#{timestamp}.#{body}"))
    signatures.split.any? do |entry|
      version, signature = entry.split(",", 2)
      version == "v1" && signature && ActiveSupport::SecurityUtils.secure_compare(expected, signature)
    end
  rescue ArgumentError
    false
  end

  def valid_identifier?(value)
    value.is_a?(String) && value.match?(/\A[a-zA-Z0-9_-]{1,100}\z/)
  end

  def response(status)
    [ status, {}, [] ]
  end
end
