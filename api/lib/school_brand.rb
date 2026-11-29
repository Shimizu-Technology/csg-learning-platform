require "uri"
require "mail"

# Boot-time brand configuration shares config.x.school with SchoolTime.
module SchoolBrand
  # Also the fixed name of the CSG school record (School::CSG_NAME), which
  # SCHOOL_NAME does not change.
  DEFAULT_NAME = "Code School of Guam".freeze
  # The platform every school runs on. Separate from school names: CSG never
  # shows it; other schools show it only as "<school> via <platform>" in sender
  # names and the small signed-in byline below (docs/SCHOOLS.md).
  DEFAULT_PLATFORM_NAME = "Hafa Class".freeze
  DEFAULT_PLATFORM_OPERATOR = "Shimizu Technology".freeze

  def self.configure(env = ENV)
    {
      name: env["SCHOOL_NAME"].presence || DEFAULT_NAME,
      product_name: env["PRODUCT_NAME"].presence || "CSG Learn",
      abbreviation: env["SCHOOL_ABBREVIATION"].presence || "CSG",
      short_name: env["SCHOOL_SHORT_NAME"].presence || "Code School",
      support_email: env["SUPPORT_EMAIL"].presence || "codeschoolofguam@gmail.com",
      site_url: public_url(env, "SCHOOL_SITE_URL", "https://codeschoolofguam.com/"),
      app_url: public_url(env, "SCHOOL_APP_URL", "https://learn.codeschoolofguam.com", origin: true).delete_suffix("/"),
      sender_name: env["EMAIL_SENDER_NAME"]&.strip.presence,
      platform_name: env["PLATFORM_NAME"]&.strip.presence || DEFAULT_PLATFORM_NAME,
      # "Hafa Class by Shimizu Technology": shown small to non-CSG schools only.
      platform_byline: env["PLATFORM_BYLINE"]&.strip.presence ||
        "#{env['PLATFORM_NAME']&.strip.presence || DEFAULT_PLATFORM_NAME} by #{DEFAULT_PLATFORM_OPERATOR}",
      platform_support_email: env["PLATFORM_SUPPORT_EMAIL"]&.strip.presence || "support@shimizu-technology.com"
    }
  end

  def self.public_url(env, key, fallback, origin: false)
    value = env[key]&.strip.presence || fallback
    uri = URI.parse(value)
    valid = uri.is_a?(URI::HTTPS) && uri.host.present? && uri.userinfo.nil? && !value.match?(/\s/)
    valid &&= uri.query.nil? && uri.fragment.nil? && [ "", "/" ].include?(uri.path) if origin
    raise ArgumentError, "#{key} must be an absolute HTTPS #{origin ? 'origin without a path' : 'URL'}" unless valid

    value
  rescue URI::InvalidURIError
    raise ArgumentError, "#{key} must be an absolute HTTPS URL"
  end

  def self.current
    Rails.application.config.x.school
  end

  # Existing sender variables may already contain a display name. Preserve it
  # unless EMAIL_SENDER_NAME explicitly requests a replacement.
  def self.email_sender
    sender = configured_sender
    return sender if sender.blank? || ENV["EMAIL_SENDER_NAME"].blank?

    with_display_name(sender, current.sender_name)
  end

  # The deployment's From mailbox (with any configured display name), or nil.
  def self.configured_sender
    ENV["RESEND_FROM_EMAIL"].presence || ENV["MAILER_FROM_EMAIL"].presence
  end

  # Same mailbox, new display name; Mail quotes and escapes it.
  def self.with_display_name(sender, display_name)
    Mail::Address.new(sender).tap { |mail| mail.display_name = display_name }.format
  end
end
