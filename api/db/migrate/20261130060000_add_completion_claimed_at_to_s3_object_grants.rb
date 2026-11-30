class AddCompletionClaimedAtToS3ObjectGrants < ActiveRecord::Migration[8.1]
  def up
    set_timeouts
    add_column :s3_object_grants, :completion_claimed_at, :datetime
  end

  def down
    set_timeouts
    remove_column :s3_object_grants, :completion_claimed_at
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
