# School audit ledger (W5-AUDIT). Additive: one new table, no change to any
# existing table. Rows record who changed memberships, roles, invitations,
# settings, feature switches, policy and brand in one school.
class CreateSchoolAuditEvents < ActiveRecord::Migration[8.1]
  ACTOR_KINDS = %w[user platform_owner system].freeze

  def up
    set_timeouts
    create_table :school_audit_events do |t|
      t.bigint :school_id, null: false
      # Historical identifiers: no foreign keys, so the ledger outlives
      # deleted accounts, memberships and cohorts.
      t.bigint :actor_id
      t.string :actor_kind, null: false
      t.string :actor_label
      t.string :action, null: false
      t.string :subject_type, null: false
      t.bigint :subject_id
      t.jsonb :changeset, null: false, default: {}
      t.jsonb :details, null: false, default: {}
      t.string :request_id
      t.datetime :created_at, null: false
      t.check_constraint "actor_kind IN (#{ACTOR_KINDS.map { |kind| "'#{kind}'" }.join(', ')})",
        name: "school_audit_events_actor_kind_valid"
      t.check_constraint "actor_kind = 'system' OR actor_id IS NOT NULL",
        name: "school_audit_events_actor_present"
    end
    add_index :school_audit_events, [ :school_id, :created_at, :id ], name: "idx_school_audit_events_school_created"
    add_index :school_audit_events, [ :school_id, :action ], name: "idx_school_audit_events_school_action"
    add_foreign_key :school_audit_events, :schools, validate: false
  end

  def down
    set_timeouts
    # Block in-flight ledger writers before checking, so no row can commit
    # between the check and the drop.
    execute "LOCK TABLE school_audit_events IN ACCESS EXCLUSIVE MODE"
    if select_value("SELECT EXISTS (SELECT 1 FROM school_audit_events)")
      raise ActiveRecord::IrreversibleMigration, "Preserve school audit history before rolling back the ledger"
    end

    drop_table :school_audit_events
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
