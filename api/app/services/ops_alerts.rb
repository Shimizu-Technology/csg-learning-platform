# Plain-text alerts to the platform ops list (OPS_ALERT_EMAILS, comma
# separated; production uses admin@shimizu-technology.com). Every alert is
# also logged as [OpsAlert], so an unset list or a Resend outage still leaves
# a searchable record. Never raises.
module OpsAlerts
  def self.recipients
    ENV.fetch("OPS_ALERT_EMAILS", "").split(",").map(&:strip).reject(&:blank?).uniq
  end

  def self.deliver(subject:, text:)
    Rails.logger.warn("[OpsAlert] #{subject}")
    list = recipients
    return :not_configured if list.empty? || ENV["RESEND_API_KEY"].blank? || (sender = SchoolBrand.email_sender).blank?

    Resend::Emails.send({ from: sender, to: list, subject: "[#{SchoolBrand.current.product_name} ops] #{subject}", text: text,
      tags: [ { name: "application", value: "csg_learn" } ] })
    :sent
  rescue StandardError => error
    Rails.logger.error("[OpsAlert] delivery_failed error_class=#{error.class.name}")
    :failed
  end
end
