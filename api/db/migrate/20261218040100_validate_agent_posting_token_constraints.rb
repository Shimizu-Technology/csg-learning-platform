# Validates the check constraints and foreign key added NOT VALID by the
# preceding migration in a separate transaction under SHARE UPDATE EXCLUSIVE so
# live reads and writes are not blocked during validation.
class ValidateAgentPostingTokenConstraints < ActiveRecord::Migration[8.1]
  def up
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"

    validate_check_constraint :agent_posting_tokens, name: "agent_posting_tokens_scopes_valid"
    validate_check_constraint :agent_posting_tokens, name: "agent_posting_tokens_scope_valid"
    validate_foreign_key :activity_events, name: "fk_activity_events_agent_posting_token"
  end

  def down
    # Intentional no-op: PostgreSQL cannot revert validated constraints back to
    # NOT VALID without dropping and recreating them; rolling back the previous
    # migration removes them.
  end
end
