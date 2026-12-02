module SchoolReadiness
  BRAND_FIELDS = %w[name short_name accent_color support_email].freeze
  POLICY_LINKS = %w[privacy_url terms_url deletion_url].freeze

  def self.call(school:, policy:, memberships:, setting:)
    school.valid?
    brand_present = BRAND_FIELDS.all? { |field| school[field].present? && school.errors[field].empty? }
    optional_urls_valid = %w[logo_url site_url].all? do |field|
      value = school.attributes[field]
      value.nil? || (School.safe_https_url?(value) && school.errors[field].empty?)
    end
    admin_states = memberships.select(&:admin?).reject { |membership| membership.user.archived? }.map(&:state).sort
    {
      brand_fields: result(brand_present && optional_urls_valid),
      logo_reachable: { status: "SKIP", detail: school.logo_url.present? ? "Network check skipped. Verify reachability separately." : "No optional logo URL configured." },
      time_zone: result(school.time_zone.present? && school.errors[:time_zone].empty?, school.time_zone),
      policy_version_and_urls: result(policy&.configured? && policy.valid? && POLICY_LINKS.all? { |field| School.safe_https_url?(policy[field]) }),
      admin_membership: result(admin_states.intersect?(%w[pending active]), admin_states.presence&.join(", ") || "No admin membership"),
      per_school_settings: result(setting&.valid?, settings_supported? ? "School settings row required." : "Blocked until school_settings.school_id is migrated."),
      activation: activation_result(school)
    }
  end

  def self.settings_supported?
    SchoolSetting.column_names.include?("school_id")
  end

  def self.activation_result(school)
    return result(false, "School slug is invalid.") if school.slug.blank? || school.errors[:slug].any?

    raw_active_slugs = ENV.fetch("ACTIVE_SCHOOL_SLUGS", "")
    active_slugs = SchoolContext.active_slugs
    if raw_active_slugs.strip.present? && active_slugs.empty?
      return result(false, "ACTIVE_SCHOOL_SLUGS is malformed (contains no valid school slugs).")
    end

    invalid_slugs = active_slugs.reject { |slug| valid_slug?(slug) }.uniq
    if invalid_slugs.any?
      return result(false, "ACTIVE_SCHOOL_SLUGS contains invalid slug(s): #{invalid_slugs.join(', ')}.")
    end

    duplicate_slugs = active_slugs.tally.select { |_, count| count > 1 }.keys
    if duplicate_slugs.any?
      return result(false, "ACTIVE_SCHOOL_SLUGS contains duplicate slug(s): #{duplicate_slugs.join(', ')}.")
    end

    if active_slugs.include?(school.slug)
      { status: "ACTIVE", detail: "Active (listed in ACTIVE_SCHOOL_SLUGS)" }
    else
      { status: "INACTIVE", detail: "Inactive (expected before activation)" }
    end
  end
  private_class_method :activation_result

  def self.valid_slug?(slug)
    slug.match?(School::SLUG_FORMAT) &&
      slug.length.between?(2, 63) &&
      !School::RESERVED_SLUGS.include?(slug)
  end
  private_class_method :valid_slug?

  def self.result(passed, detail = nil)
    { status: passed ? "PASS" : "FAIL", detail: detail }.compact
  end
  private_class_method :result
end
