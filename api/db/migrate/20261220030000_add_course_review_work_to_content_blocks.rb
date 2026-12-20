# Adds the staff-set course review marker on content blocks and enforces at
# most one marked block per curriculum. A constant default lets Postgres add
# the column without a rewrite, and the partial unique index is built
# concurrently outside a DDL transaction so live writes are not blocked.
# Pooler-safe for Neon's transaction-mode PgBouncer: SET LOCAL timeouts stay
# inside explicit transactions, and any invalid index from an interrupted run
# is dropped concurrently before rebuilding.
class AddCourseReviewWorkToContentBlocks < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  TABLE = :content_blocks
  COLUMN = :course_review_work
  INDEX_NAME = "idx_content_blocks_one_course_review_work_per_curriculum".freeze

  def up
    with_timeouts do
      unless column_exists?(TABLE, COLUMN)
        add_column TABLE, COLUMN, :boolean, null: false, default: false
      end
    end

    execute "DROP INDEX CONCURRENTLY IF EXISTS #{connection.quote_table_name(INDEX_NAME)}" unless valid_index?
    unless index_name_exists?(TABLE, INDEX_NAME)
      add_index TABLE, :curriculum_id,
        unique: true,
        where: "course_review_work = true AND curriculum_id IS NOT NULL",
        algorithm: :concurrently,
        name: INDEX_NAME
    end
  end

  def down
    execute "DROP INDEX CONCURRENTLY IF EXISTS #{connection.quote_table_name(INDEX_NAME)}"
    with_timeouts do
      remove_column TABLE, COLUMN if column_exists?(TABLE, COLUMN)
    end
  end

  private

  def with_timeouts
    transaction do
      execute "SET LOCAL lock_timeout = '2s'"
      execute "SET LOCAL statement_timeout = '30s'"
      yield
    end
  end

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
