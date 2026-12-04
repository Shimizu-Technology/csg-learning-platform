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

  private

  def validate(body, rules = {})
    template = CohortEmailTemplateVersion.new(subject: "Welcome", body: body, rules: CohortEmails::TemplateRules.normalize(rules))
    defaults = CohortEmails::SchoolDefaults.new({})
    CohortEmails::TemplateValidator.new(defaults).call(template).fetch(:validation_errors)
  end
end
