require_relative "../../lib/migration_database"

class IndexCurriculumAuthoringOwnership < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  INDEX_SPECS = [
    { table: :curricula, columns: %i[school_id course_package_key], name: "idx_curricula_school_id_course_package_key", unique: true },
    { table: :knowledge_checks, columns: %i[school_id id], name: "idx_knowledge_checks_school_id_id", unique: true },
    { table: :knowledge_checks, columns: %i[school_id curriculum_id id], name: "idx_knowledge_checks_school_id_curriculum_id_id", unique: true },
    { table: :exercise_check_policies, columns: %i[school_id curriculum_id id], name: "idx_exercise_check_policies_school_id_curriculum_id_id", unique: true },
    { table: :authoring_clones, columns: %i[school_id user_id client_request_id], name: "idx_authoring_clones_school_id_user_id_client_request_id", unique: true },
    { table: :curriculum_copies, columns: %i[school_id id], name: "idx_curriculum_copies_school_id_id", unique: true },
    { table: :curriculum_copies, columns: %i[school_id copy_curriculum_id id], name: "idx_curriculum_copies_school_id_copy_curriculum_id_id", unique: true },
    { table: :content_redirects, columns: %i[school_id cohort_id record_type old_id], name: "idx_content_redirects_school_cohort_type_old", unique: false, where: "school_id IS NOT NULL" },
    { table: :content_redirects, columns: %i[new_module_id], name: "idx_content_redirects_new_module_id", unique: false, where: "new_module_id IS NOT NULL" },
    { table: :content_redirects, columns: %i[new_lesson_id], name: "idx_content_redirects_new_lesson_id", unique: false, where: "new_lesson_id IS NOT NULL" },
    { table: :content_redirects, columns: %i[new_content_block_id], name: "idx_content_redirects_new_content_block_id", unique: false, where: "new_content_block_id IS NOT NULL" },
    { table: :content_redirects, columns: %i[new_knowledge_check_id], name: "idx_content_redirects_new_knowledge_check_id", unique: false, where: "new_knowledge_check_id IS NOT NULL" }
  ].freeze

  def up
    with_index_timeouts do
      INDEX_SPECS.each do |spec|
        table = spec.fetch(:table)
        columns = spec.fetch(:columns)
        name = spec.fetch(:name)
        unique = spec.fetch(:unique)
        where = spec[:where]

        validity = select_value("SELECT indisvalid FROM pg_index WHERE indexrelid = to_regclass(#{connection.quote(name)})")
        unless validity.nil?
          existing = connection.indexes(table).find { |index| index.name == name }
          unless index_matches?(existing, columns: columns, unique: unique, where: where)
            raise "Existing index #{name} does not match the curriculum authoring ownership key"
          end
          next if validity
        end

        # A timeout can leave an invalid index behind. Repair it on retry.
        remove_index table, name: name, algorithm: :concurrently if validity == false
        options = { name: name, unique: unique, algorithm: :concurrently }
        options[:where] = where if where
        add_index table, columns, **options
      end
    end
  end

  def down
    with_index_timeouts do
      INDEX_SPECS.each do |spec|
        remove_index spec.fetch(:table), name: spec.fetch(:name), if_exists: true, algorithm: :concurrently
      end
    end
  end

  private

  def index_matches?(existing, columns:, unique:, where:)
    return false unless existing && existing.unique == unique && existing.using == :btree && existing.columns == columns.map(&:to_s)
    return existing.where.nil? if where.nil?

    normalize_where(existing.where) == normalize_where(where)
  end

  def normalize_where(clause)
    clause.to_s.gsub(/[()]/, "").squish.downcase
  end

  # Concurrent DDL cannot run in a transaction, so SET LOCAL is unavailable.
  # Use the direct migration connection to keep the settings on one backend.
  def with_index_timeouts
    if Rails.env.production? && MigrationDatabase.pooled?(*MigrationDatabase.parse!(ENV.fetch("DATABASE_URL")))
      raise "Curriculum authoring concurrent indexes require the direct migration connection"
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
