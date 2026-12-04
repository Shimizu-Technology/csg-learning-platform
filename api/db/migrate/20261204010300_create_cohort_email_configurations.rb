class CreateCohortEmailConfigurations < ActiveRecord::Migration[8.1]
  def up
    set_timeouts

    create_table :cohort_email_configurations do |t|
      t.bigint :school_id, null: false
      t.bigint :cohort_id, null: false
      t.jsonb :phase_bindings, default: {}, null: false
      t.text :class_schedule_override
      t.jsonb :approved_resource_links, default: [], null: false
      t.jsonb :field_alias_bindings, default: {}, null: false
      t.jsonb :sequence_overrides, default: {}, null: false
      t.jsonb :send_window_override, default: {}, null: false
      t.timestamps

      t.index [ :school_id, :cohort_id ], unique: true, name: "idx_cohort_email_configurations_school_cohort"
    end

    add_foreign_key :cohort_email_configurations, :schools, name: "fk_cohort_email_configurations_school"
    add_foreign_key :cohort_email_configurations, :cohorts, column: [ :school_id, :cohort_id ],
      primary_key: [ :school_id, :id ], on_delete: :cascade, name: "fk_cohort_email_configurations_cohort_school"
  end

  def down
    set_timeouts
    drop_table :cohort_email_configurations
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
