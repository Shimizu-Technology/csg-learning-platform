class RequireSchoolForChannelsInOwnedWorkspaces < ActiveRecord::Migration[8.1]
  CONSTRAINT = "fk_channels_legacy_workspace"
  INDEX = "idx_workspaces_id_legacy_school"

  def up
    set_timeouts

    # The existing same-school FK checks owned channels. For unowned channels
    # this generated key requires the workspace to still have NULL ownership.
    add_column :workspaces, :legacy_school_key, :virtual, type: :boolean, as: "school_id IS NULL", stored: true
    add_column :channels, :legacy_workspace_key, :virtual, type: :boolean,
      as: "CASE WHEN school_id IS NULL THEN true END", stored: true
    add_index :workspaces, %i[id legacy_school_key], unique: true, name: INDEX
    add_foreign_key :channels, :workspaces,
      column: %i[workspace_id legacy_workspace_key], primary_key: %i[id legacy_school_key],
      name: CONSTRAINT, validate: false, deferrable: :immediate
  end

  def down
    set_timeouts
    remove_foreign_key :channels, name: CONSTRAINT
    remove_index :workspaces, name: INDEX
    remove_column :channels, :legacy_workspace_key
    remove_column :workspaces, :legacy_school_key
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
