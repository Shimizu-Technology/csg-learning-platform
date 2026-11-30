class AddCurriculumAuthoringOwnershipColumns < ActiveRecord::Migration[8.1]
  SCHOOL_TABLES = %i[
    knowledge_checks exercise_check_policies authoring_clones curriculum_copies content_redirects
  ].freeze
  CURRICULUM_KEY_TABLES = %i[
    knowledge_checks exercise_check_policies
  ].freeze
  REDIRECT_TYPED_COLUMNS = %i[
    destination_curriculum_id new_module_id new_lesson_id new_content_block_id new_knowledge_check_id
  ].freeze

  def up
    set_timeouts
    SCHOOL_TABLES.each { |table| add_column table, :school_id, :bigint unless column_exists?(table, :school_id) }
    CURRICULUM_KEY_TABLES.each { |table| add_column table, :curriculum_id, :bigint unless column_exists?(table, :curriculum_id) }
    REDIRECT_TYPED_COLUMNS.each { |column| add_column :content_redirects, column, :bigint unless column_exists?(:content_redirects, column) }
  end

  def down
    set_timeouts
    REDIRECT_TYPED_COLUMNS.reverse_each { |column| remove_column :content_redirects, column if column_exists?(:content_redirects, column) }
    CURRICULUM_KEY_TABLES.reverse_each { |table| remove_column table, :curriculum_id if column_exists?(table, :curriculum_id) }
    SCHOOL_TABLES.reverse_each { |table| remove_column table, :school_id if column_exists?(table, :school_id) }
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
