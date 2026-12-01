class AddObserverMembershipAndAccessAudits < ActiveRecord::Migration[8.1]
  LEGACY_ROLE_CHECK = "role IN ('student', 'instructor', 'admin')".freeze
  OBSERVER_ROLE_CHECK = "role IN ('student', 'instructor', 'admin', 'observer')".freeze
  ROLE_CONSTRAINT = "school_memberships_role_valid".freeze

  def up
    set_timeouts
    add_check_constraint :school_memberships, OBSERVER_ROLE_CHECK, name: "school_memberships_observer_role_valid", validate: false
    remove_check_constraint :school_memberships, name: ROLE_CONSTRAINT

    create_table :school_access_audits do |t|
      # Historical identifiers survive deletion of the source records.
      t.references :actor, null: false
      t.references :school, null: false
      t.bigint :cohort_id, null: false
      t.references :actor_reference
      t.references :cohort_reference
      t.string :export_kind, null: false
      t.integer :row_count, null: false
      t.string :request_id, null: false
      t.datetime :created_at, null: false
      t.check_constraint "row_count >= 0", name: "school_access_audits_nonnegative_row_count"
    end
    add_foreign_key :school_access_audits, :schools, validate: false
    add_foreign_key :school_access_audits, :users, column: :actor_reference_id, validate: false, on_delete: :nullify
    add_foreign_key :school_access_audits, :cohorts, column: :cohort_reference_id, validate: false, on_delete: :nullify
  end

  def down
    set_timeouts
    if select_value("SELECT EXISTS (SELECT 1 FROM school_memberships WHERE role = 'observer')")
      raise ActiveRecord::IrreversibleMigration, "Remove observer memberships before rolling back observer access"
    end
    if select_value("SELECT EXISTS (SELECT 1 FROM school_access_audits)")
      raise ActiveRecord::IrreversibleMigration, "Preserve school access audit history"
    end

    drop_table :school_access_audits
    add_check_constraint :school_memberships, LEGACY_ROLE_CHECK, name: ROLE_CONSTRAINT, validate: false
    remove_check_constraint :school_memberships, name: "school_memberships_observer_role_valid"
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
