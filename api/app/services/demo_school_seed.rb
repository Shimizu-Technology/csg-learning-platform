# Creates the local demo school for Actualize (Hafa Class W3-A): Actualize's
# public name with synthetic people and courses. Its logo and accent are never
# committed: they come from DEMO_SCHOOL_LOGO_URL / DEMO_SCHOOL_ACCENT or a local
# DEMO_SCHOOL_BRAND_DIR (a logo file plus accent.txt or brand.json), falling
# back to the letter tile and a neutral accent. Run through
# `bin/rails schools:seed_actualize_demo` or the QA harness
# (`QA_DEMO_SCHOOL=<confirmation> scripts/qa/run start`).
#
# Refuses unless the connected database is a local one whose name matches a
# QA or Hafa build pattern, never in production, and every apply needs the
# explicit confirmation. A dry run (the default) writes nothing.
class DemoSchoolSeed
  class Refused < StandardError
    attr_reader :reason

    def initialize(reason, message)
      @reason = reason
      super(message)
    end
  end

  CONFIRMATION = "synthetic-actualize-demo".freeze
  SAFE_DATABASE = /\A(?:csg_qa|hafa_[a-z0-9]+)_[a-z0-9_]+\z/
  LOCAL_HOSTS = [ nil, "", "localhost", "127.0.0.1", "::1" ].freeze
  LIVE_ADDRESSES = [ nil, "127.0.0.1", "::1" ].freeze
  SLUG = "actualize-demo".freeze
  NAME = "Actualize".freeze
  # Neutral teal, dark enough for white button text (WCAG AA).
  NEUTRAL_ACCENT = "#0f766e".freeze
  # The QA web server serves DEMO_SCHOOL_BRAND_DIR files at this path (scripts/qa/vite.mjs).
  LOCAL_LOGO_PATH = "/qa-demo-brand".freeze
  LOGO_FILE = /\A[\w.-]+\.(?:png|svg|webp)\z/i

  def self.attributes(env = ENV)
    brand(env).first
  end

  # [attributes, warnings]. A missing or unusable logo or accent falls back.
  def self.brand(env = ENV)
    warnings = []
    name = env["DEMO_SCHOOL_NAME"].presence || NAME
    dir = env["DEMO_SCHOOL_BRAND_DIR"].presence&.then { |path| Pathname(path) }
    accent = (env["DEMO_SCHOOL_ACCENT"].presence || dir_accent(dir))&.strip&.downcase
    if accent && !(accent.match?(School::ACCENT_FORMAT) && School.contrast_on_white(accent) >= School::MIN_ACCENT_CONTRAST)
      warnings << "accent #{accent} is not a #rrggbb color with at least 3:1 contrast against white; using #{NEUTRAL_ACCENT}"
      accent = nil
    end
    logo = env["DEMO_SCHOOL_LOGO_URL"].presence || dir_logo(dir)&.then { |file| "#{LOCAL_LOGO_PATH}/#{file}" }
    if logo && !School.safe_logo_url?(logo)
      warnings << "logo #{logo} is not an https:// URL or app path; using the letter tile"
      logo = nil
    end
    [ {
      name: name,
      time_zone: "America/Chicago",
      logo_url: logo,
      accent_color: accent || NEUTRAL_ACCENT,
      support_email: "support@example.com",
      email_sender_name: "#{name} via #{SchoolBrand.current.platform_name}"
    }, warnings ]
  end

  # A square mark: a file named *logo*, else *mark* or *icon*.
  def self.dir_logo(dir)
    return nil unless dir&.directory?

    files = dir.children.map { |path| path.basename.to_s }.select { |file| file.match?(LOGO_FILE) }.sort
    files.find { |file| file.match?(/logo/i) } || files.find { |file| file.match?(/mark|icon/i) }
  end

  def self.dir_accent(dir)
    return nil unless dir&.directory?

    text = dir.join("accent.txt")
    return text.read[/#\h{6}/] if text.file?

    json = dir.join("brand.json")
    json.file? ? JSON.parse(json.read).values_at("accent_color", "accent").compact.first : nil
  rescue JSON::ParserError
    nil
  end

  # Checks the configuration and then the live connection: the database the
  # server actually opened and the address it serves on. An inherited PGHOST,
  # PGHOSTADDR or service file can point a "local" config at another server;
  # inet_server_addr() is NULL only over a Unix socket.
  def self.check_target!(env: Rails.env, config: ActiveRecord::Base.connection_db_config, connection: nil)
    raise Refused.new("production", "Refusing to seed a demo school in production") if env.production?

    database = config.database.to_s
    host = config.configuration_hash[:host]
    unless database.match?(SAFE_DATABASE) && LOCAL_HOSTS.include?(host)
      raise Refused.new("unsafe_database", "Refusing to seed #{database.inspect} on #{host.inspect}; use a local csg_qa_* or hafa_*_* database")
    end

    connection ||= ActiveRecord::Base.connection
    live = connection.select_one("SELECT current_database() AS database, host(inet_server_addr()) AS address")
    unless live["database"].to_s.match?(SAFE_DATABASE) && LIVE_ADDRESSES.include?(live["address"])
      raise Refused.new("unsafe_connection", "Refusing: connected to #{live['database'].inspect} at #{live['address'].inspect}, not a local QA database")
    end
  end

  # members: { user => "student" | "instructor" | "admin" }, made active.
  def initialize(apply: false, confirm: nil, members: {})
    @apply = apply
    @confirm = confirm
    @members = members
  end

  def run
    self.class.check_target!
    if @apply && @confirm != CONFIRMATION
      raise Refused.new("confirmation_missing", "Applying needs CONFIRM=#{CONFIRMATION}")
    end

    school = School.find_by(slug: SLUG)
    attributes, warnings = self.class.brand
    plan = {
      status: school ? "would_update" : "would_create",
      slug: SLUG,
      attributes: attributes,
      warnings: warnings,
      members: @members.map { |user, role| { user_id: user.id, role: role } }
    }
    return plan unless @apply

    School.transaction do
      # The demo school must not take ID 1, which is reserved for CSG.
      CsgSchoolBootstrap.new(apply: true).run
      school ||= School.new(slug: SLUG)
      school.update!(attributes)
      @members.each do |user, role|
        membership = school.school_memberships.find_or_initialize_by(user: user)
        membership.update!(role: role, state: "active")
      end
    end
    plan.merge(status: plan[:status] == "would_create" ? "created" : "updated", school_id: school.id)
  end
end
