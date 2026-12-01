class AddSiteUrlToSchools < ActiveRecord::Migration[8.1]
  def up
    set_timeouts
    add_column :schools, :site_url, :string
  end

  def down
    set_timeouts
    remove_column :schools, :site_url
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
