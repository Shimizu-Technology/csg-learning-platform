class CreateCohortEmailRoleAssignments < ActiveRecord::Migration[8.1]
  def up
    set_timeouts

    create_table :cohort_email_role_assignments do |t|
      t.bigint :school_id, null: false
      t.bigint :cohort_id, null: false
      t.string :role_key, limit: 80, null: false
      t.bigint :staff_user_id, null: false
      t.string :title_override, limit: 120
      t.timestamps

      t.check_constraint "btrim(role_key) <> '' AND role_key <> 'school'", name: "chk_cohort_email_role_assignments_person_role"
      t.index [ :school_id, :cohort_id, :role_key ], unique: true, name: "idx_cohort_email_role_assignments_cohort_role"
      t.index [ :school_id, :staff_user_id ], name: "idx_cohort_email_role_assignments_school_staff"
      t.index :staff_user_id, name: "idx_cohort_email_role_assignments_staff_user"
    end

    add_foreign_key :cohort_email_role_assignments, :schools, name: "fk_cohort_email_role_assignments_school"
    add_foreign_key :cohort_email_role_assignments, :cohorts, column: [ :school_id, :cohort_id ],
      primary_key: [ :school_id, :id ], on_delete: :cascade, name: "fk_cohort_email_role_assignments_cohort_school"
    add_foreign_key :cohort_email_role_assignments, :users, column: :staff_user_id,
      on_delete: :cascade, name: "fk_cohort_email_role_assignments_staff_user"
    add_foreign_key :cohort_email_role_assignments, :school_memberships, column: [ :school_id, :staff_user_id ],
      primary_key: [ :school_id, :user_id ], on_delete: :cascade, name: "fk_cohort_email_role_assignments_staff_membership"
  end

  def down
    set_timeouts
    drop_table :cohort_email_role_assignments
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
