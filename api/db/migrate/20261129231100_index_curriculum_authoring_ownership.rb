class IndexCurriculumAuthoringOwnership < ActiveRecord::Migration[8.1]
  INDEX_SPECS = [
    { table: :curricula, columns: %i[course_package_key], name: "idx_curricula_legacy_course_package_key", unique: true, where: "school_id IS NULL AND course_package_key IS NOT NULL" },
    { table: :curricula, columns: %i[school_id course_package_key], name: "idx_curricula_school_id_course_package_key", unique: true, where: "school_id IS NOT NULL AND course_package_key IS NOT NULL" },
    { table: :knowledge_checks, columns: %i[school_id id], name: "idx_knowledge_checks_school_id_id", unique: true },
    { table: :knowledge_checks, columns: %i[school_id curriculum_id id], name: "idx_knowledge_checks_school_id_curriculum_id_id", unique: true },
    { table: :exercise_check_policies, columns: %i[school_id curriculum_id id], name: "idx_exercise_check_policies_school_id_curriculum_id_id", unique: true },
    { table: :authoring_clones, columns: %i[user_id client_request_id], name: "idx_authoring_clones_legacy_user_request", unique: true, where: "school_id IS NULL" },
    { table: :authoring_clones, columns: %i[school_id user_id client_request_id], name: "idx_authoring_clones_school_id_user_id_client_request_id", unique: true, where: "school_id IS NOT NULL" },
    { table: :curriculum_copies, columns: %i[school_id id], name: "idx_curriculum_copies_school_id_id", unique: true },
    { table: :curriculum_copies, columns: %i[school_id copy_curriculum_id id], name: "idx_curriculum_copies_school_id_copy_curriculum_id_id", unique: true },
    { table: :content_redirects, columns: %i[school_id cohort_id record_type old_id], name: "idx_content_redirects_school_cohort_type_old", unique: false, where: "school_id IS NOT NULL" },
    { table: :content_redirects, columns: %i[new_module_id], name: "idx_content_redirects_new_module_id", unique: false, where: "new_module_id IS NOT NULL" },
    { table: :content_redirects, columns: %i[new_lesson_id], name: "idx_content_redirects_new_lesson_id", unique: false, where: "new_lesson_id IS NOT NULL" },
    { table: :content_redirects, columns: %i[new_content_block_id], name: "idx_content_redirects_new_content_block_id", unique: false, where: "new_content_block_id IS NOT NULL" },
    { table: :content_redirects, columns: %i[new_knowledge_check_id], name: "idx_content_redirects_new_knowledge_check_id", unique: false, where: "new_knowledge_check_id IS NOT NULL" }
  ].freeze

  REPLACED_GLOBAL_INDEXES = [
    { table: :curricula, columns: %i[course_package_key], name: "index_curricula_on_course_package_key", unique: true },
    { table: :authoring_clones, columns: %i[user_id client_request_id], name: "index_authoring_clones_on_user_id_and_client_request_id", unique: true }
  ].freeze

  def up
    set_timeouts
    INDEX_SPECS.each do |spec|
      table = spec.fetch(:table)
      name = spec.fetch(:name)
      next if index_name_exists?(table, name)

      options = { name: name, unique: spec.fetch(:unique) }
      options[:where] = spec[:where] if spec[:where]
      add_index table, spec.fetch(:columns), **options
    end
    REPLACED_GLOBAL_INDEXES.each do |spec|
      remove_index spec.fetch(:table), name: spec.fetch(:name), if_exists: true
    end
  end

  def down
    set_timeouts
    REPLACED_GLOBAL_INDEXES.each do |spec|
      table = spec.fetch(:table)
      name = spec.fetch(:name)
      next if index_name_exists?(table, name)

      add_index table, spec.fetch(:columns), name: name, unique: spec.fetch(:unique)
    end
    INDEX_SPECS.reverse_each do |spec|
      remove_index spec.fetch(:table), name: spec.fetch(:name), if_exists: true
    end
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
