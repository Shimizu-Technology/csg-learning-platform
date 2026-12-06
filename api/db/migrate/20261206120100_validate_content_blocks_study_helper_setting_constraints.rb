# Validates the NOT VALID study_helper_setting check constraints in a separate
# transaction under SHARE UPDATE EXCLUSIVE so concurrent reads and writes are
# not blocked during the table scan. SET LOCAL keeps timeouts scoped to the
# migration transaction (Neon transaction-mode pooler).
class ValidateContentBlocksStudyHelperSettingConstraints < ActiveRecord::Migration[8.1]
  TABLE = :content_blocks

  def up
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"

    validate_check_constraint TABLE, name: "chk_content_blocks_study_helper_setting_valid"
    validate_check_constraint TABLE, name: "chk_content_blocks_study_helper_setting_exercise_only"
  end

  def down
    # Intentional no-op: PostgreSQL cannot revert a validated check constraint
    # back to NOT VALID without dropping and recreating it, and keeping both
    # constraints validated is safe; rolling back the preceding migration drops
    # both constraints with the column.
  end
end
