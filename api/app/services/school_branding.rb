# Which school's brand a person sees (Hafa Class W3-A), in one place.
#
# Rule: a person with exactly one *active* school membership gets that
# school's brand. Everyone else (no membership, only pending/paused/revoked
# ones, or several active ones) gets the deployment brand, which is CSG's
# today. Production has no active memberships yet, so CSG output is unchanged
# by construction. A CSG membership also resolves to the deployment brand:
# CSG's name, logo and sender stay on SchoolBrand until an approved step moves
# them onto its row.
#
# Branding only: a membership still grants no access (the brand editor is
# gated on PlatformOwner). Later waves extend `school_for` (a chosen school
# for people in several schools, the school that owns a cohort) without
# changing callers.
module SchoolBranding
  # School mail always leaves from this mailbox; only the display name varies.
  SCHOOL_FROM_MAILBOX = "noreply@shimizu-technology.com".freeze
  # Never literal in a display name: quotes, angle brackets, @, backslash,
  # control characters (CR/LF included) and the RFC 2047 encoded-word opener,
  # which mail libraries would decode into new header text.
  UNSAFE_SENDER_NAME = /[<>"@\\\p{Cc}]|=\?/
  SENDER_NAME_MAX = 80
  # Mail templates carry CSG's ruby; a school with an accent gets its action shade.
  EMAIL_RUBY = %w[#9c292b #842225].freeze

  Brand = Data.define(
    :source, :school_id, :slug, :name, :product_name, :abbreviation, :short_name,
    :support_email, :site_url, :logo_url, :accent_color, :action_color, :sender_name,
    :time_zone, :time_zone_label, :platform_name, :platform_byline
  ) do
    def deployment? = source == "deployment"

    # The From header. CSG keeps the existing deployment sender exactly. A
    # school sends from SCHOOL_FROM_MAILBOX with its display name as literal
    # text, and only when the deployment's configured mailbox is that one;
    # otherwise nil, and the mail is not sent.
    def email_sender
      return SchoolBrand.email_sender if deployment?

      configured = SchoolBranding.mailbox(SchoolBrand.configured_sender)
      unless configured&.casecmp?(SCHOOL_FROM_MAILBOX)
        Rails.logger.warn("[SchoolBrand] school sender refused: configured mailbox is not #{SCHOOL_FROM_MAILBOX}")
        return nil
      end
      SchoolBranding.format_sender(sender_name, SCHOOL_FROM_MAILBOX)
    end

    # The name recipients see beside the sender, without the mailbox.
    def sender_display_name
      return sender_name unless deployment?

      sender = email_sender
      parsed = sender.present? ? Mail::Address.new(sender).display_name.presence : nil
      parsed || sender_name || product_name
    rescue Mail::Field::ParseError
      sender_name || product_name
    end

    # The deployment brand's mail is unchanged.
    def paint_email(html)
      return html if deployment? || action_color.nil?

      EMAIL_RUBY.reduce(html) { |painted, ruby| painted.gsub(ruby, action_color) }
    end

    # Product and school for footers. A school whose product is its name shows
    # it once; the deployment brand keeps today's formatting exactly.
    def footer_names
      deployment? ? [ product_name, name ] : [ product_name, name ].uniq
    end

    def invite_product_name = deployment? ? platform_name : product_name

    def invite_footer_names = [ invite_product_name, name ].uniq

    def invite_subject
      destination = invite_footer_names.join(" at ")
      SchoolBranding.email_subject("You're invited to #{destination}")
    end

    def as_json(*)
      to_h.except(:sender_name, :site_url).transform_keys(&:to_s)
    end
  end

  module_function

  # Older records and deployment configuration can predate name validation.
  def email_subject(value)
    value.delete("\r\n")
  end

  # The school whose brand applies to this person, or nil for the deployment brand.
  # Fails closed: until the CSG bootstrap has run (docs/SCHOOLS.md runbook),
  # memberships are ignored and everyone keeps the deployment brand.
  def school_for(user)
    return nil unless user.is_a?(User) && user.persisted?
    return nil unless School.exists?(id: School::CSG_ID)

    active = user.school_memberships.active.eager_load(:school).limit(2).to_a
    active.one? ? active.first.school : nil
  end

  def for(user)
    for_membership_school(school_for(user))
  end

  # { user_id => Brand } for many people in two queries (digests, fan-out).
  def for_users(users)
    ids = users.map(&:id).compact.uniq
    return {} if ids.empty?
    return ids.index_with { deployment } unless School.exists?(id: School::CSG_ID)

    active = SchoolMembership.active.where(user_id: ids).eager_load(:school).group_by(&:user_id)
    by_school = {}
    ids.index_with do |id|
      memberships = active.fetch(id, [])
      school = memberships.one? ? memberships.first.school : nil
      by_school[school&.id] ||= for_membership_school(school)
    end
  end

  def for_membership_school(school)
    return deployment if school&.csg? && !SchoolContext.enabled?

    for_school(school)
  end
  private_class_method :for_membership_school

  # Delivery follows the event's owner. Legacy mail retains its original
  # recipient-brand behavior while school context is disabled.
  def for_notification(user, school_id)
    return self.for(user) unless SchoolContext.enabled?

    for_notification_school(school_id)
  end

  def for_notification_school(school_id)
    return deployment unless SchoolContext.enabled? && school_id

    for_school(School.find_by(id: school_id))
  end

  def notification_slug(brand)
    brand.slug if SchoolContext.enabled?
  end

  def multi_school_notification_user_ids(user_ids)
    return Set.new if user_ids.empty?

    SchoolMembership.active.joins(:school).where(user_id: user_ids, schools: { slug: SchoolContext.active_slugs })
      .group(:user_id).having("COUNT(*) > 1").pluck(:user_id).to_set
  end

  def multiple_notification_schools?(user)
    multi_school_notification_user_ids([ user.id ]).include?(user.id)
  end

  def notification_title(title, brand, user, multi_school: nil)
    return title unless SchoolContext.enabled? && brand.slug

    multi_school = multiple_notification_schools?(user) if multi_school.nil?
    return title unless multi_school

    "[#{email_subject(brand.short_name)}] #{title}"
  end

  def notification_path(path, slug)
    return path unless slug && path.present?

    base, fragment = path.split("#", 2)
    separator = base.include?("?") ? "&" : "?"
    [ "#{base}#{separator}#{URI.encode_www_form(school_slug: slug)}", fragment ].compact.join("#")
  end

  def for_school(school)
    return deployment(school) if school.nil? || school.csg?

    short = school.short_name || school.name
    platform = SchoolBrand.current.platform_name
    zone = TZInfo::Timezone.get(school.time_zone)
    Brand.new(
      source: "school", school_id: school.id, slug: school.slug,
      name: school.name, product_name: school.name, abbreviation: short, short_name: short,
      support_email: school.support_email || SchoolBrand.current.platform_support_email,
      site_url: (school.site_url if school.has_attribute?(:site_url)), logo_url: school.logo_url, accent_color: school.accent_color,
      action_color: School.action_color(school.accent_color),
      sender_name: sender_name_for(school, short, platform),
      time_zone: zone.identifier, time_zone_label: SchoolTime.label(zone), platform_name: platform,
      platform_byline: SchoolBrand.current.platform_byline
    )
  end

  # Today's output, read from the boot-time deployment settings.
  def deployment(school = nil)
    brand = SchoolBrand.current
    Brand.new(
      source: "deployment", school_id: school&.id, slug: school&.slug,
      name: brand.name, product_name: brand.product_name, abbreviation: brand.abbreviation, short_name: brand.short_name,
      support_email: brand.support_email, site_url: brand.site_url, logo_url: nil, accent_color: nil, action_color: nil,
      sender_name: brand.sender_name, time_zone: brand.time_zone, time_zone_label: brand.time_zone_label,
      platform_name: brand.platform_name, platform_byline: brand.platform_byline
    )
  end

  # The stored name when it is safe; otherwise "<short name> via <platform>"
  # with unsafe characters removed, or the platform name alone.
  def sender_name_for(school, short, platform)
    return school.email_sender_name if safe_sender_name?(school.email_sender_name)

    cleaned = utf8(short).to_s.gsub(UNSAFE_SENDER_NAME, "").squish
    derived = "#{cleaned} via #{platform}"
    cleaned.present? && safe_sender_name?(derived) ? derived : platform
  end

  def safe_sender_name?(name)
    name = utf8(name)
    name.present? && name.strip.present? && name.length <= SENDER_NAME_MAX && !name.match?(UNSAFE_SENDER_NAME)
  end

  # `"Name" <mailbox>` with the name as literal text (it can hold no quote or
  # backslash, so nothing needs escaping). Verified by parsing it back; any
  # surprise returns nil rather than a header we did not intend.
  def format_sender(name, mailbox)
    return nil unless safe_sender_name?(name)

    name = utf8(name).strip
    header = %("#{name}" <#{mailbox}>)
    parsed = Mail::Address.new(header)
    return nil unless parsed.address == mailbox && parsed.display_name.to_s.dup.force_encoding(Encoding::UTF_8) == name && !header.match?(/[\r\n]/)

    header
  rescue Mail::Field::ParseError
    nil
  end

  # Valid UTF-8 text or nil (bytes from env, files or the command line).
  def utf8(value)
    return nil unless value.is_a?(String)

    text = value.encoding == Encoding::UTF_8 ? value : value.dup.force_encoding(Encoding::UTF_8)
    text.valid_encoding? ? text : nil
  end

  def mailbox(sender)
    sender.present? ? Mail::Address.new(sender).address : nil
  rescue Mail::Field::ParseError
    nil
  end
end
