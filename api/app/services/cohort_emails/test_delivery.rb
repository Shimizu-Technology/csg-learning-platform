require "mail"

module CohortEmails
  class TestDelivery
    class Failed < StandardError; end

    def self.call(to:, from:, reply_to:, preview:)
      signature = preview.fetch(:signature).values_at(:name, :title).compact
        .map { |line| CGI.escapeHTML(line) }.join("<br>")
      body = preview.fetch(:body).gsub(/\r\n|\r|\n/, "<br>\n")
      payload = {
        to: to,
        from: from,
        reply_to: reply_to,
        subject: "[Test] #{CGI.unescapeHTML(preview.fetch(:subject))}",
        html: "<p><strong>Test email</strong> — sample learner data</p><div>#{body}</div><p>#{signature}</p>"
      }

      if Rails.env.local?
        message = Mail.new(**payload.except(:html), content_type: "text/html; charset=UTF-8", body: payload.fetch(:html))
        message.delivery_method(:test)
        message.deliver!
      else
        result = Resend::Emails.send(payload)
        raise Failed unless (result[:id] || result["id"]).present?
      end
    rescue StandardError => error
      # Provider failures on a private test must not feed school delivery alerts.
      Rails.logger.warn("[CohortEmailTest] delivery_failed error_class=#{error.class.name}")
      raise Failed
    end
  end
end
