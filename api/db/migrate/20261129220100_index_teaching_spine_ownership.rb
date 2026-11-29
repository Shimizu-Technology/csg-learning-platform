require_relative "../../lib/migration_database"

class IndexTeachingSpineOwnership < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  SCHOOL_KEY = %i[school_id id].freeze
  CURRICULUM_KEY = %i[school_id curriculum_id id].freeze
  UNIQUE_KEYS = {
    curricula: [ SCHOOL_KEY ],
    cohorts: [ SCHOOL_KEY, CURRICULUM_KEY ],
    enrollments: [ SCHOOL_KEY, CURRICULUM_KEY, %i[school_id id user_id], %i[school_id curriculum_id id user_id] ],
    modules: [ CURRICULUM_KEY ],
    lessons: [ CURRICULUM_KEY ],
    content_blocks: [ SCHOOL_KEY, CURRICULUM_KEY ],
    rubrics: [ CURRICULUM_KEY ],
    learning_objectives: [ CURRICULUM_KEY ],
    rubric_criteria: [ %i[school_id rubric_id id] ]
  }.freeze

  def up
    with_index_timeouts do
      each_index do |table, columns, name|
        validity = select_value("SELECT indisvalid FROM pg_index WHERE indexrelid = to_regclass(#{connection.quote(name)})")
        unless validity.nil?
          existing = connection.indexes(table).find { |index| index.name == name }
          unless existing && existing.unique && existing.using == :btree && existing.where.nil? && existing.columns == columns.map(&:to_s)
            raise "Existing index #{name} does not match the teaching spine key"
          end
          next if validity
        end

        # A timeout can leave an invalid index behind. Repair it on retry.
        remove_index table, name: name, algorithm: :concurrently if validity == false
        add_index table, columns, name: name, unique: true, algorithm: :concurrently
      end
    end
  end

  def down
    with_index_timeouts do
      each_index do |table, _, name|
        remove_index table, name: name, if_exists: true, algorithm: :concurrently
      end
    end
  end

  private

  def each_index
    UNIQUE_KEYS.each do |table, keys|
      keys.each do |columns|
        yield table, columns, "idx_#{table}_#{columns.join('_')}"
      end
    end
  end

  # Concurrent DDL cannot run in a transaction, so SET LOCAL is unavailable.
  # Use the direct migration connection to keep the settings on one backend.
  def with_index_timeouts
    if Rails.env.production? && MigrationDatabase.pooled?(*MigrationDatabase.parse!(ENV.fetch("DATABASE_URL")))
      raise "Teaching spine concurrent indexes require the direct migration connection"
    end

    lock_timeout = select_value("SHOW lock_timeout")
    statement_timeout = select_value("SHOW statement_timeout")
    begin
      execute "SET lock_timeout = '2s'"
      execute "SET statement_timeout = '120s'"
      yield
    ensure
      execute "SET lock_timeout = #{connection.quote(lock_timeout)}"
      execute "SET statement_timeout = #{connection.quote(statement_timeout)}"
    end
  end
end
