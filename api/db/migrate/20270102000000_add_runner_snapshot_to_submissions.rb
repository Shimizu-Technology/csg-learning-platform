# The Python submission snapshot (p1.02): one nullable JSONB document per
# attempt, built by the server (PythonSubmissionSnapshot). A nullable column
# with no default is a catalog-only change in PostgreSQL: it rewrites no row,
# and existing submissions read as NULL ("from before the release").
class AddRunnerSnapshotToSubmissions < ActiveRecord::Migration[8.1]
  def up
    set_timeouts
    add_column :submissions, :runner_snapshot, :jsonb, if_not_exists: true
  end

  def down
    set_timeouts
    remove_column :submissions, :runner_snapshot, if_exists: true
  end

  private

  # Adding a column takes a brief ACCESS EXCLUSIVE lock on submissions, so
  # give up quickly instead of queueing learner writes behind it.
  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
