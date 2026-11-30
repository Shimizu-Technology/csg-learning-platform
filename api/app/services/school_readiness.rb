module SchoolReadiness
  BRAND_FIELDS = %w[name short_name accent_color support_email].freeze
  POLICY_LINKS = %w[privacy_url terms_url deletion_url].freeze

  def self.https_url?(value)
    uri = URI.parse(value.to_s)
    uri.is_a?(URI::HTTPS) && uri.host.present? && uri.userinfo.nil? && !value.match?(/[[:space:][:cntrl:]]/)
  rescue URI::InvalidURIError
    false
  end

  def self.call(school:, policy:, memberships:, setting:)
    school.valid? if school
    admin_states = memberships.select(&:admin?).reject { |membership| membership.user.archived? }.map(&:state).sort
    {
      brand_fields: result(school && BRAND_FIELDS.all? { |field| school[field].present? && school.errors[field].empty? } &&
        %w[logo_url site_url].all? { |field| school.attributes[field].blank? || https_url?(school[field]) }),
      logo_reachable: { status: "SKIP", detail: school&.logo_url.present? ? "Network check skipped. Verify reachability separately." : "No optional logo URL configured." },
      time_zone: result(school && school.time_zone.present? && school.errors[:time_zone].empty?, school&.time_zone),
      policy_version_and_urls: result(policy&.configured? && policy.valid? && POLICY_LINKS.all? { |field| https_url?(policy[field]) }),
      admin_membership: result(admin_states.intersect?(%w[pending active]), admin_states.presence&.join(", ") || "No admin membership"),
      per_school_settings: result(setting&.valid?, settings_supported? ? "School settings row required." : "Blocked until school_settings.school_id is migrated."),
      activation: result(school && !SchoolContext.active_slugs.include?(school.slug),
        "Keep ACTIVE_SCHOOL_SLUGS unset until Leon approves activation.")
    }
  end

  def self.settings_supported?
    SchoolSetting.column_names.include?("school_id")
  end

  def self.result(passed, detail = nil)
    { status: passed ? "PASS" : "FAIL", detail: detail }.compact
  end
  private_class_method :result
end
