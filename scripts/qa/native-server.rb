# API server for scripts/qa/native-fixture. Wraps the QA harness server with:
# - the fixture's development Clerk JWKS, fetched once by the launcher, because
#   boot.rb blocks every non-loopback HTTP call from Rails;
# - an in-process ActionCable adapter so native presence works;
# - Rails and ActionCable logs on stdout (.qa-local/native/api.log), where the
#   PresenceChannel subscription lines appear.
require "json"
state = JSON.parse(File.read(ENV.fetch("NATIVE_QA_STATE")))
ENV["QA_ASYNC_CABLE"] = "1"
require_relative "boot"

issuer = ClerkEnvironment.normalize_issuer(state.fetch("issuer"))
abort "Issuer must match the server's development issuer" unless issuer == ClerkEnvironment.normalize_issuer(ENV.fetch("CLERK_DEVELOPMENT_ISSUER"))
abort "Native QA never trusts a production Clerk issuer" if ENV.keys.any? { |key| key.start_with?("CLERK_PRODUCTION_") }
jwks = state.fetch("jwks").freeze
ClerkAuth.singleton_class.prepend(Module.new do
  private

  define_method(:fetch_jwks) { |environment| environment.issuer == issuer ? jwks : nil }
end)

logger = ActiveSupport::TaggedLogging.new(ActiveSupport::Logger.new($stdout))
logger.level = :info
$stdout.sync = true
Rails.logger = logger
ActiveRecord::Base.logger = nil
# Debug level for Cable only: it logs each subscription confirmation or rejection.
cable_logger = ActiveSupport::TaggedLogging.new(ActiveSupport::Logger.new($stdout))
cable_logger.level = :debug
ActionCable.server.config.logger = cable_logger
ActionController::Base.logger = logger
logger.info("[NativeQA] issuer=#{issuer} mode=#{state.fetch('mode')} active_school_slugs=#{ENV.fetch('ACTIVE_SCHOOL_SLUGS', '')}")

load File.expand_path("server.rb", __dir__)
