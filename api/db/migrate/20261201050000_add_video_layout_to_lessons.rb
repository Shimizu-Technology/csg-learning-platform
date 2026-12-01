class AddVideoLayoutToLessons < ActiveRecord::Migration[8.1]
  def up
    set_timeouts
    add_column :lessons, :video_layout, :string, default: "stacked", null: false
  end

  def down
    set_timeouts
    remove_column :lessons, :video_layout
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
