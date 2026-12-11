# Validates the widened messages_source_pair check constraint and the
# study_helper_flags.dm_message_id foreign key added NOT VALID by the previous
# migration, in a separate transaction under SHARE UPDATE EXCLUSIVE so reads
# and writes are not blocked during the scan. SET LOCAL keeps the timeouts
# scoped to the migration transaction (Neon transaction-mode pooler).
class ValidateStudyHelperThreadMessageSource < ActiveRecord::Migration[8.1]
  def up
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"

    validate_check_constraint :messages, name: "messages_source_pair"
    validate_foreign_key :study_helper_flags, name: "fk_study_helper_flags_dm_message"
  end

  def down
    # Intentional no-op: PostgreSQL cannot turn a validated constraint or
    # foreign key back into NOT VALID without dropping and recreating it, and
    # keeping them validated is safe; rolling back the previous migration drops them.
  end
end
