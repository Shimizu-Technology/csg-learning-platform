class ValidateCohortsClassTemplateForeignKey < ActiveRecord::Migration[8.1]
  def up
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"

    validate_foreign_key :cohorts, :class_templates, column: %i[school_id class_template_id]
  end

  def down
    # Intentional no-op: PostgreSQL cannot revert a validated foreign key back to
    # NOT VALID without dropping and recreating the constraint, and keeping the
    # constraint validated is safe for prior releases.
  end
end
