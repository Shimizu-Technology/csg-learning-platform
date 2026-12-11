ENV["RAILS_ENV"] ||= "test"
# Tests must never inherit developer S3 credentials or make real object-storage calls.
ENV["AWS_S3_BUCKET"] = ""
ENV["AWS_ACCESS_KEY_ID"] = ""
ENV["AWS_SECRET_ACCESS_KEY"] = ""
require_relative "../config/environment"
require "rails/test_help"

class ActiveSupport::TestCase
  parallelize(workers: :number_of_processors)

  # Each example models an independent rate-limit window and warm maintenance state cache
  # so the first request in a test does not pay a one-off cache miss that skews query-count assertions.
  # Skip warming in DDL migration tests so setup does not register a prepared statement before clear_cache!.
  # The study helper is closed while its worrying-message text holds a
  # placeholder (StudyHelper::WorryingText.pending?). Tests run with a filled
  # stand-in; the tests of that gate clear it.
  WORRYING_TEXT_STAND_IN = StudyHelper::WorryingText::TEXT.sub(StudyHelper::WorryingText::CRISIS_LINE, "Test crisis line.")

  setup do
    StudyHelper::WorryingText.text = WORRYING_TEXT_STAND_IN
    ApiRateLimits::STORE.clear
    MaintenanceMode.reset_cache!
    MaintenanceMode.current unless @migration_test
  end
end

require_relative "support/non_transactional_test_cleanup"
require_relative "support/openapi_contract"

require_relative "support/pooler_migration_connections"
require_relative "support/purger_registry_snapshot"

# Keep the dedicated async fan-out deterministic; tests drain it explicitly.
AnnouncementFanoutJob.queue_adapter = :test
