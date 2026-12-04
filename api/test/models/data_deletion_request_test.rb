require_relative "../support/model_coverage"

class DataDeletionRequestTest < ModelCoverageTestCase
  test "status transitions require a documented resolution and terminal states cannot reopen" do
    row = DataDeletionRequest.create!(user: student)
    assert row.status_pending?
    assert_not row.update(status: :completed, retention_note: "Deleted")
    row.reload.update!(status: :processing)
    assert_not row.update(status: :completed, retention_note: "")
    row.reload.update!(status: :completed, retention_note: "Synthetic data deleted")
    assert_not row.update(status: :pending)
    assert_equal "completed", row.reload.status
    open_row = DataDeletionRequest.create!(user: student)
    assert_database_rejects row, { status: :processing }, ActiveRecord::RecordNotUnique, constraint: "index_one_open_deletion_request_per_user"
    open_row.update!(status: :declined, retention_note: "Retain required audit")
    assert open_row.reload.status_declined?
  end

  test "the post-lock status check rejects a stale transition despite a cached status" do
    row = DataDeletionRequest.create!(user: student, status: :processing)
    scope = DataDeletionRequest.where(id: row.id)

    DataDeletionRequest.cache do
      assert_equal "processing", scope.pick(:status)
      # Bypass Active Record so this write won't invalidate the cached SELECT.
      DataDeletionRequest.with_connection do |connection|
        connection.raw_connection.exec_params(
          "UPDATE data_deletion_requests SET status = $1, retention_note = $2 WHERE id = $3",
          [ DataDeletionRequest.statuses.fetch("completed"), "Completed elsewhere", row.id ]
        )
      end

      refute row.update(status: :declined, retention_note: "Stale change")
      assert_includes row.errors[:status], "changed while this request was being updated"
    end
    assert row.reload.status_completed?
  end
end
