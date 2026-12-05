require "mail"

module CohortEmails
  class TestDelivery
    class Failed < StandardError; end

    def self.configured?
      Rails.env.local? || ENV["RESEND_API_KEY"].present?
    end

    def self.call(to:, from:, reply_to:, preview:)
      signature = preview.fetch(:signature).values_at(:name, :title).compact_blank
        .map { |line| CGI.escapeHTML(line) }.join("<br>")
      signature_html = "<p>#{signature}</p>" if signature.present?
      body = preview.fetch(:body).gsub(/\r\n|\r|\n/, "<br>\n")
      payload = {
        to: to,
        from: from,
        reply_to: reply_to,
        subject: "[Test] #{CGI.unescapeHTML(preview.fetch(:subject))}",
        html: "<p><strong>Test email</strong> — sample learner data</p><div>#{body}</div>#{signature_html}#{preview.fetch(:footer)}"
      }

      if Rails.env.local?
        message = Mail.new(**payload.except(:html), content_type: "text/html; charset=UTF-8", body: payload.fetch(:html))
        message.delivery_method(:test)
        message.deliver!
      else
        # The pinned Resend SDK does not forward timeout options to HTTParty.
        response = HTTParty.post(
          URI.join(Resend::Request::BASE_URL, "emails").to_s,
          headers: {
            "Authorization" => "Bearer #{ENV.fetch('RESEND_API_KEY')}",
            "Content-Type" => "application/json"
          },
          body: payload.to_json, timeout: 5, follow_redirects: false
        )
        result = response.parsed_response
        raise Failed unless (200..299).cover?(response.code) && result.is_a?(Hash) && result["id"].present?
      end
    rescue StandardError => error
      # Provider failures on a private test must not feed school delivery alerts.
      Rails.logger.warn("[CohortEmailTest] delivery_failed error_class=#{error.class.name}")
      raise Failed
    end
  end
end
