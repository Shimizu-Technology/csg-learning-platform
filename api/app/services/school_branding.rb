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
# Branding only: a membership still grants no access. Later waves extend
# `school_for` (a chosen school for people in several schools, the school that
# owns a cohort) without changing callers.
module SchoolBranding
  Brand = Data.define(
    :source, :school_id, :slug, :name, :product_name, :abbreviation, :short_name,
    :support_email, :site_url, :logo_url, :accent_color, :action_color, :sender_name,
    :time_zone, :time_zone_label, :platform_name, :platform_byline
  ) do
    def deployment? = source == "deployment"

    # The From header: the deployment mailbox, with this school's display name.
    def email_sender
      return SchoolBrand.email_sender if deployment?

      sender = SchoolBrand.configured_sender
      sender.present? ? SchoolBrand.with_display_name(sender, sender_name) : nil
    end

    # The name recipients see beside the sender, without the mailbox.
    def sender_display_name
      sender = email_sender
      parsed = sender.present? ? Mail::Address.new(sender).display_name.presence : nil
      parsed || sender_name || product_name
    rescue Mail::Field::ParseError
      sender_name || product_name
    end

    # Mail templates carry CSG's ruby; a school with an accent gets its AA
    # action shade instead. The deployment brand's mail is unchanged.
    EMAIL_RUBY = %w[#9c292b #842225].freeze
    def paint_email(html)
      return html if deployment? || action_color.nil?

      EMAIL_RUBY.reduce(html) { |painted, ruby| painted.gsub(ruby, action_color) }
    end

    # Product and school for footers, without repeating a name that is both.
    def footer_names
      [ product_name, name ].uniq
    end

    def as_json(*)
      to_h.except(:sender_name, :site_url).transform_keys(&:to_s)
    end
  end

  module_function

  # The school whose brand applies to this person, or nil for the deployment brand.
  # Fails closed: until the CSG bootstrap has run (docs/SCHOOLS.md runbook),
  # memberships are ignored and everyone keeps the deployment brand.
  def school_for(user)
    return nil unless user.is_a?(User) && user.persisted?
    return nil unless School.exists?(id: School::CSG_ID)

    active = user.school_memberships.active.includes(:school).limit(2).to_a
    active.one? ? active.first.school : nil
  end

  def for(user)
    for_school(school_for(user))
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
      site_url: SchoolBrand.current.site_url, logo_url: school.logo_url, accent_color: school.accent_color,
      action_color: School.action_color(school.accent_color),
      sender_name: school.email_sender_name || "#{short} via #{platform}",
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
end
