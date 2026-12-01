require "test_helper"
require "yaml"

# Fails closed controllers must not grow while the Wave 2 slices migrate them.
# See test/config/unmigrated_controllers_allowlist.yml.
class UnmigratedControllersRatchetTest < ActiveSupport::TestCase
  ALLOWLIST = YAML.safe_load_file(
    Rails.root.join("test/config/unmigrated_controllers_allowlist.yml"), freeze: true
  )
  UNMIGRATED = Array(ALLOWLIST.fetch("unmigrated")).freeze
  PUBLIC_EXCEPTIONS = (ALLOWLIST.fetch("public_exceptions") || {}).freeze
  # Each of these runs authenticate_user!, which calls authorize_school_request!.
  AUTH_FILTERS = %i[
    authenticate_user! require_admin! require_staff! require_student!
    require_staff_or_observer_read! require_admin_or_observer_read! require_platform_owner!
  ].freeze

  setup do
    Rails.autoloaders.main.eager_load_dir(Rails.root.join("app/controllers/api"))
  end

  test "no authenticated controller is newly unmigrated" do
    unexpected = authenticated_unmigrated - UNMIGRATED
    assert_empty unexpected,
      "Declare school_access (:required, :optional or :account) for: #{unexpected.sort.join(', ')}. " \
      "The default :unmigrated fails closed for every school under activation."
  end

  test "migrated controllers leave the allowlist" do
    stale = UNMIGRATED - authenticated_unmigrated
    assert_empty stale,
      "Remove migrated or deleted controllers from unmigrated_controllers_allowlist.yml: #{stale.sort.join(', ')}"
  end

  test "public controllers are listed with a reason" do
    exceptions = PUBLIC_EXCEPTIONS
    unlisted = public_controllers - exceptions.keys
    assert_empty unlisted,
      "Add these controllers to public_exceptions with a reason, or authenticate them: #{unlisted.sort.join(', ')}"

    stale = exceptions.keys - public_controllers
    assert_empty stale, "Remove stale public_exceptions entries: #{stale.sort.join(', ')}"
    exceptions.each { |path, reason| assert reason.to_s.strip.present?, "Missing reason for #{path}" }
  end

  private

  def api_controllers
    ActionController::API.descendants.select { |klass| klass.name&.start_with?("Api::") && !klass.abstract? }
  end

  def authenticated?(klass)
    klass._process_action_callbacks.any? { |callback| callback.kind == :before && AUTH_FILTERS.include?(callback.filter) }
  end

  def school_unmigrated?(klass)
    klass <= ApplicationController && klass.school_access == :unmigrated
  end

  def authenticated_unmigrated
    api_controllers.select { |klass| school_unmigrated?(klass) && authenticated?(klass) }.map(&:controller_path)
  end

  def public_controllers
    api_controllers.reject { |klass| klass <= ApplicationController && authenticated?(klass) }
      .select { |klass| !(klass <= ApplicationController) || school_unmigrated?(klass) }
      .map(&:controller_path)
  end
end
