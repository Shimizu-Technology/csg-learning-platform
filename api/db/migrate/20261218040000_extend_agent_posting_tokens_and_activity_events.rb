# Extends agent_posting_tokens with multi-scope support (`read`,
# `messages:write`, `grading:write`) while preserving existing tokens as
# `messages:write`, and adds a nullable `agent_posting_token_id` on
# `activity_events` so grades and help replies made with an agent key are
# traceable to that key.
#
# Constraints and foreign keys are added NOT VALID so no table scan runs under
# an exclusive lock; the following migration validates them under
# SHARE UPDATE EXCLUSIVE. SET LOCAL keeps timeouts scoped to the transaction
# for Neon's transaction-mode pooler.
class ExtendAgentPostingTokensAndActivityEvents < ActiveRecord::Migration[8.1]
  SCOPE_CONSTRAINT = "agent_posting_tokens_scope_valid".freeze
  SCOPES_CONSTRAINT = "agent_posting_tokens_scopes_valid".freeze
  WIDENED_SCOPE_EXPR = "scope IN ('read', 'messages:write', 'grading:write', " \
    "'read messages:write', 'read grading:write', 'messages:write grading:write', " \
    "'read messages:write grading:write')".freeze
  LEGACY_SCOPE_EXPR = "scope = 'messages:write'".freeze
  SCOPES_EXPR = "cardinality(scopes) >= 1 AND scopes <@ ARRAY['read', 'messages:write', 'grading:write']::character varying[]".freeze

  def up
    set_timeouts

    add_column :agent_posting_tokens, :scopes, :string, array: true, default: [ "messages:write" ], null: false
    add_check_constraint :agent_posting_tokens, SCOPES_EXPR, name: SCOPES_CONSTRAINT, validate: false

    remove_check_constraint :agent_posting_tokens, name: SCOPE_CONSTRAINT if check_constraint_exists?(:agent_posting_tokens, name: SCOPE_CONSTRAINT)
    add_check_constraint :agent_posting_tokens, WIDENED_SCOPE_EXPR, name: SCOPE_CONSTRAINT, validate: false

    add_column :activity_events, :agent_posting_token_id, :bigint
    add_foreign_key :activity_events, :agent_posting_tokens,
      column: :agent_posting_token_id,
      on_delete: :nullify,
      name: "fk_activity_events_agent_posting_token",
      validate: false
  end

  def down
    set_timeouts

    remove_foreign_key :activity_events, name: "fk_activity_events_agent_posting_token"
    remove_column :activity_events, :agent_posting_token_id

    # Revoke tokens that do not have messages:write before rewriting scope back
    # to messages:write, so older code cannot accept read-only or grading-only
    # keys as message-posting credentials.
    execute <<~SQL.squish
      UPDATE agent_posting_tokens
      SET revoked_at = COALESCE(revoked_at, NOW())
      WHERE NOT ('messages:write' = ANY(scopes))
    SQL
    execute "UPDATE agent_posting_tokens SET scope = 'messages:write' WHERE scope <> 'messages:write'"
    remove_check_constraint :agent_posting_tokens, name: SCOPE_CONSTRAINT if check_constraint_exists?(:agent_posting_tokens, name: SCOPE_CONSTRAINT)
    add_check_constraint :agent_posting_tokens, LEGACY_SCOPE_EXPR, name: SCOPE_CONSTRAINT, validate: false

    remove_check_constraint :agent_posting_tokens, name: SCOPES_CONSTRAINT if check_constraint_exists?(:agent_posting_tokens, name: SCOPES_CONSTRAINT)
    remove_column :agent_posting_tokens, :scopes
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
