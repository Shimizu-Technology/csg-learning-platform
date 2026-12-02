# A school on Hafa Class (wave 1). Each school has an immutable ID, a stable
# URL slug and an IANA time zone. Code School of Guam is always school 1 with
# slug `csg`; the database constraint `schools_csg_is_id_1` holds that pairing,
# the ID sequence starts at 2, and only CsgSchoolBootstrap creates that row.
#
# Brand columns (W3-A) give a non-CSG school its own short name, logo, accent,
# support email and sender display name; SchoolBranding reads them. CSG's
# brand stays on the deployment settings (SchoolBrand), so its row leaves them
# null. The school model provides identity; membership policy governs access.
class School < ApplicationRecord
  # Bootstrap and provisioning can run before optional columns are migrated.
  # Insert only assigned values so stale schema metadata cannot add them.
  self.partial_inserts = true

  CSG_ID = 1
  CSG_SLUG = "csg".freeze
  CSG_NAME = SchoolBrand::DEFAULT_NAME
  CSG_TIME_ZONE = "Pacific/Guam".freeze
  SLUG_FORMAT = /\A[a-z0-9]+(-[a-z0-9]+)*\z/
  # Would collide with app, API or platform paths under /s/:slug.
  RESERVED_SLUGS = %w[admin api app auth edit health new www].freeze
  BRAND_ATTRIBUTES = %i[name short_name logo_url accent_color support_email email_sender_name time_zone].freeze
  ACCENT_FORMAT = /\A#[0-9a-f]{6}\z/
  # An absolute HTTPS image URL or a path served by the web app (as CSG's /CSG-Logo.png is).
  LOGO_FORMAT = %r{\A(?:https://\S+|/[A-Za-z0-9._-][A-Za-z0-9._/-]*)\z}
  LOCAL_LOGO_PATH = %r{\A/[A-Za-z0-9._-][A-Za-z0-9._/-]*\z}
  # The brand accent marks tiles, indicators and tints: WCAG 1.4.11 asks 3:1
  # against white. Fills behind white text and link text use action_color,
  # the accent darkened to 5.1:1 on white so it still clears AA (4.5:1) on the
  # off-white page and tinted surfaces. web/src/lib/schoolPalette.ts derives
  # the same shade (and the dark-theme ones) for the app.
  MIN_ACCENT_CONTRAST = 3.0
  ACTION_CONTRAST = 5.1

  normalizes :short_name, :logo_url, :site_url, :support_email, :email_sender_name, with: ->(value) { value.strip.presence }
  normalizes :accent_color, with: ->(value) { value.strip.downcase.presence }

  has_many :school_memberships, dependent: :restrict_with_error

  # School audit ledger rows join this save's transaction (W5-AUDIT).
  after_create { SchoolAuditLedger.school_saved(self) }
  after_update { SchoolAuditLedger.school_saved(self) }
  has_many :members, through: :school_memberships, source: :user

  validates :name, presence: true, length: { maximum: 120 },
    format: { without: /\p{Cc}/, message: "can't contain control characters" }
  validates :slug, presence: true, length: { in: 2..63 }, format: { with: SLUG_FORMAT }, uniqueness: true,
    exclusion: { in: RESERVED_SLUGS, message: "is reserved" }
  validates :time_zone, presence: true
  validate :time_zone_is_iana
  validates :short_name, length: { maximum: 60 }, allow_nil: true
  validates :logo_url, length: { maximum: 500 }, allow_nil: true
  validate :logo_url_is_safe
  validates :site_url, length: { maximum: 500 }, allow_nil: true, if: -> { has_attribute?(:site_url) }
  validate :site_url_is_safe
  validates :accent_color, format: { with: ACCENT_FORMAT, message: "must be a hex color such as #0f766e" }, allow_nil: true
  validate :accent_is_readable
  validates :support_email, length: { maximum: 254 }, format: { with: URI::MailTo::EMAIL_REGEXP, message: "must be an email address" }, allow_nil: true
  # A display name only, sent as literal text (SchoolBranding.format_sender).
  validates :email_sender_name, length: { maximum: SchoolBranding::SENDER_NAME_MAX },
    format: { without: SchoolBranding::UNSAFE_SENDER_NAME, message: "can't contain quotes, <, >, @, backslashes, line breaks or =?" }, allow_nil: true
  validate :csg_identity
  validate :slug_unchanged, on: :update

  def self.csg
    find_by(id: CSG_ID)
  end

  def csg?
    id == CSG_ID
  end

  # An https:// URL with a host and no user:password, or an app path.
  def self.safe_logo_url?(value)
    return true if value.match?(LOCAL_LOGO_PATH)
    return false unless value.match?(LOGO_FORMAT)

    uri = URI.parse(value)
    uri.is_a?(URI::HTTPS) && uri.host.present? && uri.userinfo.nil?
  rescue URI::InvalidURIError
    false
  end

  def self.safe_https_url?(value)
    return false if value.match?(/[[:space:][:cntrl:]]/)

    uri = URI.parse(value)
    uri.is_a?(URI::HTTPS) && uri.host.present? && uri.userinfo.nil? && !value.match?(%r{\Ahttps://[^/?#]*@}i)
  rescue URI::InvalidURIError
    false
  end

  # Contrast of white text on the accent (1–21).
  def self.contrast_on_white(hex)
    channels = hex.delete_prefix("#").scan(/../).map { |pair| pair.to_i(16) / 255.0 }
    linear = channels.map { |c| c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055)**2.4 }
    luminance = (0.2126 * linear[0]) + (0.7152 * linear[1]) + (0.0722 * linear[2])
    1.05 / (luminance + 0.05)
  end

  # The accent itself when it reaches ACTION_CONTRAST on white, else the
  # lightest darker shade that does ("#0b98d8" becomes "#0874a4").
  def self.action_color(hex)
    return nil unless hex&.match?(ACCENT_FORMAT)

    channels = hex.delete_prefix("#").scan(/../).map { |pair| pair.to_i(16) }
    (0..50).each do |step|
      shade = format("#%02x%02x%02x", *channels.map { |c| (c * (1 - (step * 0.02))).round })
      return shade if contrast_on_white(shade) >= ACTION_CONTRAST
    end
    "#000000"
  end

  private

  def logo_url_is_safe
    return if logo_url.nil? || self.class.safe_logo_url?(logo_url)

    errors.add(:logo_url, "must be an https:// image URL with a host, or a path such as /logos/school.svg")
  end

  def site_url_is_safe
    return unless has_attribute?(:site_url) && site_url
    return if self.class.safe_https_url?(site_url)

    errors.add(:site_url, "must be an absolute HTTPS URL without credentials")
  end

  def accent_is_readable
    return unless accent_color&.match?(ACCENT_FORMAT)
    return if self.class.contrast_on_white(accent_color) >= MIN_ACCENT_CONTRAST

    errors.add(:accent_color, "is too light to see on white; choose a darker shade")
  end

  # Rails-only names such as "Eastern Time (US & Canada)" are not IANA zones.
  def time_zone_is_iana
    return if time_zone.blank?

    TZInfo::Timezone.get(time_zone)
  rescue TZInfo::InvalidTimezoneIdentifier
    errors.add(:time_zone, "must be an IANA time zone such as America/Chicago or Pacific/Guam")
  end

  # Links and cached school context key on the slug; later aliases add redirects.
  def slug_unchanged
    errors.add(:slug, "cannot change after the school is created") if will_save_change_to_slug?
  end

  # Mirrors schools_csg_is_id_1 for records whose ID is known before insert.
  def csg_identity
    if slug == CSG_SLUG && id != CSG_ID
      errors.add(:slug, "#{CSG_SLUG} is reserved for school #{CSG_ID}")
    elsif id == CSG_ID && slug != CSG_SLUG
      errors.add(:id, "#{CSG_ID} is reserved for the #{CSG_SLUG} school")
    end
  end
end
