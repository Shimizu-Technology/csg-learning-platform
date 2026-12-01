require "test_helper"
require Rails.root.join("db/migrate/20261201130000_create_ownership_stamp_ledger").to_s

class CreateOwnershipStampLedgerTest < ActiveSupport::TestCase
  test "round trip creates the ledger, admits one running apply, and refuses to drop live records" do
    migration = CreateOwnershipStampLedger.new
    migration.verbose = false
    connection = ActiveRecord::Base.connection
    migration.migrate(:down)
    assert_not OwnershipStampLedger.ready?(connection)
    migration.migrate(:up)
    [ OwnershipStampRun, OwnershipStampEntry ].each(&:reset_column_information)
    assert OwnershipStampLedger.ready?(connection)

    OwnershipStampLedger.start!(connection, run_id: "run-a", kind: "stamp")
    assert_raises(OwnershipStampLedger::Refused) { OwnershipStampLedger.start!(connection, run_id: "run-b", kind: "stamp") }
    OwnershipStampLedger.finish!(connection, run_id: "run-a", status: "finished", row_count: 1)
    OwnershipStampLedger.start!(connection, run_id: "run-b", kind: "unstamp", target_run_id: "run-a")

    error = assert_raises(ActiveRecord::IrreversibleMigration) { migration.migrate(:down) }
    assert_match(/still running/, error.message)
    OwnershipStampLedger.finish!(connection, run_id: "run-b", status: "finished", row_count: 0)
    connection.execute(<<~SQL)
      INSERT INTO ownership_stamp_entries (run_id, table_name, row_id, stamped_at) VALUES ('run-a', 'curricula', 1, now())
    SQL
    error = assert_raises(ActiveRecord::IrreversibleMigration) { migration.migrate(:down) }
    assert_match(/Stamped rows are still recorded/, error.message)
    assert_raises(ActiveRecord::InvalidForeignKey) do
      connection.transaction(requires_new: true) do
        connection.execute("INSERT INTO ownership_stamp_entries (run_id, table_name, row_id, stamped_at) VALUES ('nope', 't', 1, now())")
      end
    end
  ensure
    [ OwnershipStampRun, OwnershipStampEntry ].each(&:reset_column_information)
    ActiveRecord::Base.connection_handler.connection_pool_list.each do |pool|
      pool.with_connection(&:clear_cache!)
    end
  end
end
