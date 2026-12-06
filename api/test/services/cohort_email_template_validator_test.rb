require "test_helper"

class CohortEmailTemplateValidatorTest < ActiveSupport::TestCase
  test "bare markers are uppercase while bracketed markers are case insensitive" do
    assert_empty validate("Cierra todo el lunes")
    [ "TODO: confirm date", "TBD", "[todo: confirm date]", "[Placeholder]" ].each do |text|
      assert_equal [ [ "body", "draft_placeholder" ] ], validate(text).map { |error| error.values_at(:path, :code) }
    end
  end

  test "scans variant copy only while the variant is enabled" do
    variant = { "key" => "started", "enabled" => false, "progress_filter" => "started", "category" => "optional",
      "subject" => "TODO", "body" => "{missing_field} {completed_lessons_count}" }
    audience = { "students" => false, "staff" => true, "include_pending_students" => false }

    assert_empty validate("Welcome.", "variants" => [ variant ], "audience" => audience)
    errors = validate("Welcome.", "variants" => [ variant.merge("enabled" => true) ], "audience" => audience)
    assert_equal [
      [ "variants.started.subject", "draft_placeholder" ],
      [ "variants.started.body", "unknown_field" ],
      [ "rules.audience", "progress_requires_students" ]
    ], errors.map { |error| error.values_at(:path, :code) }
  end

  test "meeting destinations are blocked by the validator, resources and class-template copy" do
    destinations = %w[zoom.us/j/123 zoom.com/s/123 zoomgov.com/my/class meet.google.com/room
      teams.microsoft.com/l/meetup-join teams.live.com/meet/123 webex.com/meet/class webex.com/join/class whereby.com/class]
    resources = CohortEmails::ConfigurationOptions.new(Cohort.new)
    destinations.each do |destination|
      assert_equal [ "raw_meeting_link" ], validate("Join #{destination}").pluck(:code)
      assert_not resources.public_resource_url?("https://#{destination}")
      assert_equal "Join", ClassTemplateDefaults.strip_links("Join #{destination}")
    end
  end

  test "first_course_open access help warns for sign_in_link without blocking valid templates" do
    rules = {
      "trigger" => { "kind" => "personal_start", "event" => "first_course_open", "offset_days" => 2 },
      "audience" => { "students" => true, "staff" => false, "include_pending_students" => false }
    }
    result = validate_result("Need help signing in? {sign_in_link}", rules)
    assert_empty result.fetch(:validation_errors)
    assert_equal [ "first_open_access_help" ], result.fetch(:warnings).pluck(:code)

    purchase_result = validate_result("Need help signing in? {sign_in_link}", rules.merge(
      "trigger" => { "kind" => "personal_start", "event" => "purchase_fulfillment", "offset_days" => 2 }
    ))
    assert_empty purchase_result.fetch(:validation_errors)
    assert_empty purchase_result.fetch(:warnings)
  end

  private

  def validate(body, rules = {})
    validate_result(body, rules).fetch(:validation_errors)
  end

  def validate_result(body, rules = {})
    template = CohortEmailTemplateVersion.new(subject: "Welcome", body: body, rules: CohortEmails::TemplateRules.normalize(rules))
    defaults = CohortEmails::SchoolDefaults.new({})
    CohortEmails::TemplateValidator.new(defaults).call(template)
  end
end
