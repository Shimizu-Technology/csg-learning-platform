require "test_helper"

class RequireSchoolForChannelsInOwnedWorkspacesTest < ActiveSupport::TestCase
  setup do
    @school = School.create!(name: "Actualize", slug: "actualize", time_zone: "America/Chicago")
    @owned = Workspace.create!(name: "Owned", slug: "owned", workspace_type: :community, school_id: @school.id)
    @legacy = Workspace.create!(name: "Legacy", slug: "legacy", workspace_type: :community)
  end

  test "database rejects unowned inserts, moves and clearing ownership under an owned workspace" do
    assert_ownership_violation { Channel.insert!({ workspace_id: @owned.id, name: "New" }) }
    channel_id = Channel.insert!({ workspace_id: @legacy.id, name: "Legacy" }, returning: %w[id]).rows.sole.sole
    assert_nil Channel.find(channel_id).school_id
    assert_ownership_violation { Channel.where(id: channel_id).update_all(workspace_id: @owned.id) }

    owned_channel = @owned.channels.create!(name: "Owned")
    assert_ownership_violation { Channel.where(id: owned_channel.id).update_all(school_id: nil) }
  end

  test "database requires legacy channels to be stamped when their workspace is stamped" do
    channel = @legacy.channels.create!(name: "Legacy")
    workspace = Workspace.where(id: @legacy.id)
    assert_ownership_violation { workspace.update_all(school_id: @school.id) }

    connection.execute("SET CONSTRAINTS fk_channels_legacy_workspace DEFERRED")
    workspace.update_all(school_id: @school.id)
    Channel.where(id: channel.id).update_all(school_id: @school.id)
    connection.execute("SET CONSTRAINTS fk_channels_legacy_workspace IMMEDIATE")
    assert_equal @school.id, channel.reload.school_id
  end

  private

  def connection
    ActiveRecord::Base.connection
  end

  def assert_ownership_violation(&block)
    error = assert_raises(ActiveRecord::InvalidForeignKey) { connection.transaction(requires_new: true, &block) }
    assert_equal "fk_channels_legacy_workspace", error.cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
  end
end
