class CreateCohortEmailDispatchControls < ActiveRecord::Migration[8.1]
  def up
    set_timeouts

    create_table :cohort_email_dispatch_controls do |t|
      t.bigint :school_id, null: false
      t.bigint :cohort_id, null: false
      t.datetime :paused_at
      t.bigint :paused_by_id
      t.timestamps

      t.index [ :school_id, :cohort_id ], unique: true, name: "idx_cohort_email_dispatch_controls_school_cohort"
      t.index :paused_by_id, where: "paused_by_id IS NOT NULL", name: "idx_cohort_email_dispatch_controls_paused_by"
    end

    add_foreign_key :cohort_email_dispatch_controls, :schools, name: "fk_cohort_email_dispatch_controls_school"
    add_foreign_key :cohort_email_dispatch_controls, :cohorts, column: [ :school_id, :cohort_id ],
      primary_key: [ :school_id, :id ], on_delete: :cascade, name: "fk_cohort_email_dispatch_controls_cohort_school"
    add_foreign_key :cohort_email_dispatch_controls, :users, column: :paused_by_id,
      on_delete: :restrict, name: "fk_cohort_email_dispatch_controls_paused_by"
  end

  def down
    set_timeouts

    drop_table :cohort_email_dispatch_controls
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
