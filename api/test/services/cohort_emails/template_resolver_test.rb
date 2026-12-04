require "test_helper"

class CohortEmails::TemplateResolverTest < ActiveSupport::TestCase
  setup do
    school = School.create!(name: "Template School", slug: "template-school", time_zone: "America/Chicago")
    curriculum = Curriculum.create!(school_id: school.id, name: "Template curriculum")
    cohort = Cohort.create!(school_id: school.id, curriculum: curriculum, name: "Template cohort", start_date: Date.new(2026, 12, 7))
    @configuration = CohortEmailConfiguration.create!(cohort: cohort, school: school)
    @template = CohortEmailTemplateVersion.create!(school: school, template_key: "welcome",
      name: "Welcome", version: 1, subject: "Hello", body: "Welcome to class.")
    @entry = { "key" => "welcome", "template_key" => "welcome", "template_version_id" => @template.id, "variant_overrides" => {} }
    setting = SchoolSetting.create!(school_id: school.id, cohort_email_defaults: { "sequence" => [ @entry ] })
    @resolver = CohortEmails::TemplateResolver.new(cohort, setting: setting, configuration: @configuration)
  end

  test "default overrides inherit but an explicitly empty custom sequence stays empty" do
    assert_equal({ "mode" => "inherit", "entries" => [ @entry ], "omitted_keys" => [] }, @resolver.sequence)
    custom = { "mode" => "custom", "entries" => [], "omitted_keys" => [] }
    @configuration.update!(sequence_overrides: custom)
    assert_equal custom, @resolver.sequence
  end

  test "configuration validates the shape of nonempty sequence overrides" do
    invalid_overrides = [
      [], { "mode" => "inherit" }, { "mode" => "custom", "entries" => {}, "omitted_keys" => [] },
      { "mode" => "custom", "entries" => [ @entry.except("template_version_id") ], "omitted_keys" => [] },
      { "mode" => "inherit", "entries" => [ @entry ], "omitted_keys" => [ @entry.fetch("key") ] },
      { "mode" => "custom", "entries" => [ @entry.merge("variant_overrides" => { "started" => "on" }) ], "omitted_keys" => [] }
    ]
    invalid_overrides.each do |overrides|
      @configuration.sequence_overrides = overrides
      assert_not @configuration.valid?, overrides.inspect
      assert @configuration.errors[:sequence_overrides].any?
    end
  end
end
