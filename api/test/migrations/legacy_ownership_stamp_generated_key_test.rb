require "test_helper"
require_relative "../support/legacy_ownership_seed"
require_relative "../support/legacy_ownership_stamp_test_helpers"

# #466 (20261201110000) adds stored generated columns and a DEFERRABLE key over
# them. These cases create that schema inside the test, so they live under
# test/migrations: the pooler suite runs them on a direct connection and then
# resets PgBouncer's server plans (PoolerMigrationConnections). Run through the
# transaction pooler with prepared statements, the changed result shape would
# hit "cached plan must not change result type" and abort the transaction.
class LegacyOwnershipStampGeneratedKeyTest < ActiveSupport::TestCase
  include LegacyOwnershipStampTestHelpers

  setup do
    @activation = ENV.delete("ACTIVE_SCHOOL_SLUGS")
    @seed = LegacyOwnershipSeed.build
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    ActiveRecord::Base.connection.schema_cache.clear!
    [ Workspace, Channel ].each(&:reset_column_information)
  end

  test "with #466's legacy-workspace key, workspaces and channels stamp and unstamp together" do
    add_legacy_workspace_key!
    before = snapshot

    dry = stamp.run
    applied = stamp(apply: true).run
    reasons = applied[:tables].flat_map { |row| row[:skipped].keys }

    assert_equal dry[:summary][:would_stamp], applied[:summary][:stamped]
    assert_equal dry[:tables].map { |r| r.slice(:table, :stamped, :skipped) }, applied[:tables].map { |r| r.slice(:table, :stamped, :skipped) }
    assert_not reasons.any? { |reason| reason.include?("fk_channels_legacy_workspace") }
    assert_equal School::CSG_ID, @seed[:channel].reload.school_id
    assert_equal School::CSG_ID, Workspace.find(@seed[:channel].workspace_id).school_id
    channels = applied[:tables].find { |row| row[:table] == "channels" }
    assert_operator channels[:coupled_with_parent], :>, 0, "channels stamped in their workspace's transaction"
    assert_equal({}, OwnershipValidatePlan.new.blocker_counts)

    rollback = unstamp(applied, apply: true).run
    assert_equal applied[:summary][:stamped], rollback[:summary][:unstamped]
    assert_equal 0, rollback[:summary][:blocked]
    assert_equal before, snapshot
  end

  test "stamp and unstamp refuse a generated-key coupling that is not deferrable" do
    result = stamp(apply: true).run
    add_legacy_workspace_key!(deferrable: false)

    error = assert_raises(LegacyOwnershipUnstamp::Refused) { unstamp(result, apply: true).run }
    assert_match(/fk_channels_legacy_workspace is not DEFERRABLE/, error.message)
    assert_raises(LegacyOwnershipStamp::Refused) { stamp(apply: true).run }
    assert_equal School::CSG_ID, @seed[:channel].reload.school_id, "nothing reversed"
  end

  test "with #466's key, a workspace whose channel cannot stamp stays NULL with it" do
    add_legacy_workspace_key!
    workspace = Workspace.find(@seed[:channel].workspace_id)
    odd = workspace.channels.create!(name: "Outsider room", visibility: :cohort, position: 9)
    # A channel whose cohort belongs to another school cannot become CSG.
    Channel.where(id: odd.id).update_all(cohort_id: Cohort.where(school_id: @seed[:other].id).pick(:id))

    dry = stamp.run[:tables].index_by { |row| row[:table] }
    applied = stamp(apply: true).run[:tables].index_by { |row| row[:table] }

    assert_nil workspace.reload.school_id
    assert_equal({ "coupled_child_blocked:channels" => 1 }, applied.fetch("workspaces")[:skipped].slice("coupled_child_blocked:channels"))
    assert_equal dry.fetch("workspaces").slice(:stamped, :skipped), applied.fetch("workspaces").slice(:stamped, :skipped)
    assert_equal dry.fetch("channels").slice(:stamped, :skipped), applied.fetch("channels").slice(:stamped, :skipped)
  end
end
