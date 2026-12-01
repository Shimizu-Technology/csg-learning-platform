require "test_helper"
require "rake"
require "timeout"

class CsgMembershipBackfillTest < ActiveSupport::TestCase
  FLAGS = %w[ACTIVE_SCHOOL_SLUGS OWNER_ADMIN_EMAILS PLATFORM_OWNER_USER_ID APPLY DRY_RUN CONFIRM ACCEPT_RECIPIENT_CHANGES].freeze

  setup do
    @environment = FLAGS.index_with { |key| ENV.delete(key) }
    CsgSchoolBootstrap.new(apply: true).run
    @school = School.csg
    @output = StringIO.new
  end

  teardown do
    @environment.each { |key, value| ENV[key] = value }
  end

  test "maps every stored role and account state and records inserted IDs once" do
    expected = {}
    %w[admin instructor student].each do |role|
      expected[account("#{role}-active", role: role).id] = [ role, "active" ]
      expected[account("pending_#{role}", role: role).id] = [ role, "pending" ]
      expected[account("pending_#{role}-archived", role: role, archived_at: 1.day.ago).id] = [ role, "revoked" ]
    end

    ENV["OWNER_ADMIN_EMAILS"] = "admin-active@example.test"
    ledger_statements = []
    counter = ->(*, payload) { ledger_statements << payload[:sql] if payload[:sql].include?("school_audit_events") }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
      assert_difference("SchoolMembership.count", 9) { backfill(accept_recipient_changes: true) }
    end
    assert_equal expected, @school.school_memberships.pluck(:user_id, :role, :state).to_h { |id, role, state| [ id, [ role, state ] ] }
    created = events.select { |event| event.fetch("event") == "created" }
    assert_equal @school.school_memberships.ids.sort, created.pluck("membership_id").sort
    # One batch, one ledger INSERT for all nine memberships, attributed to the task.
    assert_equal 1, ledger_statements.count { |sql| sql.start_with?("INSERT") }, ledger_statements.join("\n")
    audited = SchoolAuditEvent.where(action: "membership.added", school_id: @school.id, subject_id: created.pluck("membership_id"))
    assert_equal 9, audited.count
    assert_equal [ [ nil, "system", CsgMembershipBackfill::AUDIT_LABEL ] ], audited.distinct.pluck(:actor_id, :actor_kind, :actor_label)
    snapshot = @school.school_memberships.as_json
    assert_no_difference("SchoolMembership.count") { backfill }
    assert_equal snapshot, @school.school_memberships.reload.as_json
  end

  test "keeps existing memberships and skips other-school-only users" do
    reviewer = account("reviewer")
    staff = account("staff", role: :admin)
    owner = account("owner", role: :admin)
    foreign_user = account("foreign")
    existing = @school.school_memberships.create!(user: reviewer, role: :student, state: :active)
    conflicting = @school.school_memberships.create!(user: staff, role: :student, state: :paused)
    foreign = School.create!(name: "Other", slug: "other", time_zone: "UTC")
    foreign.school_memberships.create!(user: foreign_user, role: :student, state: :active)
    @school.school_memberships.create!(user: owner, role: :admin, state: :active)
    ENV["PLATFORM_OWNER_USER_ID"] = owner.id.to_s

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

  test "reports each owner problem even when the configured ID is missing" do
    archived = account("archived-owner", role: :admin, archived_at: 1.day.ago)
    pending = account("pending_owner", role: :admin)
    @school.school_memberships.create!(user: pending, role: :student, state: :paused)
    ENV["OWNER_ADMIN_EMAILS"] = [ archived.email, pending.email, "missing@example.test" ].join(",")
    ENV["PLATFORM_OWNER_USER_ID"] = "999999999"
    assert_no_difference("SchoolMembership.count") do
      assert_raises(CsgMembershipBackfill::Refused, match: /Owner pre-check/) { backfill }
    end

    assert_equal [
      "configured email has no account", "configured platform owner ID has no account", "owner account is archived",
      "owner invite is pending", "CSG membership is not active", "CSG membership role is not admin"
    ].sort, events.pluck("reason").sort
    assert_equal [ archived.id, pending.id ].sort, events.filter_map { |event| event["user_id"] }.uniq.sort
  end

  test "refuses apply with no owner configured" do
    assert_no_difference("SchoolMembership.count") do
      assert_raises(CsgMembershipBackfill::Refused, match: /Owner pre-check/) { backfill }
    end
    assert_includes events.pluck("reason"), "configure OWNER_ADMIN_EMAILS or PLATFORM_OWNER_USER_ID"
  end

  test "refuses when any school is activated or school 1 is missing" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "another-school"
    assert_raises(CsgMembershipBackfill::Refused, match: /ACTIVE_SCHOOL_SLUGS/) { backfill }

    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    # A missing school 1 predates bootstrap, so it has no ledger history yet.
    SchoolAuditEvent.where(school_id: @school.id).delete_all
    @school.destroy!
    assert_raises(CsgMembershipBackfill::Refused, match: /School 1/) { backfill }
  end

  test "reports an unsupported stored role without creating an observer" do
    owner = account("owner", role: :admin)
    unsupported = account("unsupported")
    unsupported.update_columns(role: 99)
    ENV["PLATFORM_OWNER_USER_ID"] = owner.id.to_s
    assert_difference("SchoolMembership.count", 1) { backfill }
    assert_includes events, { "event" => "skipped", "user_id" => unsupported.id,
      "role" => nil, "state" => "active", "reason" => "unsupported stored role" }
  end

  test "reports recipient risks in dry run and refuses apply until explicitly approved" do
    owner = account("owner", role: :admin)
    pending_staff = account("pending_instructor", role: :instructor)
    stale = account("stale-instructor", role: :instructor)
    cohort = Cohort.create!(name: "Backfill cohort", start_date: Date.current, curriculum: Curriculum.create!(name: "Backfill"))
    cohort.cohort_instructor_assignments.create!(user: pending_staff)
    cohort.cohort_instructor_assignments.create!(user: stale)
    stale.student!
    ENV["PLATFORM_OWNER_USER_ID"] = owner.id.to_s

    assert_no_difference("SchoolMembership.count") { CsgMembershipBackfill.new(output: @output).run }
    risks = events.select { |event| event["event"] == "recipient-risk" }
    assert_equal [ pending_staff.id, stale.id ], risks.pluck("user_id")
    assert_includes risks.first.fetch("reasons"), "pending staff invite"
    assert_includes risks.last.fetch("reasons"), "instructor assignment for a pending or student-role account"

    assert_no_difference("SchoolMembership.count") do
      error = assert_raises(CsgMembershipBackfill::Refused) { backfill }
      assert_includes error.message, "Accept or resolve pending staff invites"
      assert_includes error.message, "Clear stale student-role instructor assignments"
    end
    ENV.update("APPLY" => "1", "CONFIRM" => CsgMembershipBackfill::CONFIRMATION, "ACCEPT_RECIPIENT_CHANGES" => "1")
    assert_difference("SchoolMembership.count", 3) do
      stdout, stderr = capture_io { invoke_task }
      assert_empty stderr
      assert_includes stdout.lines.map { |line| JSON.parse(line) },
        { "event" => "override", "flag" => "ACCEPT_RECIPIENT_CHANGES", "recipient_risk_accounts" => 2 }
    end
  end

  test "rake dry run takes precedence over apply even without confirmation" do
    account("reviewer")
    ENV.update("APPLY" => "1", "DRY_RUN" => "1")
    assert_no_difference("SchoolMembership.count") do
      stdout, stderr = capture_io { invoke_task }
      assert_empty stderr
      assert_includes stdout.lines.map { |line| JSON.parse(line).fetch("event") }, "planned"
    end
  end

  test "rake emits refusal JSON for invalid flags or missing confirmation" do
    %w[APPLY DRY_RUN ACCEPT_RECIPIENT_CHANGES].each do |flag|
      ENV[flag] = "yes"
      assert_task_refusal("#{flag} must be empty, 0 or 1")
      ENV.delete(flag)
    end
    ENV["APPLY"] = "1"
    assert_task_refusal("APPLY requires CONFIRM=backfill-csg-memberships")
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

  def backfill(accept_recipient_changes: false)
    CsgMembershipBackfill.new(apply: true, confirm: CsgMembershipBackfill::CONFIRMATION,
      accept_recipient_changes: accept_recipient_changes, output: @output).run
  end

  def invoke_task
    Rake.with_application do |rake|
      rake.define_task(Rake::Task, :environment)
      load Rails.root.join("lib/tasks/csg_membership_backfill.rake")
      rake["schools:backfill_csg_memberships"].invoke
    end
  end

  def assert_task_refusal(reason)
    _, stderr = capture_io do
      assert_equal 1, assert_raises(SystemExit) { invoke_task }.status
    end
    assert_equal({ "event" => "refused", "reason" => reason }, JSON.parse(stderr))
  end

  def events
    @output.string.lines.map { |line| JSON.parse(line) }
  end
end

class CsgMembershipBackfillConcurrencyTest < ActiveSupport::TestCase
  include NonTransactionalTestCleanup
  self.use_transactional_tests = false

  setup do
    @environment = CsgMembershipBackfillTest::FLAGS.index_with { |key| ENV.delete(key) }
    @had_school = School.csg.present?
    CsgSchoolBootstrap.new(apply: true).run
    @school = School.csg
    @owner = User.create!(email: "backfill-owner@example.test", clerk_id: "backfill_owner", role: :admin)
    @invite = User.create!(email: "backfill-race@example.test", clerk_id: "pending_backfill_race")
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s
  end

  teardown do
    memberships = SchoolMembership.where(user_id: [ @owner&.id, @invite&.id ].compact)
    SchoolAuditEvent.where(subject_type: "SchoolMembership", subject_id: memberships.select(:id)).delete_all
    memberships.delete_all
    delete_test_users(@owner, @invite)
    SchoolAuditEvent.where(school_id: @school.id).delete_all if @school && !@had_school
    @school&.destroy! unless @had_school
    @environment.each { |key, value| ENV[key] = value }
  end

  test "refuses a batch when another connection holds its advisory lock" do
    worker = nil
    User.transaction do
      User.connection.execute("SELECT pg_advisory_xact_lock(#{CsgMembershipBackfill::ADVISORY_LOCK_KEY})")
      worker = Thread.new do
        User.with_connection(prevent_permanent_checkout: true) do
          begin
            CsgMembershipBackfill.new(apply: true, confirm: CsgMembershipBackfill::CONFIRMATION, output: StringIO.new).run
          rescue CsgMembershipBackfill::Refused => error
            error.message
          end
        end
      end
      assert worker.join(5), "backfill did not finish"
      assert_match(/Another membership backfill batch is running/, worker.value)
    end
    assert_empty @school.school_memberships
  ensure
    finish_test_threads(worker)
  end

  test "backfill reads accepted Clerk identity after waiting for the account writer" do
    output = StringIO.new
    worker = nil
    User.transaction do
      @invite.lock!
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
      @invite.update!(clerk_id: "accepted_backfill_race")
    end
    assert worker.join(5), "backfill did not finish"
    worker.value
    assert @school.school_memberships.find_by!(user_id: @invite.id).active?
    assert_includes output.string.lines.map { |line| JSON.parse(line) },
      { "event" => "reconcile", "user_ids" => [ @invite.id ] }
  ensure
    finish_test_threads(worker)
  end
end
