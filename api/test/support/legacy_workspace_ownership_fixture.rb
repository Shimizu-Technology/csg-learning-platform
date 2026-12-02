module LegacyWorkspaceOwnershipFixture
  private

  def with_deferred_legacy_workspace_key
    connection = ActiveRecord::Base.connection
    key_present = connection.foreign_keys(:channels).any? { |key| key.name == "fk_channels_legacy_workspace" }

    connection.transaction(requires_new: true) do
      connection.execute("SET CONSTRAINTS fk_channels_legacy_workspace DEFERRED") if key_present
      yield connection
      connection.execute("SET CONSTRAINTS fk_channels_legacy_workspace IMMEDIATE") if key_present
    end
  end
end
