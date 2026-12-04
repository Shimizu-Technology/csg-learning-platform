class CreateCohortEmailTemplateVersions < ActiveRecord::Migration[8.1]
  def up
    set_timeouts

    create_table :cohort_email_template_versions do |t|
      t.bigint :school_id, null: false
      t.bigint :cohort_id
      t.string :template_key, limit: 80, null: false
      t.integer :version, null: false
      t.string :name, limit: 120, null: false
      t.string :subject, limit: 300, null: false
      t.text :body, null: false
      t.jsonb :rules, default: {}, null: false
      t.bigint :created_by_id
      t.datetime :archived_at
      t.timestamps

      t.index [ :school_id, :id ], unique: true, name: "idx_cohort_email_tmpl_school_id_id"
      t.index [ :school_id, :template_key, :version ], unique: true,
        where: "cohort_id IS NULL", name: "idx_cohort_email_tmpl_library_version"
      t.index [ :school_id, :cohort_id, :template_key, :version ], unique: true,
        where: "cohort_id IS NOT NULL", name: "idx_cohort_email_tmpl_cohort_version"
      t.index [ :school_id, :cohort_id, :template_key ], where: "archived_at IS NULL",
        name: "idx_cohort_email_tmpl_school_cohort_active"
      t.index :created_by_id, where: "created_by_id IS NOT NULL", name: "idx_cohort_email_tmpl_created_by"

      t.check_constraint "template_key ~ '^[a-z0-9][a-z0-9_-]{0,79}$'", name: "chk_cohort_email_tmpl_key"
      t.check_constraint "version > 0", name: "chk_cohort_email_tmpl_version"
      %w[name subject body].each do |column|
        t.check_constraint "btrim(#{column}) <> ''", name: "chk_cohort_email_tmpl_#{column}"
      end
      t.check_constraint "jsonb_typeof(rules) = 'object'", name: "chk_cohort_email_tmpl_rules"
    end

    add_foreign_key :cohort_email_template_versions, :schools, name: "fk_cohort_email_template_versions_school"
    add_foreign_key :cohort_email_template_versions, :cohorts, column: [ :school_id, :cohort_id ],
      primary_key: [ :school_id, :id ], on_delete: :cascade, name: "fk_cohort_email_template_versions_cohort_school"
    add_foreign_key :cohort_email_template_versions, :users, column: :created_by_id, on_delete: :nullify,
      name: "fk_cohort_email_template_versions_created_by"

    # Membership deletion removes attribution while preserving the owning school.
    execute <<~SQL
      ALTER TABLE cohort_email_template_versions
        ADD CONSTRAINT fk_cohort_email_template_versions_created_by_membership
        FOREIGN KEY (school_id, created_by_id) REFERENCES school_memberships (school_id, user_id)
        ON DELETE SET NULL (created_by_id)
    SQL
  end

  def down
    set_timeouts
    drop_table :cohort_email_template_versions
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
