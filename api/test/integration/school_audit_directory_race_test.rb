require "test_helper"
require_relative "../support/non_transactional_test_cleanup"
require_relative "../support/lock_wait_helpers"
require "timeout"

# W5-AUDIT: an admin revoking an invitation while the invitee redeems it must
# record what actually happened. The directory locks the membership (after the
# school) so it reads the committed redemption instead of a stale pending row.
class SchoolAuditDirectoryRaceTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup
  include LockWaitHelpers

  setup do
    @previous_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    @slug = "auditrace#{SecureRandom.hex(3)}"
    ENV["ACTIVE_SCHOOL_SLUGS"] = @slug
    @created_csg = School.csg.nil?
    School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "America/Chicago") if @created_csg
    @school = School.create!(slug: @slug, name: "Audit Race #{@slug}", time_zone: "America/Chicago")
    @admin = User.create!(clerk_id: "ar_admin_#{@slug}", email: "ar-admin-#{@slug}@example.invalid", role: :student)
    @invitee = User.create!(clerk_id: "ar_inv_#{@slug}", email: "ar-inv-#{@slug}@example.invalid", role: :student)
    @school.school_memberships.create!(user: @admin, role: :admin, state: :active)
    @membership = @school.school_memberships.create!(user: @invitee, role: :student, state: :pending)
    @threads = []
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @previous_slugs
    finish_test_threads(@threads)
    SchoolAuditEvent.where(school_id: @school&.id).delete_all
    SchoolMembership.where(school_id: @school&.id).delete_all
    delete_test_users(@admin, @invitee)
    School.where(id: @school&.id).delete_all
    if @created_csg
      SchoolAuditEvent.where(school_id: School::CSG_ID).delete_all
      School.where(id: School::CSG_ID).delete_all
    end
  end

  test "a revoke that waits on a redemption records the redeemed state it replaced" do
    holding = Queue.new
    release = Queue.new
    redeemer = Thread.new do
      ActiveRecord::Base.with_connection do |connection|
        SchoolMembership.transaction do
          membership = SchoolMembership.lock.find(@membership.id)
          SchoolAuditLedger.redeeming(@invitee) { membership.active! }
          holding << connection.select_value("SELECT pg_backend_pid()").to_i
          release.pop
        end
      end
      :redeemed
    end
    @threads << redeemer
    holder_pid = Timeout.timeout(10) { holding.pop }

    revoker = Thread.new do
      ActiveRecord::Base.with_connection do
        context = SchoolContext.resolve(user: @admin, selector: @slug)
        SchoolAuditLedger::Current.set(actor: @admin) { SchoolDirectory.new(context).revoke(@invitee.id) }
      end
      :revoked
    end
    @threads << revoker
    wait_for_lock_waiters(holder_pid, workers: [ revoker ])
    release << true

    assert_equal :redeemed, Timeout.timeout(30) { redeemer.value }
    assert_equal :revoked, Timeout.timeout(30) { revoker.value }
    assert @membership.reload.revoked?
    events = SchoolAuditEvent.where(school_id: @school.id, subject_id: @membership.id).order(:id).pluck(:action, :changeset, :actor_id)
    assert_equal [
      [ "invite.redeemed", { "state" => %w[pending active] }, @invitee.id ],
      [ "membership.removed", { "state" => %w[active revoked] }, @admin.id ]
    ], events.last(2)
  end
end
