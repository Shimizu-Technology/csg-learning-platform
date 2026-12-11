module StudyHelperEval
  # The checks that run before a run reads, builds or sends anything. It
  # prints the database the run would use, then refuses production, any
  # database that isn't on this machine, and any credential that isn't
  # evaluation configuration: the production model key, a second database
  # URL, the platform owner (a worrying conversation alerts them) and every
  # outbound alert channel. Everything it reads comes from the env it is
  # given, never the process's ENV behind it.
  module StartCheck
    class Refused < StandardError; end

    LOCAL_HOSTS = %w[localhost 127.0.0.1 ::1].freeze
    FORBIDDEN_ENV = %w[
      ANTHROPIC_API_KEY MIGRATION_DATABASE_URL PLATFORM_OWNER_USER_ID RESEND_API_KEY OPS_ALERT_EMAILS WEB_PUSH_PRIVATE_KEY EXPO_ACCESS_TOKEN
    ].freeze
    # A service file can point libpq anywhere, so the run refuses to use one.
    SERVICE_ENV = %w[PGSERVICE PGSERVICEFILE].freeze

    # host: the host or socket directory (nil is the default socket).
    # hostaddr: the numeric address libpq connects to instead, when set.
    Target = Data.define(:database, :host, :hostaddr, :environment) do
      def local? = [ host, hostaddr ].compact.all? { |value| local_value?(value) }

      def to_s
        place = host || "the local socket"
        place += " (address #{hostaddr})" if hostaddr
        "database #{database} on #{place} (#{environment})"
      end

      private

      # One host only: libpq reads a comma as a list of hosts to try.
      def local_value?(value) = !value.include?(",") && (value.start_with?("/") || LOCAL_HOSTS.include?(value))
    end

    module_function

    def run!(out: $stdout, env: ENV, rails_env: Rails.env, db_config: ActiveRecord::Base.connection_db_config.configuration_hash)
      target = target(db_config, env, rails_env)
      out.puts("Evaluation target: #{target}")
      if rails_env.to_s == "production" || env["AI_ENV_MODE"].to_s.strip.downcase == "production"
        raise Refused, "The study helper evaluation never runs in production."
      end

      services = SERVICE_ENV.select { |key| env[key].to_s.strip.present? }
      services << "service" if db_config.to_h.transform_keys(&:to_sym)[:service].present?
      raise Refused, "Unset #{services.join(', ')}: an evaluation run names its database directly." if services.any?
      raise Refused, "The study helper evaluation runs only against a database on this machine, not #{target}." unless target.local?

      present = FORBIDDEN_ENV.select { |key| env[key].to_s.strip.present? }
      raise Refused, "Set #{present.join(', ')} empty for an evaluation run: it uses evaluation configuration only." if present.any?

      target
    end

    # libpq falls back to PGHOST and PGHOSTADDR for what the config leaves
    # out, and connects to hostaddr when there is one.
    def target(db_config, env, rails_env)
      config = db_config.to_h.transform_keys(&:to_sym)
      host = config[:host].presence || env["PGHOST"].presence
      hostaddr = config[:hostaddr].presence || env["PGHOSTADDR"].presence
      Target.new(database: config[:database].to_s, host: host&.to_s, hostaddr: hostaddr&.to_s, environment: rails_env.to_s)
    end
  end
end
