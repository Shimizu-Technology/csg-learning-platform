require "test_helper"
require Rails.root.join("db/migrate/20261204030100_create_class_templates").to_s
require Rails.root.join("db/migrate/20261204152000_validate_cohorts_class_template_foreign_key").to_s

class ValidateCohortsClassTemplateForeignKeyTest < ActiveSupport::TestCase
  test "up validates the composite class template foreign key with transactional timeouts and down is a no-op" do
    connection = ActiveRecord::Base.connection
    assert_equal true, fk_validated?(connection)

    create_migration = CreateClassTemplates.new.tap { |m| m.verbose = false }
    create_migration.migrate(:down)
    create_migration.migrate(:up)
    assert_equal false, fk_validated?(connection)

    connection.execute("SET LOCAL lock_timeout = '8s'")
    connection.execute("SET LOCAL statement_timeout = '1min'")

    migration = ValidateCohortsClassTemplateForeignKey.new.tap { |m| m.verbose = false }
    migration.migrate(:up)

    assert_equal "2s", connection.select_value("SHOW lock_timeout")
    assert_equal "30s", connection.select_value("SHOW statement_timeout")
    assert_equal true, fk_validated?(connection)

    migration.migrate(:down)
    assert_equal true, fk_validated?(connection)
  end

  test "validated foreign key rejects a cohort referencing a class template from another school" do
    school_a = School.create!(name: "School A", slug: "fk-school-a", time_zone: "UTC")
    school_b = School.create!(name: "School B", slug: "fk-school-b", time_zone: "UTC")
    creator = User.create!(clerk_id: "fk_template_creator", email: "fk-creator@example.test", role: :admin)
    curriculum_a = Curriculum.create!(school_id: school_a.id, name: "Curriculum A", status: :active)
    curriculum_b = Curriculum.create!(school_id: school_b.id, name: "Curriculum B", status: :active)

    template_a = ClassTemplate.create!(
      school: school_a,
      curriculum: curriculum_a,
      created_by: creator,
      template_key: "tpl-a",
      name: "Template A",
      version: 1,
      defaults: {}
    )

    cohort_a = Cohort.create!(
      school_id: school_a.id,
      curriculum: curriculum_a,
      name: "Cohort A",
      cohort_type: :bootcamp,
      start_date: Date.new(2027, 1, 10),
      status: :upcoming
    )
    cohort_b = Cohort.create!(
      school_id: school_b.id,
      curriculum: curriculum_b,
      name: "Cohort B",
      cohort_type: :bootcamp,
      start_date: Date.new(2027, 1, 10),
      status: :upcoming
    )

    cohort_a.update_columns(class_template_id: template_a.id)
    assert_equal template_a.id, cohort_a.reload.class_template_id

    assert_raises(ActiveRecord::InvalidForeignKey) do
      ActiveRecord::Base.transaction(requires_new: true) do
        cohort_b.update_columns(class_template_id: template_a.id)
      end
    end
  end

  private

  def fk_validated?(connection)
    fk = connection.foreign_keys(:cohorts).find do |key|
      key.to_table == "class_templates" && Array(key.column) == %w[school_id class_template_id]
    end
    assert_not_nil fk, "expected composite foreign key from cohorts to class_templates"

    connection.select_value(<<~SQL)
      SELECT convalidated
      FROM pg_constraint
      WHERE conrelid = 'cohorts'::regclass
        AND conname = #{connection.quote(fk.name)}
    SQL
  end
end
