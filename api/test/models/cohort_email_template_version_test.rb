require "test_helper"

class CohortEmailTemplateVersionTest < ActiveSupport::TestCase
  test "archives legacy rules while keeping the saved content immutable" do
    school = School.create!(name: "Template School", slug: "template-school", time_zone: "UTC")
    attributes = { school: school, template_key: "welcome", name: "Welcome", subject: "Hello", body: "Welcome to class." }
    version = CohortEmailTemplateVersion.create!(**attributes, version: 1)
    legacy_rules = version.rules.except("recipient_local_send_window")
    version.update_columns(rules: legacy_rules)
    version.reload

    assert_raises(ActiveRecord::RecordInvalid) { version.update!(body: "Edited copy") }
    assert_includes version.errors[:base], "Template versions are immutable. Save a new version to make changes."
    version.reload.archive!
    assert version.reload.archived_at?
    assert_equal legacy_rules, version.rules
    assert_equal "Welcome to class.", version.body
  end
end
