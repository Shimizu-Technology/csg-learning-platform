require_relative "../../lib/migration_database"

class IndexFileAndRecordingOwnership < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  SCHOOL_KEY = %i[school_id id].freeze
  CURRICULUM_KEY = %i[school_id curriculum_id id].freeze
  COHORT_KEY = %i[school_id cohort_id id].freeze
  INDEXES = {
    curriculum_files: [
      { columns: SCHOOL_KEY, unique: true },
      { columns: CURRICULUM_KEY, unique: true }
    ],
    curriculum_resources: [
      { columns: SCHOOL_KEY, unique: true }
    ],
    cohort_files: [
      { columns: SCHOOL_KEY, unique: true },
      { columns: COHORT_KEY, unique: true }
    ],
    recordings: [
      { columns: SCHOOL_KEY, unique: true },
      { columns: COHORT_KEY, unique: true }
    ],
    pending_s3_deletions: [
      { columns: %i[school_id next_attempt_at], unique: false }
    ]
  }.freeze

  def up
    with_index_timeouts do
      each_index do |table, columns, unique, name|
        validity = select_value("SELECT indisvalid FROM pg_index WHERE indexrelid = to_regclass(#{connection.quote(name)})")
        unless validity.nil?
          existing = connection.indexes(table).find { |index| index.name == name }
          unless existing && existing.unique == unique && existing.using == :btree && existing.where.nil? && existing.columns == columns.map(&:to_s)
            raise "Existing index #{name} does not match the file/recording ownership key"
          end
          next if validity
        end

        # A timeout can leave an invalid index behind. Repair it on retry.
        remove_index table, name: name, algorithm: :concurrently if validity == false
        add_index table, columns, name: name, unique: unique, algorithm: :concurrently
      end
    end
  end

  def down
    with_index_timeouts do
      each_index do |table, _, _, name|
        remove_index table, name: name, if_exists: true, algorithm: :concurrently
      end
    end
  end

  private

  def each_index
    INDEXES.each do |table, entries|
      entries.each do |entry|
        columns = entry.fetch(:columns)
        yield table, columns, entry.fetch(:unique), "idx_#{table}_#{columns.join('_')}"
      end
    end
  end

  # Concurrent DDL cannot run in a transaction, so SET LOCAL is unavailable.
  # Use the direct migration connection to keep the settings on one backend.
  def with_index_timeouts
    if Rails.env.production? && MigrationDatabase.pooled?(*MigrationDatabase.parse!(ENV.fetch("DATABASE_URL")))
      raise "File/recording ownership concurrent indexes require the direct migration connection"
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
