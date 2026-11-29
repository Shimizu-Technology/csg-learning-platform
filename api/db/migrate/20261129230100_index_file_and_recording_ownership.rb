class IndexFileAndRecordingOwnership < ActiveRecord::Migration[8.1]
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
    set_timeouts
    each_index do |table, columns, unique, name|
      existing = connection.indexes(table).find { |index| index.name == name }
      if existing
        unless existing.unique == unique && existing.using == :btree && existing.where.nil? && existing.columns == columns.map(&:to_s)
          raise "Existing index #{name} does not match the file/recording ownership key"
        end
        next
      end

      add_index table, columns, name: name, unique: unique
    end
  end

  def down
    set_timeouts
    each_index do |table, _, _, name|
      remove_index table, name: name, if_exists: true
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

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
