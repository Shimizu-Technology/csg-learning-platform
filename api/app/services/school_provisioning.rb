class SchoolProvisioning
  class Refused < StandardError; end
  class Conflict < Refused; end

  SCHOOL_FIELDS = %w[name short_name time_zone support_email accent_color logo_url site_url].freeze
  POLICY_FIELDS = { "POLICY_VERSION" => "version", "PRIVACY_URL" => "privacy_url",
    "TERMS_URL" => "terms_url", "DELETION_URL" => "deletion_url" }.freeze
  UPDATE_FIELDS = (SCHOOL_FIELDS.map(&:upcase) + POLICY_FIELDS.keys).freeze

  def initialize(env)
    @env = env
    @slug = env["SLUG"].to_s.strip
    dry_run = flag("DRY_RUN")
    @apply = flag("APPLY") && !dry_run
    @update = flag("UPDATE")
    @fields = env.fetch("UPDATE_FIELDS", "").split(",").map(&:strip)
    @email = env["ADMIN_EMAIL"].to_s.strip.downcase
  end

  def run
    guard!
    if @apply
      SchoolAuditLedger.as_system("task:schools:provision") { apply }
    else
      ApplicationRecord.while_preventing_writes { provision(School.find_by(slug: @slug)) }
    end
  end

  def apply
    School.transaction(requires_new: true) do
      # Provisioning can race before either the school or account exists.
      School.with_connection do |connection|
        [ "schools:provision:slug:#{@slug}", "schools:provision:admin:#{@email}" ].each do |key|
          connection.execute("SELECT pg_advisory_xact_lock(hashtextextended(#{connection.quote(key)}, 0))")
        end
      end
      provision(School.lock.find_by(slug: @slug))
    end
  end
  private :apply

  def self.readiness(slug)
    ApplicationRecord.while_preventing_writes do
      school = School.find_by!(slug: slug)
      SchoolReadiness.call(school: school, policy: SchoolCommunityPolicy.find_by(school: school),
        memberships: school.school_memberships.includes(:user),
        setting: SchoolReadiness.settings_supported? ? SchoolSetting.find_by(school_id: school.id) : nil)
    end
  end

  private

  def flag(name)
    value = @env[name].to_s
    raise Refused, "#{name} must be empty, 0 or 1" unless [ "", "0", "1" ].include?(value)

    value == "1"
  end

  def guard!
    raise Refused, "CSG is reserved" if [ School::CSG_SLUG, School::CSG_ID.to_s ].include?(@slug)
    raise Refused, "SLUG must be a valid school slug" unless @slug.match?(School::SLUG_FORMAT) && @slug.length.between?(2, 63) && !School::RESERVED_SLUGS.include?(@slug)
    raise Refused, "School is already active" if SchoolContext.active_slugs.include?(@slug)
    raise Refused, "Applying requires Leon's approval and CONFIRM=provision-#{@slug}" if @apply && @env["CONFIRM"] != "provision-#{@slug}"
    raise Refused, "ADMIN_EMAIL must be a valid email" unless @email.length <= 254 && @email.match?(URI::MailTo::EMAIL_REGEXP)
    return if !@update && @fields.empty?
    return if @update && @fields.any? && (@fields - UPDATE_FIELDS).empty? && @fields.all? { |field| @env.key?(field) }

    raise Refused, "Supply UPDATE=1 and a comma-separated UPDATE_FIELDS list of supplied school or policy fields"
  end

  def provision(school)
    raise Refused, "CSG is reserved" if school&.csg?

    school ||= School.new(slug: @slug)
    policy = school.persisted? && SchoolCommunityPolicy.find_by(school: school)
    policy ||= SchoolCommunityPolicy.new(school: school)
    setting = school_setting(school)
    user = admin_account
    membership = school.persisted? && user.persisted? && school.school_memberships.find_by(user: user)
    membership ||= SchoolMembership.new(school: school, user: user, role: :admin, state: :pending)

    rows = {
      school: [ school, %w[id slug] + SCHOOL_FIELDS ],
      policy: [ policy, %w[id school_id] + POLICY_FIELDS.values ],
      settings: [ setting, %w[id school_id] + SchoolSetting.column_defaults.keys.excluding("id", "school_id", "created_at", "updated_at") ],
      admin_account: [ user, %w[id email role] ],
      admin_membership: [ membership, %w[id school_id user_id role state] ]
    }.reject { |_, (record, _)| record.nil? }
    existing = rows.filter_map { |key, (record, fields)| [ key, record.attributes.slice(*fields) ] if record.persisted? }.to_h

    assign_inputs(school, SCHOOL_FIELDS.index_by(&:upcase))
    assign_inputs(policy, POLICY_FIELDS)
    writes = rows.filter_map do |key, (record, fields)|
      values = record.attributes.slice(*fields).except("id")
      if record.new_record?
        [ key, { action: "insert", values: insert_values(key, values, school, user) } ]
      elsif record.changed?
        [ key, { action: "update", values: record.changes.transform_values(&:last) } ]
      end
    end.to_h

    if @apply
      school.save! if school.new_record? || school.changed?
      policy.save! if policy.new_record? || policy.changed?
      setting.update!(school_id: school.id) if setting&.new_record?
      if user.new_record?
        user.skip_legacy_csg_membership_on_create = true
        user.clerk_id = "pending_#{SecureRandom.uuid}"
        user.save!
      end
      membership.save! if membership.new_record?
    end

    admins = school.persisted? ? school.school_memberships.includes(:user).where.not(id: membership.id).to_a : []
    report = { status: @apply ? "applied" : "dry_run", slug: @slug, existing: existing, writes: writes,
      readiness: SchoolReadiness.call(school: school, policy: policy, memberships: admins + [ membership ], setting: setting) }
    if membership.pending? && membership.admin?
      report[:admin_follow_up] = "After activation approval, arrange school-bound invitation delivery for the verified admin using SchoolInvitation."
    end
    report
  end

  def admin_account
    matching_users = User.where("LOWER(email) = ?", @email)
    matching_users = matching_users.lock if @apply
    user = matching_users.first
    return User.new(email: @email) unless user

    raise Conflict, "ADMIN_EMAIL belongs to an archived account" if user.archived?
    unless user.school_memberships.exists?
      raise Conflict, "ADMIN_EMAIL belongs to an existing account without a school membership. Verify its legacy CSG access and backfill its membership before provisioning."
    end

    user
  end

  def school_setting(school)
    return unless SchoolReadiness.settings_supported?

    (SchoolSetting.find_by(school_id: school.id) if school.persisted?) || SchoolSetting.new(school_id: school.id)
  end

  def assign_inputs(record, mapping)
    mapping.each do |name, field|
      next unless record.new_record? || @fields.include?(name)

      value = @env[name].to_s.strip.presence
      optional = %w[LOGO_URL SITE_URL].include?(name)
      next if optional && !@env.key?(name)

      raise Refused, "#{name} is required" unless optional || value
      if name.end_with?("_URL") && value && !School.safe_https_url?(value)
        raise Refused, "#{name} must be an absolute HTTPS URL without credentials"
      end
      raise Refused, "Apply the site_url migration before setting SITE_URL" if field == "site_url" && !School.column_names.include?(field)

      record[field] = value
    end
    record.validate!
  end

  def insert_values(key, values, school, user)
    case key
    when :policy, :settings
      values.merge("school_id" => school.id || "new school ID")
    when :admin_account
      values.merge("clerk_id" => "generated pending_<uuid>")
    when :admin_membership
      values.merge("school_id" => school.id || "new school ID", "user_id" => user.id || "new admin account ID")
    else
      values
    end
  end
end
