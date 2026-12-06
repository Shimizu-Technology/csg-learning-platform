# The owner-set mark that names a course's final project for the study helper
# checks. A constant default lets Postgres add the column without a rewrite.
class AddStudyHelperFinalProjectToContentBlocks < ActiveRecord::Migration[8.1]
  TABLE = :content_blocks

  def change
    reversible do |direction|
      direction.up { set_timeouts }
    end

    add_column TABLE, :study_helper_final_project, :boolean, null: false, default: false

    # change replays commands in reverse on rollback, so this block runs
    # before remove_column.
    reversible do |direction|
      direction.down { set_timeouts }
    end
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
