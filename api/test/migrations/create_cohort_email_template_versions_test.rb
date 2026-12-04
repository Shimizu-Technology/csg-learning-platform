require "test_helper"
require Rails.root.join("db/migrate/20261204010200_create_cohort_email_template_versions").to_s
require Rails.root.join("db/migrate/20261205050000_create_cohort_email_occurrences").to_s
require Rails.root.join("db/migrate/20261205060000_create_cohort_email_recipient_deliveries").to_s
require Rails.root.join("db/migrate/20261205070000_create_cohort_email_attention_items").to_s

class CreateCohortEmailTemplateVersionsTest < ActiveSupport::TestCase
  test "up and down apply transactional timeouts and restore the table" do
    migration = CreateCohortEmailTemplateVersions.new
    connection = ActiveRecord::Base.connection
    assert connection.table_exists?(:cohort_email_template_versions)

    # Occurrences reference template versions and are themselves protected by delivery history and attention items.
    dependents = [ CreateCohortEmailAttentionItems.new, CreateCohortEmailRecipientDeliveries.new, CreateCohortEmailOccurrences.new ]
    dependents.each { |dependent| dependent.migrate(:down) }

    { down: false, up: true }.each do |direction, table_exists|
      connection.execute("SET LOCAL lock_timeout = '8s'")
      connection.execute("SET LOCAL statement_timeout = '1min'")
      migration.migrate(direction)

      assert_equal "2s", connection.select_value("SHOW lock_timeout")
      assert_equal "30s", connection.select_value("SHOW statement_timeout")
      assert_equal table_exists, connection.table_exists?(:cohort_email_template_versions)
    end

    dependents.reverse_each { |dependent| dependent.migrate(:up) }
  end

  test "deleting a school membership clears author attribution and preserves school ownership" do
    school = School.create!(name: "School", slug: "sample-school", time_zone: "UTC")
    author = User.create!(clerk_id: "author_fixture", email: "author@example.test", role: :admin)
    membership = SchoolMembership.create!(school: school, user: author, role: :admin, state: :active)
    version = CohortEmailTemplateVersion.create!(school: school, created_by: author, template_key: "sample",
      version: 1, name: "Sample", subject: "Welcome", body: "Welcome.")
    refute version.update(subject: "Changed")

    membership.delete

    version.reload
    assert_equal school.id, version.school_id
    assert_nil version.created_by_id
    assert_equal "Welcome", version.subject
  end
end
