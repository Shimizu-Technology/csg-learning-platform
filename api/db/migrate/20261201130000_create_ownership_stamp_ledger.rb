# The durable record of the OK B legacy ownership stamp (schools:stamp_legacy_ownership).
#
# ownership_stamp_entries gets one row per stamped row, inserted in the same
# transaction as the stamp UPDATE, so a crash can never leave a committed
# stamp without its record. schools:unstamp_legacy_ownership RUN_ID=<run>
# reverses exactly the rows that run stamped and marks them unstamped.
#
# ownership_stamp_runs holds one row per stamp or unstamp apply. The partial
# unique index admits one running apply at a time without session-level
# advisory locks, which PgBouncer transaction pooling cannot hold.
#
# Additive only: two new tables, no change to existing tables.
class CreateOwnershipStampLedger < ActiveRecord::Migration[8.1]
  def up
    set_timeouts

    create_table :ownership_stamp_runs do |t|
      t.string :run_id, limit: 64, null: false
      t.string :kind, limit: 16, null: false
      t.string :status, limit: 16, null: false, default: "running"
      t.string :target_run_id, limit: 64
      t.string :release, limit: 64
      t.bigint :row_count, null: false, default: 0
      t.datetime :started_at, null: false
      t.datetime :finished_at
      t.timestamps
    end
    add_index :ownership_stamp_runs, :run_id, unique: true
    add_index :ownership_stamp_runs, "(1)", unique: true, where: "status = 'running'", name: "idx_ownership_stamp_runs_one_running"
    add_check_constraint :ownership_stamp_runs, "kind IN ('stamp', 'unstamp')", name: "chk_ownership_stamp_runs_kind"
    add_check_constraint :ownership_stamp_runs, "status IN ('running', 'finished', 'interrupted', 'abandoned')",
      name: "chk_ownership_stamp_runs_status"

    create_table :ownership_stamp_entries do |t|
      t.string :run_id, limit: 64, null: false
      t.string :table_name, limit: 63, null: false
      t.bigint :row_id, null: false
      t.string :key_columns, array: true, null: false, default: []
      t.datetime :stamped_at, null: false
      t.datetime :unstamped_at
      t.string :unstamped_by_run_id, limit: 64
    end
    add_index :ownership_stamp_entries, %i[run_id table_name row_id], unique: true,
      name: "idx_ownership_stamp_entries_run_table_row"
    add_index :ownership_stamp_entries, %i[table_name row_id], name: "idx_ownership_stamp_entries_table_row"
    add_foreign_key :ownership_stamp_entries, :ownership_stamp_runs, column: :run_id, primary_key: :run_id,
      name: "fk_ownership_stamp_entries_run"
  end

  def down
    set_timeouts
    # Hold off any in-flight batch so the checks below see its final state.
    execute "LOCK TABLE ownership_stamp_runs, ownership_stamp_entries IN ACCESS EXCLUSIVE MODE"
    if select_value("SELECT 1 FROM ownership_stamp_runs WHERE status = 'running' LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, "A stamp or unstamp run is still running"
    end
    if select_value("SELECT 1 FROM ownership_stamp_entries WHERE unstamped_at IS NULL LIMIT 1")
      raise ActiveRecord::IrreversibleMigration,
        "Stamped rows are still recorded; unstamp them or keep the ledger before rolling back"
    end

    drop_table :ownership_stamp_entries
    drop_table :ownership_stamp_runs
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
