class CreateClassTemplates < ActiveRecord::Migration[8.1]
  def up
    set_timeouts

    create_table :class_templates do |t|
      t.references :school, null: false, foreign_key: true, index: false
      t.references :curriculum, null: false
      t.references :created_by, null: false, foreign_key: { to_table: :users }
      t.string :template_key, null: false, limit: 36
      t.string :name, null: false, limit: 120
      t.integer :version, null: false
      t.jsonb :defaults, null: false
      t.datetime :archived_at
      t.timestamps
      t.index [ :school_id, :id ], unique: true
      t.index [ :school_id, :template_key, :version ], unique: true
      t.check_constraint "version > 0", name: "class_template_version_positive"
      t.check_constraint "jsonb_typeof(defaults) = 'object'", name: "class_template_defaults_object"
    end
    add_foreign_key :class_templates, :curricula, column: %i[school_id curriculum_id], primary_key: %i[school_id id]

    add_reference :cohorts, :class_template
    add_column :cohorts, :class_setup_snapshot, :jsonb
    add_check_constraint :cohorts, "class_template_id IS NULL OR school_id IS NOT NULL", name: "class_template_cohort_school_required"
    add_foreign_key :cohorts, :class_templates, column: %i[school_id class_template_id], primary_key: %i[school_id id], validate: false

    create_table :cohort_setup_session_drafts do |t|
      t.references :school, null: false, foreign_key: true, index: false
      t.references :cohort, null: false
      t.references :created_by, null: false, foreign_key: { to_table: :users }
      t.references :activated_event, foreign_key: { to_table: :office_hours, on_delete: :nullify }, index: { unique: true }
      t.string :event_kind, null: false
      t.string :title, null: false, limit: 120
      t.text :description
      t.datetime :starts_at
      t.datetime :ends_at
      t.string :recurrence, null: false
      t.timestamps
      t.check_constraint "event_kind IN ('live_class', 'office_hours')", name: "cohort_setup_session_kind"
      t.check_constraint "recurrence IN ('once', 'weekly')", name: "cohort_setup_session_recurrence"
      t.check_constraint "(starts_at IS NULL AND ends_at IS NULL) OR (starts_at IS NOT NULL AND ends_at IS NOT NULL AND ends_at > starts_at)",
        name: "cohort_setup_session_times"
    end
    add_foreign_key :cohort_setup_session_drafts, :cohorts, column: %i[school_id cohort_id], primary_key: %i[school_id id], on_delete: :cascade
  end

  def down
    set_timeouts

    drop_table :cohort_setup_session_drafts
    remove_foreign_key :cohorts, :class_templates, column: %i[school_id class_template_id]
    remove_check_constraint :cohorts, name: "class_template_cohort_school_required"
    remove_column :cohorts, :class_setup_snapshot
    remove_reference :cohorts, :class_template
    drop_table :class_templates
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
