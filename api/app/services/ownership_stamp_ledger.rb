# Run bookkeeping shared by LegacyOwnershipStamp and LegacyOwnershipUnstamp.
# One running apply at a time (idx_ownership_stamp_runs_one_running). A run
# row is committed on its own before the first batch and closed at the end; a
# crashed run stays "running" until an operator passes TAKEOVER_RUN=<run_id>.
module OwnershipStampLedger
  class Refused < StandardError; end

  module_function

  def ready?(connection = ActiveRecord::Base.connection)
    connection.table_exists?(:ownership_stamp_runs) && connection.table_exists?(:ownership_stamp_entries)
  end

  def new_run_id
    "#{Time.now.utc.strftime('%Y%m%dT%H%M%SZ')}-#{SecureRandom.hex(3)}"
  end

  def start!(connection, run_id:, kind:, target_run_id: nil, takeover: nil)
    raise Refused, "Run the ledger migration (20261201130000) before applying" unless ready?(connection)

    # Abandon the crashed run and claim the slot in one transaction: either
    # both happen or neither does.
    ActiveRecord::Base.transaction(requires_new: true) do
      # A stalled old batch holds its run row FOR SHARE; do not wait on it forever.
      connection.execute("SET LOCAL lock_timeout = '#{LegacyOwnershipStamp::LOCK_TIMEOUT}'")
      if takeover.present?
        count = OwnershipStampRun.where(run_id: takeover, status: "running")
          .update_all(status: "abandoned", finished_at: Time.current, updated_at: Time.current)
        raise Refused, "TAKEOVER_RUN=#{takeover} is not a running run" unless count == 1
      end
      OwnershipStampRun.create!(run_id: run_id, kind: kind, status: "running", target_run_id: target_run_id,
        release: ENV["RENDER_GIT_COMMIT"].to_s[0, 64].presence, started_at: Time.current)
    end
  rescue ActiveRecord::LockWaitTimeout
    raise Refused, "Run #{takeover} still holds its batch lock; its process may still be writing. Stop it, then retry the takeover"
  rescue ActiveRecord::RecordNotUnique
    running = OwnershipStampRun.where(status: "running").pick(:run_id)
    raise Refused, "Another stamp or unstamp run (#{running}) is running. If it crashed, rerun with TAKEOVER_RUN=#{running}"
  end

  # Called inside every write batch. FOR SHARE holds off a takeover until the
  # batch commits; once taken over, the old process cannot write again.
  def assert_running!(run_id)
    return if OwnershipStampRun.where(run_id: run_id, status: "running").lock("FOR SHARE").exists?

    raise Refused, "Run #{run_id} is no longer running (taken over or closed); stopping without writing"
  end

  def finish!(_connection, run_id:, status:, row_count:)
    OwnershipStampRun.where(run_id: run_id, status: "running")
      .update_all(status: status, row_count: row_count, finished_at: Time.current, updated_at: Time.current)
  end
end
