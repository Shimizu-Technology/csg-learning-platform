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

  private

  def validate(body, rules = {})
    template = CohortEmailTemplateVersion.new(subject: "Welcome", body: body, rules: CohortEmails::TemplateRules.normalize(rules))
    defaults = CohortEmails::SchoolDefaults.new({})
    CohortEmails::TemplateValidator.new(defaults).call(template).fetch(:validation_errors)
  end
end
