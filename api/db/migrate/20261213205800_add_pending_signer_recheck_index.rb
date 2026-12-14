class AddPendingSignerRecheckIndex < ActiveRecord::Migration[8.1]
  TABLE = :cohort_email_recipient_deliveries
  INDEX = "idx_cohort_email_deliveries_pending_signer_recheck"
  PENDING_RECHECK = <<~SQL.squish
    scrubbed = FALSE
    AND state = 'review_required'
    AND reason_code = 'signer_needs_reassignment'
    AND recipient_user_id IS NOT NULL
    AND resolved_cutoff_at IS NOT NULL
    AND dispatch_timing ->> 'signer_review_recheck' = 'true'
  SQL

  # The production table was empty before rollout. Use the migration transaction
  # so the lock timeout and DDL share one connection through the transaction pooler.
  def up
    execute "SET LOCAL lock_timeout = '5s'"
    add_index TABLE, %i[school_id resolved_cutoff_at id], name: INDEX, where: PENDING_RECHECK
  end

  def down
    execute "SET LOCAL lock_timeout = '5s'"
    remove_index TABLE, name: INDEX
  end
end
