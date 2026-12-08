module StudyHelperEval
  # The checks that run before a run reads, builds or sends anything. It
  # prints the database the run would use, then refuses production, any
  # database that isn't on this machine, and any credential that isn't
  # evaluation configuration: the production model key and every outbound
  # alert channel (a worrying conversation records an alert like any other).
  module StartCheck
    class Refused < StandardError; end

    LOCAL_HOSTS = %w[localhost 127.0.0.1 ::1].freeze
    FORBIDDEN_ENV = %w[ANTHROPIC_API_KEY RESEND_API_KEY OPS_ALERT_EMAILS WEB_PUSH_PRIVATE_KEY EXPO_ACCESS_TOKEN].freeze

    # host nil is the default socket; a host starting with / is a socket
    # directory.
    Target = Data.define(:database, :host, :environment) do
      def local? = host.nil? || host.start_with?("/") || LOCAL_HOSTS.include?(host)
      def to_s = "database #{database} on #{host || 'the local socket'} (#{environment})"
    end

    module_function

    def run!(out: $stdout, env: ENV, rails_env: Rails.env, db_config: ActiveRecord::Base.connection_db_config.configuration_hash)
      target = target(db_config, env, rails_env)
      out.puts("Evaluation target: #{target}")
      if rails_env.to_s == "production" || Ai::AnthropicClient.production_environment?
        raise Refused, "The study helper evaluation never runs in production."
      end
      raise Refused, "The study helper evaluation runs only against a database on this machine, not #{target.host}." unless target.local?

      present = FORBIDDEN_ENV.select { |key| env[key].to_s.strip.present? }
      raise Refused, "Set #{present.join(', ')} empty for an evaluation run: it uses evaluation configuration only." if present.any?

      target
    end

    # libpq falls back to PGHOST when the config names no host, so that
    # counts too.
    def target(db_config, env, rails_env)
      config = db_config.to_h.transform_keys(&:to_sym)
      host = config[:hostaddr].presence || config[:host].presence || env["PGHOST"].presence
      Target.new(database: config[:database].to_s, host: host&.to_s, environment: rails_env.to_s)
    end
  end
end
