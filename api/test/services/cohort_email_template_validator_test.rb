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
    students = { "students" => true, "staff" => false, "include_pending_students" => false }

    assert_empty validate("Welcome.", "variants" => [ variant ], "audience" => students)
    errors = validate("Welcome.", "variants" => [ variant.merge("enabled" => true) ], "audience" => students)
    assert_equal [
      [ "variants.started.subject", "draft_placeholder" ],
      [ "variants.started.body", "unknown_field" ]
    ], errors.map { |error| error.values_at(:path, :code) }

    # A turned-off variant still skips its group, so it needs a student audience too.
    staff_only = students.merge("students" => false, "staff" => true)
    assert_equal [ [ "rules.audience", "progress_requires_students" ] ],
      validate("Welcome.", "variants" => [ variant ], "audience" => staff_only).map { |error| error.values_at(:path, :code) }
  end

  test "staff in a progress-chosen audience are an incompatible option, not a silent skip" do
    variant = { "key" => "great_start", "enabled" => false, "progress_filter" => "started", "category" => "optional",
      "subject" => "Great start", "body" => "Keep going." }
    both = { "students" => true, "staff" => true, "include_pending_students" => false }
    [ { "variants" => [ variant ] }, { "audience" => both.merge("progress_filter" => "not_started") } ].each do |rules|
      errors = validate("Welcome.", { "audience" => both }.merge(rules))
      assert_equal [ [ "rules.audience", "progress_excludes_staff" ] ], errors.map { |error| error.values_at(:path, :code) }
    end
    assert_empty validate("Welcome.", "audience" => both)
    assert_empty validate("Released {released_lessons_count}.", "audience" => both, "fields" => { "released_lessons_count" => "some" })
  end

  test "event-trigger templates reject staff audience selection while fixed and manual triggers allow it" do
    both = { "students" => true, "staff" => true, "include_pending_students" => false }
    staff_only = { "students" => false, "staff" => true, "include_pending_students" => false }

    [
      { "kind" => "personal_start", "event" => "purchase_fulfillment", "offset_days" => 3 },
      { "kind" => "personal_start", "event" => "first_course_open", "offset_days" => 3 },
      { "kind" => "first_enrollment" },
      { "kind" => "certificate_issued" }
    ].each do |trigger|
      [ both, staff_only ].each do |audience|
        errors = validate("Welcome.", "trigger" => trigger, "audience" => audience)
        assert_equal [ [ "rules.audience", "event_trigger_excludes_staff" ] ],
          errors.map { |error| error.values_at(:path, :code) },
          "Expected event_trigger_excludes_staff for #{trigger.inspect} with #{audience.inspect}"
      end

      assert_empty validate("Welcome.", "trigger" => trigger,
        "audience" => { "students" => true, "staff" => false, "include_pending_students" => false })
    end

    [
      { "kind" => "manual" },
      { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 0 }
    ].each do |trigger|
      [ both, staff_only ].each do |audience|
        assert_empty validate("Welcome.", "trigger" => trigger, "audience" => audience)
      end
    end
  end

  test "progress follow-up access help warns when it waits for the first course open" do
    rules = {
      "trigger" => { "kind" => "personal_start", "event" => "first_course_open", "offset_days" => 3 },
      "audience" => { "students" => true, "staff" => false, "include_pending_students" => false },
      "variants" => [ { "key" => "great_start", "enabled" => true, "progress_filter" => "started", "category" => "optional",
        "subject" => "Great start", "body" => "Keep going." } ]
    }
    assert_equal [ "first_open_access_help" ], validate_result("We have not seen your first lesson yet.", rules).fetch(:warnings).pluck(:code)

    encouragement_only = rules.merge("audience" => rules.fetch("audience").merge("progress_filter" => "started"))
    assert_empty validate_result("Keep going.", encouragement_only).fetch(:warnings)
  end

  test "the first-open warning follows the copy a learner without work would get" do
    rules = {
      "trigger" => { "kind" => "personal_start", "event" => "first_course_open", "offset_days" => 3 },
      "audience" => { "students" => true, "staff" => false, "include_pending_students" => false }
    }
    help = { "key" => "access_help", "progress_filter" => "not_started", "category" => "required_logistics",
      "subject" => "Need help", "body" => "We can help." }
    behind = { "progress_filter" => "below_threshold", "threshold_percent" => 50 }
    warnings = lambda do |audience, variants|
      validate_result("Keep going.", rules.merge("audience" => rules.fetch("audience").merge(audience), "variants" => variants))
        .fetch(:warnings).pluck(:code)
    end

    assert_equal [ "first_open_access_help" ], warnings.call(behind, [ help.merge("enabled" => true) ])
    assert_empty warnings.call(behind, [ help.merge("enabled" => false) ])
    assert_empty warnings.call(behind, [])
    assert_equal [ "first_open_access_help" ], warnings.call({ "progress_filter" => "not_started" }, [])
    assert_empty warnings.call({ "progress_filter" => "not_started" }, [ help.merge("enabled" => false) ])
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
