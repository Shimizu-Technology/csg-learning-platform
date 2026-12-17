# Adds the partial index on activity_events.agent_posting_token_id concurrently
# outside a DDL transaction so live writes are not blocked. Pooler-safe for
# Neon's transaction-mode PgBouncer: no session-level SET timeouts, and any
# invalid index left by an interrupted run is dropped concurrently before
# rebuilding.
class AddAgentPostingTokenIndexToActivityEvents < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  INDEX_NAME = "idx_activity_events_on_agent_posting_token".freeze

  def up
    execute "DROP INDEX CONCURRENTLY IF EXISTS #{connection.quote_table_name(INDEX_NAME)}" unless valid_index?
    unless index_name_exists?(:activity_events, INDEX_NAME)
      add_index :activity_events, :agent_posting_token_id,
        where: "agent_posting_token_id IS NOT NULL",
        algorithm: :concurrently,
        name: INDEX_NAME
    end
  end

  def down
    execute "DROP INDEX CONCURRENTLY IF EXISTS #{connection.quote_table_name(INDEX_NAME)}"
  end

  private

  def valid_index?
    ActiveModel::Type::Boolean.new.cast(connection.select_value(<<~SQL.squish))
      SELECT COALESCE(bool_and(index.indisvalid AND index.indisready), FALSE)
      FROM pg_class relation
      JOIN pg_index index ON index.indexrelid = relation.oid
      JOIN pg_namespace namespace ON namespace.oid = relation.relnamespace
      WHERE relation.relname = #{connection.quote(INDEX_NAME)}
        AND namespace.nspname = ANY (current_schemas(false))
    SQL
  end
end
