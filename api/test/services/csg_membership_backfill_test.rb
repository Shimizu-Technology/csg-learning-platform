require "test_helper"

class CsgMembershipBackfillTest < ActiveSupport::TestCase
  setup do
    @environment = ENV.to_h.slice("ACTIVE_SCHOOL_SLUGS", "OWNER_ADMIN_EMAILS", "PLATFORM_OWNER_USER_ID")
    %w[ACTIVE_SCHOOL_SLUGS OWNER_ADMIN_EMAILS PLATFORM_OWNER_USER_ID].each { |key| ENV.delete(key) }
    CsgSchoolBootstrap.new(apply: true).run
    @school = School.csg
    @output = StringIO.new
  end

  teardown do
    %w[ACTIVE_SCHOOL_SLUGS OWNER_ADMIN_EMAILS PLATFORM_OWNER_USER_ID].each { |key| ENV[key] = @environment[key] }
  end

  test "maps every stored role and account state and records inserted IDs once" do
    expected = {}
    %w[admin instructor student].each do |role|
      expected[account("#{role}-active", role: role).id] = [ role, "active" ]
      expected[account("pending_#{role}", role: role).id] = [ role, "pending" ]
      expected[account("pending_#{role}-archived", role: role, archived_at: 1.day.ago).id] = [ role, "revoked" ]
    end

    assert_difference("SchoolMembership.count", 9) { backfill }
    assert_equal expected, @school.school_memberships.pluck(:user_id, :role, :state).to_h { |id, role, state| [ id, [ role, state ] ] }
    created = events.select { |event| event.fetch("event") == "created" }
    assert_equal @school.school_memberships.ids.sort, created.pluck("membership_id").sort
    snapshot = @school.school_memberships.as_json
    assert_no_difference("SchoolMembership.count") { backfill }
    assert_equal snapshot, @school.school_memberships.reload.as_json
  end

  test "keeps existing memberships and skips other-school-only users" do
    reviewer = account("reviewer")
    staff = account("staff", role: :admin)
    foreign_user = account("foreign")
    existing = @school.school_memberships.create!(user: reviewer, role: :student, state: :active)
    conflicting = @school.school_memberships.create!(user: staff, role: :student, state: :paused)
    foreign = School.create!(name: "Other", slug: "other", time_zone: "UTC")
    foreign.school_memberships.create!(user: foreign_user, role: :student, state: :active)

    assert_no_difference("SchoolMembership.count") { backfill }
    [ existing, conflicting ].each { |membership| assert_equal membership.attributes, SchoolMembership.find(membership.id).attributes }
    assert_equal [ conflicting.user_id ], events.select { |event| event["event"] == "conflict" }.pluck("user_id")
    assert events.any? { |event| event["reason"] == "other-school memberships only" }
  end

  test "owner pre-check reports missing and non-admin owners and refuses apply" do
    email_owner = account("email-owner")
    id_owner = account("id-owner", role: :instructor)
    ENV["OWNER_ADMIN_EMAILS"] = " EMAIL-OWNER@EXAMPLE.TEST, missing@example.test "
    ENV["PLATFORM_OWNER_USER_ID"] = id_owner.id.to_s
    assert_no_difference("SchoolMembership.count") do
      assert_raises(CsgMembershipBackfill::Refused, match: /Owner pre-check/) { backfill }
    end
    assert_equal [ email_owner.id, id_owner.id ].sort, events.filter_map { |event| event["user_id"] }.sort
    assert_includes events.pluck("count"), 1
    refute_includes @output.string, "@example.test"
  end

  test "dry run is the default and writes nothing" do
    account("reviewer")
    assert_no_difference("SchoolMembership.count") { CsgMembershipBackfill.new(output: @output).run }
    assert_includes events.pluck("event"), "planned"
    assert_not_includes events.pluck("event"), "created"
  end

  private

  def account(clerk_id, **attributes)
    User.create!(email: "#{clerk_id}@example.test", clerk_id: clerk_id, **attributes)
  end

  def backfill
    CsgMembershipBackfill.new(apply: true, confirm: CsgMembershipBackfill::CONFIRMATION, output: @output).run
  end

  def events
    @output.string.lines.map { |line| JSON.parse(line) }
  end
end

class CsgMembershipBackfillConcurrencyTest < ActiveSupport::TestCase
  include NonTransactionalTestCleanup
  self.use_transactional_tests = false

  test "backfill reads accepted Clerk identity after waiting for the account writer" do
    had_school = School.csg.present?
    CsgSchoolBootstrap.new(apply: true).run
    school = School.csg
    invite = User.create!(email: "backfill-race@example.test", clerk_id: "pending_backfill_race")
    output = StringIO.new
    worker = nil
    User.transaction do
      invite.lock!
      worker = Thread.new do
        User.with_connection(prevent_permanent_checkout: true) do
          CsgMembershipBackfill.new(apply: true, confirm: CsgMembershipBackfill::CONFIRMATION, output: output).run
        end
      end

      # Both transaction-pooler modes pin this transaction to the lock holder.
      # Wait for an actual blocked backend before completing invite acceptance.
      Timeout.timeout(1.5) do
        loop do
          blocked = User.uncached do
            User.connection.select_value("SELECT EXISTS (SELECT 1 FROM pg_locks WHERE NOT granted AND pg_backend_pid() = ANY(pg_blocking_pids(pid)))")
          end
          break if blocked
          sleep 0.01
        end
      end
      invite.update!(clerk_id: "accepted_backfill_race")
    end
    assert worker.join(5), "backfill did not finish"
    worker.value
    assert school.school_memberships.find_by!(user_id: invite.id).active?
    assert_includes output.string.lines.map { |line| JSON.parse(line) },
      { "event" => "reconcile", "user_ids" => [ invite.id ] }
  ensure
    finish_test_threads(worker)
    SchoolMembership.where(user_id: invite.id).delete_all if invite
    delete_test_users(invite)
    school&.destroy! unless had_school
  end
end
