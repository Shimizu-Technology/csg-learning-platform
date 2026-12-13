class AddCohortEmailOptionsToAnnouncements < ActiveRecord::Migration[8.1]
  # "Also email" on a cohort Update (A3-02). One JSON object per Update holds
  # a school admin's confirmation: what they confirmed (a fingerprint of the
  # title, body, audience and cohort), whether consent stands, who confirmed
  # it and who signs (both cleared by deletion completion and revocation), the
  # category, the send-window rule, the activation version, and once posted
  # the id of the one email occasion it queued. CohortEmails::UpdateEmail
  # reads and writes it.
  #
  # Additive only, so the previous release keeps working during rollout:
  # existing Updates start with an empty object (a constant default, so no
  # table rewrite) and no other row is touched. The type check is added NOT
  # VALID and validated in its own short transaction. The partial GIN index
  # covers only Updates with options, so it starts empty; deletion and
  # revocation cleanup use it to find the Updates that name a person. The
  # table holds a school's Updates (hundreds of rows), so it is built in the
  # transaction rather than concurrently. Each step runs in an explicit
  # transaction with SET LOCAL lock_timeout, so the timeout and the DDL share
  # one session through Neon's transaction-mode pooler (docs/DEPLOYMENT.md).
  disable_ddl_transaction!

  TABLE = :announcements
  COLUMN = :cohort_email_options
  CHECK = "chk_announcements_cohort_email_options_object"
  INDEX = "idx_announcements_cohort_email_options"
  LOCK_TIMEOUT = "5s"

  def up
    with_lock_timeout do
      add_column TABLE, COLUMN, :jsonb, default: {}, null: false unless column_exists?(TABLE, COLUMN)
    end
    unless check_constraint_exists?(TABLE, name: CHECK)
      with_lock_timeout { add_check_constraint TABLE, "jsonb_typeof(#{COLUMN}) = 'object'", name: CHECK, validate: false }
    end
    with_lock_timeout { validate_check_constraint TABLE, name: CHECK }
    unless index_exists?(TABLE, COLUMN, name: INDEX)
      with_lock_timeout do
        add_index TABLE, COLUMN, name: INDEX, using: :gin, opclass: :jsonb_path_ops, where: "#{COLUMN} <> '{}'::jsonb"
      end
    end
  end

  def down
    with_lock_timeout do
      remove_index TABLE, name: INDEX if index_exists?(TABLE, COLUMN, name: INDEX)
      remove_check_constraint TABLE, name: CHECK if check_constraint_exists?(TABLE, name: CHECK)
      remove_column TABLE, COLUMN if column_exists?(TABLE, COLUMN)
    end
  end

  private

  # One transaction, so SET LOCAL and the DDL run on the same pooled session.
  def with_lock_timeout(&block)
    transaction do
      execute "SET LOCAL lock_timeout = '#{LOCK_TIMEOUT}'"
      block.call
    end
  end
end
