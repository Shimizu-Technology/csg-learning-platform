require "base64"
require "openssl"

class ResendMailWebhookEndpoint
  MAX_BYTES = 64.kilobytes
  TOLERANCE = 5.minutes

  def call(env)
    request = Rack::Request.new(env)
    body = request.body.read(MAX_BYTES + 1).to_s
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
    result = ResendMailEvent.insert_all([ {
      webhook_id: id, provider_id: provider_id, recipient_digest: SchoolMailDelivery.recipient_digest(recipients.first),
      kind: kind, suppress: suppress
    } ], unique_by: :webhook_id, returning: %w[id])
    response(result.rows.empty? ? 409 : 204)
  rescue JSON::ParserError
    response(400)
  end

  private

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
