class AddCohortEmailAttemptBinding < ActiveRecord::Migration[8.1]
  TABLE = :cohort_email_recipient_deliveries

  def change
    reversible do |direction|
      direction.up { set_timeouts }
    end

    add_column TABLE, :attempt_approval_digest, :string, limit: 64
    add_column TABLE, :attempt_required_logistics, :boolean

    add_check_constraint TABLE,
      "NOT scrubbed OR (attempt_approval_digest IS NULL AND attempt_required_logistics IS NULL)",
      name: "chk_cohort_email_deliveries_scrubbed_attempt_binding"
    reversible do |direction|
      direction.down { set_timeouts }
    end
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
