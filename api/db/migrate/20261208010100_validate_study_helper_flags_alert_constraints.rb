# Validates the NOT VALID alert CHECKs on study_helper_flags in a separate
# transaction, under SHARE UPDATE EXCLUSIVE, so concurrent reads and writes
# aren't blocked during the scan. SET LOCAL keeps the timeouts scoped to the
# migration transaction (Neon transaction-mode pooler).
class ValidateStudyHelperFlagsAlertConstraints < ActiveRecord::Migration[8.1]
  TABLE = :study_helper_flags

  def up
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"

    validate_check_constraint TABLE, name: "chk_study_helper_flags_alert_state"
    validate_check_constraint TABLE, name: "chk_study_helper_flags_worrying_alert"
  end

  def down
    # Intentional no-op: PostgreSQL can't turn a validated CHECK back into a
    # NOT VALID one without dropping and recreating it, and keeping both
    # validated is safe; rolling back the previous migration drops them.
  end
end
