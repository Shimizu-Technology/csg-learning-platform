require "test_helper"
require "minitest/mock"
require_relative "../support/row_lock_race_helpers"

# When a mapped signer or approving admin loses authority, unsent mail that
# relied on them returns to the ordinary "Signer needs reassignment" review,
# and a current admin remaps and approves again to send each message once.
class CohortEmailSignerRecoveryTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup
  include RowLockRaceHelpers

  KEY_ENV = CohortEmails::RecipientKey::ENV_NAME
  ENV_KEYS = [ "ACTIVE_SCHOOL_SLUGS", "RESEND_FROM_EMAIL", "SCHOOL_SEND_BUDGETS", KEY_ENV ].freeze
  # A Monday comfortably in the future, so approvals made at the real clock always precede the sends.
  START = Date.current.advance(days: 60).then { |day| day + ((1 - day.wday) % 7) }
  NOW = START.in_time_zone("UTC").change(hour: 9, min: 30) # inside the 09:00-12:00 UTC window
  WINDOW = { "start_minute" => 540, "end_minute" => 720, "weekdays" => CohortEmails::TemplateRules::WEEKDAYS }.freeze
  TIMING = { "send_zone" => "UTC", "local_target_date" => START.iso8601, "first_eligible_utc_at" => NOW.change(min: 0).utc.iso8601,
    "window_rule" => WINDOW }.freeze
  RULES = {
    "trigger" => { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 0 },
    "validity" => { "kind" => "date_offset", "anchor" => "phase_end", "phase_key" => "live", "offset_days" => 0 },
    "signer_role_key" => "program_lead", "recipient_local_send_window" => false
  }.freeze
  EMAIL_WRITE = /\b(?:INSERT\s+INTO|UPDATE|DELETE\s+FROM)\s+"?cohort_email_/i
  EMAIL_TABLE = /\b(?:FROM|JOIN|INTO|UPDATE)\s+"?cohort_email_/i
  RACE_LOCK_TIMEOUT = "5s".freeze
  Fixture = Struct.new(:school, :cohort, :admin, :backup, :signer, keyword_init: true)

  # With prepared statements off (the transaction-pooler CI mode), binds arrive as literals.
  def self.binds(sql) = sql.gsub(/\$\d+|(?<=[=(,\s])\d+(?=[),\s]|\z)/, "?")

  setup do
    @threads, @users, @schools, @resend_event_ids = [], [], [], []
    @elapsed = 0
    @prefix = "signer-recovery-#{SecureRandom.hex(4)}"
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
    ENV[KEY_ENV] = { current: "k1", keys: { k1: "ef" * 32 } }.to_json
    ENV.delete("SCHOOL_SEND_BUDGETS")
    @created_csg = School.create!(id: School::CSG_ID, name: School::CSG_NAME, slug: School::CSG_SLUG, time_zone: "UTC") unless School.csg
  end

  teardown do
    finish_test_threads(@threads)
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] } if @original_env
    @schools.each do |school|
      cohort_ids = Cohort.where(school_id: school.id).ids
      Notification.where(school_id: school.id).delete_all
      [
        CohortEmailAttentionItem, CohortEmailRecipientDelivery, CohortEmailOccurrence, CohortEmailScheduleRevision,
        CohortEmailDispatchControl, CohortEmailRoleAssignment, CohortEmailConfiguration, CohortEmailTriggerEvent,
        CohortEmailTemplateVersion, Announcement, PendingSchoolMailAcceptance, SchoolMailDelivery, CohortInstructorAssignment, Enrollment,
        CohortLearningDateAdjustment, LearningSkipDate, CohortModuleSchedule, Lesson, CurriculumModule,
        CalendarSubscription, FeatureSwitchChange, SchoolAuditEvent, SchoolSetting
      ].each { |model| model.where(school_id: school.id).delete_all }
      ActivityEvent.where(cohort_id: cohort_ids).delete_all
      SchoolMembership.where(school_id: school.id).delete_all
      Cohort.where(id: cohort_ids).delete_all
      Curriculum.where(school_id: school.id).delete_all
    end
    DataDeletionRequest.where(user_id: @users.map(&:id)).delete_all
    DataDeletionRequest.where(resolved_by_id: @users.map(&:id)).delete_all
    delete_test_users(*@users)
    ResendMailEvent.where(id: @resend_event_ids).delete_all if @resend_event_ids&.any?
    NonTransactionalTestCleanup.clean_delivery_signals!
    @schools.each(&:delete)
    if @created_csg
      SchoolAuditEvent.where(school_id: @created_csg.id).delete_all
      @created_csg.delete
    end
  end

  test "pending and processing keep a signer's mail sending and completion detaches them everywhere until a remap is approved" do
    first = school("North")
    second = school("West", signer: first.signer)
    [ first, second ].each { |fixture| approve(fixture) }
    occurrence = occurrence(first)
    elsewhere = delivery(occurrence(second), learner(second, "west"))
    sent = []

    request = DataDeletionRequest.create!(user: first.signer)
    delivery(occurrence, learner(first, "pending"))
    dispatch(first, sent)
    request.update!(status: :processing)
    delivery(occurrence, learner(first, "processing"))
    dispatch(first, sent)
    assert_equal 2, sent.size, "Pending and processing leave the signer's approved mail going out"
    assert sent.all? { |mail| mail.fetch("html").include?(first.signer.full_name) }
    assert CohortEmailRoleAssignment.exists?(staff_user: first.signer)

    later = delivery(occurrence, learner(first, "later"))
    complete(request, operator: first.admin)

    assert_empty CohortEmailRoleAssignment.where(staff_user: first.signer), "Completion detaches the mapping in every school"
    assert SchoolMembership.exists?(school: second.school, user: first.signer), "The membership row can stay"
    assert_not_named first.signer
    [ [ later, first ], [ elsewhere, second ] ].each do |row, fixture|
      assert_equal [ "review_required", "signer_needs_reassignment" ], row.reload.values_at(:state, :reason_code)
      entry = send_log(fixture).find { |item| item.dig(:recipient, :email) == row.recipient_user.email }
      assert_equal "Signer needs reassignment", entry.fetch(:reason_label)
      assert_equal %w[signer_needs_reassignment signer_needs_reassignment],
        CohortEmailAttentionItem.open.where(cohort: fixture.cohort).order(:id).pluck(:reason_code)
    end
    assert_equal unmapped_role_errors, timeline_errors(first), "The timeline matches a role nobody was mapped to"

    dispatch(first, sent, transport: refusing_transport)
    remap(first, first.backup)
    approve(first)
    dispatch(first, sent)
    dispatch(first, sent)
    assert_equal 3, sent.size, "Each unsent message goes out once"
    assert_includes sent.last.fetch("html"), first.backup.full_name
    assert_equal "accepted", later.reload.state
    assert_empty CohortEmailAttentionItem.open.where(cohort: first.cohort)
  end

  test "revoking a signer in one school leaves their other school, quarantines changed attempts and lets committed calls settle" do
    first = school("North")
    second = school("West", signer: first.signer)
    [ first, second ].each { |fixture| approve(fixture) }
    occurrence = occurrence(first)
    queued = delivery(occurrence, learner(first, "queued"))
    retrying = delivery(occurrence, learner(first, "retrying"), **attempted("retryable_uncertain"), ever_ambiguous: true)
    definite = delivery(occurrence, learner(first, "definite"), **attempted("planned"))
    in_flight = in_flight(delivery(occurrence, learner(first, "in-flight")), first)
    reclaimed = in_flight(delivery(occurrence, learner(first, "reclaimed")), first)
    other = delivery(occurrence(second), learner(second, "west"))

    as(first.admin, first) { |headers| delete "/api/v1/users/#{first.signer.id}", headers: }
    assert_response :ok

    assert_empty CohortEmailRoleAssignment.where(school: first.school)
    assert_equal first.signer.id, CohortEmailRoleAssignment.find_by!(school: second.school).staff_user_id
    assert_not_named first.signer, school: first.school
    assert_includes CohortEmailScheduleRevision.active.find_by!(school: second.school).schedule_snapshot.to_json, first.signer.full_name
    assert_equal [ "review_required", "signer_needs_reassignment" ], queued.reload.values_at(:state, :reason_code)
    assert_equal [ "uncertain", "signer_needs_reassignment", nil ], retrying.reload.values_at(:state, :reason_code, :replay_body)
    assert_equal [ "failed", "signer_needs_reassignment", nil ], definite.reload.values_at(:state, :reason_code, :replay_body)
    assert_equal [ "authorized", "reapproval_required" ], in_flight.attempt.reload.values_at(:state, :reason_code)
    codes = CohortEmailAttentionItem.open.where(cohort: first.cohort).pluck(:dedupe_key, :reason_code).to_h
    assert_equal "required_mail_uncertain", codes.fetch("required_mail_uncertain:delivery:#{retrying.id}")
    assert_equal "required_mail_failed", codes.fetch("required_mail_failed:delivery:#{definite.id}")
    assert_equal "signer_needs_reassignment", codes.fetch("signer_needs_reassignment:delivery:#{queued.id}")

    # The committed call settles. A reclaim after its lease ends never replays.
    assert CohortEmails::Settlement.new(clock: -> { NOW }).call(in_flight.attempt, in_flight.response)
    assert_equal "accepted", in_flight.attempt.reload.state
    reclaimed.attempt.update_columns(attempt_lease_expires_at: NOW - 1.minute)
    assert_nil attempt(reclaimed.attempt, transport: refusing_transport)
    assert_equal "uncertain", reclaimed.attempt.reload.state

    sent = []
    dispatch(first, sent, transport: refusing_transport)
    dispatch(second, sent)
    assert_equal [ other.recipient_user.email ], sent.pluck("to")
    assert_includes sent.sole.fetch("html"), first.signer.full_name, "The other school keeps its signer"
  end

  test "demotion and assignment loss detach only lost mappings and an approver's demotion withdraws their approval" do
    fixture = school("North", signer_role: :instructor)
    approve(fixture)
    occurrence = occurrence(fixture)
    row = delivery(occurrence, learner(fixture, "learner"))

    as(fixture.admin, fixture) { |headers| delete "/api/v1/cohorts/#{fixture.cohort.id}/instructor_assignments/#{fixture.signer.id}", headers: }
    assert_response :no_content
    assert_empty CohortEmailRoleAssignment.where(cohort: fixture.cohort)
    assert_equal "review_required", row.reload.state
    assert_includes occurrence.reload.message_snapshot.to_json, fixture.signer.full_name, "Assignment loss keeps sent copy"

    remap(fixture, fixture.backup)
    approve(fixture)
    assert_equal "planned", row.reload.state
    as(fixture.admin, fixture) { |headers| patch "/api/v1/users/#{fixture.backup.id}", headers:, params: { role: "instructor" }, as: :json }
    assert_response :ok
    assert_empty CohortEmailRoleAssignment.where(cohort: fixture.cohort), "An unassigned instructor cannot sign"
    assert_equal [ "review_required", "signer_needs_reassignment" ], row.reload.values_at(:state, :reason_code)

    # Gaining authority changes nothing.
    statements = capture_sql do
      as(fixture.admin, fixture) { |headers| patch "/api/v1/users/#{fixture.backup.id}", headers:, params: { role: "admin" }, as: :json }
    end
    assert_response :ok
    assert_empty statements.grep(EMAIL_WRITE)
    remap(fixture, fixture.backup)
    approve(fixture, actor: fixture.backup)
    revision = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort)

    # The approver loses admin: their approval no longer authorizes the schedule.
    as(fixture.admin, fixture) { |headers| patch "/api/v1/users/#{fixture.backup.id}", headers:, params: { role: "instructor" }, as: :json }
    assert_response :ok
    assert revision.reload.superseded_at
    assert_equal [ "review_required", "signer_needs_reassignment" ], row.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(cohort: fixture.cohort, dedupe_key: "signer_needs_reassignment:cohort")
    sent = []
    dispatch(fixture, sent, transport: refusing_transport)

    remap(fixture, fixture.admin)
    approve(fixture)
    dispatch(fixture, sent)
    dispatch(fixture, sent)
    assert_equal 1, sent.size
    assert_equal "accepted", row.reload.state
    assert_includes sent.sole.fetch("html"), fixture.admin.full_name
  end

  test "a former admin no longer sees the alerts and the removed signer cannot authorize" do
    fixture = school("North")
    approve(fixture, actor: fixture.backup)
    row = delivery(occurrence(fixture), learner(fixture, "learner"))
    stale = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort)
    as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
    CohortEmails::AttentionManager.new(fixture.school, clock: -> { NOW }).call
    visible = ->(user) { Notification.visible_to(user, context: SchoolContext.from_membership(SchoolMembership.find_by!(school: fixture.school, user:))) }
    assert visible.call(fixture.backup).exists?(notifiable_type: "CohortEmailAttentionItem")
    assert Notification.exists?(user: fixture.admin, notifiable_type: "CohortEmailAttentionItem")

    as(fixture.backup, fixture) { |headers| patch "/api/v1/users/#{fixture.admin.id}", headers:, params: { role: "instructor" }, as: :json }
    assert_response :ok
    refute visible.call(fixture.admin).exists?(notifiable_type: "CohortEmailAttentionItem")

    # Neither the unchanged approval nor the removed signer's identity can authorize a send.
    assert_nil stale.reload.superseded_at
    row.update_columns(state: "planned", reason_code: nil)
    assert_nil attempt(row, transport: refusing_transport, signer_ids: { "program_lead" => fixture.signer.id })
    assert_nil attempt(row, transport: refusing_transport)
    assert_equal "planned", row.reload.state
  end

  test "with cohort email off everywhere, losing authority and deletion behave as before and write nothing" do
    fixture = school("North", signer_role: :instructor)
    staff = person("staff", fixture.school, :admin)
    CohortEmailRoleAssignment.where(school_id: fixture.school.id).delete_all
    SchoolSetting.where(school_id: @schools.map(&:id)).update_all(features: { "cohort_emails" => false })
    context = SchoolContext.from_membership(SchoolMembership.find_by!(school: fixture.school, user: fixture.admin))

    operations = {
      assignment: -> { as(fixture.admin, fixture) { |headers| delete "/api/v1/cohorts/#{fixture.cohort.id}/instructor_assignments/#{fixture.signer.id}", headers: } },
      demotion: -> { SchoolDirectory.new(context).update(staff.id, role: "instructor") },
      revocation: -> { SchoolDirectory.new(context).revoke(staff.id) },
      deletion: -> { complete(DataDeletionRequest.create!(user: staff).tap { |request| request.update!(status: :processing) }, operator: fixture.admin) }
    }
    operations.each do |name, operation|
      statements = capture_sql { operation.call }
      assert_empty statements.grep(EMAIL_WRITE), name
      assert_empty statements.grep(/FROM "cohorts".* FOR /), name
      assert_equal 1, statements.grep(EMAIL_TABLE).size, "#{name}: only the reference probe reads cohort email tables"
    end
    assert_empty CohortInstructorAssignment.where(cohort: fixture.cohort, user: fixture.signer)
    assert_equal "revoked", SchoolMembership.find_by!(school: fixture.school, user: staff).state
  end

  test "revocation takes the school, user, membership and then cohort email locks in ascending order" do
    fixture = school("North")
    approve(fixture)
    delivery(occurrence(fixture), learner(fixture, "learner"))
    context = SchoolContext.from_membership(SchoolMembership.find_by!(school: fixture.school, user: fixture.admin))

    statements = capture_sql { SchoolDirectory.new(context).revoke(fixture.signer.id) }

    order = [
      /\ASELECT "schools"\.\* FROM "schools" WHERE "schools"\."id" = \? LIMIT \? FOR NO KEY UPDATE\z/,
      /\ASELECT "users"\.\* FROM "users" WHERE "users"\."id" = \? LIMIT \? FOR UPDATE\z/,
      /\ASELECT "school_memberships"\.\* FROM "school_memberships" WHERE "school_memberships"\."id" = \? LIMIT \? FOR UPDATE\z/,
      /\ASELECT 'named', cohort_id FROM cohort_email_role_assignments/,
      /\ASELECT "cohorts"\.\* FROM "cohorts" WHERE "cohorts"\."id" = \? ORDER BY "cohorts"\."id" ASC FOR NO KEY UPDATE\z/,
      /FROM "cohort_email_role_assignments" .*FOR UPDATE\z/,
      /FROM "cohort_email_schedule_revisions" .*FOR NO KEY UPDATE\z/,
      /FROM "cohort_email_occurrences" .*FOR NO KEY UPDATE\z/,
      /FROM "cohort_email_recipient_deliveries" .*FOR NO KEY UPDATE\z/,
      /\AINSERT INTO "cohort_email_attention_items"/
    ].map { |pattern| statements.index { |sql| sql.match?(pattern) } }
    assert order.all?, statements.grep(/FOR |cohort_id FROM|INSERT/).inspect
    assert_equal order.sort, order
  end

  def test_h1_disable_b1_shift_signer_revoke_and_reapprove_race_tx_auth
    blockers = {
      school_disable: ->(fixture) {
        School.lock("FOR NO KEY UPDATE").find(fixture.school.id)
        setting = SchoolSetting.lock("FOR NO KEY UPDATE").find_by!(school_id: fixture.school.id)
        setting.update!(features: { "cohort_emails" => false })
        CohortEmails::SchoolDisableHandler.after_settings_write!(setting, actor: fixture.admin)
      },
      # The review B1's date observer applies to occurrences a shifted date affects.
      b1_shift: ->(fixture) {
        School.lock("FOR NO KEY UPDATE").find(fixture.school.id)
        CohortEmails::CohortLifecycleHandler.new(Cohort.lock("FOR NO KEY UPDATE").find(fixture.cohort.id)).review! { true }
      },
      signer_revoke: ->(fixture) { SchoolDirectory.new(admin_context(fixture)).revoke(fixture.signer.id) },
      signer_demotion: ->(fixture) { SchoolDirectory.new(admin_context(fixture)).update(fixture.signer.id, role: "student") },
      assignment_loss: ->(fixture) {
        # The instructor assignments controller's removal, in its lock order.
        School.lock("FOR NO KEY UPDATE").find(fixture.school.id)
        User.lock("FOR NO KEY UPDATE").find(fixture.signer.id)
        CohortInstructorAssignment.lock.find_by!(cohort: fixture.cohort, user: fixture.signer).destroy!
        CohortEmails::DeletionHandler.revoke_authority!(fixture.signer.id, school_id: fixture.school.id, cohort_id: fixture.cohort.id)
      },
      signer_deletion: ->(fixture) { complete(processing_request(fixture.signer), operator: fixture.admin) },
      approver_demotion: ->(fixture) { SchoolDirectory.new(admin_context(fixture, fixture.backup)).update(fixture.admin.id, role: "instructor") },
      # Approval rereads the timeline if authorization changed it while waiting.
      reapprove: lambda do |fixture|
        approve(fixture)
      rescue CohortEmails::ScheduleApprover::Conflict
        approve(fixture)
      end
    }
    blockers.each do |name, blocker|
      %i[blocker_first authorization_first].each do |order|
        label = "#{name} #{order}"
        fixture = school("Race#{@schools.size}", signer_role: name == :assignment_loss ? :instructor : :admin)
        approve(fixture)
        row = delivery(occurrence(fixture), learner(fixture, "learner"))
        prepare_blocker(name, fixture)
        signer_ids = { "program_lead" => CohortEmailRoleAssignment.find_by!(cohort: fixture.cohort).staff_user_id }
        sent = Queue.new
        transport = accepting_transport(sent)

        if order == :blocker_first
          worker = nil
          race_transaction do
            blocker.call(fixture)
            worker = in_thread { attempt(row, transport:, signer_ids:) }
            wait_until_blocked_or_done(worker)
            assert worker.alive?, "#{label}: authorization waits for the blocking change"
          end
          result = Timeout.timeout(20) { worker.value }
          if name == :reapprove
            assert result, "#{label}: the new approval sends"
            CohortEmails::Settlement.new(clock: -> { NOW }).call(result.attempt, result.response)
            assert_equal 1, sent.size, label
          else
            assert_nil result, label
            assert_equal 0, sent.size, "#{label}: nothing crosses into HTTP after the block commits"
            refute_equal "authorized", row.reload.state, label
          end
        else
          locked, release = Queue.new, Queue.new
          worker = in_thread do
            attempt(row, transport:, signer_ids:) do
              locked << true
              release.pop
              true
            end
          end
          Timeout.timeout(20) { locked.pop }
          writer = in_thread { race_transaction { blocker.call(fixture) } }
          wait_until_blocked_or_done(writer)
          assert writer.alive?, "#{label}: the change waits for authorization"
          release << true
          result = Timeout.timeout(20) { worker.value }
          Timeout.timeout(20) { writer.value }
          assert result, label
          assert_equal "authorized", row.reload.state, "#{label}: the committed call is left to settle"
          CohortEmails::Settlement.new(clock: -> { NOW }).call(result.attempt, result.response)
          assert_equal "accepted", row.reload.state, label
          assert_equal 1, sent.size, label
        end
        assert_nil attempt(row, transport: refusing_transport, signer_ids:), "#{label}: no second send"
      end
    end
  end

  test "a non-approver admin's confirmed manual send returns to review when they lose authority before fan-out" do
    losses = {
      demotion: ->(fixture) { SchoolDirectory.new(admin_context(fixture, fixture.backup)).update(fixture.admin.id, role: "instructor") },
      revocation: ->(fixture) { SchoolDirectory.new(admin_context(fixture, fixture.backup)).revoke(fixture.admin.id) },
      deletion: ->(fixture) { complete(processing_request(fixture.admin), operator: fixture.backup) }
    }
    losses.each do |name, loss|
      fixture = school("Manual#{@schools.size}")
      add_manual(fixture)
      learners = [ learner(fixture, "first"), learner(fixture, "second") ]
      approve(fixture, actor: fixture.backup)
      confirm_manual(fixture, fixture.admin)
      occurrence = CohortEmailOccurrence.find_by!(cohort: fixture.cohort, source_kind: "manual")
      assert_equal [ "active", fixture.admin.id ], occurrence.values_at(:state, :created_by_id), name
      assert_empty CohortEmailRecipientDelivery.where(occurrence_id: occurrence.id), "#{name}: before fan-out"

      loss.call(fixture)

      assert_equal "review_required", occurrence.reload.state, name
      assert CohortEmailAttentionItem.open.exists?(cohort: fixture.cohort, dedupe_key: "signer_needs_reassignment:cohort",
        reason_code: "signer_needs_reassignment"), "#{name}: the cohort alert opens"
      review = timeline(fixture, fixture.backup)
      assert_equal [ true, true ], review.values_at("needs_reapproval", "can_approve"), name
      assert_includes review.fetch("changes").pluck("key"), "blockers", "#{name}: the timeline lists the held send"
      plan(fixture)
      assert_empty CohortEmailRecipientDelivery.where(occurrence_id: occurrence.id), "#{name}: nothing fans out while held"

      approve(fixture, actor: fixture.backup)
      assert_equal "active", occurrence.reload.state, name
      assert_empty CohortEmailAttentionItem.open.where(cohort: fixture.cohort, reason_code: "signer_needs_reassignment"), name
      sent = []
      [ NOW, NOW + 1.hour, NOW + 2.hours ].each do |instant|
        plan(fixture)
        dispatch(fixture, sent, at: instant)
      end
      manual = sent.select { |mail| mail.fetch("subject") == "Blockers notice" }
      assert_equal learners.map(&:email).sort, manual.pluck("to").sort, "#{name}: each recipient gets exactly one send"
    end
  end

  test "an admin whose deletion completed cannot approve or confirm while their membership stays active" do
    fixture = school("North")
    add_manual(fixture)
    approve(fixture, actor: fixture.backup)
    complete(processing_request(fixture.admin), operator: fixture.backup)
    assert SchoolMembership.find_by!(school: fixture.school, user: fixture.admin).active?
    widen_window(fixture)

    assert_raises(SchoolContext::Denied) { approve(fixture) }
    assert_raises(SchoolContext::Denied) { confirm_manual(fixture, fixture.admin) }
    assert_empty CohortEmailScheduleRevision.where(approved_by_id: fixture.admin.id)
    assert_empty CohortEmailOccurrence.where(created_by_id: fixture.admin.id)
    approve(fixture, actor: fixture.backup)
    assert_equal fixture.backup.id, CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort).approved_by_id
  end

  def test_deleted_admin_approval_and_confirmation_race_completion_in_both_orders
    actions = {
      approve: ->(fixture) { approve(fixture) },
      confirm: ->(fixture) { confirm_manual(fixture, fixture.admin) }
    }
    actions.each do |name, action|
      %i[completion_first actor_first].each do |order|
        label = "#{name} #{order}"
        fixture = school("Race#{@schools.size}")
        add_manual(fixture)
        approve(fixture, actor: fixture.backup)
        widen_window(fixture) if name == :approve
        request = processing_request(fixture.admin)
        before = CohortEmailScheduleRevision.where(cohort: fixture.cohort).ids

        if order == :completion_first
          worker = nil
          race_transaction do
            complete(request, operator: fixture.backup)
            worker = in_thread do
              race_transaction { action.call(fixture) }
              :done
            rescue SchoolContext::Denied
              :denied
            end
            wait_until_blocked_or_done(worker)
            assert worker.alive?, "#{label}: the action waits for completion"
          end
          assert_equal :denied, Timeout.timeout(20) { worker.value }, label
          assert_equal before, CohortEmailScheduleRevision.where(cohort: fixture.cohort).ids, label
          assert_empty CohortEmailOccurrence.where(cohort: fixture.cohort, source_kind: "manual"), label
        else
          locked, release = Queue.new, Queue.new
          worker = in_thread do
            race_transaction do
              action.call(fixture)
              locked << true
              release.pop
            end
            :done
          end
          Timeout.timeout(20) { locked.pop }
          writer = in_thread { race_transaction { complete(request, operator: fixture.backup) } }
          wait_until_blocked_or_done(writer)
          assert writer.alive?, "#{label}: completion waits for the action"
          release << true
          assert_equal :done, Timeout.timeout(20) { worker.value }, label
          Timeout.timeout(20) { writer.value }
          # Completion withdrew what the action committed and held it for review.
          if name == :approve
            assert_empty CohortEmailScheduleRevision.active.where(cohort: fixture.cohort), label
          else
            assert_equal "review_required", CohortEmailOccurrence.find_by!(cohort: fixture.cohort, source_kind: "manual").state, label
          end
          assert CohortEmailAttentionItem.open.exists?(cohort: fixture.cohort, dedupe_key: "signer_needs_reassignment:cohort"), label
        end
        assert DataDeletionRequest.find(request.id).status_completed?, label
        assert_empty CohortEmailScheduleRevision.where(approved_by_id: fixture.admin.id), "#{label}: no revision names the deleted admin"
        assert_empty CohortEmailOccurrence.where(created_by_id: fixture.admin.id), "#{label}: no occurrence names the deleted admin"
      end
    end
  end

  test "an approval left by an admin whose deletion completed is withdrawn when they lose a membership" do
    fixture = school("North")
    approve(fixture, actor: fixture.backup)
    complete(processing_request(fixture.admin), operator: fixture.backup)
    # An approval that predates the completed-deletion check.
    revision = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort)
    revision.update_columns(approved_by_id: fixture.admin.id)
    row = delivery(occurrence(fixture), learner(fixture, "learner"))

    ApplicationRecord.transaction do
      CohortEmails::DeletionHandler.revoke_authority!(fixture.admin.id, school_id: fixture.school.id)
    end

    assert revision.reload.superseded_at, "A completed deletion is never approval authority"
    assert_equal [ "review_required", "signer_needs_reassignment" ], row.reload.values_at(:state, :reason_code)
  end

  test "losing authority leaves an unstarted delivery past its cutoff for expiry" do
    fixture = school("North")
    approve(fixture)
    occurrence = occurrence(fixture)
    lapsed = delivery(occurrence, learner(fixture, "lapsed"), resolved_cutoff_at: Time.current - 1.hour)
    queued = delivery(occurrence, learner(fixture, "queued"))

    SchoolDirectory.new(admin_context(fixture)).revoke(fixture.signer.id)

    assert_equal [ "review_required", "signer_needs_reassignment" ], queued.reload.values_at(:state, :reason_code)
    assert_equal [ "planned", nil ], lapsed.reload.values_at(:state, :reason_code)
    refute CohortEmailAttentionItem.open.exists?(recipient_delivery_id: lapsed.id), "No unactionable reassignment item"
    assert CohortEmails::Settlement.new.expire(lapsed)
    assert_equal [ "expired", "cutoff_expired" ], lapsed.reload.values_at(:state, :reason_code)
  end

  test "a demoted approver's own unsent mail is held with everyone else's" do
    staff_rules = RULES.merge("audience" => { "students" => true, "staff" => true, "include_pending_students" => false })
    fixture = school("North", rules: staff_rules)
    assign_as_prior_instructor(fixture.school, fixture.cohort, fixture.admin)
    approve(fixture)
    occurrence = occurrence(fixture)
    own = delivery(occurrence, fixture.admin)
    other = delivery(occurrence, learner(fixture, "learner"))

    SchoolDirectory.new(admin_context(fixture, fixture.backup)).update(fixture.admin.id, role: "instructor")

    [ own, other ].each do |row|
      assert_equal [ "review_required", "signer_needs_reassignment" ], row.reload.values_at(:state, :reason_code)
      assert CohortEmailAttentionItem.open.exists?(dedupe_key: "signer_needs_reassignment:delivery:#{row.id}")
    end
    approve(fixture, actor: fixture.backup)
    assert_equal [ [ "planned", nil ] ] * 2, [ own, other ].map { |row| row.reload.values_at(:state, :reason_code) }

    sent = []
    dispatch(fixture, sent)
    assert_equal [ fixture.admin.email, other.recipient_user.email ].sort, sent.pluck("to").sort
    assert_equal [ "accepted", "accepted" ], [ own.reload.state, other.reload.state ]
  end

  test "demotion discovers stored signer references after remap without reapproval and fences only affected cohorts" do
    first = school("North")
    second = school("West", signer: first.signer)
    second_cohort = Cohort.create!(school_id: first.school.id, curriculum: first.cohort.curriculum,
      name: "North cohort 2", start_date: START, end_date: START + 7, status: :active)
    assign_as_prior_instructor(first.school, second_cohort, first.signer)
    template = CohortEmailTemplateVersion.find_by!(school: first.school, template_key: "welcome")
    CohortEmailConfiguration.create!(school: first.school, cohort: second_cohort,
      phase_bindings: { "live" => { "label" => "Live class", "start_anchor" => { "kind" => "cohort_start" },
        "end_anchor" => { "kind" => "cohort_end" } } },
      send_window_override: { "weekdays" => WINDOW.fetch("weekdays"), "start_minute" => 540, "end_minute" => 720 },
      sequence_overrides: { "mode" => "custom", "omitted_keys" => [], "entries" => [
        { "key" => "welcome", "template_key" => "welcome", "template_version_id" => template.id, "variant_overrides" => {} }
      ] })
    CohortEmailRoleAssignment.create!(school: first.school, cohort: second_cohort, role_key: "program_lead", staff_user: first.signer)
    keep_fixture = Fixture.new(school: first.school, cohort: second_cohort, admin: first.admin, backup: first.backup, signer: first.signer)

    approve(first, actor: first.backup)
    approve(keep_fixture, actor: first.backup)
    approve(second, actor: second.backup)

    affected_occ = occurrence(first)
    affected_row = delivery(affected_occ, learner(first, "affected"))
    kept_occ = occurrence(keep_fixture)
    kept_row = delivery(kept_occ, learner(keep_fixture, "kept"))
    other_school_occ = occurrence(second)
    other_school_row = delivery(other_school_occ, learner(second, "west"))

    # Remap Cohort 1 from signer to backup WITHOUT reapproving.
    remap(first, first.backup)
    assert_equal first.backup.id, CohortEmailRoleAssignment.find_by!(cohort: first.cohort, role_key: "program_lead").staff_user_id

    # Demoting signer to instructor loses authority in Cohort 1 (unassigned) but keeps it in Cohort 2 (assigned) and School West.
    as(first.admin, first) { |headers| patch "/api/v1/users/#{first.signer.id}", headers:, params: { role: "instructor" }, as: :json }
    assert_response :ok

    assert_equal first.backup.id, CohortEmailRoleAssignment.find_by!(cohort: first.cohort, role_key: "program_lead").staff_user_id,
      "Existing valid remapped assignment is preserved"
    assert_equal "review_required", affected_occ.reload.state
    assert_includes affected_occ.message_snapshot.to_json, first.signer.full_name, "Demotion preserves stored copy"
    assert_equal [ "review_required", "signer_needs_reassignment" ], affected_row.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(cohort: first.cohort, dedupe_key: "signer_needs_reassignment:cohort")
    assert CohortEmailAttentionItem.open.exists?(cohort: first.cohort, dedupe_key: "signer_needs_reassignment:delivery:#{affected_row.id}")

    # Cohort 2 (still assigned instructor) and School West are untouched.
    assert_equal "active", kept_occ.reload.state
    assert_equal [ "planned", nil ], kept_row.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(cohort: second_cohort)
    assert_equal "active", other_school_occ.reload.state
    assert_equal [ "planned", nil ], other_school_row.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(cohort: second.cohort)

    # Reapproving Cohort 1 uses the preserved remapped assignment and sends once.
    approve(first, actor: first.backup)
    sent = []
    dispatch(first, sent)
    affected_mails = sent.select { |mail| mail.fetch("to") == affected_row.recipient_user.email }
    assert_equal 1, affected_mails.size
    assert_includes affected_mails.sole.fetch("html"), first.backup.full_name
    assert_equal "accepted", affected_row.reload.state
  end

  test "cohort assignment loss discovers stored signer references after remap without reapproval and ignores historical cohorts" do
    fixture = school("North", signer_role: :instructor)
    other_cohort = Cohort.create!(school_id: fixture.school.id, curriculum: fixture.cohort.curriculum,
      name: "North cohort 2", start_date: START, end_date: START + 7, status: :active)
    CohortInstructorAssignment.create!(cohort: other_cohort, user: fixture.signer)
    template = CohortEmailTemplateVersion.find_by!(school: fixture.school, template_key: "welcome")
    CohortEmailConfiguration.create!(school: fixture.school, cohort: other_cohort,
      phase_bindings: { "live" => { "label" => "Live class", "start_anchor" => { "kind" => "cohort_start" },
        "end_anchor" => { "kind" => "cohort_end" } } },
      send_window_override: { "weekdays" => WINDOW.fetch("weekdays"), "start_minute" => 540, "end_minute" => 720 },
      sequence_overrides: { "mode" => "custom", "omitted_keys" => [], "entries" => [
        { "key" => "welcome", "template_key" => "welcome", "template_version_id" => template.id, "variant_overrides" => {} }
      ] })
    CohortEmailRoleAssignment.create!(school: fixture.school, cohort: other_cohort, role_key: "program_lead", staff_user: fixture.signer)
    other_fixture = Fixture.new(school: fixture.school, cohort: other_cohort, admin: fixture.admin, backup: fixture.backup, signer: fixture.signer)

    approve(fixture)
    approve(other_fixture)
    affected_occ = occurrence(fixture)
    affected_row = delivery(affected_occ, learner(fixture, "affected"))
    other_occ = occurrence(other_fixture)
    other_row = delivery(other_occ, learner(other_fixture, "other"))

    # Remap Cohort 1 to backup WITHOUT reapproving, then remove signer's cohort assignment.
    remap(fixture, fixture.backup)
    as(fixture.admin, fixture) { |headers| delete "/api/v1/cohorts/#{fixture.cohort.id}/instructor_assignments/#{fixture.signer.id}", headers: }
    assert_response :no_content

    assert_equal fixture.backup.id, CohortEmailRoleAssignment.find_by!(cohort: fixture.cohort, role_key: "program_lead").staff_user_id
    assert_equal "review_required", affected_occ.reload.state
    assert_equal [ "review_required", "signer_needs_reassignment" ], affected_row.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(cohort: fixture.cohort, dedupe_key: "signer_needs_reassignment:cohort")
    assert CohortEmailAttentionItem.open.exists?(cohort: fixture.cohort, dedupe_key: "signer_needs_reassignment:delivery:#{affected_row.id}")

    # Cohort 2 is untouched.
    assert_equal "active", other_occ.reload.state
    assert_equal [ "planned", nil ], other_row.reload.values_at(:state, :reason_code)
    assert_equal fixture.signer.id, CohortEmailRoleAssignment.find_by!(cohort: other_cohort, role_key: "program_lead").staff_user_id

    # Now remap Cohort 2, reapprove it (so signer only appears in a superseded revision) and complete its occurrence.
    remap(other_fixture, fixture.backup)
    approve(other_fixture)
    other_occ.update!(state: "completed")
    other_row.update!(state: "accepted", settled_at: NOW)
    statements = capture_sql do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/cohorts/#{other_cohort.id}/instructor_assignments/#{fixture.signer.id}", headers: }
    end
    assert_response :no_content
    assert_empty statements.grep(EMAIL_WRITE), "Historical superseded/completed references trigger no cohort email writes"
    assert_empty statements.grep(/FROM "cohorts".* FOR /), "Historical superseded/completed references do not lock the cohort"
  end

  test "ineligible recipients do not get delivery-level reassignment alerts while eligible learners, suppressed, and in-flight rows are preserved" do
    staff_rules = RULES.merge("audience" => { "students" => true, "staff" => true, "include_pending_students" => false })
    fixture = school("North", rules: staff_rules)
    approve(fixture)
    occ = occurrence(fixture)

    eligible = delivery(occ, learner(fixture, "eligible"))
    dropped_user = learner(fixture, "dropped")
    dropped = delivery(occ, dropped_user)
    dropped_old_alert = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "required_mail_held:delivery:#{dropped.id}", reason_code: "required_mail_held",
      schedule_revision_id: occ.schedule_revision_id, occurrence_id: occ.id, recipient_delivery_id: dropped.id)
    unenrolled_user = learner(fixture, "unenrolled")
    unenrolled = delivery(occ, unenrolled_user)
    excluded_user = learner(fixture, "excluded")
    excluded = delivery(occ, excluded_user)
    dropped_ambiguous_user = learner(fixture, "dropped-ambiguous")
    dropped_ambiguous = delivery(occ, dropped_ambiguous_user, **attempted("retryable_uncertain"), ever_ambiguous: true)
    dropped_in_flight_user = learner(fixture, "dropped-in-flight")
    dropped_in_flight = in_flight(delivery(occ, dropped_in_flight_user), fixture)
    suppressed = delivery(occ, learner(fixture, "suppressed"), state: "failed", reason_code: "suppressed", settled_at: NOW)
    suppressed_alert = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "required_mail_suppressed:delivery:#{suppressed.id}", reason_code: "required_mail_suppressed",
      schedule_revision_id: occ.schedule_revision_id, occurrence_id: occ.id, recipient_delivery_id: suppressed.id)
    revoked_signer_own = delivery(occ, fixture.signer)

    # Make recipients ineligible before signer loss.
    Enrollment.find_by!(cohort: fixture.cohort, user: dropped_user).update!(status: :dropped)
    Enrollment.find_by!(cohort: fixture.cohort, user: unenrolled_user).destroy!
    DataDeletionRequest.create!(user: excluded_user, status: :pending)
    Enrollment.find_by!(cohort: fixture.cohort, user: dropped_ambiguous_user).update!(status: :dropped)
    Enrollment.find_by!(cohort: fixture.cohort, user: dropped_in_flight_user).update!(status: :dropped)

    as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
    assert_response :ok

    # Eligible learner and cohort-level review still open reassignment items.
    assert_equal [ "review_required", "signer_needs_reassignment" ], eligible.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(cohort: fixture.cohort, dedupe_key: "signer_needs_reassignment:cohort")
    assert CohortEmailAttentionItem.open.exists?(cohort: fixture.cohort, dedupe_key: "signer_needs_reassignment:delivery:#{eligible.id}")

    # Dropped, unenrolled, and revoked signer's own unattempted rows are deferred to review_required (not permanently skipped at L11)
    # with no delivery-level alerts and prior alerts closed; truly deletion-excluded rows remain sticky skipped.
    [ dropped, unenrolled, revoked_signer_own ].each do |row|
      assert_equal [ "review_required", "signer_needs_reassignment", nil ], row.reload.values_at(:state, :reason_code, :settled_at)
      assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: row.id)
    end
    assert_equal [ "skipped", "not_eligible_for_email", nil ], excluded.reload.values_at(:state, :reason_code, :replay_body)
    assert_not_nil excluded.settled_at
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: excluded.id)
    assert_equal "no_longer_applicable", dropped_old_alert.reload.resolution_code
    assert_not_nil dropped_old_alert.resolved_at

    # Ambiguous retry for a dropped learner stays uncertain with private reason and no alert.
    assert_equal [ "uncertain", "not_eligible_for_email", nil ], dropped_ambiguous.reload.values_at(:state, :reason_code, :replay_body)
    assert_not_nil dropped_ambiguous.settled_at
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: dropped_ambiguous.id)

    # Already-authorized in-flight delivery for a dropped learner stays signer-invalidated (not frozen at L11) while still settling late acceptance.
    assert_equal [ "authorized", "reapproval_required" ], dropped_in_flight.attempt.reload.values_at(:state, :reason_code)
    assert_equal true, dropped_in_flight.attempt.dispatch_timing["signer_invalidated"]
    assert CohortEmails::Settlement.new(clock: -> { NOW }).call(dropped_in_flight.attempt, dropped_in_flight.response)
    assert_equal "accepted", dropped_in_flight.attempt.reload.state
    assert_nil dropped_in_flight.attempt.reason_code

    # Already-suppressed terminal delivery and its alert remain intact.
    assert_equal [ "failed", "suppressed" ], suppressed.reload.values_at(:state, :reason_code)
    assert_nil suppressed_alert.reload.resolved_at
  end

  test "demotion discovers held review_required Update confirmations across cohorts without locking unrelated terminal history" do
    fixture = school("North")
    cohort_b = Cohort.create!(school_id: fixture.school.id, curriculum: fixture.cohort.curriculum,
      name: "North cohort B", start_date: START, end_date: START + 7, status: :active)
    cohort_c = Cohort.create!(school_id: fixture.school.id, curriculum: fixture.cohort.curriculum,
      name: "North cohort C", start_date: START, end_date: START + 7, status: :active)

    # Cohort A: remapped stored signer reference (actor A is fixture.signer, who is also an admin).
    approve(fixture, actor: fixture.backup)
    occ_a = occurrence(fixture)
    row_a = delivery(occ_a, learner(fixture, "cohort-a"))
    remap(fixture, fixture.backup)

    # Cohort B: School-signed Update previously confirmed by fixture.signer, held in review_required
    # after a material edit cleared live announcement confirmer options, leaving created_by_id and an unsent copy.
    learner_b = person("North-cohort-b", fixture.school, :student)
    Enrollment.create!(school_id: fixture.school.id, cohort: cohort_b, user: learner_b, status: :active)
    update_b = Announcement.create!(school_id: fixture.school.id, cohort: cohort_b, author: fixture.signer,
      title: "Cohort B update", body: "Edited body", audience: :cohort, status: :published, published_at: NOW - 2.hours,
      cohort_email_options: { "consent" => false, "actor_id" => nil, "signer_user_id" => nil, "cleared_reason" => "material_edit" })
    occ_b = CohortEmailOccurrence.create!(school: fixture.school, cohort: cohort_b, created_by: fixture.signer,
      template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, occurrence_key: "announcement:#{update_b.id}",
      source_kind: CohortEmails::UpdateEmail::SOURCE_KIND, source_key: "announcement:#{update_b.id}",
      activation_version: SchoolSetting.find_by!(school_id: fixture.school.id).cohort_email_activation_version,
      state: "review_required", anchor_date: START, scheduled_at: NOW - 1.hour, expires_at: (START + 8).in_time_zone("UTC"),
      message_snapshot: {
        "name" => "Cohort B update",
        "rules" => { "category" => "required_logistics", "signer_role_key" => "school",
          "audience" => { "students" => true, "staff" => false } },
        "signer_inputs" => [ { "role_key" => "school", "staff_user_id" => nil } ]
      })
    row_b = delivery(occ_b, learner_b, state: "review_required", reason_code: "reapproval_required")
    old_alert_b = CohortEmailAttentionItem.create_or_find_open!(cohort: cohort_b,
      dedupe_key: "reapproval_required:delivery:#{row_b.id}", reason_code: "reapproval_required",
      occurrence_id: occ_b.id, recipient_delivery_id: row_b.id)

    # Cohort C: unrelated earlier terminal confirmation by fixture.signer (no unsent copies).
    learner_c = person("North-cohort-c", fixture.school, :student)
    Enrollment.create!(school_id: fixture.school.id, cohort: cohort_c, user: learner_c, status: :active)
    occ_c = CohortEmailOccurrence.create!(school: fixture.school, cohort: cohort_c, created_by: fixture.signer,
      template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, occurrence_key: "announcement:999999",
      source_kind: CohortEmails::UpdateEmail::SOURCE_KIND, source_key: "announcement:999999",
      activation_version: SchoolSetting.find_by!(school_id: fixture.school.id).cohort_email_activation_version,
      state: "completed", anchor_date: START - 10, scheduled_at: NOW - 10.days, expires_at: NOW - 5.days,
      message_snapshot: {
        "name" => "Old terminal update",
        "rules" => { "category" => "required_logistics", "signer_role_key" => "school",
          "audience" => { "students" => true, "staff" => false } },
        "signer_inputs" => [ { "role_key" => "school", "staff_user_id" => nil } ]
      })
    row_c = delivery(occ_c, learner_c, state: "accepted", settled_at: NOW - 9.days)

    # Demote fixture.signer from admin to instructor; must not raise KeyError or lock Cohort C.
    locked_cohort_ids = capture_cohort_lock_ids do
      as(fixture.admin, fixture) do |headers|
        patch "/api/v1/users/#{fixture.signer.id}", headers:, as: :json, params: { role: "instructor" }
      end
    end
    assert_response :ok

    assert_equal "review_required", occ_a.reload.state
    assert_equal [ "review_required", "signer_needs_reassignment" ], row_a.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(cohort: fixture.cohort, dedupe_key: "signer_needs_reassignment:delivery:#{row_a.id}")

    assert_equal "review_required", occ_b.reload.state
    assert_equal [ "review_required", "signer_needs_reassignment" ], row_b.reload.values_at(:state, :reason_code)
    assert_equal "no_longer_applicable", old_alert_b.reload.resolution_code
    assert CohortEmailAttentionItem.open.exists?(cohort: cohort_b, dedupe_key: "signer_needs_reassignment:delivery:#{row_b.id}")

    # Cohort C was not locked and its terminal history is untouched.
    assert_equal "completed", occ_c.reload.state
    assert_equal "accepted", row_c.reload.state
    assert_includes locked_cohort_ids, fixture.cohort.id, "Affected Cohort A must be locked: #{locked_cohort_ids.inspect}"
    assert_includes locked_cohort_ids, cohort_b.id, "Affected Cohort B must be locked: #{locked_cohort_ids.inspect}"
    assert_not_includes locked_cohort_ids, cohort_c.id, "Terminal confirmation cohort C must not be locked: #{locked_cohort_ids.inspect}"
  end

  test "authorized deliveries for dropped recipients (before or after signer loss) handle rejection, reclaim, and cutoff privately while eligible controls still alert" do
    fixture = school("North")
    approve(fixture)
    occ = occurrence(fixture)

    dropped_accept_user = learner(fixture, "dropped-accept")
    dropped_reject_user = learner(fixture, "dropped-reject")
    dropped_reclaim_user = learner(fixture, "dropped-reclaim")
    post_loss_reject_user = learner(fixture, "post-loss-reject")
    post_loss_reclaim_user = learner(fixture, "post-loss-reclaim")
    post_loss_cutoff_user = learner(fixture, "post-loss-cutoff")
    eligible_reject_user = learner(fixture, "eligible-reject")
    eligible_reclaim_user = learner(fixture, "eligible-reclaim")
    eligible_cutoff_user = learner(fixture, "eligible-cutoff")

    dropped_accept = in_flight(delivery(occ, dropped_accept_user), fixture)
    dropped_reject = in_flight(delivery(occ, dropped_reject_user), fixture)
    dropped_reclaim = in_flight(delivery(occ, dropped_reclaim_user), fixture)
    post_loss_reject = in_flight(delivery(occ, post_loss_reject_user), fixture)
    post_loss_reclaim = in_flight(delivery(occ, post_loss_reclaim_user), fixture)
    post_loss_cutoff = in_flight(delivery(occ, post_loss_cutoff_user), fixture)
    eligible_reject = in_flight(delivery(occ, eligible_reject_user), fixture)
    eligible_reclaim = in_flight(delivery(occ, eligible_reclaim_user), fixture)
    eligible_cutoff = in_flight(delivery(occ, eligible_cutoff_user), fixture)

    # Drop the first three BEFORE signer loss.
    [ dropped_accept_user, dropped_reject_user, dropped_reclaim_user ].each do |user|
      Enrollment.find_by!(cohort: fixture.cohort, user:).update!(status: :dropped)
    end

    as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
    assert_response :ok

    # Drop the next three AFTER signer loss (before rejection, reclaim, or cutoff expiry).
    [ post_loss_reject_user, post_loss_reclaim_user, post_loss_cutoff_user ].each do |user|
      Enrollment.find_by!(cohort: fixture.cohort, user:).update!(status: :dropped)
    end

    # 1. Late acceptance preserves real receipt outcome even for dropped recipient.
    assert_equal [ "authorized", "reapproval_required" ], dropped_accept.attempt.reload.values_at(:state, :reason_code)
    assert CohortEmails::Settlement.new(clock: -> { NOW }).call(dropped_accept.attempt, dropped_accept.response)
    assert_equal [ "accepted", nil ], dropped_accept.attempt.reload.values_at(:state, :reason_code)
    assert_not_nil dropped_accept.attempt.provider_id

    # 2. Definitive rejection for learners dropped before OR after signer loss settles privately with no required alert.
    reject_response = CohortEmails::Transport::Response.new(status: 422, body: JSON.generate(message: "invalid"), headers: "")
    [ dropped_reject, post_loss_reject ].each do |flight|
      assert_equal [ "authorized", "reapproval_required" ], flight.attempt.reload.values_at(:state, :reason_code)
      assert_nil CohortEmails::Settlement.new(clock: -> { NOW }).call(flight.attempt, reject_response)
      assert_equal [ "skipped", "not_eligible_for_email", nil ], flight.attempt.reload.values_at(:state, :reason_code, :replay_body)
      assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: flight.attempt.id)
    end

    # 3. Expired reclaim for learners dropped before OR after signer loss preserves uncertainty privately and never reauthorizes.
    expired_clock = -> { NOW + 5.minutes }
    [ dropped_reclaim, post_loss_reclaim ].each do |flight|
      assert_equal [ "authorized", "reapproval_required" ], flight.attempt.reload.values_at(:state, :reason_code)
      assert_nil CohortEmails::DeliveryAttempt.new(transport: refusing_transport, clock: expired_clock)
        .call(CohortEmailRecipientDelivery.includes(:occurrence).find(flight.attempt.id)) { true }
      assert_equal [ "uncertain", "not_eligible_for_email", nil ], flight.attempt.reload.values_at(:state, :reason_code, :replay_body)
      assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: flight.attempt.id)
    end

    # 4. Eligible controls still open normal required alerts on rejection and expired reclaim.
    assert_equal [ "authorized", "reapproval_required" ], eligible_reject.attempt.reload.values_at(:state, :reason_code)
    assert_nil CohortEmails::Settlement.new(clock: -> { NOW }).call(eligible_reject.attempt, reject_response)
    assert_equal [ "failed", "provider_rejected" ], eligible_reject.attempt.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: eligible_reject.attempt.id, reason_code: "required_mail_failed")

    assert_equal [ "authorized", "reapproval_required" ], eligible_reclaim.attempt.reload.values_at(:state, :reason_code)
    assert_nil CohortEmails::DeliveryAttempt.new(transport: refusing_transport, clock: expired_clock)
      .call(CohortEmailRecipientDelivery.includes(:occurrence).find(eligible_reclaim.attempt.id)) { true }
    assert_equal [ "uncertain", "reapproval_required" ], eligible_reclaim.attempt.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: eligible_reclaim.attempt.id, reason_code: "required_mail_uncertain")

    # 5. Cutoff expiry via MaintenancePass: learner dropped after signer loss settles privately with no required alert,
    #    while eligible cutoff control STILL opens required_mail_uncertain.
    cutoff_time = post_loss_cutoff.attempt.resolved_cutoff_at + 5.minutes
    CohortEmails::MaintenancePass.new(clock: -> { cutoff_time }, live_clock: -> { cutoff_time }).call(school_id: fixture.school.id)
    assert_equal [ "uncertain", "not_eligible_for_email", nil ], post_loss_cutoff.attempt.reload.values_at(:state, :reason_code, :replay_body)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: post_loss_cutoff.attempt.id)

    assert_equal [ "uncertain", "reapproval_required" ], eligible_cutoff.attempt.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: eligible_cutoff.attempt.id, reason_code: "required_mail_uncertain")
  end

  test "optional and variant-dependent deliveries defer per-delivery alerts without stale terminal drops" do
    # 1. Required base with only optional progress variants (nil variant_key before attempt).
    optional_variants_rules = RULES.merge(
      "category" => "required_logistics",
      "variants" => [
        { "key" => "started", "progress_filter" => "started", "enabled" => true, "category" => "optional",
          "subject" => "Keep going {first_name}", "body" => "Nice start!" },
        { "key" => "not_started", "progress_filter" => "not_started", "enabled" => true, "category" => "optional",
          "subject" => "Ready to start {first_name}", "body" => "Jump in whenever you're ready." }
      ]
    )
    fixture = school("Variants", rules: optional_variants_rules)
    approve(fixture)
    occ = occurrence(fixture)
    opted_out_variant = learner(fixture, "opted-out-variant")
    SchoolMembership.find_by!(school: fixture.school, user: opted_out_variant).update!(optional_cohort_email_enabled: false)
    variant_row = delivery(occ, opted_out_variant, variant_key: nil)

    # 2. Optional base with a required 'started' variant, plus a known attempted base optional copy (variant_key: nil, attempt_required_logistics: false).
    mixed_rules = RULES.merge(
      "category" => "optional",
      "variants" => [
        { "key" => "started", "progress_filter" => "started", "enabled" => true, "category" => "required_logistics",
          "subject" => "Important update {first_name}", "body" => "Required logistics for started learners." }
      ]
    )
    revision = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort)
    mixed_snapshot = occ.message_snapshot.merge("rules" => mixed_rules)
    mixed_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, schedule_revision: revision,
      template_version_id: occ.template_version_id, template_key: "welcome", sequence_entry_key: "welcome-mixed",
      occurrence_key: "entry:welcome-mixed", source_kind: "fixed_schedule", source_key: "welcome-mixed",
      activation_version: revision.activation_version, state: "active", anchor_date: START, message_snapshot: mixed_snapshot,
      scheduled_at: NOW.change(min: 0), expires_at: (START + 8).in_time_zone("UTC"),
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)
    no_progress_opted_out = learner(fixture, "no-progress-opted-out")
    SchoolMembership.find_by!(school: fixture.school, user: no_progress_opted_out).update!(optional_cohort_email_enabled: false)
    mixed_unattempted = delivery(mixed_occ, no_progress_opted_out, variant_key: nil)

    attempted_base_optional_user = learner(fixture, "attempted-base-optional")
    attempted_base_optional = delivery(mixed_occ, attempted_base_optional_user,
      **attempted("planned").merge(variant_key: nil, attempt_required_logistics: false))

    as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
    assert_response :ok

    # Cohort-level review action opens, but none of the optional/variant-uncertain/attempted-optional deliveries get named alerts.
    assert CohortEmailAttentionItem.open.exists?(cohort: fixture.cohort, dedupe_key: "signer_needs_reassignment:cohort")
    assert_equal [ "review_required", "signer_needs_reassignment" ], variant_row.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: variant_row.id)

    assert_equal [ "review_required", "signer_needs_reassignment" ], mixed_unattempted.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: mixed_unattempted.id)

    assert_equal [ "failed", "signer_needs_reassignment" ], attempted_base_optional.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: attempted_base_optional.id)
  end

  test "optional delivery is not terminally dropped on signer loss so opt-in recovers after reapproval and opt-out skips privately at dispatch" do
    optional_rules = RULES.merge("category" => "optional")
    fixture = school("OptPref", rules: optional_rules)
    approve(fixture)
    occ = occurrence(fixture)

    opt_in_later = learner(fixture, "opt-in-later")
    opt_out_later = learner(fixture, "opt-out-later")
    opt_in_membership = SchoolMembership.find_by!(school: fixture.school, user: opt_in_later)
    opt_out_membership = SchoolMembership.find_by!(school: fixture.school, user: opt_out_later)
    opt_in_membership.update!(optional_cohort_email_enabled: false)
    opt_out_membership.update!(optional_cohort_email_enabled: true)

    opt_in_row = delivery(occ, opt_in_later)
    opt_out_row = delivery(occ, opt_out_later)

    as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
    assert_response :ok

    # Neither delivery is terminally skipped; neither gets a named delivery-level alert; cohort-level alert is shown.
    assert CohortEmailAttentionItem.open.exists?(cohort: fixture.cohort, dedupe_key: "signer_needs_reassignment:cohort")
    [ opt_in_row, opt_out_row ].each do |row|
      assert_equal [ "review_required", "signer_needs_reassignment", nil ], row.reload.values_at(:state, :reason_code, :settled_at)
      assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: row.id)
    end

    # Preferences flip before reapproval and dispatch.
    opt_in_membership.update!(optional_cohort_email_enabled: true)
    opt_out_membership.update!(optional_cohort_email_enabled: false)

    remap(fixture, fixture.backup)
    approve(fixture)
    sent = []
    dispatch(fixture, sent)

    assert_equal [ opt_in_later.email ], sent.map { |mail| mail.fetch("to") }
    assert_equal "accepted", opt_in_row.reload.state
    assert_equal [ "skipped", "optional_opt_out" ], opt_out_row.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: opt_out_row.id)
  end

  test "unattempted progress-dependent rows with nil or stale stored variant_key never raise named required alerts on signer loss, timing, or real cutoff" do
    # Base required with two optional variants (plus a second occurrence with a required variant that can be stored stale at budget hold).
    base_req_two_opt = RULES.merge(
      "category" => "required_logistics",
      "variants" => [
        { "key" => "started", "progress_filter" => "started", "enabled" => true, "category" => "optional",
          "subject" => "Keep going {first_name}", "body" => "Nice start!" },
        { "key" => "not_started", "progress_filter" => "not_started", "enabled" => true, "category" => "optional",
          "subject" => "Ready {first_name}", "body" => "Jump in!" }
      ]
    )
    fixture = school("ProgCutoff", rules: base_req_two_opt)
    approve(fixture)
    occ_nil_variant = occurrence(fixture)

    opt_out_user = learner(fixture, "opt-out-nil")
    SchoolMembership.find_by!(school: fixture.school, user: opt_out_user).update!(optional_cohort_email_enabled: false)
    nil_variant_row = delivery(occ_nil_variant, opt_out_user, variant_key: nil)

    # Occurrence with optional base and a required variant (simulates variant_key stored stale at budget hold).
    stale_variant_rules = RULES.merge(
      "category" => "optional",
      "variants" => [
        { "key" => "started", "progress_filter" => "started", "enabled" => true, "category" => "required_logistics",
          "subject" => "Action needed {first_name}", "body" => "Please check in." }
      ]
    )
    revision = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort)
    stale_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, schedule_revision: revision,
      template_version_id: occ_nil_variant.template_version_id, template_key: "welcome", sequence_entry_key: "welcome-stale",
      occurrence_key: "entry:welcome-stale", source_kind: "fixed_schedule", source_key: "welcome-stale",
      activation_version: revision.activation_version, state: "active", anchor_date: START,
      message_snapshot: occ_nil_variant.message_snapshot.merge("rules" => stale_variant_rules),
      scheduled_at: NOW.change(min: 0), expires_at: (START + 8).in_time_zone("UTC"),
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)
    stale_signer_loss = delivery(stale_occ, learner(fixture, "stale-signer"), state: "held", reason_code: "budget_exceeded", variant_key: "started")
    stale_timing = delivery(stale_occ, learner(fixture, "stale-timing"), state: "held", reason_code: "budget_exceeded", variant_key: "started",
      resolved_cutoff_at: NOW + 10.minutes, dispatch_timing: TIMING.merge("signer_invalidated" => true))
    stale_cutoff = delivery(stale_occ, learner(fixture, "stale-cutoff"), state: "held", reason_code: "budget_exceeded", variant_key: "started")

    # Control: non-progress known-required occurrence MUST still raise required_mail_at_cutoff on real cutoff.
    known_req_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, schedule_revision: revision,
      template_version_id: occ_nil_variant.template_version_id, template_key: "welcome", sequence_entry_key: "welcome-req",
      occurrence_key: "entry:welcome-req", source_kind: "fixed_schedule", source_key: "welcome-req",
      activation_version: revision.activation_version, state: "active", anchor_date: START,
      message_snapshot: occ_nil_variant.message_snapshot.merge("rules" => RULES.merge("category" => "required_logistics")),
      scheduled_at: NOW.change(min: 0), expires_at: (START + 8).in_time_zone("UTC"),
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)
    known_req_row = delivery(known_req_occ, learner(fixture, "known-req"))

    # Control: attempted progress row with frozen attempt_required_logistics: true MUST preserve its frozen required category.
    frozen_req_row = delivery(stale_occ, learner(fixture, "frozen-req"),
      **attempted("retryable_uncertain").merge(variant_key: "started", attempt_required_logistics: true, ever_ambiguous: true))

    # 1. Delivery timing expiry (DeliveryAttempt#call past cutoff) on unattempted stale-variant progress row opens NO required alert.
    assert_nil CohortEmails::DeliveryAttempt.new(transport: refusing_transport, clock: -> { NOW + 15.minutes })
      .call(CohortEmailRecipientDelivery.includes(:occurrence).find(stale_timing.id)) { true }
    assert_equal [ "expired", "cutoff_expired" ], stale_timing.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: stale_timing.id)

    # 2. Signer loss on nil-variant and stale-variant unattempted progress rows opens NO named delivery-level alerts;
    #    frozen attempted required row STILL raises required_mail_uncertain.
    as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
    assert_response :ok
    [ nil_variant_row, stale_signer_loss, stale_cutoff ].each do |row|
      assert_equal [ "review_required", "signer_needs_reassignment" ], row.reload.values_at(:state, :reason_code)
      assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: row.id)
    end
    assert_equal [ "uncertain", "signer_needs_reassignment" ], frozen_req_row.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: frozen_req_row.id, reason_code: "required_mail_uncertain")

    # 3. Real cutoff expiry via MaintenancePass: neither nil-variant (base required / two optional) nor stored-stale-variant
    #    raises required_mail_at_cutoff, while known-required control DOES raise required_mail_at_cutoff.
    cutoff_time = known_req_row.resolved_cutoff_at + 5.minutes
    CohortEmails::MaintenancePass.new(clock: -> { cutoff_time }, live_clock: -> { cutoff_time }).call(school_id: fixture.school.id)
    [ nil_variant_row, stale_signer_loss, stale_cutoff ].each do |row|
      assert_equal [ "expired", "cutoff_expired" ], row.reload.values_at(:state, :reason_code)
      assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: row.id)
    end
    assert_equal [ "expired", "cutoff_expired" ], known_req_row.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: known_req_row.id, reason_code: "required_mail_at_cutoff")
  end

  test "ad-hoc signer review summary is review-only, closes when last copy expires concurrently, and preserves private authorized sibling precedence on retire" do
    fixture = school("AdHocSummary")
    approve(fixture)
    setting = SchoolSetting.find_by!(school_id: fixture.school.id)

    # 1. Optional ad-hoc one-off with two learners -> signer loss opens non-identifying occurrence summary.
    first_learner = learner(fixture, "adhoc-one")
    second_learner = learner(fixture, "adhoc-two")
    ad_hoc_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, created_by: fixture.signer,
      template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, occurrence_key: "one_off:summary-test",
      source_kind: "manual", source_key: "one_off:summary-test",
      activation_version: setting.cohort_email_activation_version, state: "active", anchor_date: START,
      scheduled_at: NOW.change(min: 0), expires_at: (START + 8).in_time_zone("UTC"),
      message_snapshot: {
        "name" => "Optional one-off", "subject" => "Hello {first_name}", "body" => "Optional note",
        "rules" => { "category" => "optional", "signer_role_key" => "program_lead",
          "audience" => { "students" => true, "staff" => false } },
        "signer_inputs" => [ { "role_key" => "program_lead", "staff_user_id" => fixture.signer.id } ]
      })
    first_row = delivery(ad_hoc_occ, first_learner)
    second_row = delivery(ad_hoc_occ, second_learner)

    as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
    assert_response :ok

    summary = CohortEmailAttentionItem.open.find_by!(cohort: fixture.cohort,
      dedupe_key: "signer_needs_reassignment:occurrence:#{ad_hoc_occ.id}")
    assert_nil summary.recipient_delivery_id

    # UI payload exposes reconfirm, hides recipient identity, and disables outside resolution.
    payload = CohortEmails::AttentionResolution.payload(summary, actionable: true)
    assert_nil payload[:recipient_name]
    assert_equal true, payload[:can_reconfirm_one_off]
    assert_equal false, payload[:can_resolve_separately]

    # API rejects resolved_separately with 409 without cancelling the occurrence or siblings.
    as(fixture.admin, fixture) do |headers|
      post "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items/#{summary.id}/resolve", headers:, as: :json,
        params: { resolution_code: "resolved_separately" }
    end
    assert_response :conflict
    assert_equal "review_required", ad_hoc_occ.reload.state
    assert_equal [ "review_required", "review_required" ], [ first_row.reload.state, second_row.reload.state ]
    assert_nil summary.reload.resolved_at

    # Concurrent expiries of both deliveries close the summary once the last copy becomes terminal.
    cutoff_time = first_row.resolved_cutoff_at + 5.minutes
    t1 = in_thread { CohortEmails::Settlement.new(clock: -> { cutoff_time }, live_clock: -> { cutoff_time }).expire(first_row) }
    t2 = in_thread { CohortEmails::Settlement.new(clock: -> { cutoff_time }, live_clock: -> { cutoff_time }).expire(second_row) }
    [ t1, t2 ].each { |thread| Timeout.timeout(20) { thread.value } }
    # Retry any row that yielded :locked under NOWAIT so both finish cleanly.
    CohortEmails::MaintenancePass.new(clock: -> { cutoff_time }, live_clock: -> { cutoff_time }).call(school_id: fixture.school.id)

    assert_equal [ "expired", "expired" ], [ first_row.reload.state, second_row.reload.state ]
    assert_equal "no_longer_applicable", summary.reload.resolution_code
    assert_not_nil summary.resolved_at
    CohortEmails::AttentionManager.new(fixture.school, clock: -> { cutoff_time }).call
    assert_empty Notification.where(notifiable: summary)

    # 2. Existing occurrence-level retire path preserves not_eligible_for_email on private authorized siblings
    #    while still allowing accepted late receipts.
    fixture2 = school("RetirePriv")
    approve(fixture2)
    sched_occ = occurrence(fixture2)
    public_row = delivery(sched_occ, learner(fixture2, "public-pending"))
    private_reject_user = learner(fixture2, "priv-auth-reject")
    private_accept_user = learner(fixture2, "priv-auth-accept")
    priv_reject = in_flight(delivery(sched_occ, private_reject_user), fixture2)
    priv_accept = in_flight(delivery(sched_occ, private_accept_user), fixture2)
    DataDeletionRequest.create!(user: private_reject_user, status: :pending)
    DataDeletionRequest.create!(user: private_accept_user, status: :pending)
    priv_reject.attempt.update!(reason_code: "not_eligible_for_email")
    priv_accept.attempt.update!(reason_code: "not_eligible_for_email")

    occ_alert = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture2.cohort,
      dedupe_key: "reapproval_required:occurrence:#{sched_occ.id}", reason_code: "reapproval_required",
      schedule_revision_id: sched_occ.schedule_revision_id, occurrence_id: sched_occ.id)
    as(fixture2.admin, fixture2) do |headers|
      post "/api/v1/cohorts/#{fixture2.cohort.id}/email_attention_items/#{occ_alert.id}/resolve", headers:, as: :json,
        params: { resolution_code: "resolved_separately" }
    end
    assert_response :ok
    assert_equal [ "cancelled", "resolved_separately" ], public_row.reload.values_at(:state, :reason_code)
    assert_equal [ "authorized", "not_eligible_for_email" ], priv_reject.attempt.reload.values_at(:state, :reason_code)
    assert_equal [ "authorized", "not_eligible_for_email" ], priv_accept.attempt.reload.values_at(:state, :reason_code)

    # Late acceptance still records real accepted receipt; rejection settles privately with no alert.
    assert CohortEmails::Settlement.new(clock: -> { NOW }).call(priv_accept.attempt, priv_accept.response)
    assert_equal [ "accepted", nil ], priv_accept.attempt.reload.values_at(:state, :reason_code)
    assert_not_nil priv_accept.attempt.provider_id

    reject_response = CohortEmails::Transport::Response.new(status: 422, body: JSON.generate(message: "invalid"), headers: "")
    assert_nil CohortEmails::Settlement.new(clock: -> { NOW }).call(priv_reject.attempt, reject_response)
    assert_equal [ "skipped", "not_eligible_for_email" ], priv_reject.attempt.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: priv_reject.attempt.id)
  end

  test "paused or dropped unattempted learners recover and send once if resumed before reapproval, or skip privately at cutoff if still ineligible" do
    fixture = school("Recoverable")
    approve(fixture)
    occ = occurrence(fixture)

    resumed_user = learner(fixture, "resumed")
    still_dropped_user = learner(fixture, "still-dropped")
    resumed_row = delivery(occ, resumed_user)
    still_dropped_row = delivery(occ, still_dropped_user)
    resumed_enrollment = Enrollment.find_by!(cohort: fixture.cohort, user: resumed_user)
    still_dropped_enrollment = Enrollment.find_by!(cohort: fixture.cohort, user: still_dropped_user)
    resumed_enrollment.update!(status: :dropped)
    still_dropped_enrollment.update!(status: :dropped)

    # Signer loss defers both to review_required without permanent skip or named delivery alerts.
    as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
    assert_response :ok
    [ resumed_row, still_dropped_row ].each do |row|
      assert_equal [ "review_required", "signer_needs_reassignment", nil ], row.reload.values_at(:state, :reason_code, :settled_at)
      assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: row.id)
    end

    # Without reapproval, a still-dropped learner hitting cutoff via MaintenancePass skips privately with no cutoff alert.
    cutoff_only_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort,
      schedule_revision: occ.schedule_revision, template_version_id: occ.template_version_id,
      template_key: "welcome", sequence_entry_key: "welcome-cutoff", occurrence_key: "entry:welcome-cutoff",
      source_kind: "fixed_schedule", source_key: "welcome-cutoff", activation_version: occ.activation_version,
      state: "review_required", anchor_date: START, message_snapshot: occ.message_snapshot,
      scheduled_at: NOW.change(min: 0), expires_at: NOW + 1.hour,
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)
    cutoff_dropped_row = delivery(cutoff_only_occ, still_dropped_user, state: "review_required",
      reason_code: "signer_needs_reassignment", resolved_cutoff_at: NOW + 30.minutes)
    CohortEmails::MaintenancePass.new(clock: -> { NOW + 1.hour }, live_clock: -> { NOW + 1.hour }).call(school_id: fixture.school.id)
    assert_equal [ "skipped", "not_eligible_for_email" ], cutoff_dropped_row.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: cutoff_dropped_row.id)

    # Resume first learner before reapproval; remap & reapprove; restored copy sends once, still-dropped skips privately.
    resumed_enrollment.update!(status: :active)
    remap(fixture, fixture.backup)
    approve(fixture)
    sent = []
    dispatch(fixture, sent)

    assert_equal [ resumed_user.email ], sent.map { |mail| mail.fetch("to") }
    assert_equal "accepted", resumed_row.reload.state
    assert_equal [ "skipped", "not_eligible_for_email" ], still_dropped_row.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: still_dropped_row.id)
  end

  test "expired manual confirmation with lingering authorized copy settles independently without putting active schedule entry in review" do
    fixture = school("ManualExp")
    manual_template = CohortEmailTemplateVersion.create!(school: fixture.school, template_key: "manual_check", version: 1,
      name: "Manual check", subject: "Manual check for {first_name}", body: "Hello from {sender_name}.",
      rules: CohortEmails::TemplateRules.normalize(RULES.merge("category" => "required_logistics", "trigger" => { "kind" => "manual" })))
    config = CohortEmailConfiguration.find_by!(cohort: fixture.cohort)
    config.update!(sequence_overrides: config.sequence_overrides.merge(
      "entries" => config.sequence_overrides.fetch("entries") + [
        { "key" => "manual_check", "template_key" => "manual_check", "template_version_id" => manual_template.id, "variant_overrides" => {} }
      ]
    ))
    # Map signer to backup and approve schedule with backup so fixture.signer is ONLY the confirmer of the expired manual send.
    remap(fixture, fixture.backup)
    approve(fixture, actor: fixture.backup)
    revision = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort)
    manual_entry = revision.schedule_snapshot.fetch("entries").find { |item| item["sequence_entry_key"] == "manual_check" }
    learner_user = learner(fixture, "manual-learner")

    # 1. Expired manual occurrence confirmed by fixture.signer with a lingering authorized delivery.
    expired_manual_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort,
      schedule_revision: revision, created_by: fixture.signer,
      template_version_id: manual_entry.fetch("template_version_id"), template_key: "manual_check",
      sequence_entry_key: manual_entry.fetch("sequence_entry_key"), occurrence_key: "manual:expired-1",
      source_kind: "manual", source_key: "manual:expired-1",
      activation_version: revision.activation_version, state: "active", anchor_date: START - 3,
      message_snapshot: manual_entry.slice("template_version_id", "template_key", "rules", "signer_inputs",
        "progress_modules", "message_digest", "material_digest"),
      scheduled_at: 2.days.ago, expires_at: 1.hour.ago)

    lingering = delivery(expired_manual_occ, learner_user, state: "authorized", reason_code: nil,
      attempt_number: 1, attempt_token: SecureRandom.uuid, first_attempted_at: NOW - 2.minutes,
      attempt_lease_expires_at: NOW + 2.minutes, replay_deadline_at: NOW + 22.hours,
      replay_body: JSON.generate(to: learner_user.email, subject: "Old", html: "<p>Old</p>"),
      attempt_required_logistics: true)

    # Demote fixture.signer (loses admin confirmation authority).
    as(fixture.admin, fixture) { |headers| patch "/api/v1/users/#{fixture.signer.id}", headers:, params: { role: "instructor" }, as: :json }
    assert_response :ok

    # Lingering authorized copy under the expired confirmation IS discovered and invalidated independently.
    assert_equal [ "authorized", "reapproval_required" ], lingering.reload.values_at(:state, :reason_code)
    assert_equal true, lingering.dispatch_timing["signer_invalidated"]
    # Active schedule revision's manual entry is NOT put in review, so a fresh current admin confirmation stays possible.
    rev_entry = revision.reload.schedule_snapshot.fetch("entries").find { |item| item["sequence_entry_key"] == "manual_check" }
    refute rev_entry["review_required"], "Expired manual confirmation must not put active schedule entry in review"
    assert_empty CohortEmailAttentionItem.open.where(cohort: fixture.cohort, dedupe_key: "signer_needs_reassignment:cohort")

    # Fresh current admin confirmation succeeds on the unblocked manual entry.
    admin_context = SchoolContext.from_membership(SchoolMembership.find_by!(school: fixture.school, user: fixture.admin))
    CohortEmails::ManualOccasion.new(fixture.cohort.id, actor: fixture.admin, context: admin_context, clock: -> { NOW })
      .confirm!(entry_key: "manual_check", client_request_id: SecureRandom.uuid, revision: revision.revision,
        activation_version: revision.activation_version)
    open_manual_occ = CohortEmailOccurrence.find_by!(cohort: fixture.cohort, source_kind: "manual", created_by: fixture.admin)

    # 2. Contrast: an open, unexpired manual confirmation by an admin who loses confirmation authority DOES put the active entry in review.
    as(fixture.backup, fixture) { |headers| patch "/api/v1/users/#{fixture.admin.id}", headers:, params: { role: "instructor" }, as: :json }
    assert_response :ok

    rev_entry = revision.reload.schedule_snapshot.fetch("entries").find { |item| item["sequence_entry_key"] == "manual_check" }
    assert_equal true, rev_entry["review_required"]
    assert_equal "review_required", open_manual_occ.reload.state
    assert CohortEmailAttentionItem.open.exists?(cohort: fixture.cohort, dedupe_key: "signer_needs_reassignment:cohort")
  end

  test "L12 attention locks acquire lower summary id before higher delivery item id across settlement, resolution, and deletion" do
    fixture = school("LockOrderL12")
    approve(fixture)
    learner_a = learner(fixture, "l12-a")
    learner_b = learner(fixture, "l12-b")
    learner_c = learner(fixture, "l12-c")

    activation_version = SchoolSetting.for_school_id(fixture.school.id).cohort_email_activation_version

    # 1. Settlement#expire: lower summary id + higher delivery item id in one ascending L12 query.
    occ1 = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort,
      template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, source_kind: "manual",
      occurrence_key: "one_off:l12-1", source_key: "one_off:l12-1",
      activation_version:,
      state: "review_required", created_by: fixture.admin,
      message_snapshot: ad_hoc_snapshot(fixture, category: "optional"),
      scheduled_at: NOW, expires_at: NOW + 1.hour)
    del1 = delivery(occ1, learner_a, state: "review_required", reason_code: "signer_needs_reassignment",
      resolved_cutoff_at: NOW - 5.minutes)
    summary1 = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "signer_needs_reassignment:occurrence:#{occ1.id}",
      reason_code: "signer_needs_reassignment", occurrence_id: occ1.id)
    alert1 = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "required_mail_held:delivery:#{del1.id}",
      reason_code: "required_mail_held", occurrence_id: occ1.id, recipient_delivery_id: del1.id)
    assert_operator summary1.id, :<, alert1.id

    l12_locks = capture_attention_locks do
      assert CohortEmails::Settlement.new(clock: -> { NOW }, live_clock: -> { NOW }).expire(del1)
    end
    assert_equal 1, l12_locks.size, "Expected one ordered L12 lock query, got: #{l12_locks.inspect}"
    assert_match(/ORDER BY .*id.* ASC/i, l12_locks.first)
    assert_equal "no_longer_applicable", alert1.reload.resolution_code
    assert_equal "no_longer_applicable", summary1.reload.resolution_code

    # 2. AttentionResolution.call: lower summary id + higher delivery item id in one ascending L12 query.
    occ2 = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort,
      template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, source_kind: "manual",
      occurrence_key: "one_off:l12-2", source_key: "one_off:l12-2",
      activation_version:,
      state: "review_required", created_by: fixture.admin,
      message_snapshot: ad_hoc_snapshot(fixture, category: "optional"),
      scheduled_at: NOW, expires_at: NOW + 1.day)
    del2 = delivery(occ2, learner_b, state: "review_required", reason_code: "signer_needs_reassignment",
      resolved_cutoff_at: NOW + 1.day)
    summary2 = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "signer_needs_reassignment:occurrence:#{occ2.id}",
      reason_code: "signer_needs_reassignment", occurrence_id: occ2.id)
    alert2 = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "signer_needs_reassignment:delivery:#{del2.id}",
      reason_code: "signer_needs_reassignment", occurrence_id: occ2.id, recipient_delivery_id: del2.id)
    assert_operator summary2.id, :<, alert2.id

    res_locks = capture_attention_locks do
      as(fixture.admin, fixture) do |headers|
        post "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items/#{alert2.id}/resolve", headers:, as: :json,
          params: { resolution_code: "resolved_separately" }
      end
    end
    assert_response :ok
    assert_equal 1, res_locks.size, "Expected one ordered L12 lock query in AttentionResolution, got: #{res_locks.inspect}"
    assert_match(/ORDER BY .*id.* ASC/i, res_locks.first)
    assert_equal "resolved_separately", alert2.reload.resolution_code
    assert_equal "no_longer_applicable", summary2.reload.resolution_code

    # 3. DeletionHandler.complete!: two ad-hoc occurrences where higher occurrence_id has lower summary id,
    #    plus a higher delivery item id, all locked in ONE ascending id query.
    occ3_low = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort,
      template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, source_kind: "manual",
      occurrence_key: "one_off:l12-3a", source_key: "one_off:l12-3a",
      activation_version:,
      state: "review_required", created_by: fixture.admin,
      message_snapshot: ad_hoc_snapshot(fixture, category: "optional"),
      scheduled_at: NOW, expires_at: NOW + 1.day)
    occ3_high = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort,
      template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, source_kind: "manual",
      occurrence_key: "one_off:l12-3b", source_key: "one_off:l12-3b",
      activation_version:,
      state: "review_required", created_by: fixture.admin,
      message_snapshot: ad_hoc_snapshot(fixture, category: "optional"),
      scheduled_at: NOW, expires_at: NOW + 1.day)
    del3_low = delivery(occ3_low, learner_c, state: "review_required", reason_code: "signer_needs_reassignment",
      resolved_cutoff_at: NOW + 1.day)
    del3_high = delivery(occ3_high, learner_c, state: "review_required", reason_code: "signer_needs_reassignment",
      resolved_cutoff_at: NOW + 1.day)
    summary3_high = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "signer_needs_reassignment:occurrence:#{occ3_high.id}",
      reason_code: "signer_needs_reassignment", occurrence_id: occ3_high.id)
    summary3_low = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "signer_needs_reassignment:occurrence:#{occ3_low.id}",
      reason_code: "signer_needs_reassignment", occurrence_id: occ3_low.id)
    alert3 = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "required_mail_held:delivery:#{del3_low.id}",
      reason_code: "required_mail_held", occurrence_id: occ3_low.id, recipient_delivery_id: del3_low.id)
    assert_operator summary3_high.id, :<, summary3_low.id
    assert_operator summary3_low.id, :<, alert3.id

    del_locks = capture_attention_locks do
      complete(processing_request(learner_c), operator: fixture.admin)
    end
    assert_equal 1, del_locks.size, "Expected one ordered L12 lock query in DeletionHandler, got: #{del_locks.inspect}"
    assert_match(/ORDER BY .*id.* ASC/i, del_locks.first)
    assert_equal "no_longer_applicable", summary3_high.reload.resolution_code
    assert_equal "no_longer_applicable", summary3_low.reload.resolution_code
    assert_equal "no_longer_applicable", alert3.reload.resolution_code
    assert del3_low.reload.scrubbed?
    assert del3_high.reload.scrubbed?
  end

  test "signer cutoff paths handle past-cutoff signer loss, reapproval winning over maintenance, stale variant, pause/opt-out, and eligible controls" do
    # Part A: Past-cutoff signer loss on planned/held rows enters fenced MaintenancePass check.
    fixture_a = school("PastCutoff")
    approve(fixture_a)
    occ_a = occurrence(fixture_a)

    paused_user = learner(fixture_a, "past-paused")
    eligible_user = learner(fixture_a, "past-eligible")
    progress_user = learner(fixture_a, "past-progress")
    Enrollment.find_by!(cohort: fixture_a.cohort, user: paused_user).update!(status: :paused)

    paused_planned = delivery(occ_a, paused_user, state: "planned", resolved_cutoff_at: NOW - 10.minutes)
    stale_hold_alert = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture_a.cohort,
      dedupe_key: "required_mail_held:delivery:#{paused_planned.id}",
      reason_code: "required_mail_held", occurrence_id: occ_a.id, recipient_delivery_id: paused_planned.id)
    missing_field_paused_user = learner(fixture_a, "past-missing-paused")
    Enrollment.find_by!(cohort: fixture_a.cohort, user: missing_field_paused_user).update!(status: :paused)
    missing_field_paused = delivery(occ_a, missing_field_paused_user, state: "review_required",
      reason_code: "missing_required_field", resolved_cutoff_at: NOW - 10.minutes)
    missing_field_alert = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture_a.cohort,
      dedupe_key: "reapproval_required:delivery:#{missing_field_paused.id}",
      reason_code: "reapproval_required", occurrence_id: occ_a.id, recipient_delivery_id: missing_field_paused.id)
    eligible_held = delivery(occ_a, eligible_user, state: "held", resolved_cutoff_at: NOW - 10.minutes)

    progress_rules = CohortEmails::TemplateRules.normalize(RULES.merge(
      "category" => "required_logistics",
      "variants" => [
        { "key" => "not_started", "progress_filter" => "not_started", "enabled" => true, "category" => "required_logistics",
          "subject" => "Start {first_name}", "body" => "Hi {first_name} from {sender_name}." },
        { "key" => "started", "progress_filter" => "started", "enabled" => true, "category" => "optional",
          "subject" => "Keep going {first_name}", "body" => "Nice work {first_name} from {sender_name}." }
      ]
    ))
    progress_occ = CohortEmailOccurrence.create!(school: fixture_a.school, cohort: fixture_a.cohort,
      schedule_revision: occ_a.schedule_revision, template_version_id: occ_a.template_version_id,
      template_key: "welcome", sequence_entry_key: "welcome-progress-past", occurrence_key: "entry:welcome-progress-past",
      source_kind: "fixed_schedule", source_key: "welcome-progress-past", activation_version: occ_a.activation_version,
      state: "planned", anchor_date: START,
      message_snapshot: occ_a.message_snapshot.merge("rules" => progress_rules),
      scheduled_at: NOW - 2.hours, expires_at: NOW - 10.minutes,
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW - 2.hours, staff_fanout_completed_at: NOW - 2.hours)
    progress_planned = delivery(progress_occ, progress_user, state: "planned", variant_key: "not_started",
      resolved_cutoff_at: NOW - 10.minutes)

    travel_to(NOW) do
      as(fixture_a.admin, fixture_a) { |headers| delete "/api/v1/users/#{fixture_a.signer.id}", headers: }
      assert_response :ok
    end

    assert_equal true, paused_planned.reload.dispatch_timing["signer_invalidated"]
    assert_equal true, missing_field_paused.reload.dispatch_timing["signer_invalidated"]
    assert_equal true, missing_field_paused.dispatch_timing["signer_review_ineligible"]
    assert_equal true, eligible_held.reload.dispatch_timing["signer_invalidated"]
    assert_equal true, progress_planned.reload.dispatch_timing["signer_invalidated"]
    assert_equal "no_longer_applicable", stale_hold_alert.reload.resolution_code
    assert_equal "no_longer_applicable", missing_field_alert.reload.resolution_code

    CohortEmails::MaintenancePass.new(clock: -> { NOW }, live_clock: -> { NOW }).call(school_id: fixture_a.school.id)
    assert_equal [ "skipped", "not_eligible_for_email" ], paused_planned.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: paused_planned.id)
    assert_equal [ "skipped", "not_eligible_for_email" ], missing_field_paused.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: missing_field_paused.id)
    assert_equal [ "expired", "cutoff_expired" ], progress_planned.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: progress_planned.id)
    assert_equal [ "expired", "cutoff_expired" ], eligible_held.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: eligible_held.id, reason_code: "required_mail_at_cutoff")

    # Part B: Real reapproval winning over MaintenancePass after cutoff.
    fixture_b = school("ReapproveCutoff")
    optional_template = CohortEmailTemplateVersion.create!(school: fixture_b.school, template_key: "optional_note", version: 1,
      name: "Optional note", subject: "Optional note for {first_name}", body: "Hello {first_name} from {sender_name}.",
      rules: CohortEmails::TemplateRules.normalize(RULES.merge("category" => "optional")))
    progress_template = CohortEmailTemplateVersion.create!(school: fixture_b.school, template_key: "progress_note", version: 1,
      name: "Progress note", subject: "Progress for {first_name}", body: "Hello {first_name} from {sender_name}.",
      rules: progress_rules)
    config_b = CohortEmailConfiguration.find_by!(cohort: fixture_b.cohort)
    config_b.update!(sequence_overrides: config_b.sequence_overrides.merge(
      "entries" => config_b.sequence_overrides.fetch("entries") + [
        { "key" => "optional_note", "template_key" => "optional_note", "template_version_id" => optional_template.id, "variant_overrides" => {} },
        { "key" => "progress_note", "template_key" => "progress_note", "template_version_id" => progress_template.id, "variant_overrides" => {} }
      ]
    ))
    approve(fixture_b)
    rev_b = CohortEmailScheduleRevision.active.find_by!(cohort: fixture_b.cohort)
    entries_b = rev_b.schedule_snapshot.fetch("entries").index_by { |e| e["sequence_entry_key"] }

    occ_req = CohortEmailOccurrence.create!(school: fixture_b.school, cohort: fixture_b.cohort,
      schedule_revision: rev_b, template_version_id: entries_b.fetch("welcome").fetch("template_version_id"),
      template_key: "welcome", sequence_entry_key: "welcome", occurrence_key: "entry:welcome",
      source_kind: "fixed_schedule", source_key: "welcome", activation_version: rev_b.activation_version,
      state: "active", anchor_date: START, message_snapshot: entries_b.fetch("welcome"),
      scheduled_at: NOW.change(min: 0), expires_at: NOW + 2.hours,
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)
    occ_opt = CohortEmailOccurrence.create!(school: fixture_b.school, cohort: fixture_b.cohort,
      schedule_revision: rev_b, template_version_id: optional_template.id,
      template_key: "optional_note", sequence_entry_key: "optional_note", occurrence_key: "entry:optional_note",
      source_kind: "fixed_schedule", source_key: "optional_note", activation_version: rev_b.activation_version,
      state: "planned", anchor_date: START, message_snapshot: entries_b.fetch("optional_note"),
      scheduled_at: NOW.change(min: 0), expires_at: NOW + 2.hours,
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)
    occ_prog = CohortEmailOccurrence.create!(school: fixture_b.school, cohort: fixture_b.cohort,
      schedule_revision: rev_b, template_version_id: progress_template.id,
      template_key: "progress_note", sequence_entry_key: "progress_note", occurrence_key: "entry:progress_note",
      source_kind: "fixed_schedule", source_key: "progress_note", activation_version: rev_b.activation_version,
      state: "planned", anchor_date: START, message_snapshot: entries_b.fetch("progress_note"),
      scheduled_at: NOW.change(min: 0), expires_at: NOW + 2.hours,
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)

    paused_b = learner(fixture_b, "reapp-paused")
    opt_out_b = learner(fixture_b, "reapp-optout")
    eligible_b = learner(fixture_b, "reapp-eligible")
    Enrollment.find_by!(cohort: fixture_b.cohort, user: paused_b).update!(status: :paused)
    SchoolMembership.find_by!(school: fixture_b.school, user: opt_out_b).update!(optional_cohort_email_enabled: false)

    paused_req_del = delivery(occ_req, paused_b, resolved_cutoff_at: NOW + 2.hours)
    eligible_req_del = delivery(occ_req, eligible_b, resolved_cutoff_at: NOW + 2.hours)
    opt_out_del = delivery(occ_opt, opt_out_b, resolved_cutoff_at: NOW + 2.hours)
    stale_var_del = delivery(occ_prog, eligible_b, variant_key: "not_started", resolved_cutoff_at: NOW + 2.hours)

    # Signer loss before cutoff puts rows into signer review.
    travel_to(NOW) do
      as(fixture_b.admin, fixture_b) { |headers| delete "/api/v1/users/#{fixture_b.signer.id}", headers: }
      assert_response :ok
    end

    # Advance past real cutoff and run REAL reapproval BEFORE MaintenancePass.
    # ScheduleReconciler defers terminal adjudication of lapsing signer-review rows
    # to fenced MaintenancePass instead of turning advisory L11 reads into skips.
    past_cutoff = (START + 10.days).in_time_zone(fixture_b.school.time_zone).change(hour: 12)
    travel_to(past_cutoff) do
      remap(fixture_b, fixture_b.backup)
      approve(fixture_b)
    end

    [ paused_req_del, opt_out_del, stale_var_del, eligible_req_del ].each do |row|
      assert_equal "review_required", row.reload.state
      assert_equal true, row.dispatch_timing["signer_invalidated"]
      assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: row.id)
    end

    CohortEmails::MaintenancePass.new(clock: -> { past_cutoff }, live_clock: -> { past_cutoff }).call(school_id: fixture_b.school.id)

    assert_equal [ "skipped", "not_eligible_for_email" ], paused_req_del.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: paused_req_del.id)
    assert_equal [ "skipped", "not_eligible_for_email" ], opt_out_del.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: opt_out_del.id)
    assert_equal [ "expired", "cutoff_expired" ], stale_var_del.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(occurrence_id: occ_prog.id, reason_code: "required_mail_at_cutoff")
    assert_equal [ "expired", "cutoff_expired" ], eligible_req_del.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: eligible_req_del.id, reason_code: "required_mail_at_cutoff")
  end

  test "early reapproval preserves signer provenance across post-reapproval pause and clears obsolete hide flags on pause-to-resume before real expiry" do
    fixture = school("EarlyReapprove")
    approve(fixture)
    occ = occurrence(fixture)

    # 1. Eligible at signer loss -> early reapproval -> paused -> no dispatch -> expiry skips privately with no cutoff alert.
    paused_after_reapproval_user = learner(fixture, "paused-after-reapprove")
    paused_after_reapproval_row = delivery(occ, paused_after_reapproval_user, resolved_cutoff_at: NOW + 2.days)

    # 2. Paused at signer loss (with previously named held alert) -> early reapproval -> resumed -> no dispatch ->
    #    real expiry clears obsolete hide flag and visibly alerts known-required cutoff.
    resumed_before_expiry_user = learner(fixture, "resumed-before-expiry")
    resumed_enrollment = Enrollment.find_by!(cohort: fixture.cohort, user: resumed_before_expiry_user)
    resumed_row = delivery(occ, resumed_before_expiry_user, state: "held", resolved_cutoff_at: NOW + 2.days)
    old_held_alert = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "required_mail_held:delivery:#{resumed_row.id}",
      reason_code: "required_mail_held", occurrence_id: occ.id, recipient_delivery_id: resumed_row.id)
    resumed_enrollment.update!(status: :paused)

    travel_to(NOW) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end

    assert_equal true, paused_after_reapproval_row.reload.dispatch_timing["signer_invalidated"]
    assert_nil paused_after_reapproval_row.dispatch_timing["signer_review_ineligible"]
    assert_equal true, resumed_row.reload.dispatch_timing["signer_invalidated"]
    assert_equal true, resumed_row.dispatch_timing["signer_review_ineligible"]
    assert_equal "no_longer_applicable", old_held_alert.reload.resolution_code

    # Early reapproval before cutoff preserves signer_invalidated AND does not clear signer_review_ineligible via advisory L11 read.
    travel_to(NOW + 1.minute) do
      remap(fixture, fixture.backup)
      approve(fixture)
    end

    assert_equal [ "planned", nil ], paused_after_reapproval_row.reload.values_at(:state, :reason_code)
    assert_equal true, paused_after_reapproval_row.dispatch_timing["signer_invalidated"]
    assert_equal [ "planned", nil ], resumed_row.reload.values_at(:state, :reason_code)
    assert_equal true, resumed_row.dispatch_timing["signer_invalidated"]
    assert_equal true, resumed_row.dispatch_timing["signer_review_ineligible"]

    # Pause first learner after reapproval; resume second learner before real cutoff; no dispatch runs.
    Enrollment.find_by!(cohort: fixture.cohort, user: paused_after_reapproval_user).update!(status: :paused)
    resumed_enrollment.update!(status: :active)

    past_cutoff = [ paused_after_reapproval_row.resolved_cutoff_at, resumed_row.resolved_cutoff_at ].max + 5.minutes
    CohortEmails::MaintenancePass.new(clock: -> { past_cutoff }, live_clock: -> { past_cutoff }).call(school_id: fixture.school.id)

    # First learner (paused after reapproval) skips privately with no named cutoff alert.
    assert_equal [ "skipped", "not_eligible_for_email" ], paused_after_reapproval_row.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: paused_after_reapproval_row.id)

    # Second learner (pause -> resume before real expiry) clears obsolete hide flag and visibly alerts known-required cutoff.
    assert_equal [ "expired", "cutoff_expired" ], resumed_row.reload.values_at(:state, :reason_code)
    assert_nil resumed_row.dispatch_timing["signer_review_ineligible"]
    assert_nil resumed_row.dispatch_timing["signer_invalidated"]
    cutoff_alert = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: resumed_row.id, reason_code: "required_mail_at_cutoff")

    assert_operator CohortEmails::AttentionManager.new(fixture.school, clock: -> { past_cutoff }).call, :>=, 1
    admin_context = SchoolContext.from_membership(SchoolMembership.find_by!(school: fixture.school, user: fixture.admin))
    assert Notification.visible_to(fixture.admin, context: admin_context)
      .exists?(notifiable_type: "CohortEmailAttentionItem", notifiable_id: cutoff_alert.id)
    as(fixture.admin, fixture) { |headers| get "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items", headers: }
    assert_response :ok
    assert_includes response.parsed_body.fetch("items").map { |item| item.fetch("id") }, cutoff_alert.id
  end

  test "signer-invalidated in-flight private attempts stay private after archive, feature-off, and outside resolution while late receipts settle and unrelated reapprovals stay untagged" do
    fixture = school("AttributionPersist")
    approve(fixture)
    occ = occurrence(fixture)

    dropped = learner(fixture, "attr-dropped")
    Enrollment.find_by!(cohort: fixture.cohort, user: dropped).update!(status: :dropped)

    auth_attrs = ->(email, token) {
      {
        state: "authorized", reason_code: nil, attempt_number: 1, attempt_token: token,
        first_attempted_at: NOW - 2.minutes, attempt_lease_expires_at: NOW + 2.minutes,
        replay_deadline_at: NOW + 22.hours, attempt_required_logistics: true,
        replay_body: JSON.generate(to: email, subject: "Welcome", html: "<p>Hi</p>")
      }
    }

    # Three signer-invalidated in-flight deliveries + one late-receipt delivery +
    # one co-caused delivery (in the affected occurrence, previously put in reapproval_required by material review) +
    # two negative controls in a SEPARATE occurrence not relying on the lost signer.
    d_archive = delivery(occ, dropped, **auth_attrs.call(dropped.email, SecureRandom.uuid))
    d_disable = delivery(occ, learner(fixture, "attr-dropped-2").tap { |u| Enrollment.find_by!(cohort: fixture.cohort, user: u).update!(status: :dropped) },
      **auth_attrs.call("attr-dropped-2@example.test", SecureRandom.uuid))
    d_outside = delivery(occ, learner(fixture, "attr-dropped-3").tap { |u| Enrollment.find_by!(cohort: fixture.cohort, user: u).update!(status: :dropped) },
      **auth_attrs.call("attr-dropped-3@example.test", SecureRandom.uuid))
    d_late_ok = delivery(occ, learner(fixture, "attr-dropped-4").tap { |u| Enrollment.find_by!(cohort: fixture.cohort, user: u).update!(status: :dropped) },
      **auth_attrs.call("attr-dropped-4@example.test", SecureRandom.uuid))
    d_cocaused = delivery(occ, learner(fixture, "attr-cocaused").tap { |u| Enrollment.find_by!(cohort: fixture.cohort, user: u).update!(status: :dropped) },
      **auth_attrs.call("attr-cocaused@example.test", SecureRandom.uuid).merge(reason_code: "reapproval_required"))

    school_signed_rules = CohortEmails::TemplateRules.normalize(RULES.merge("signer_role_key" => "school"))
    unrelated_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort,
      schedule_revision: occ.schedule_revision, template_version_id: occ.template_version_id,
      template_key: "welcome", sequence_entry_key: "welcome-school-signed", occurrence_key: "entry:welcome-school-signed",
      source_kind: "fixed_schedule", source_key: "welcome-school-signed", activation_version: occ.activation_version,
      state: "active", anchor_date: START,
      message_snapshot: occ.message_snapshot.merge(
        "rules" => school_signed_rules,
        "signer_inputs" => [ { "role_key" => "school", "staff_user_id" => nil } ]
      ),
      scheduled_at: NOW.change(min: 0), expires_at: (START + 8).in_time_zone("UTC"),
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)
    d_unrelated = delivery(unrelated_occ, learner(fixture, "attr-unrelated").tap { |u| Enrollment.find_by!(cohort: fixture.cohort, user: u).update!(status: :dropped) },
      **auth_attrs.call("attr-unrelated@example.test", SecureRandom.uuid).merge(reason_code: "reapproval_required"))
    d_unrelated_ok = delivery(unrelated_occ, learner(fixture, "attr-unrelated-ok").tap { |u| Enrollment.find_by!(cohort: fixture.cohort, user: u).update!(status: :dropped) },
      **auth_attrs.call("attr-unrelated-ok@example.test", SecureRandom.uuid).merge(reason_code: "reapproval_required"))

    as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
    assert_response :ok

    [ d_archive, d_disable, d_outside, d_late_ok, d_cocaused ].each do |row|
      assert_equal true, row.reload.dispatch_timing["signer_invalidated"]
    end
    assert_nil d_unrelated.reload.dispatch_timing["signer_invalidated"],
      "Separate occurrence not relying on the lost signer must stay untagged"
    assert_nil d_unrelated_ok.reload.dispatch_timing["signer_invalidated"]

    # Mutate reason_code via archive, feature-off, and outside resolution.
    d_archive.update!(reason_code: "cohort_archived")
    d_disable.update!(reason_code: "school_disabled")
    d_outside.update!(reason_code: "resolved_separately")
    d_late_ok.update!(reason_code: "cohort_archived")

    reject_response = CohortEmails::Transport::Response.new(status: 422, body: JSON.generate(message: "invalid"), headers: "")
    [ d_archive, d_disable, d_outside, d_cocaused ].each do |row|
      assert_nil CohortEmails::Settlement.new(clock: -> { NOW }, live_clock: -> { NOW }).call(row, reject_response)
      assert_equal [ "skipped", "not_eligible_for_email" ], row.reload.values_at(:state, :reason_code)
      assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: row.id)
    end

    # Unrelated generic invalidation in a separate occurrence settles normally (not private skip), and late receipt still accepts.
    assert_nil CohortEmails::Settlement.new(clock: -> { NOW }, live_clock: -> { NOW }).call(d_unrelated, reject_response)
    assert_equal [ "failed", "provider_rejected" ], d_unrelated.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: d_unrelated.id, reason_code: "required_mail_failed")

    # Successful late receipts still settle as accepted (both co-caused/signer-invalidated and unrelated).
    ok_response = CohortEmails::Transport::Response.new(status: 200, body: JSON.generate(id: "re_late_ok_123"), headers: "")
    assert_equal "re_late_ok_123", CohortEmails::Settlement.new(clock: -> { NOW }, live_clock: -> { NOW }).call(d_late_ok, ok_response)
    assert_equal [ "accepted", nil ], d_late_ok.reload.values_at(:state, :reason_code)

    ok_unrelated = CohortEmails::Transport::Response.new(status: 200, body: JSON.generate(id: "re_unrelated_ok_456"), headers: "")
    assert_equal "re_unrelated_ok_456", CohortEmails::Settlement.new(clock: -> { NOW }, live_clock: -> { NOW }).call(d_unrelated_ok, ok_unrelated)
    assert_equal [ "accepted", nil ], d_unrelated_ok.reload.values_at(:state, :reason_code)
  end

  test "previously named alert for a newly ineligible learner is hidden in resolved history and notifications while nonterminal row stays recoverable on reapproval" do
    fixture = school("HiddenHistory")
    approve(fixture)
    occ = occurrence(fixture)

    student = learner(fixture, "hidden-hist")
    row = delivery(occ, student, state: "held", resolved_cutoff_at: NOW + 2.days)
    named_alert = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "required_mail_held:delivery:#{row.id}",
      reason_code: "required_mail_held", occurrence_id: occ.id, recipient_delivery_id: row.id)

    assert_operator CohortEmails::AttentionManager.new(fixture.school, clock: -> { NOW }).call, :>=, 1
    admin_context = SchoolContext.from_membership(SchoolMembership.find_by!(school: fixture.school, user: fixture.admin))
    assert Notification.visible_to(fixture.admin, context: admin_context)
      .exists?(notifiable_type: "CohortEmailAttentionItem", notifiable_id: named_alert.id)

    # Learner becomes ineligible (paused), then signer loss runs before cutoff.
    enrollment = Enrollment.find_by!(cohort: fixture.cohort, user: student)
    enrollment.update!(status: :paused)

    travel_to(NOW) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end

    # Delivery stays nonterminal (recoverable), old named alert is resolved AND hidden in 7-day history + notifications.
    assert_equal [ "review_required", "signer_needs_reassignment", nil ], row.reload.values_at(:state, :reason_code, :settled_at)
    assert_equal "no_longer_applicable", named_alert.reload.resolution_code
    assert_equal true, row.dispatch_timing["signer_review_ineligible"]

    as(fixture.admin, fixture) { |headers| get "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items", headers: }
    assert_response :ok
    returned_ids = response.parsed_body.fetch("items").map { |item| item.fetch("id") }
    assert_not_includes returned_ids, named_alert.id
    refute Notification.visible_to(fixture.admin, context: admin_context)
      .exists?(notifiable_type: "CohortEmailAttentionItem", notifiable_id: named_alert.id)

    # Reapproval while still paused keeps delivery recoverable (planned) AND keeps old alert hidden.
    travel_to(NOW + 1.minute) do
      remap(fixture, fixture.backup)
      approve(fixture)
    end
    assert_equal [ "planned", nil ], row.reload.values_at(:state, :reason_code)
    assert_equal true, row.dispatch_timing["signer_review_ineligible"]
    as(fixture.admin, fixture) { |headers| get "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items", headers: }
    assert_response :ok
    assert_not_includes response.parsed_body.fetch("items").map { |item| item.fetch("id") }, named_alert.id

    # Resuming learner before cutoff recovers and sends the copy once, clearing the hidden flag.
    enrollment.update!(status: :active)
    sent = []
    dispatch(fixture, sent, at: row.reload.next_eligible_at || (NOW + 1.hour))
    assert_equal [ student.email ], sent.map { |mail| mail.fetch("to") }
    assert_equal "accepted", row.reload.state
    assert_nil row.dispatch_timing["signer_review_ineligible"]
  end

  test "authorized structurally ineligible sibling keeps previously named held items hidden in resolved history and notifications across settlement" do
    fixture = school("InFlightHidden")
    approve(fixture)
    occ = occurrence(fixture)

    dropped_accept_user = learner(fixture, "inflight-hide-accept")
    dropped_reject_user = learner(fixture, "inflight-hide-reject")
    resumed_reject_user = learner(fixture, "inflight-resumed-reject")

    auth_attrs = ->(email, token) {
      {
        state: "authorized", reason_code: nil, attempt_number: 1, attempt_token: token,
        first_attempted_at: NOW - 2.minutes, attempt_lease_expires_at: NOW + 2.minutes,
        replay_deadline_at: NOW + 22.hours, attempt_required_logistics: true,
        replay_body: JSON.generate(to: email, subject: "Welcome", html: "<p>Hi</p>")
      }
    }

    row_accept = delivery(occ, dropped_accept_user, **auth_attrs.call(dropped_accept_user.email, SecureRandom.uuid))
    row_reject = delivery(occ, dropped_reject_user, **auth_attrs.call(dropped_reject_user.email, SecureRandom.uuid))
    row_resumed = delivery(occ, resumed_reject_user, **auth_attrs.call(resumed_reject_user.email, SecureRandom.uuid))

    held_accept = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "required_mail_held:delivery:#{row_accept.id}",
      reason_code: "required_mail_held", occurrence_id: occ.id, recipient_delivery_id: row_accept.id)
    held_reject = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "required_mail_held:delivery:#{row_reject.id}",
      reason_code: "required_mail_held", occurrence_id: occ.id, recipient_delivery_id: row_reject.id)
    held_resumed = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "required_mail_held:delivery:#{row_resumed.id}",
      reason_code: "required_mail_held", occurrence_id: occ.id, recipient_delivery_id: row_resumed.id)

    assert_operator CohortEmails::AttentionManager.new(fixture.school, clock: -> { NOW }).call, :>=, 3
    admin_context = SchoolContext.from_membership(SchoolMembership.find_by!(school: fixture.school, user: fixture.admin))

    # Drop all three while in-flight, then trigger signer loss.
    [ dropped_accept_user, dropped_reject_user, resumed_reject_user ].each do |user|
      Enrollment.find_by!(cohort: fixture.cohort, user:).update!(status: :dropped)
    end
    travel_to(NOW) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end

    # All three stay authorized with signer_invalidated + signer_review_ineligible and hidden resolved history/notifications.
    [ [ row_accept, held_accept ], [ row_reject, held_reject ], [ row_resumed, held_resumed ] ].each do |row, alert|
      assert_equal [ "authorized", "reapproval_required" ], row.reload.values_at(:state, :reason_code)
      assert_equal true, row.dispatch_timing["signer_invalidated"]
      assert_equal true, row.dispatch_timing["signer_review_ineligible"]
      assert_equal "no_longer_applicable", alert.reload.resolution_code
      refute Notification.visible_to(fixture.admin, context: admin_context)
        .exists?(notifiable_type: "CohortEmailAttentionItem", notifiable_id: alert.id)
    end
    as(fixture.admin, fixture) { |headers| get "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items", headers: }
    assert_response :ok
    returned_ids = response.parsed_body.fetch("items").map { |item| item.fetch("id") }
    [ held_accept, held_reject, held_resumed ].each { |alert| assert_not_includes returned_ids, alert.id }

    # 1. Existing provider authorization settles as accepted: receipt is recorded, previously named held item REMAINS hidden.
    ok_response = CohortEmails::Transport::Response.new(status: 200, body: JSON.generate(id: "re_inflight_hidden_1"), headers: "")
    assert_equal "re_inflight_hidden_1", CohortEmails::Settlement.new(clock: -> { NOW }, live_clock: -> { NOW }).call(row_accept, ok_response)
    assert_equal [ "accepted", nil, "re_inflight_hidden_1" ], row_accept.reload.values_at(:state, :reason_code, :provider_id)
    assert_equal true, row_accept.dispatch_timing["signer_review_ineligible"]
    refute Notification.visible_to(fixture.admin, context: admin_context)
      .exists?(notifiable_type: "CohortEmailAttentionItem", notifiable_id: held_accept.id)
    as(fixture.admin, fixture) { |headers| get "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items", headers: }
    assert_response :ok
    assert_not_includes response.parsed_body.fetch("items").map { |item| item.fetch("id") }, held_accept.id

    # 2. Rejected while still dropped settles privately and remains hidden.
    reject_response = CohortEmails::Transport::Response.new(status: 422, body: JSON.generate(message: "invalid"), headers: "")
    assert_nil CohortEmails::Settlement.new(clock: -> { NOW }, live_clock: -> { NOW }).call(row_reject, reject_response)
    assert_equal [ "skipped", "not_eligible_for_email" ], row_reject.reload.values_at(:state, :reason_code)
    refute Notification.visible_to(fixture.admin, context: admin_context)
      .exists?(notifiable_type: "CohortEmailAttentionItem", notifiable_id: held_reject.id)

    # 3. Resumed (actually eligible again) before rejection clears hide flag and visibly alerts required_mail_failed.
    Enrollment.find_by!(cohort: fixture.cohort, user: resumed_reject_user).update!(status: :active)
    assert_nil CohortEmails::Settlement.new(clock: -> { NOW }, live_clock: -> { NOW }).call(row_resumed, reject_response)
    assert_equal [ "failed", "provider_rejected" ], row_resumed.reload.values_at(:state, :reason_code)
    assert_nil row_resumed.dispatch_timing["signer_review_ineligible"]
    failed_alert = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: row_resumed.id, reason_code: "required_mail_failed")
    as(fixture.admin, fixture) { |headers| get "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items", headers: }
    assert_response :ok
    assert_includes response.parsed_body.fetch("items").map { |item| item.fetch("id") }, failed_alert.id
  end

  test "equal timing reapproval and unchanged untimeable Update reconfirm preserve signer provenance and hide flags" do
    # 1. ScheduleReconciler: realistic previously planned row whose revised_timing equals persisted base timing.
    fixture = school("EqualTiming")
    approve(fixture)
    eligible_user = learner(fixture, "eq-eligible")
    paused_user = learner(fixture, "eq-paused")

    # Run real Planner so dispatch_timing contains exact planner/reconciler keys (send_zone, school_zone, school_fallback, etc.).
    plan(fixture)
    occ = CohortEmailOccurrence.find_by!(cohort: fixture.cohort, sequence_entry_key: "welcome")
    eligible_row = CohortEmailRecipientDelivery.find_by!(occurrence: occ, recipient_user: eligible_user)
    paused_row = CohortEmailRecipientDelivery.find_by!(occurrence: occ, recipient_user: paused_user)
    original_base_timing = eligible_row.dispatch_timing.deep_dup

    old_held = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "required_mail_held:delivery:#{paused_row.id}",
      reason_code: "required_mail_held", occurrence_id: occ.id, recipient_delivery_id: paused_row.id)
    Enrollment.find_by!(cohort: fixture.cohort, user: paused_user).update!(status: :paused)

    travel_to(NOW) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end

    assert_equal original_base_timing.merge("signer_invalidated" => true), eligible_row.reload.dispatch_timing
    assert_equal original_base_timing.merge("signer_invalidated" => true, "signer_review_ineligible" => true), paused_row.reload.dispatch_timing
    assert_equal "no_longer_applicable", old_held.reload.resolution_code

    # Reapprove with the exact same send window / timing (only signer remapped).
    travel_to(NOW + 1.minute) do
      remap(fixture, fixture.backup)
      approve(fixture)
    end

    assert_equal [ "planned", nil ], eligible_row.reload.values_at(:state, :reason_code)
    assert_equal true, eligible_row.dispatch_timing["signer_invalidated"]
    assert_equal [ "planned", nil ], paused_row.reload.values_at(:state, :reason_code)
    assert_equal true, paused_row.dispatch_timing["signer_invalidated"]
    assert_equal true, paused_row.dispatch_timing["signer_review_ineligible"]

    # Pausing eligible_row after equal-timing reapproval still settles privately at cutoff (provenance survived).
    Enrollment.find_by!(cohort: fixture.cohort, user: eligible_user).update!(status: :paused)
    past_cutoff = [ eligible_row.resolved_cutoff_at, paused_row.resolved_cutoff_at ].max + 5.minutes
    CohortEmails::MaintenancePass.new(clock: -> { past_cutoff }, live_clock: -> { past_cutoff }).call(school_id: fixture.school.id)
    assert_equal [ "skipped", "not_eligible_for_email" ], eligible_row.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: eligible_row.id)
    assert_equal [ "skipped", "not_eligible_for_email" ], paused_row.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: paused_row.id)

    # 2. UpdateEmail: unchanged untimeable reconfirm preserves signer_invalidated and signer_review_ineligible.
    upd_fixture = school("EqualTimingUpdate")
    narrow_window = WINDOW.merge("start_minute" => 540, "end_minute" => 570)
    CohortEmailConfiguration.find_by!(cohort: upd_fixture.cohort).update!(send_window_override: narrow_window)
    utc_learner = learner(upd_fixture, "upd-utc")
    utc_learner.update!(time_zone: "UTC")
    km_eligible = learner(upd_fixture, "upd-km-elig")
    km_eligible.update!(time_zone: "Asia/Kathmandu")
    km_paused = learner(upd_fixture, "upd-km-paused")
    km_paused.update!(time_zone: "Asia/Kathmandu")

    update_now = NOW
    announcement = Announcement.create!(school_id: upd_fixture.school.id, cohort: upd_fixture.cohort, author: upd_fixture.signer,
      title: "Local window update", body: "Important cohort details.", audience: :cohort, status: :published, published_at: update_now - 10.minutes)
    draft = CohortEmails::AdHocIntent::Draft.new(
      subject: "Local window update", body: "Important cohort details.",
      category: "required_logistics", signer_role_key: "school", students: true, staff: false
    )
    snapshot = CohortEmails::AdHocIntent.snapshot(
      draft,
      signer: { role_key: "school", staff_user_id: nil, name: upd_fixture.school.name, title: nil, signature: upd_fixture.school.name },
      school_zone: upd_fixture.school.time_zone, send_window: narrow_window, now: update_now, recipient_local: true
    )
    policy = CohortEmails::EnrollmentPolicy.new(snapshot, cohort: upd_fixture.cohort, now: update_now)
    upd_occ = CohortEmailOccurrence.create!(school: upd_fixture.school, cohort: upd_fixture.cohort, created_by: upd_fixture.signer,
      template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, occurrence_key: "announcement:#{announcement.id}",
      source_kind: CohortEmails::UpdateEmail::SOURCE_KIND, source_key: "announcement:#{announcement.id}",
      activation_version: SchoolSetting.find_by!(school_id: upd_fixture.school.id).cohort_email_activation_version,
      state: "active", scheduled_at: update_now, expires_at: policy.cutoff_at, message_snapshot: snapshot)
    announcement.update_columns(cohort_email_options: {
      "enabled" => true, "consent" => true, "actor_id" => upd_fixture.signer.id, "signer_user_id" => nil,
      "occurrence_id" => upd_occ.id, "send_time" => "learner_local"
    })

    utc_timing = policy.timing(user: utc_learner, learner: true, joined_at: update_now, approved_at: update_now, catch_up: false)
    km_timing = policy.untimeable_timing(user: km_eligible, learner: true, joined_at: update_now)
    assert_not_nil utc_timing
    assert_not_nil km_timing

    utc_del = delivery(upd_occ, utc_learner, **utc_timing, state: "planned", reason_code: nil)
    km_elig_del = delivery(upd_occ, km_eligible, **km_timing, state: "review_required", reason_code: "no_eligible_tick", next_eligible_at: nil)
    km_paused_del = delivery(upd_occ, km_paused, **km_timing, state: "review_required", reason_code: "no_eligible_tick", next_eligible_at: nil)
    km_paused_alert = CohortEmailAttentionItem.create_or_find_open!(cohort: upd_fixture.cohort,
      dedupe_key: "reapproval_required:delivery:#{km_paused_del.id}",
      reason_code: "reapproval_required", occurrence_id: upd_occ.id, recipient_delivery_id: km_paused_del.id)

    Enrollment.find_by!(cohort: upd_fixture.cohort, user: km_paused).update!(status: :paused)

    travel_to(update_now) do
      as(upd_fixture.admin, upd_fixture) { |headers| delete "/api/v1/users/#{upd_fixture.signer.id}", headers: }
      assert_response :ok
    end

    assert_equal true, km_elig_del.reload.dispatch_timing["signer_invalidated"]
    assert_equal true, km_paused_del.reload.dispatch_timing["signer_invalidated"]
    assert_equal true, km_paused_del.reload.dispatch_timing["signer_review_ineligible"]
    assert_equal "no_longer_applicable", km_paused_alert.reload.resolution_code

    # Reconfirm at the same timestamp (so untimeable_timing computes identical base dispatch_timing).
    reconfirm_preview = travel_to(update_now) do
      as(upd_fixture.admin, upd_fixture) do |headers|
        post "/api/v1/cohorts/#{upd_fixture.cohort.id}/update_email/preview", headers:, as: :json, params: {
          title: announcement.title, body: announcement.body, category: "required_logistics",
          signer_role_key: "school", send_time: "learner_local"
        }
        assert_response :ok, response.body
        response.parsed_body
      end
    end
    travel_to(update_now) do
      as(upd_fixture.admin, upd_fixture) do |headers|
        patch "/api/v1/announcements/#{announcement.id}", headers:, as: :json, params: {
          title: announcement.title, body: announcement.body,
          cohort_email: {
            enabled: true,
            category: reconfirm_preview.dig("preview", "category"),
            signer_role_key: reconfirm_preview.dig("preview", "signer", "role_key"),
            preview_digest: reconfirm_preview.fetch("preview_digest"),
            activation_version: reconfirm_preview.fetch("activation_version"),
            send_time: reconfirm_preview.fetch("send_time")
          }
        }
        assert_response :ok, response.body
      end
    end

    assert_equal "planned", utc_del.reload.state
    assert_equal [ "review_required", "no_eligible_tick" ], km_elig_del.reload.values_at(:state, :reason_code)
    assert_equal true, km_elig_del.dispatch_timing["signer_invalidated"]
    assert_equal [ "review_required", "no_eligible_tick" ], km_paused_del.reload.values_at(:state, :reason_code)
    assert_equal true, km_paused_del.dispatch_timing["signer_invalidated"]
    assert_equal true, km_paused_del.dispatch_timing["signer_review_ineligible"]
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: km_paused_del.id)
  end

  test "tick runner capacity exhaustion verifies fenced eligibility and definite requiredness before named signer cutoff alerts" do
    fixture = school("RunnerCapacity")
    prog_template = CohortEmailTemplateVersion.create!(
      school: fixture.school, template_key: "prog_cap", version: 1, name: "Progress cap",
      subject: "Progress cap", body: "Hello {first_name}",
      rules: RULES.merge(
        "category" => "required_logistics",
        "variants" => [
          { "key" => "started", "progress_filter" => "started", "enabled" => true, "category" => "required_logistics",
            "subject" => "Keep going {first_name}", "body" => "Nice start!" },
          { "key" => "not_started", "progress_filter" => "not_started", "enabled" => true, "category" => "optional",
            "subject" => "Ready {first_name}", "body" => "Jump in!" }
        ]
      )
    )
    req_template = CohortEmailTemplateVersion.create!(
      school: fixture.school, template_key: "req_unrelated", version: 1, name: "Unrelated req",
      subject: "Unrelated req", body: "Hello {first_name}",
      rules: RULES.merge("category" => "required_logistics", "signer_role_key" => "school")
    )
    cfg = CohortEmailConfiguration.find_by!(cohort: fixture.cohort)
    overrides = cfg.sequence_overrides.deep_dup
    overrides.fetch("entries") << { "key" => "prog_cap", "template_key" => "prog_cap", "template_version_id" => prog_template.id, "variant_overrides" => {} }
    overrides.fetch("entries") << { "key" => "req_unrelated", "template_key" => "req_unrelated", "template_version_id" => req_template.id, "variant_overrides" => {} }
    cfg.update!(sequence_overrides: overrides)
    approve(fixture)

    revision = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort)
    entries = revision.schedule_snapshot.fetch("entries").index_by { |e| e.fetch("sequence_entry_key") }
    phase_cutoff = (START + 8).in_time_zone("UTC")
    make_occ = ->(key) {
      entry = entries.fetch(key)
      CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, schedule_revision: revision,
        template_version_id: entry.fetch("template_version_id"), template_key: key, sequence_entry_key: key,
        occurrence_key: "entry:#{key}", source_kind: "fixed_schedule", source_key: key,
        activation_version: revision.activation_version, state: "active", anchor_date: START, message_snapshot: entry,
        scheduled_at: NOW.change(min: 0), expires_at: phase_cutoff,
        initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)
    }

    occ_req = make_occ.call("welcome")
    occ_prog = make_occ.call("prog_cap")
    occ_unrelated = make_occ.call("req_unrelated")

    prog_user = learner(fixture, "cap-prog")
    paused_after_user = learner(fixture, "cap-paused-after")
    resumed_req_user = learner(fixture, "cap-resumed-req")
    elig_req_user = learner(fixture, "cap-elig-req")
    unrelated_user = learner(fixture, "cap-unrelated")

    prog_row = delivery(occ_prog, prog_user, resolved_cutoff_at: phase_cutoff)
    paused_after_row = delivery(occ_req, paused_after_user, resolved_cutoff_at: phase_cutoff)
    resumed_req_row = delivery(occ_req, resumed_req_user, resolved_cutoff_at: phase_cutoff)
    elig_req_row = delivery(occ_req, elig_req_user, resolved_cutoff_at: phase_cutoff)
    unrelated_row = delivery(occ_unrelated, unrelated_user, resolved_cutoff_at: phase_cutoff)

    # Pause resumed_req_user before signer loss so they acquire signer_review_ineligible.
    Enrollment.find_by!(cohort: fixture.cohort, user: resumed_req_user).update!(status: :paused)

    travel_to(NOW) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end

    assert_equal true, prog_row.reload.dispatch_timing["signer_invalidated"]
    assert_equal true, paused_after_row.reload.dispatch_timing["signer_invalidated"]
    assert_equal true, resumed_req_row.reload.dispatch_timing["signer_review_ineligible"]
    assert_equal true, elig_req_row.reload.dispatch_timing["signer_invalidated"]
    assert_nil unrelated_row.reload.dispatch_timing["signer_invalidated"]

    # Reapprove at 22:30 UTC on phase_end (START + 7) with a 22:00-24:00 UTC window:
    # next valid hourly tick is 23:00 UTC and cutoff is 00:00 UTC (inside the 23:xx tick hour),
    # so ScheduleReconciler legitimately replans the signer rows into planned at 23:00 UTC.
    cfg.update!(send_window_override: WINDOW.merge("start_minute" => 1320, "end_minute" => 1440))
    reapprove_at = (START + 7).in_time_zone("UTC").change(hour: 22, min: 30)
    expected_tick = (START + 7).in_time_zone("UTC").change(hour: 23, min: 0)
    travel_to(reapprove_at) do
      remap(fixture, fixture.backup)
      approve(fixture)
    end
    [ prog_row, paused_after_row, resumed_req_row, elig_req_row ].each do |row|
      assert_equal [ "planned", nil, expected_tick ], row.reload.values_at(:state, :reason_code, :next_eligible_at)
      assert_equal (START + 8).in_time_zone("UTC"), row.resolved_cutoff_at
    end
    unrelated_row.reload.update!(resolved_cutoff_at: (START + 8).in_time_zone("UTC"), next_eligible_at: expected_tick)

    # Pause paused_after_user AFTER signer loss & reapproval; resume resumed_req_user.
    Enrollment.find_by!(cohort: fixture.cohort, user: paused_after_user).update!(status: :paused)
    Enrollment.find_by!(cohort: fixture.cohort, user: resumed_req_user).update!(status: :active)

    # Run TickRunner at 23:32 UTC with tight budget so dispatcher stops before claiming and exhaustion handles at-risk rows.
    ENV["ACTIVE_SCHOOL_SLUGS"] = fixture.school.slug
    tick_now = expected_tick + 32.minutes
    mono_calls = 0
    budget_mono = -> {
      mono_calls += 1
      # Let loop start, exhaust work_deadline right before dispatcher/planner finish, but keep invocation reserve (>0) for handle_exhaustion.
      mono_calls >= 5 ? 9.0 : 0.0
    }
    runner = CohortEmails::TickRunner.new(
      transport: refusing_transport,
      clock: -> { tick_now },
      live_clock: -> { tick_now },
      monotonic: budget_mono,
      sleeper: ->(*) { },
      max_passes: 1,
      max_tick_seconds: 12,
      per_pass_wall_budget: 1.second
    )
    membership = SchoolMembership.find_by!(school: fixture.school, user: elig_req_user)
    race_transaction do
      membership.lock!("FOR UPDATE")
      worker = in_thread { runner.call }
      assert_equal true, Timeout.timeout(10) { worker.value }[:backlog_remaining]
      assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: elig_req_row.id)
    end
    assert runner.send(:open_at_cutoff_attention, elig_req_row, tick_hour_end: phase_cutoff)

    # Progress-dependent required-base signer row and post-reapproval paused learner MUST NOT emit named cutoff alerts.
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: prog_row.id, reason_code: "required_mail_at_cutoff")
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: paused_after_row.id, reason_code: "required_mail_at_cutoff")

    # Required eligible signer-recovered controls and unrelated control DO emit named cutoff alerts.
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: elig_req_row.id, reason_code: "required_mail_at_cutoff")
    resumed_alert = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: resumed_req_row.id, reason_code: "required_mail_at_cutoff")
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: unrelated_row.id, reason_code: "required_mail_at_cutoff")

    # Resumed control cleared stale hide flag (so alert is visible & notify-able) while keeping signer_invalidated provenance.
    assert_nil resumed_req_row.reload.dispatch_timing["signer_review_ineligible"]
    assert_equal true, resumed_req_row.dispatch_timing["signer_invalidated"]
    assert_operator CohortEmails::AttentionManager.new(fixture.school, clock: -> { tick_now }).call, :>=, 1
    assert Notification.visible_to(fixture.admin, context: admin_context(fixture))
      .exists?(notifiable_type: "CohortEmailAttentionItem", notifiable_id: resumed_alert.id)
    as(fixture.admin, fixture) { |headers| get "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items", headers: }
    assert_response :ok
    assert_includes response.parsed_body.fetch("items").map { |item| item.fetch("id") }, resumed_alert.id
  end

  test "dispatcher clears stale signer hide on resumed required suppression and budget hold while preserving provenance and controls" do
    fixture = school("DispatchClearHide")
    opt_template = CohortEmailTemplateVersion.create!(
      school: fixture.school, template_key: "opt_disp", version: 1, name: "Optional dispatch",
      subject: "Optional hello", body: "Hello {first_name}",
      rules: RULES.merge("category" => "optional")
    )
    cfg = CohortEmailConfiguration.find_by!(cohort: fixture.cohort)
    overrides = cfg.sequence_overrides.deep_dup
    overrides.fetch("entries") << { "key" => "opt_disp", "template_key" => "opt_disp", "template_version_id" => opt_template.id, "variant_overrides" => {} }
    cfg.update!(sequence_overrides: overrides)
    approve(fixture)

    revision = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort)
    entries = revision.schedule_snapshot.fetch("entries").index_by { |e| e.fetch("sequence_entry_key") }
    req_entry = entries.fetch("welcome")
    occ_req = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, schedule_revision: revision,
      template_version_id: req_entry.fetch("template_version_id"), template_key: "welcome", sequence_entry_key: "welcome",
      occurrence_key: "entry:welcome", source_kind: "fixed_schedule", source_key: "welcome",
      activation_version: revision.activation_version, state: "active", anchor_date: START, message_snapshot: req_entry,
      scheduled_at: NOW.change(min: 0), expires_at: (START + 8).in_time_zone("UTC"),
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)
    opt_entry = entries.fetch("opt_disp")
    occ_opt = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, schedule_revision: revision,
      template_version_id: opt_entry.fetch("template_version_id"), template_key: "opt_disp", sequence_entry_key: "opt_disp",
      occurrence_key: "entry:opt_disp", source_kind: "fixed_schedule", source_key: "opt_disp",
      activation_version: revision.activation_version, state: "active", anchor_date: START, message_snapshot: opt_entry,
      scheduled_at: NOW.change(min: 0), expires_at: (START + 8).in_time_zone("UTC"),
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)

    resumed_supp_user = learner(fixture, "disp-resumed-supp")
    resumed_held_user = learner(fixture, "disp-resumed-held")
    paused_supp_user = learner(fixture, "disp-paused-supp")
    opt_supp_user = learner(fixture, "disp-opt-supp")
    opt_held_user = learner(fixture, "disp-opt-held")

    resumed_supp_row = delivery(occ_req, resumed_supp_user)
    resumed_held_row = delivery(occ_req, resumed_held_user)
    paused_supp_row = delivery(occ_req, paused_supp_user)
    opt_supp_row = delivery(occ_opt, opt_supp_user)
    opt_held_row = delivery(occ_opt, opt_held_user)

    # Pause all five before signer loss so every row gets signer_invalidated + signer_review_ineligible.
    [ resumed_supp_user, resumed_held_user, paused_supp_user, opt_supp_user, opt_held_user ].each do |u|
      Enrollment.find_by!(cohort: fixture.cohort, user: u).update!(status: :paused)
    end
    travel_to(NOW) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end
    [ resumed_supp_row, resumed_held_row, paused_supp_row, opt_supp_row, opt_held_row ].each do |row|
      assert_equal true, row.reload.dispatch_timing["signer_invalidated"]
      assert_equal true, row.dispatch_timing["signer_review_ineligible"]
    end

    # Remap and reapprove (all five keep both flags).
    travel_to(NOW + 1.minute) do
      remap(fixture, fixture.backup)
      approve(fixture)
    end

    # Suppress resumed_supp_user, paused_supp_user, and opt_supp_user; trip a send hold for budget-hold rows.
    [ resumed_supp_user, paused_supp_user, opt_supp_user ].each_with_index do |u, idx|
      provider_id = "disp-bounce-#{fixture.school.id}-#{idx}"
      PendingSchoolMailAcceptance.enqueue!(fixture.school.id, u.email, provider_id)
      event = ResendMailEvent.create!(webhook_id: "wh-#{provider_id}", provider_id:,
        recipient_digest: SchoolMailDelivery.recipient_digest(u.email),
        kind: "email.bounced", suppress: true, created_at: NOW)
      @resend_event_ids << event.id
    end
    SchoolSendHold.trip!(fixture.school.id, "email_budget", {})

    # Resume everyone EXCEPT paused_supp_user.
    [ resumed_supp_user, resumed_held_user, opt_supp_user, opt_held_user ].each do |u|
      Enrollment.find_by!(cohort: fixture.cohort, user: u).update!(status: :active)
    end

    sent = []
    dispatch(fixture, sent, transport: refusing_transport, at: NOW.change(min: 0) + 1.hour)
    assert_empty sent

    # 1. Resumed required suppressed: hide cleared, alert visible and notify-able.
    assert_equal [ "failed", "suppressed" ], resumed_supp_row.reload.values_at(:state, :reason_code)
    assert_nil resumed_supp_row.dispatch_timing["signer_review_ineligible"]
    supp_alert = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: resumed_supp_row.id, reason_code: "required_mail_suppressed")

    # 2. Resumed required budget-held: hide cleared, alert visible and notify-able, signer_invalidated KEPT!
    assert_equal [ "held", "email_budget" ], resumed_held_row.reload.values_at(:state, :reason_code)
    assert_nil resumed_held_row.dispatch_timing["signer_review_ineligible"]
    assert_equal true, resumed_held_row.dispatch_timing["signer_invalidated"]
    held_alert = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: resumed_held_row.id, reason_code: "required_mail_held")

    # 3. Paused control: settled privately with no alert.
    assert_equal [ "skipped", "not_eligible_for_email" ], paused_supp_row.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: paused_supp_row.id)

    # 4. Optional controls: skipped with no alert.
    assert_equal [ "skipped", "suppressed" ], opt_supp_row.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: opt_supp_row.id)
    assert_equal [ "skipped", "email_budget" ], opt_held_row.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: opt_held_row.id)

    # Both required alerts notify admins and appear in email_attention_items.
    assert_operator CohortEmails::AttentionManager.new(fixture.school, clock: -> { NOW + 2.minutes }).call, :>=, 2
    ctx = admin_context(fixture)
    [ supp_alert, held_alert ].each do |alert|
      assert Notification.visible_to(fixture.admin, context: ctx)
        .exists?(notifiable_type: "CohortEmailAttentionItem", notifiable_id: alert.id)
    end
    as(fixture.admin, fixture) { |headers| get "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items", headers: }
    assert_response :ok
    returned_ids = response.parsed_body.fetch("items").map { |item| item.fetch("id") }
    assert_includes returned_ids, supp_alert.id
    assert_includes returned_ids, held_alert.id

    # 5. Because signer_invalidated stayed on the budget-held row, pausing again before cutoff settles privately.
    Enrollment.find_by!(cohort: fixture.cohort, user: resumed_held_user).update!(status: :paused)
    past_cutoff = resumed_held_row.resolved_cutoff_at + 5.minutes
    CohortEmails::MaintenancePass.new(clock: -> { past_cutoff }, live_clock: -> { past_cutoff }).call(school_id: fixture.school.id)
    assert_equal [ "skipped", "not_eligible_for_email" ], resumed_held_row.reload.values_at(:state, :reason_code)
    assert_equal "no_longer_applicable", held_alert.reload.resolution_code
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: resumed_held_row.id)
  end

  test "late DeliveryAttempt elapsed-deadline exits enforce locked privacy on callback expiry and respect frozen attempted category" do
    fixture = school("LateDeadlinePrivacy")
    prog_template = CohortEmailTemplateVersion.create!(
      school: fixture.school, template_key: "prog_frozen", version: 1, name: "Progress frozen",
      subject: "Progress frozen", body: "Hello {first_name}",
      rules: RULES.merge(
        "category" => "required_logistics",
        "variants" => [
          { "key" => "started", "progress_filter" => "started", "enabled" => true, "category" => "required_logistics",
            "subject" => "Keep going {first_name}", "body" => "Nice start!" },
          { "key" => "not_started", "progress_filter" => "not_started", "enabled" => true, "category" => "optional",
            "subject" => "Ready {first_name}", "body" => "Jump in!" }
        ]
      )
    )
    cfg = CohortEmailConfiguration.find_by!(cohort: fixture.cohort)
    overrides = cfg.sequence_overrides.deep_dup
    overrides.fetch("entries") << { "key" => "prog_frozen", "template_key" => "prog_frozen", "template_version_id" => prog_template.id, "variant_overrides" => {} }
    cfg.update!(sequence_overrides: overrides)
    approve(fixture)

    revision = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort)
    entries = revision.schedule_snapshot.fetch("entries").index_by { |e| e.fetch("sequence_entry_key") }
    welcome_entry = entries.fetch("welcome")
    occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, schedule_revision: revision,
      template_version_id: welcome_entry.fetch("template_version_id"), template_key: "welcome", sequence_entry_key: "welcome",
      occurrence_key: "entry:welcome", source_kind: "fixed_schedule", source_key: "welcome",
      activation_version: revision.activation_version, state: "active", anchor_date: START, message_snapshot: welcome_entry,
      scheduled_at: NOW.change(min: 0), expires_at: (START + 8).in_time_zone("UTC"),
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)
    prog_entry = entries.fetch("prog_frozen")
    occ_prog = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, schedule_revision: revision,
      template_version_id: prog_entry.fetch("template_version_id"), template_key: "prog_frozen", sequence_entry_key: "prog_frozen",
      occurrence_key: "entry:prog_frozen", source_kind: "fixed_schedule", source_key: "prog_frozen",
      activation_version: revision.activation_version, state: "active", anchor_date: START, message_snapshot: prog_entry,
      scheduled_at: NOW.change(min: 0), expires_at: NOW + 30.seconds,
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)

    # 1. Access expiry + cutoff crossing during prepare (NO existing signer_review_ineligible hide flag).
    prep_user = learner(fixture, "late-prep")
    Enrollment.find_by!(cohort: fixture.cohort, user: prep_user).update!(access_expires_at: NOW + 30.seconds)
    prep_row = delivery(occ, prep_user, resolved_cutoff_at: NOW + 30.seconds,
      dispatch_timing: TIMING.merge("signer_invalidated" => true))
    assert_nil prep_row.dispatch_timing["signer_review_ineligible"]

    prep_now = NOW
    prep_attempt = CohortEmails::DeliveryAttempt.new(transport: refusing_transport, clock: -> { prep_now }, live_clock: -> { prep_now })
    candidate = CohortEmailRecipientDelivery.includes(:occurrence).find(prep_row.id)
    result = prep_attempt.call(candidate, body: body_for(prep_row), signer_ids: { "program_lead" => fixture.signer.id }) do |_d, _locks|
      prep_now = NOW + 1.minute
      true
    end
    assert_nil result
    assert_equal [ "skipped", "not_eligible_for_email", 0 ], prep_row.reload.values_at(:state, :reason_code, :attempt_number)
    assert_equal true, prep_row.dispatch_timing["signer_review_ineligible"]
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: prep_row.id)

    # 2. Access expiry + cutoff crossing during admit callback (NO existing hide flag), zero provider calls.
    admit_user = learner(fixture, "late-admit")
    Enrollment.find_by!(cohort: fixture.cohort, user: admit_user).update!(access_expires_at: NOW + 30.seconds)
    admit_row = delivery(occ, admit_user, resolved_cutoff_at: NOW + 30.seconds,
      dispatch_timing: TIMING.merge("signer_invalidated" => true))
    assert_nil admit_row.dispatch_timing["signer_review_ineligible"]

    admit_now = NOW
    admit_attempt = CohortEmails::DeliveryAttempt.new(transport: refusing_transport, clock: -> { admit_now }, live_clock: -> { admit_now })
    admit_candidate = CohortEmailRecipientDelivery.includes(:occurrence).find(admit_row.id)
    admit_result = admit_attempt.call(
      admit_candidate,
      body: body_for(admit_row),
      signer_ids: { "program_lead" => fixture.signer.id },
      admit: ->(_d, _locks, _now) { admit_now = NOW + 1.minute; true }
    ) { true }
    assert_nil admit_result
    assert_equal [ "skipped", "not_eligible_for_email", 0 ], admit_row.reload.values_at(:state, :reason_code, :attempt_number)
    assert_equal true, admit_row.dispatch_timing["signer_review_ineligible"]
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: admit_row.id)

    # 3. Eligible attempted rows crossing cutoff during prepare respect frozen attempt_required_logistics.
    req_replay_user = learner(fixture, "late-frozen-req")
    opt_replay_user = learner(fixture, "late-frozen-opt")
    req_digest = Digest::SHA256.hexdigest(JSON.generate([ occ_prog.activation_version, "started", [ "approved-message", prog_entry.fetch("message_digest") ] ]))
    opt_digest = Digest::SHA256.hexdigest(JSON.generate([ occ_prog.activation_version, "not_started", [ "approved-message", prog_entry.fetch("message_digest") ] ]))

    req_replay = delivery(occ_prog, req_replay_user,
      state: "planned", variant_key: "started", resolved_cutoff_at: NOW + 30.seconds,
      first_attempted_at: NOW - 10.minutes, attempt_number: 1, ever_ambiguous: false,
      replay_deadline_at: NOW + 22.hours, replay_body: JSON.generate(to: req_replay_user.email, subject: "Replay"),
      attempt_approval_digest: req_digest, attempt_required_logistics: true)
    opt_replay = delivery(occ_prog, opt_replay_user,
      state: "planned", variant_key: "not_started", resolved_cutoff_at: NOW + 30.seconds,
      first_attempted_at: NOW - 10.minutes, attempt_number: 1, ever_ambiguous: false,
      replay_deadline_at: NOW + 22.hours, replay_body: JSON.generate(to: opt_replay_user.email, subject: "Replay"),
      attempt_approval_digest: opt_digest, attempt_required_logistics: false)

    [ [ req_replay, true ], [ opt_replay, false ] ].each do |row, expected_alert|
      replay_now = NOW
      svc = CohortEmails::DeliveryAttempt.new(transport: refusing_transport, clock: -> { replay_now }, live_clock: -> { replay_now })
      cand = CohortEmailRecipientDelivery.includes(:occurrence).find(row.id)
      assert_nil svc.call(cand, signer_ids: { "program_lead" => fixture.signer.id }) { replay_now = NOW + 1.minute; true }
      assert_equal [ "expired", "cutoff_expired_after_attempt" ], row.reload.values_at(:state, :reason_code)
      assert_equal expected_alert, CohortEmailAttentionItem.open.exists?(recipient_delivery_id: row.id, reason_code: "required_mail_at_cutoff")
    end
  end

  test "signer-attributed late 2xx hides resolved named history for post-signer-loss drops across direct, reclaim, and expiry while keeping eligible controls visible" do
    fixture = school("Late2xxPrivacy")
    approve(fixture)
    occ = occurrence(fixture)

    direct_drop_user = learner(fixture, "l2xx-direct-drop")
    reclaim_pause_user = learner(fixture, "l2xx-reclaim-pause")
    expire_drop_user = learner(fixture, "l2xx-expire-drop")
    eligible_ctrl_user = learner(fixture, "l2xx-elig-ctrl")
    scrub_user = learner(fixture, "l2xx-scrub")
    sticky_user = learner(fixture, "l2xx-sticky")
    retry_user = learner(fixture, "l2xx-older-receipt")

    auth_attrs = ->(email, token, cutoff: NOW + 2.days) {
      {
        state: "authorized", reason_code: nil, attempt_number: 1, attempt_token: token,
        first_attempted_at: NOW - 2.minutes, attempt_lease_expires_at: NOW + 2.minutes,
        replay_deadline_at: NOW + 22.hours, attempt_required_logistics: true,
        resolved_cutoff_at: cutoff,
        replay_body: JSON.generate(to: email, subject: "Welcome", html: "<p>Hi</p>")
      }
    }

    row_direct = delivery(occ, direct_drop_user, **auth_attrs.call(direct_drop_user.email, SecureRandom.uuid))
    row_reclaim = delivery(occ, reclaim_pause_user, **auth_attrs.call(reclaim_pause_user.email, SecureRandom.uuid))
    row_expire = delivery(occ, expire_drop_user, **auth_attrs.call(expire_drop_user.email, SecureRandom.uuid, cutoff: NOW + 10.minutes))
    row_elig = delivery(occ, eligible_ctrl_user, **auth_attrs.call(eligible_ctrl_user.email, SecureRandom.uuid))
    row_scrub = delivery(occ, scrub_user, **auth_attrs.call(scrub_user.email, SecureRandom.uuid))
    row_sticky = delivery(occ, sticky_user, **auth_attrs.call(sticky_user.email, SecureRandom.uuid))
    row_retry = delivery(occ, retry_user, **auth_attrs.call(retry_user.email, SecureRandom.uuid))
    sticky_attempt = CohortEmailRecipientDelivery.find(row_sticky.id)
    old_attempt = CohortEmailRecipientDelivery.find(row_retry.id)
    row_retry.update!(state: "retryable_uncertain", attempt_number: 2, ever_ambiguous: true,
      attempt_token: nil, attempt_lease_expires_at: nil)

    # Each delivery has a previously resolved named held alert + admin notification (7-day resolved history).
    make_resolved_hold = ->(row) {
      item = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
        dedupe_key: "required_mail_held:delivery:#{row.id}",
        reason_code: "required_mail_held", occurrence_id: occ.id, recipient_delivery_id: row.id)
      CohortEmails::AttentionManager.new(fixture.school, clock: -> { NOW - 5.minutes }).call
      item.update!(resolved_at: NOW - 3.minutes, resolution_code: "cleared_automatically")
      item
    }
    held_direct = make_resolved_hold.call(row_direct)
    held_reclaim = make_resolved_hold.call(row_reclaim)
    held_expire = make_resolved_hold.call(row_expire)
    held_elig = make_resolved_hold.call(row_elig)
    held_sticky = make_resolved_hold.call(row_sticky)
    held_retry = make_resolved_hold.call(row_retry)
    pending = processing_request(sticky_user)
    Enrollment.find_by!(cohort: fixture.cohort, user: retry_user).update!(status: :dropped)

    # The four remaining in-flight learners are eligible at signer loss.
    travel_to(NOW) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end
    [ row_direct, row_reclaim, row_expire, row_elig ].each do |row|
      assert_equal [ "authorized", "reapproval_required" ], row.reload.values_at(:state, :reason_code)
      assert_equal true, row.dispatch_timing["signer_invalidated"]
      assert_nil row.dispatch_timing["signer_review_ineligible"]
    end

    # Capture in-flight attempts before state transitions.
    att_direct = row_direct.dup.tap { |d| d.id = row_direct.id }
    att_reclaim = row_reclaim.dup.tap { |d| d.id = row_reclaim.id }
    att_expire = row_expire.dup.tap { |d| d.id = row_expire.id }
    att_elig = row_elig.dup.tap { |d| d.id = row_elig.id }
    att_scrub = row_scrub.dup.tap { |d| d.id = row_scrub.id }

    # Post-signer-loss drops/pauses; eligible_ctrl_user remains active; scrub_user completes deletion.
    Enrollment.find_by!(cohort: fixture.cohort, user: direct_drop_user).update!(status: :dropped)
    Enrollment.find_by!(cohort: fixture.cohort, user: reclaim_pause_user).update!(status: :paused)
    Enrollment.find_by!(cohort: fixture.cohort, user: expire_drop_user).update!(status: :dropped)
    complete(processing_request(scrub_user), operator: fixture.backup)
    assert_equal [ true, "uncertain" ], row_scrub.reload.values_at(:scrubbed, :state)

    ok = ->(pid) { CohortEmails::Transport::Response.new(status: 200, body: JSON.generate(id: pid), headers: "") }
    ctx = admin_context(fixture)

    # 1. Direct late 2xx after post-signer-loss drop -> accepted, sets durable hide marker, hides resolved hold, idempotent on repeat.
    settlement = CohortEmails::Settlement.new(clock: -> { NOW + 3.minutes }, live_clock: -> { NOW + 3.minutes })
    assert_equal "re_direct_drop_1", settlement.call(att_direct, ok.call("re_direct_drop_1"))
    assert_equal [ "accepted", nil, "re_direct_drop_1" ], row_direct.reload.values_at(:state, :reason_code, :provider_id)
    assert_equal true, row_direct.dispatch_timing["signer_review_ineligible"]
    # Duplicate 2xx is idempotent.
    assert_nil settlement.call(att_direct, ok.call("re_direct_drop_dup"))
    assert_equal "re_direct_drop_1", row_direct.reload.provider_id

    # 2. Private reclaim (DeliveryAttempt) after attempt lease expires, then late 2xx -> stays hidden!
    reclaim_now = NOW + 5.minutes
    reclaim_cand = CohortEmailRecipientDelivery.includes(:occurrence).find(row_reclaim.id)
    assert_nil CohortEmails::DeliveryAttempt.new(transport: refusing_transport, clock: -> { reclaim_now }, live_clock: -> { reclaim_now })
      .call(reclaim_cand, body: body_for(row_reclaim), signer_ids: { "program_lead" => nil }) { true }
    assert_equal [ "uncertain", "not_eligible_for_email" ], row_reclaim.reload.values_at(:state, :reason_code)
    assert_equal true, row_reclaim.dispatch_timing["signer_review_ineligible"]

    reclaim_settlement = CohortEmails::Settlement.new(clock: -> { reclaim_now + 1.minute }, live_clock: -> { reclaim_now + 1.minute })
    assert_equal "re_reclaim_pause_1", reclaim_settlement.call(att_reclaim, ok.call("re_reclaim_pause_1"))
    assert_equal [ "accepted", nil, "re_reclaim_pause_1" ], row_reclaim.reload.values_at(:state, :reason_code, :provider_id)
    assert_equal true, row_reclaim.dispatch_timing["signer_review_ineligible"]

    # 3. Private expiry (MaintenancePass / Settlement#expire) past cutoff, then late 2xx -> stays hidden!
    expire_now = NOW + 15.minutes
    CohortEmails::MaintenancePass.new(clock: -> { expire_now }, live_clock: -> { expire_now }).call(school_id: fixture.school.id)
    assert_equal [ "uncertain", "not_eligible_for_email" ], row_expire.reload.values_at(:state, :reason_code)
    assert_equal true, row_expire.dispatch_timing["signer_review_ineligible"]

    expire_settlement = CohortEmails::Settlement.new(clock: -> { expire_now + 1.minute }, live_clock: -> { expire_now + 1.minute })
    assert_equal "re_expire_drop_1", expire_settlement.call(att_expire, ok.call("re_expire_drop_1"))
    assert_equal [ "accepted", nil, "re_expire_drop_1" ], row_expire.reload.values_at(:state, :reason_code, :provider_id)
    assert_equal true, row_expire.dispatch_timing["signer_review_ineligible"]

    # The private disposition remains after the deletion request is declined and
    # when an older provider receipt lands after an ambiguous retry.
    assert_equal [ "authorized", "not_eligible_for_email" ], row_sticky.reload.values_at(:state, :reason_code)
    assert_equal [ "uncertain", "not_eligible_for_email" ], row_retry.reload.values_at(:state, :reason_code)
    pending.update!(status: :declined, retention_note: "Synthetic decline")
    assert_equal "re_sticky_1", settlement.call(sticky_attempt, ok.call("re_sticky_1"))
    assert_equal "re_older_1", settlement.call(old_attempt, ok.call("re_older_1"))
    [ row_sticky, row_retry ].each do |row|
      assert_equal [ "accepted", nil ], row.reload.values_at(:state, :reason_code)
      assert_equal true, row.dispatch_timing["signer_review_ineligible"]
    end

    # 4. Eligible control -> accepted, clears signer flags, resolved hold STAYS VISIBLE.
    assert_equal "re_elig_ctrl_1", settlement.call(att_elig, ok.call("re_elig_ctrl_1"))
    assert_equal [ "accepted", nil, "re_elig_ctrl_1" ], row_elig.reload.values_at(:state, :reason_code, :provider_id)
    assert_nil row_elig.dispatch_timing["signer_review_ineligible"]
    assert_nil row_elig.dispatch_timing["signer_invalidated"]

    # 5. Scrubbed acceptance stays intact (state -> accepted, returns nil, no SchoolMailDelivery tracked).
    assert_nil settlement.call(att_scrub, ok.call("re_scrub_1"))
    assert_equal [ true, "accepted", nil ], row_scrub.reload.values_at(:scrubbed, :state, :provider_id)
    refute SchoolMailDelivery.exists?(provider_id: "re_scrub_1")

    # Verify visibility in both email_attention_items and Notification.visible_to.
    [ held_direct, held_reclaim, held_expire, held_sticky, held_retry ].each do |alert|
      refute Notification.visible_to(fixture.admin, context: ctx)
        .exists?(notifiable_type: "CohortEmailAttentionItem", notifiable_id: alert.id)
    end
    assert Notification.visible_to(fixture.admin, context: ctx)
      .exists?(notifiable_type: "CohortEmailAttentionItem", notifiable_id: held_elig.id)

    as(fixture.admin, fixture) { |headers| get "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items", headers: }
    assert_response :ok
    returned_ids = response.parsed_body.fetch("items").map { |item| item.fetch("id") }
    assert_not_includes returned_ids, held_direct.id
    assert_not_includes returned_ids, held_reclaim.id
    assert_not_includes returned_ids, held_expire.id
    assert_not_includes returned_ids, held_sticky.id
    assert_not_includes returned_ids, held_retry.id
    assert_includes returned_ids, held_elig.id

    # 6. Verify L4->L5->L6->L11->L12 lock order (including lower summary ID before higher delivery alert ID) on ad-hoc signer-attributed late 2xx.
    ad_hoc_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, created_by: fixture.admin,
      template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, occurrence_key: "one-off:l12-2xx",
      source_kind: "manual", source_key: "one-off:l12-2xx",
      activation_version: SchoolSetting.find_by!(school_id: fixture.school.id).cohort_email_activation_version,
      state: "review_required", scheduled_at: NOW, expires_at: NOW + 2.days,
      message_snapshot: ad_hoc_snapshot(fixture, category: "required_logistics"))
    ad_hoc_user = learner(fixture, "l2xx-adhoc")
    ad_hoc_row = delivery(ad_hoc_occ, ad_hoc_user, **auth_attrs.call(ad_hoc_user.email, SecureRandom.uuid),
      reason_code: "reapproval_required", dispatch_timing: TIMING.merge("signer_invalidated" => true))
    summary_item = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "signer_needs_reassignment:occurrence:#{ad_hoc_occ.id}",
      reason_code: "signer_needs_reassignment", occurrence_id: ad_hoc_occ.id, recipient_delivery_id: nil)
    delivery_item = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "required_mail_held:delivery:#{ad_hoc_row.id}",
      reason_code: "required_mail_held", occurrence_id: ad_hoc_occ.id, recipient_delivery_id: ad_hoc_row.id)
    assert_operator summary_item.id, :<, delivery_item.id

    lock_tables = []
    l12_locks = []
    sqls = capture_sql do
      assert_equal "re_adhoc_l12_1", settlement.call(ad_hoc_row, ok.call("re_adhoc_l12_1"))
    end
    sqls.each do |sql|
      next unless sql.match?(/FOR (?:SHARE|NO KEY UPDATE|UPDATE)/i)

      table = sql[/FROM "(\w+)"/, 1]
      lock_tables << table if table
      l12_locks << sql if table == "cohort_email_attention_items"
    end
    # After the read-only fast-path check, the fenced transaction locks users -> school_memberships -> cohorts -> deliveries -> attention_items.
    fenced_idx = lock_tables.index("school_memberships")
    assert_not_nil fenced_idx, "Expected L5 school_memberships lock in #{lock_tables.inspect}"
    assert_equal %w[users school_memberships cohorts cohort_email_recipient_deliveries cohort_email_attention_items],
      lock_tables[(fenced_idx - 1)..(fenced_idx + 3)]
    assert_equal 1, l12_locks.size
    assert_match(/ORDER BY "cohort_email_attention_items"\."id" ASC FOR NO KEY UPDATE/i, l12_locks.sole)
    assert_equal "cleared_automatically", delivery_item.reload.resolution_code
    assert_equal "no_longer_applicable", summary_item.reload.resolution_code
  end

  test "ordinary unattempted progress-filtered deliveries retain cutoff alerts in DeliveryAttempt and Settlement while signer-review stays definite-only" do
    fixture = school("OrdinaryProgressCutoff")
    approve(fixture)
    base_occ = occurrence(fixture)

    started_rules = CohortEmails::TemplateRules.normalize(RULES.merge(
      "category" => "required_logistics",
      "audience" => { "students" => true, "staff" => false, "include_pending_students" => false, "progress_filter" => "started" },
      "variants" => []
    ))
    variant_rules = CohortEmails::TemplateRules.normalize(RULES.merge(
      "category" => "optional",
      "variants" => [
        { "key" => "not_started", "progress_filter" => "not_started", "enabled" => true, "category" => "required_logistics",
          "subject" => "Start {first_name}", "body" => "Hi {first_name} from {sender_name}." },
        { "key" => "started", "progress_filter" => "started", "enabled" => true, "category" => "optional",
          "subject" => "Keep going {first_name}", "body" => "Nice work {first_name} from {sender_name}." }
      ]
    ))

    started_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort,
      schedule_revision: base_occ.schedule_revision, template_version_id: base_occ.template_version_id,
      template_key: "welcome", sequence_entry_key: "welcome-started-only", occurrence_key: "entry:welcome-started-only",
      source_kind: "fixed_schedule", source_key: "welcome-started-only", activation_version: base_occ.activation_version,
      state: "active", anchor_date: START,
      message_snapshot: base_occ.message_snapshot.merge("rules" => started_rules),
      scheduled_at: NOW.change(min: 0), expires_at: NOW + 3.hours,
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)
    variant_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort,
      schedule_revision: base_occ.schedule_revision, template_version_id: base_occ.template_version_id,
      template_key: "welcome", sequence_entry_key: "welcome-variant-selected", occurrence_key: "entry:welcome-variant-selected",
      source_kind: "fixed_schedule", source_key: "welcome-variant-selected", activation_version: base_occ.activation_version,
      state: "active", anchor_date: START,
      message_snapshot: base_occ.message_snapshot.merge("rules" => variant_rules),
      scheduled_at: NOW.change(min: 0), expires_at: NOW + 3.hours,
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)

    # 1. DeliveryAttempt window_open? / no_eligible_tick expiry on final send day after send window closes:
    #    ordinary progress-filtered and selected-variant required deliveries MUST alert; signer-review progress row MUST NOT;
    #    attempted rows keep frozen attempt_required_logistics.
    da_started_user = learner(fixture, "da-started")
    da_variant_user = learner(fixture, "da-variant")
    da_signer_user = learner(fixture, "da-signer-prog")
    da_attempted_req_user = learner(fixture, "da-att-req")
    da_attempted_opt_user = learner(fixture, "da-att-opt")

    after_window = Time.utc(2026, 4, 10, 12, 30)
    midnight_cutoff = Time.utc(2026, 4, 11, 0, 0)
    day_timing = TIMING.merge(
      "local_target_date" => "2026-04-10",
      "first_eligible_utc_at" => Time.utc(2026, 4, 10, 9, 0).iso8601,
      "window_rule" => WINDOW
    )

    da_started = delivery(started_occ, da_started_user, dispatch_timing: day_timing, next_eligible_at: after_window - 30.minutes,
      resolved_cutoff_at: midnight_cutoff)
    da_variant = delivery(variant_occ, da_variant_user, variant_key: "not_started", dispatch_timing: day_timing,
      next_eligible_at: after_window - 30.minutes, resolved_cutoff_at: midnight_cutoff)
    da_signer = delivery(started_occ, da_signer_user, dispatch_timing: day_timing.merge("signer_invalidated" => true),
      next_eligible_at: after_window - 30.minutes, resolved_cutoff_at: midnight_cutoff)
    da_att_req = delivery(started_occ, da_attempted_req_user, dispatch_timing: day_timing, next_eligible_at: after_window - 30.minutes,
      resolved_cutoff_at: midnight_cutoff, first_attempted_at: after_window - 2.hours, attempt_number: 1,
      replay_deadline_at: after_window + 20.hours, replay_body: JSON.generate(to: da_attempted_req_user.email),
      attempt_required_logistics: true)
    da_att_opt = delivery(started_occ, da_attempted_opt_user, dispatch_timing: day_timing, next_eligible_at: after_window - 30.minutes,
      resolved_cutoff_at: midnight_cutoff, first_attempted_at: after_window - 2.hours, attempt_number: 1,
      replay_deadline_at: after_window + 20.hours, replay_body: JSON.generate(to: da_attempted_opt_user.email),
      attempt_required_logistics: false)

    refusing_transport = Object.new
    refusing_transport.define_singleton_method(:post!) { |*| raise "must not send" }
    attempt_runner = CohortEmails::DeliveryAttempt.new(transport: refusing_transport, clock: -> { after_window }, live_clock: -> { after_window })
    [ da_started, da_variant, da_signer, da_att_req, da_att_opt ].each do |row|
      cand = CohortEmailRecipientDelivery.includes(:occurrence).find(row.id)
      assert_nil attempt_runner.call(cand, signer_ids: { "program_lead" => fixture.signer.id }) { true }
    end

    assert_equal [ "expired", "no_eligible_tick" ], da_started.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: da_started.id, reason_code: "required_mail_at_cutoff"),
      "Ordinary progress-filtered required delivery must open cutoff alert in DeliveryAttempt"
    assert_equal [ "expired", "no_eligible_tick" ], da_variant.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: da_variant.id, reason_code: "required_mail_at_cutoff"),
      "Ordinary selected-variant required delivery must open cutoff alert in DeliveryAttempt"
    assert_equal [ "expired", "no_eligible_tick" ], da_signer.reload.values_at(:state, :reason_code)
    assert_nil da_signer.dispatch_timing["signer_invalidated"], "Signer flags cleared on eligible terminal expiry"
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: da_signer.id),
      "Signer-review progress-filtered delivery must stay silent (classified before flag clearing)"
    assert_equal [ "expired", "no_eligible_tick" ], da_att_req.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: da_att_req.id, reason_code: "required_mail_at_cutoff")
    assert_equal [ "expired", "no_eligible_tick" ], da_att_opt.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: da_att_opt.id)

    # 2. Settlement#expire (MaintenancePass) past cutoff: same contract for ordinary vs signer-review vs frozen attempted.
    mp_started_user = learner(fixture, "mp-started")
    mp_variant_user = learner(fixture, "mp-variant")
    mp_signer_user = learner(fixture, "mp-signer-prog")
    mp_att_req_user = learner(fixture, "mp-att-req")
    mp_att_opt_user = learner(fixture, "mp-att-opt")
    mp_cutoff = midnight_cutoff + 5.minutes

    mp_started = delivery(started_occ, mp_started_user, dispatch_timing: day_timing, resolved_cutoff_at: midnight_cutoff)
    mp_variant = delivery(variant_occ, mp_variant_user, variant_key: "not_started", dispatch_timing: day_timing, resolved_cutoff_at: midnight_cutoff)
    mp_signer = delivery(started_occ, mp_signer_user, dispatch_timing: day_timing.merge("signer_invalidated" => true), resolved_cutoff_at: midnight_cutoff)
    mp_att_req = delivery(started_occ, mp_att_req_user, dispatch_timing: day_timing, resolved_cutoff_at: midnight_cutoff,
      first_attempted_at: after_window - 2.hours, attempt_number: 1, replay_deadline_at: mp_cutoff + 12.hours,
      replay_body: JSON.generate(to: mp_att_req_user.email), attempt_required_logistics: true)
    mp_att_opt = delivery(started_occ, mp_att_opt_user, dispatch_timing: day_timing, resolved_cutoff_at: midnight_cutoff,
      first_attempted_at: after_window - 2.hours, attempt_number: 1, replay_deadline_at: mp_cutoff + 12.hours,
      replay_body: JSON.generate(to: mp_att_opt_user.email), attempt_required_logistics: false)

    CohortEmails::MaintenancePass.new(clock: -> { mp_cutoff }, live_clock: -> { mp_cutoff }).call(school_id: fixture.school.id)

    assert_equal [ "expired", "cutoff_expired" ], mp_started.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: mp_started.id, reason_code: "required_mail_at_cutoff"),
      "Ordinary progress-filtered required delivery must open cutoff alert in Settlement#expire"
    assert_equal [ "expired", "cutoff_expired" ], mp_variant.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: mp_variant.id, reason_code: "required_mail_at_cutoff"),
      "Ordinary selected-variant required delivery must open cutoff alert in Settlement#expire"
    assert_equal [ "expired", "cutoff_expired" ], mp_signer.reload.values_at(:state, :reason_code)
    assert_nil mp_signer.dispatch_timing["signer_invalidated"]
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: mp_signer.id),
      "Signer-review progress-filtered delivery must stay silent in Settlement#expire"
    assert_equal [ "expired", "cutoff_expired_after_attempt" ], mp_att_req.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: mp_att_req.id, reason_code: "required_mail_at_cutoff")
    assert_equal [ "expired", "cutoff_expired_after_attempt" ], mp_att_opt.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: mp_att_opt.id)
  end

  test "reapproval with no future permitted tick never dispatches or charges budget, stays safely reviewable or cutoff-only, and extended cutoffs retain valid future ticks" do
    # Template with 0-day validity from phase_start so target_date == cutoff_date == START, window 09:00-12:00 UTC.
    same_day_rules = CohortEmails::TemplateRules.normalize(RULES.merge(
      "validity" => { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 0 }
    ))
    fixture = school("NonHourReapprove", rules: same_day_rules)
    approve(fixture)
    occ = occurrence(fixture)

    elig_user = learner(fixture, "nonhour-elig")
    paused_user = learner(fixture, "nonhour-paused")
    Enrollment.find_by!(cohort: fixture.cohort, user: paused_user).update!(status: :paused)

    cutoff_midnight = (START + 1).in_time_zone("UTC")
    elig_row = delivery(occ, elig_user, resolved_cutoff_at: cutoff_midnight)
    paused_row = delivery(occ, paused_user, resolved_cutoff_at: cutoff_midnight)

    # Lose signer before cutoff.
    travel_to(NOW) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end

    # Reapprove at 11:01 UTC on final send day (inside 09:00-12:00 window, but next hourly tick 12:00 is outside window!).
    in_window_non_hour = START.in_time_zone("UTC").change(hour: 11, min: 1)
    travel_to(in_window_non_hour) do
      remap(fixture, fixture.backup)
      approve(fixture)
    end

    [ elig_row, paused_row ].each do |row|
      assert_equal [ "review_required", "no_eligible_tick", nil ], row.reload.values_at(:state, :reason_code, :next_eligible_at)
      assert_equal cutoff_midnight, row.resolved_cutoff_at
      assert_equal true, row.dispatch_timing["signer_invalidated"]
    end
    # Eligible definite-required copy keeps an actionable pre-cutoff review item; paused copy stays private/unalerted.
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: elig_row.id, reason_code: "reapproval_required")
    assert_nil elig_row.dispatch_timing["signer_review_ineligible"]
    assert_equal true, paused_row.dispatch_timing["signer_review_ineligible"]
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: paused_row.id)

    # Must NEVER be selected by DueWorkSelector, dispatched, sent, or charge SendBudget at 11:01 UTC.
    selector = CohortEmails::DueWorkSelector.new(school_id: fixture.school.id, clock: -> { in_window_non_hour }, live_clock: -> { in_window_non_hour })
    assert_empty selector.claim(token: SecureRandom.uuid, handled_ids: Set.new)

    posts = []
    fake_transport = Object.new
    fake_transport.define_singleton_method(:post!) { |attempt, **| posts << attempt.id; raise "must not send" }
    receipts = CohortEmails::Dispatcher.new(transport: fake_transport, clock: -> { in_window_non_hour }, live_clock: -> { in_window_non_hour },
      monotonic: -> { 0.0 }, sleeper: ->(*) { }).call(school_id: fixture.school.id)
    assert_empty receipts
    assert_empty posts
    assert_equal 0, SendBudget.usage(fixture.school.id, now: in_window_non_hour).fetch("email")

    # Control A: at real midnight cutoff, MaintenancePass settles paused privately and eligible with required_mail_at_cutoff.
    after_midnight = cutoff_midnight + 1.minute
    CohortEmails::MaintenancePass.new(clock: -> { after_midnight }, live_clock: -> { after_midnight }).call(school_id: fixture.school.id)
    assert_equal [ "skipped", "not_eligible_for_email" ], paused_row.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: paused_row.id)
    assert_equal [ "expired", "cutoff_expired" ], elig_row.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: elig_row.id, reason_code: "required_mail_at_cutoff")

    # Control B: extending an already-past cutoff and widening the window retains the revised future next_eligible_at
    # instead of expiring on the old delivery.resolved_cutoff_at.
    fixture2 = school("ExtendCutoff", rules: same_day_rules)
    approve(fixture2)
    occ2 = occurrence(fixture2)
    recover_user = learner(fixture2, "extend-recover")
    recover_row = delivery(occ2, recover_user, resolved_cutoff_at: START.in_time_zone("UTC").change(hour: 10, min: 0))

    travel_to(NOW) do
      as(fixture2.admin, fixture2) { |headers| delete "/api/v1/users/#{fixture2.signer.id}", headers: }
      assert_response :ok
    end

    # Extend cutoff via a new template version and widen window to 09:00-15:00 UTC before reapproving at 11:01.
    extended_v2 = CohortEmailTemplateVersion.create!(school: fixture2.school, template_key: "welcome", version: 2,
      name: "Welcome extended", subject: "Welcome {first_name}", body: "Hello {first_name} from {sender_name}.",
      rules: CohortEmails::TemplateRules.normalize(RULES))
    cfg2 = CohortEmailConfiguration.find_by!(cohort: fixture2.cohort)
    cfg2.update!(
      send_window_override: WINDOW.merge("start_minute" => 540, "end_minute" => 900),
      sequence_overrides: cfg2.sequence_overrides.merge(
        "entries" => [ { "key" => "welcome", "template_key" => "welcome", "template_version_id" => extended_v2.id, "variant_overrides" => {} } ]
      )
    )
    travel_to(in_window_non_hour) do
      remap(fixture2, fixture2.backup)
      approve(fixture2)
    end

    assert_equal [ "planned", nil ], recover_row.reload.values_at(:state, :reason_code)
    assert_equal START.in_time_zone("UTC").change(hour: 12, min: 0), recover_row.next_eligible_at, "Valid future hourly tick must be retained"
    assert_operator recover_row.resolved_cutoff_at, :>, in_window_non_hour
    assert_nil recover_row.dispatch_timing["signer_cutoff_revision_id"]
    assert_nil recover_row.dispatch_timing["signer_cutoff_required"]
  end

  test "deferred signer cutoff uses the reapproval rules that decided expiry without mutating occurrence snapshot or attempted copies" do
    fixture = school("DeferredRules")
    optional_template = CohortEmailTemplateVersion.create!(school: fixture.school, template_key: "opt_to_req", version: 1,
      name: "Opt to req", subject: "Notice for {first_name}", body: "Hello {first_name} from {sender_name}.",
      rules: CohortEmails::TemplateRules.normalize(RULES.merge("category" => "optional")))
    config = CohortEmailConfiguration.find_by!(cohort: fixture.cohort)
    config.update!(sequence_overrides: config.sequence_overrides.merge(
      "entries" => config.sequence_overrides.fetch("entries") + [
        { "key" => "opt_to_req", "template_key" => "opt_to_req", "template_version_id" => optional_template.id, "variant_overrides" => {} }
      ]
    ))
    approve(fixture)
    rev = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort)
    entries = rev.schedule_snapshot.fetch("entries").index_by { |e| e["sequence_entry_key"] }

    req_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort,
      schedule_revision: rev, template_version_id: entries.fetch("welcome").fetch("template_version_id"),
      template_key: "welcome", sequence_entry_key: "welcome", occurrence_key: "entry:welcome",
      source_kind: "fixed_schedule", source_key: "welcome", activation_version: rev.activation_version,
      state: "active", anchor_date: START, message_snapshot: entries.fetch("welcome"),
      scheduled_at: NOW.change(min: 0), expires_at: NOW + 2.hours,
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)
    opt_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort,
      schedule_revision: rev, template_version_id: optional_template.id,
      template_key: "opt_to_req", sequence_entry_key: "opt_to_req", occurrence_key: "entry:opt_to_req",
      source_kind: "fixed_schedule", source_key: "opt_to_req", activation_version: rev.activation_version,
      state: "active", anchor_date: START, message_snapshot: entries.fetch("opt_to_req"),
      scheduled_at: NOW.change(min: 0), expires_at: NOW + 2.hours,
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)

    elig_u = learner(fixture, "def-elig")
    paused_u = learner(fixture, "def-paused")
    attempted_u = learner(fixture, "def-attempted")
    opt_out_u = learner(fixture, "def-optout")
    Enrollment.find_by!(cohort: fixture.cohort, user: paused_u).update!(status: :paused)
    SchoolMembership.find_by!(school: fixture.school, user: opt_out_u).update!(optional_cohort_email_enabled: false)

    # Old required occurrence has: unattempted eligible, unattempted opted-out, unattempted paused, AND an already-attempted frozen required copy.
    req_unattempted = delivery(req_occ, elig_u, resolved_cutoff_at: NOW + 2.hours)
    req_opt_out = delivery(req_occ, opt_out_u, resolved_cutoff_at: NOW + 2.hours)
    req_paused = delivery(req_occ, paused_u, resolved_cutoff_at: NOW + 2.hours)
    frozen_body = JSON.generate(to: attempted_u.email, subject: "Original required bytes")
    req_attempted = delivery(req_occ, attempted_u, state: "retryable_uncertain", ever_ambiguous: true,
      first_attempted_at: NOW - 10.minutes, attempt_number: 1, replay_deadline_at: NOW + 20.hours,
      replay_body: frozen_body, attempt_required_logistics: true, resolved_cutoff_at: NOW + 2.hours)

    # Reverse control: old optional occurrence changed to definitely required on past-cutoff reapproval.
    opt_becomes_req_elig = delivery(opt_occ, opt_out_u, resolved_cutoff_at: NOW + 2.hours)
    opt_becomes_req_paused = delivery(opt_occ, paused_u, resolved_cutoff_at: NOW + 2.hours)

    travel_to(NOW) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end

    snapshot_before_reapprove = req_occ.reload.message_snapshot.deep_dup

    # Change welcome (old required) -> optional, and opt_to_req (old optional) -> required_logistics; reapprove past cutoff.
    welcome_v2 = CohortEmailTemplateVersion.create!(school: fixture.school, template_key: "welcome", version: 2,
      name: "Welcome optional", subject: "Welcome {first_name}", body: "Hello {first_name} from {sender_name}.",
      rules: CohortEmails::TemplateRules.normalize(RULES.merge("category" => "optional")))
    opt_to_req_v2 = CohortEmailTemplateVersion.create!(school: fixture.school, template_key: "opt_to_req", version: 2,
      name: "Opt now required", subject: "Required {first_name}", body: "Hello {first_name} from {sender_name}.",
      rules: CohortEmails::TemplateRules.normalize(RULES.merge("category" => "required_logistics")))
    config.update!(sequence_overrides: config.sequence_overrides.merge(
      "entries" => [
        { "key" => "welcome", "template_key" => "welcome", "template_version_id" => welcome_v2.id, "variant_overrides" => {} },
        { "key" => "opt_to_req", "template_key" => "opt_to_req", "template_version_id" => opt_to_req_v2.id, "variant_overrides" => {} }
      ]
    ))

    past_cutoff = (START + 10.days).in_time_zone(fixture.school.time_zone).change(hour: 12)
    travel_to(past_cutoff) do
      remap(fixture, fixture.backup)
      approve(fixture)
    end

    deciding_rev = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort)
    # Occurrence snapshot untouched by reapproval; already-attempted copy kept frozen category (and alerted uncertain on signer loss).
    assert_equal snapshot_before_reapprove, req_occ.reload.message_snapshot
    assert_equal true, req_attempted.reload.attempt_required_logistics
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: req_attempted.id, reason_code: "required_mail_uncertain")

    assert_equal deciding_rev.id, req_unattempted.reload.dispatch_timing["signer_cutoff_revision_id"]
    assert_equal deciding_rev.id, req_opt_out.reload.dispatch_timing["signer_cutoff_revision_id"]
    assert_equal deciding_rev.id, opt_becomes_req_elig.reload.dispatch_timing["signer_cutoff_revision_id"]
    assert_nil req_unattempted.dispatch_timing["signer_cutoff_required"]

    CohortEmails::MaintenancePass.new(clock: -> { past_cutoff }, live_clock: -> { past_cutoff }).call(school_id: fixture.school.id)

    # Old required -> new optional: unattempted eligible expires WITHOUT required_mail_at_cutoff;
    # opted-out student skips privately under the new optional category; paused skips privately.
    assert_equal [ "expired", "cutoff_expired" ], req_unattempted.reload.values_at(:state, :reason_code)
    assert_nil req_unattempted.dispatch_timing["signer_cutoff_revision_id"]
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: req_unattempted.id)
    assert_equal [ "skipped", "not_eligible_for_email" ], req_opt_out.reload.values_at(:state, :reason_code)
    assert_nil req_opt_out.dispatch_timing["signer_cutoff_revision_id"]
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: req_opt_out.id)
    assert_equal [ "skipped", "not_eligible_for_email" ], req_paused.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: req_paused.id)

    # Old optional -> new required: eligible learner (even optional-opted-out!) gets required_mail_at_cutoff; paused skips privately.
    assert_equal [ "expired", "cutoff_expired" ], opt_becomes_req_elig.reload.values_at(:state, :reason_code)
    assert_nil opt_becomes_req_elig.dispatch_timing["signer_cutoff_revision_id"]
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: opt_becomes_req_elig.id, reason_code: "required_mail_at_cutoff")
    assert_equal [ "skipped", "not_eligible_for_email" ], opt_becomes_req_paused.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: opt_becomes_req_paused.id)
  end

  test "occurrence-level resolved_separately closes hidden sibling alerts with non-admin no_longer_applicable under ascending L12 order" do
    fixture = school("HiddenSiblingResolve")
    approve(fixture)
    occ = occurrence(fixture)

    visible_u = learner(fixture, "hsr-visible")
    excluded_u = learner(fixture, "hsr-excluded")
    hidden_signer_u = learner(fixture, "hsr-hidden-signer")
    DataDeletionRequest.create!(user: excluded_u, status: :pending)

    visible_del = delivery(occ, visible_u, state: "review_required", reason_code: "reapproval_required")
    excluded_del = delivery(occ, excluded_u, state: "review_required", reason_code: "reapproval_required")
    hidden_signer_del = delivery(occ, hidden_signer_u, state: "review_required", reason_code: "signer_needs_reassignment",
      dispatch_timing: TIMING.merge("signer_invalidated" => true, "signer_review_ineligible" => true))

    excluded_alert = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "reapproval_required:delivery:#{excluded_del.id}", reason_code: "reapproval_required",
      schedule_revision_id: occ.schedule_revision_id, occurrence_id: occ.id, recipient_delivery_id: excluded_del.id)
    hidden_signer_alert = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "signer_needs_reassignment:delivery:#{hidden_signer_del.id}", reason_code: "signer_needs_reassignment",
      schedule_revision_id: occ.schedule_revision_id, occurrence_id: occ.id, recipient_delivery_id: hidden_signer_del.id)
    occ_alert = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "reapproval_required:occurrence:#{occ.id}", reason_code: "reapproval_required",
      schedule_revision_id: occ.schedule_revision_id, occurrence_id: occ.id)
    visible_alert = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "reapproval_required:delivery:#{visible_del.id}", reason_code: "reapproval_required",
      schedule_revision_id: occ.schedule_revision_id, occurrence_id: occ.id, recipient_delivery_id: visible_del.id)

    l12_locks = capture_attention_locks do
      as(fixture.admin, fixture) do |headers|
        post "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items/#{occ_alert.id}/resolve", headers:, as: :json,
          params: { resolution_code: "resolved_separately" }
      end
    end
    assert_response :ok
    assert_equal 1, l12_locks.size
    assert_match(/ORDER BY "cohort_email_attention_items"\."id" ASC FOR NO KEY UPDATE/i, l12_locks.sole)

    assert_equal [ fixture.admin.id, "resolved_separately" ], occ_alert.reload.values_at(:resolved_by_id, :resolution_code)
    assert_equal [ fixture.admin.id, "resolved_separately" ], visible_alert.reload.values_at(:resolved_by_id, :resolution_code)
    assert_equal [ nil, "no_longer_applicable" ], excluded_alert.reload.values_at(:resolved_by_id, :resolution_code)
    assert_equal [ nil, "no_longer_applicable" ], hidden_signer_alert.reload.values_at(:resolved_by_id, :resolution_code)
    assert_not_nil excluded_alert.resolved_at
    assert_not_nil hidden_signer_alert.resolved_at
  end

  test "ad-hoc exclusion bounds L12 summary lock wait under contention without crashing dispatcher and retries cleanly" do
    fixture = school("SummaryContention")
    approve(fixture)
    setting = SchoolSetting.find_by!(school_id: fixture.school.id)

    paused_u = learner(fixture, "cont-paused")
    Enrollment.find_by!(cohort: fixture.cohort, user: paused_u).update!(status: :paused)

    ad_hoc_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, created_by: fixture.admin,
      template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, occurrence_key: "one_off:contention-test",
      source_kind: "manual", source_key: "one_off:contention-test",
      activation_version: setting.cohort_email_activation_version, state: "active", anchor_date: START,
      scheduled_at: NOW.change(min: 0), expires_at: NOW + 2.days,
      message_snapshot: ad_hoc_snapshot(fixture, category: "required_logistics"))
    contended_row = delivery(ad_hoc_occ, paused_u, state: "planned", next_eligible_at: NOW, resolved_cutoff_at: NOW + 2.days)
    summary = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "signer_needs_reassignment:occurrence:#{ad_hoc_occ.id}", reason_code: "signer_needs_reassignment",
      occurrence_id: ad_hoc_occ.id, recipient_delivery_id: nil)
    delivery_alert = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "signer_needs_reassignment:delivery:#{contended_row.id}", reason_code: "signer_needs_reassignment",
      occurrence_id: ad_hoc_occ.id, recipient_delivery_id: contended_row.id)

    locked = Queue.new
    release = Queue.new
    holder = in_thread do
      CohortEmailAttentionItem.transaction do
        CohortEmailAttentionItem.lock("FOR NO KEY UPDATE").find(summary.id)
        locked << true
        release.pop
      end
    end

    Timeout.timeout(5) { locked.pop }
    begin
      refusing_transport = Object.new
      refusing_transport.define_singleton_method(:post!) { |*| raise "must not send" }
      stats = {}
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      receipts = CohortEmails::Dispatcher.new(transport: refusing_transport, clock: -> { NOW }, live_clock: -> { NOW },
        sleeper: ->(*) { }).call(school_id: fixture.school.id, remaining: -> { 2.0 }, run_maintenance: false, stats:)
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

      assert_empty receipts
      assert_operator elapsed, :<, 1.5, "Contended L12 summary lock must bound wait well below pass deadline"
      # Transaction rolled back cleanly: row stays planned, lease released for natural retry, no partial alert closure.
      assert_equal "planned", contended_row.reload.state
      assert_nil contended_row.queue_lease_token
      assert_nil summary.reload.resolved_at
      assert_nil delivery_alert.reload.resolved_at
    ensure
      release << true
      Timeout.timeout(5) { holder.value }
    end

    # Once the summary lock releases, the next dispatcher pass retries naturally and closes both alerts cleanly.
    refusing_transport = Object.new
    refusing_transport.define_singleton_method(:post!) { |*| raise "must not send" }
    receipts = CohortEmails::Dispatcher.new(transport: refusing_transport, clock: -> { NOW }, live_clock: -> { NOW },
      sleeper: ->(*) { }).call(school_id: fixture.school.id, run_maintenance: false)
    assert_empty receipts
    assert_equal [ "skipped", "not_eligible_for_email" ], contended_row.reload.values_at(:state, :reason_code)
    assert_equal "no_longer_applicable", delivery_alert.reload.resolution_code
    assert_equal "no_longer_applicable", summary.reload.resolution_code
  end

  test "hide-only late 2xx receipts recheck current eligibility to unhide resumed recipients while keeping paused hidden and ordinary fast path untouched" do
    fixture = school("HideOnlyReceipt")
    approve(fixture)
    occ = occurrence(fixture)

    resumed_u = learner(fixture, "hideonly-resumed")
    still_paused_u = learner(fixture, "hideonly-paused")
    ordinary_u = learner(fixture, "hideonly-ordinary")

    Enrollment.find_by!(cohort: fixture.cohort, user: resumed_u).update!(status: :paused)
    Enrollment.find_by!(cohort: fixture.cohort, user: still_paused_u).update!(status: :paused)

    auth_attrs = ->(email, token) {
      {
        state: "authorized", reason_code: "school_disabled",
        first_attempted_at: NOW - 1.minute, attempt_number: 1, attempt_token: token,
        attempt_lease_expires_at: NOW + 2.minutes, replay_deadline_at: NOW + 20.hours,
        replay_body: JSON.generate(to: email, subject: "Welcome"), attempt_required_logistics: true
      }
    }
    resumed_row = delivery(occ, resumed_u, **auth_attrs.call(resumed_u.email, SecureRandom.uuid))
    paused_row = delivery(occ, still_paused_u, **auth_attrs.call(still_paused_u.email, SecureRandom.uuid))

    resumed_alert = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "required_mail_held:delivery:#{resumed_row.id}", reason_code: "required_mail_held",
      schedule_revision_id: occ.schedule_revision_id, occurrence_id: occ.id, recipient_delivery_id: resumed_row.id)
    paused_alert = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "required_mail_held:delivery:#{paused_row.id}", reason_code: "required_mail_held",
      schedule_revision_id: occ.schedule_revision_id, occurrence_id: occ.id, recipient_delivery_id: paused_row.id)
    CohortEmails::AttentionManager.new(fixture.school, clock: -> { NOW }).call

    # Signer loss on already school_disabled authorized rows records signer_invalidated
    # (preserving school_disabled) and sets signer_review_ineligible for paused learners.
    travel_to(NOW) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end

    # Also cover a pure hide-only row (signer_review_ineligible without signer_invalidated)
    # and an ordinary authorized control created outside signer loss (neither marker).
    hide_only_u = learner(fixture, "hideonly-pure")
    Enrollment.find_by!(cohort: fixture.cohort, user: hide_only_u).update!(status: :paused)
    hide_only_row = delivery(occ, hide_only_u, **auth_attrs.call(hide_only_u.email, SecureRandom.uuid).merge(
      dispatch_timing: TIMING.merge("signer_review_ineligible" => true)
    ))
    hide_only_alert = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "required_mail_held:delivery:#{hide_only_row.id}", reason_code: "required_mail_held",
      schedule_revision_id: occ.schedule_revision_id, occurrence_id: occ.id, recipient_delivery_id: hide_only_row.id)
    ordinary_row = delivery(occ, ordinary_u, **auth_attrs.call(ordinary_u.email, SecureRandom.uuid).merge(reason_code: nil))

    [ resumed_row, paused_row ].each do |row|
      assert_equal "school_disabled", row.reload.reason_code
      assert_equal true, row.dispatch_timing["signer_invalidated"]
      assert_equal true, row.dispatch_timing["signer_review_ineligible"]
    end
    assert_nil hide_only_row.reload.dispatch_timing["signer_invalidated"]
    assert_equal true, hide_only_row.dispatch_timing["signer_review_ineligible"]

    # Resume first learner and pure hide-only learner before 2xx receipt arrives; second learner stays paused.
    Enrollment.find_by!(cohort: fixture.cohort, user: resumed_u).update!(status: :active)
    Enrollment.find_by!(cohort: fixture.cohort, user: hide_only_u).update!(status: :active)

    settlement = CohortEmails::Settlement.new(clock: -> { NOW + 1.minute }, live_clock: -> { NOW + 1.minute })
    ok = ->(id) { CohortEmails::Transport::Response.new(status: 200, body: JSON.generate(id:), headers: "") }

    assert_equal "re_hideonly_resumed", settlement.call(resumed_row.dup.tap { |a| a.id = resumed_row.id }, ok.call("re_hideonly_resumed"))
    assert_equal "re_hideonly_paused", settlement.call(paused_row.dup.tap { |a| a.id = paused_row.id }, ok.call("re_hideonly_paused"))
    assert_equal "re_hideonly_pure", settlement.call(hide_only_row.dup.tap { |a| a.id = hide_only_row.id }, ok.call("re_hideonly_pure"))

    # Resumed learner's hide marker cleared -> history & notifications visible again!
    assert_equal [ "accepted", nil ], resumed_row.reload.values_at(:state, :reason_code)
    assert_nil resumed_row.dispatch_timing["signer_invalidated"]
    assert_nil resumed_row.dispatch_timing["signer_review_ineligible"]
    assert_equal [ "accepted", nil ], hide_only_row.reload.values_at(:state, :reason_code)
    assert_nil hide_only_row.dispatch_timing["signer_review_ineligible"]
    assert_equal "cleared_automatically", hide_only_alert.reload.resolution_code

    # Still-paused learner stays hidden!
    assert_equal [ "accepted", nil ], paused_row.reload.values_at(:state, :reason_code)
    assert_equal true, paused_row.dispatch_timing["signer_review_ineligible"]

    ctx = SchoolContext.from_membership(SchoolMembership.find_by!(school: fixture.school, user: fixture.admin))
    assert Notification.visible_to(fixture.admin, context: ctx)
      .exists?(notifiable_type: "CohortEmailAttentionItem", notifiable_id: resumed_alert.id)
    refute Notification.visible_to(fixture.admin, context: ctx)
      .exists?(notifiable_type: "CohortEmailAttentionItem", notifiable_id: paused_alert.id)
    as(fixture.admin, fixture) { |headers| get "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items", headers: }
    assert_response :ok
    ids = response.parsed_body.fetch("items").map { |item| item.fetch("id") }
    assert_includes ids, resumed_alert.id
    assert_not_includes ids, paused_alert.id

    # Ordinary fast receipt (neither flag) takes the single-statement fast path without locking school_memberships.
    ordinary_sqls = capture_sql do
      assert_equal "re_hideonly_fast", settlement.call(ordinary_row.dup.tap { |a| a.id = ordinary_row.id }, ok.call("re_hideonly_fast"))
    end
    assert_equal "accepted", ordinary_row.reload.state
    assert_empty ordinary_sqls.grep(/FROM "school_memberships".*FOR /i), "Ordinary fast path must not lock school_memberships"
  end

  test "twice-lost signer recovery restores review attention via fenced MaintenancePass recheck after recipient resumes while keeping still-paused hidden" do
    fixture = school("TwiceLost")
    approve(fixture)
    setting = SchoolSetting.find_by!(school_id: fixture.school.id)
    admin_b = person("TwiceLost-admin-b", fixture.school, :admin)

    resumed_u = learner(fixture, "twice-resumed")
    still_paused_u = learner(fixture, "twice-paused")
    Enrollment.find_by!(cohort: fixture.cohort, user: resumed_u).update!(status: :paused)
    Enrollment.find_by!(cohort: fixture.cohort, user: still_paused_u).update!(status: :paused)

    req_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, created_by: fixture.signer,
      template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, occurrence_key: "one_off:twice-req",
      source_kind: "manual", source_key: "one_off:twice-req",
      activation_version: setting.cohort_email_activation_version, state: "active", anchor_date: START,
      scheduled_at: NOW.change(min: 0), expires_at: NOW + 7.days,
      message_snapshot: ad_hoc_snapshot(fixture, category: "required_logistics"))
    opt_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, created_by: fixture.signer,
      template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, occurrence_key: "one_off:twice-opt",
      source_kind: "manual", source_key: "one_off:twice-opt",
      activation_version: setting.cohort_email_activation_version, state: "active", anchor_date: START,
      scheduled_at: NOW.change(min: 0), expires_at: NOW + 7.days,
      message_snapshot: ad_hoc_snapshot(fixture, category: "optional"))

    req_resumed = delivery(req_occ, resumed_u, resolved_cutoff_at: NOW + 7.days)
    req_paused = delivery(req_occ, still_paused_u, resolved_cutoff_at: NOW + 7.days)
    opt_resumed = delivery(opt_occ, resumed_u, resolved_cutoff_at: NOW + 7.days)

    # 1. First confirmer loses authority while both learners are paused -> both hidden.
    travel_to(NOW) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end
    [ req_resumed, req_paused, opt_resumed ].each do |row|
      assert_equal true, row.reload.dispatch_timing["signer_review_ineligible"]
      assert_nil row.dispatch_timing["signer_review_recheck"]
    end

    # 2. Second admin reconfirms both one-offs (preserves signer_review_ineligible).
    travel_to(NOW + 1.minute) do
      [ req_occ, opt_occ ].each do |occ|
        as(admin_b, fixture) do |headers|
          post "/api/v1/cohorts/#{fixture.cohort.id}/email_one_offs/#{occ.id}/confirm", headers:, as: :json,
            params: {
              signer_role_key: "school",
              activation_version: setting.cohort_email_activation_version,
              message_digest: occ.reload.message_snapshot.fetch("message_digest")
            }
          assert_response :ok, response.body
        end
      end
    end
    [ req_resumed, req_paused, opt_resumed ].each do |row|
      assert_equal "planned", row.reload.state
      assert_equal true, row.dispatch_timing["signer_review_ineligible"]
    end

    # 3. Set the reconfirmed required parent completed before loss #2 (supported completed parent with
    # pending still-precutoff unattempted children), resume first learner, keep second paused, then lose admin_b.
    req_occ.update!(state: "completed")
    Enrollment.find_by!(cohort: fixture.cohort, user: resumed_u).update!(status: :active)
    travel_to(NOW + 2.minutes) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{admin_b.id}", headers: }
      assert_response :ok
    end

    # Under L11 alone, completed parent stays completed while DeletionHandler keeps signer_review_ineligible,
    # opens no named alert, and flags only the resumed copies for one fenced recheck before cutoff.
    assert_equal "completed", req_occ.reload.state
    assert_equal "review_required", opt_occ.reload.state
    assert_equal [ true, true ], req_resumed.reload.dispatch_timing.values_at("signer_review_ineligible", "signer_review_recheck")
    assert_equal [ true, true ], opt_resumed.reload.dispatch_timing.values_at("signer_review_ineligible", "signer_review_recheck")
    assert_equal [ true, nil ], req_paused.reload.dispatch_timing.values_at("signer_review_ineligible", "signer_review_recheck")
    assert_empty CohortEmailAttentionItem.open.where(occurrence_id: [ req_occ.id, opt_occ.id ])

    # 4. Bounded MaintenancePass recheck under L4->L5->L6->L11->L12 restores required named alert (under
    # completed parent) and optional summary before cutoff without reopening or sending the child.
    CohortEmails::MaintenancePass.new(clock: -> { NOW + 3.minutes }, live_clock: -> { NOW + 3.minutes }).call(school_id: fixture.school.id)

    assert_equal "completed", req_occ.reload.state, "Completed parent must remain completed after maintenance recheck"
    assert_equal [ "review_required", "signer_needs_reassignment" ], req_resumed.reload.values_at(:state, :reason_code)
    assert_nil req_resumed.dispatch_timing["signer_review_ineligible"]
    assert_nil req_resumed.dispatch_timing["signer_review_recheck"]
    assert_equal true, req_resumed.dispatch_timing["signer_invalidated"]
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: req_resumed.id, reason_code: "signer_needs_reassignment")
    selector = CohortEmails::DueWorkSelector.new(school_id: fixture.school.id, clock: -> { NOW + 3.minutes }, live_clock: -> { NOW + 3.minutes })
    planned = delivery(req_occ, learner(fixture, "twice-due-control"), resolved_cutoff_at: NOW + 7.days)
    token = SecureRandom.uuid
    begin
      assert_empty selector.claim(token:, handled_ids: Set.new), "Even a due planned copy must stay unclaimable under a completed occurrence"
      req_occ.update!(state: "active")
      assert_equal [ planned.id ], selector.claim(token:, handled_ids: Set.new).map(&:id)
    ensure
      selector.release(token:)
      req_occ.update!(state: "completed")
    end

    assert_nil opt_resumed.reload.dispatch_timing["signer_review_ineligible"]
    assert_nil opt_resumed.dispatch_timing["signer_review_recheck"]
    assert CohortEmailAttentionItem.open.exists?(occurrence_id: opt_occ.id, recipient_delivery_id: nil, reason_code: "signer_needs_reassignment")

    # Still-paused control stays hidden with no alert.
    assert_equal true, req_paused.reload.dispatch_timing["signer_review_ineligible"]
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: req_paused.id)
  end

  test "deferred unattempted signer cutoff binds full audience eligibility to deciding approval for required students to required staff flip" do
    fixture = school("AudienceFlipCutoff")
    approve(fixture)
    occ = occurrence(fixture)

    # All recipients were originally students when the delivery was planned under required students.
    promoted_inst = learner(fixture, "flip-inst")
    promoted_admin = learner(fixture, "flip-admin")
    unassigned_inst = learner(fixture, "flip-unassigned")
    still_student = learner(fixture, "flip-student")
    attempted_student = learner(fixture, "flip-attempted")

    promoted_inst_row = delivery(occ, promoted_inst, resolved_cutoff_at: NOW + 2.hours)
    promoted_admin_row = delivery(occ, promoted_admin, resolved_cutoff_at: NOW + 2.hours)
    unassigned_inst_row = delivery(occ, unassigned_inst, resolved_cutoff_at: NOW + 2.hours)
    still_student_row = delivery(occ, still_student, resolved_cutoff_at: NOW + 2.hours)
    frozen_body = JSON.generate(to: attempted_student.email, subject: "Frozen student copy")
    attempted_row = delivery(occ, attempted_student, state: "retryable_uncertain", ever_ambiguous: true,
      first_attempted_at: NOW - 10.minutes, attempt_number: 1, replay_deadline_at: NOW + 20.hours,
      replay_body: frozen_body, attempt_required_logistics: true, resolved_cutoff_at: NOW + 2.hours)

    # Three former students become staff (assigned instructor, admin, unassigned instructor) before signer loss.
    SchoolMembership.find_by!(school: fixture.school, user: promoted_inst).update!(role: :instructor)
    CohortInstructorAssignment.create!(school_id: fixture.school.id, cohort: fixture.cohort, user: promoted_inst)
    SchoolMembership.find_by!(school: fixture.school, user: promoted_admin).update!(role: :admin)
    SchoolMembership.find_by!(school: fixture.school, user: unassigned_inst).update!(role: :instructor)

    travel_to(NOW) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end

    # Under old required-students occurrence, former students were ineligible/hidden; active student was eligible/alerted.
    [ promoted_inst_row, promoted_admin_row, unassigned_inst_row ].each do |row|
      assert_equal true, row.reload.dispatch_timing["signer_review_ineligible"]
      assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: row.id)
    end
    assert_nil still_student_row.reload.dispatch_timing["signer_review_ineligible"]
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: still_student_row.id, reason_code: "signer_needs_reassignment")

    snapshot_before_reapprove = occ.reload.message_snapshot.deep_dup

    # Change template to required staff (students: false, staff: true) and reapprove past cutoff.
    staff_v2 = CohortEmailTemplateVersion.create!(school: fixture.school, template_key: "welcome", version: 2,
      name: "Staff welcome", subject: "Staff brief for {first_name}", body: "Hello {first_name} from {sender_name}.",
      rules: CohortEmails::TemplateRules.normalize(RULES.merge("audience" => { "students" => false, "staff" => true, "include_pending_students" => false })))
    cfg = CohortEmailConfiguration.find_by!(cohort: fixture.cohort)
    cfg.update!(sequence_overrides: cfg.sequence_overrides.merge(
      "entries" => [ { "key" => "welcome", "template_key" => "welcome", "template_version_id" => staff_v2.id, "variant_overrides" => {} } ]
    ))

    past_cutoff = (START + 10.days).in_time_zone(fixture.school.time_zone).change(hour: 12)
    travel_to(past_cutoff) do
      remap(fixture, fixture.backup)
      approve(fixture)
    end

    deciding_rev = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort)
    assert_equal snapshot_before_reapprove, occ.reload.message_snapshot
    assert_equal true, attempted_row.reload.attempt_required_logistics
    assert_equal deciding_rev.id, promoted_inst_row.reload.dispatch_timing["signer_cutoff_revision_id"]
    assert_equal deciding_rev.id, still_student_row.reload.dispatch_timing["signer_cutoff_revision_id"]

    # Cross-school/cross-cohort safeguard: a foreign revision id is ignored by deciding_approval.
    foreign = school("ForeignRevGuard")
    approve(foreign)
    foreign_rev = CohortEmailScheduleRevision.active.find_by!(cohort: foreign.cohort)
    tampered = promoted_inst_row.dup.tap do |row|
      row.id = promoted_inst_row.id
      row.dispatch_timing = promoted_inst_row.dispatch_timing.merge("signer_cutoff_revision_id" => foreign_rev.id)
    end
    guarded = CohortEmails::DeletionHandler.deciding_approval(tampered, occ)
    assert_equal false, guarded[:from_deciding_revision]
    assert_equal occ.message_snapshot, guarded[:snapshot]

    # A course-delivery change before maintenance reviews the cohort under
    # L4/L5 -> L6: it decides past-cutoff rows by the deciding approval
    # (required staff), keeps its marker for expiry, and only the truly
    # private student closes its named review privately.
    travel_to(past_cutoff + 1.minute) do
      as(fixture.admin, fixture) do |headers|
        patch "/api/v1/cohorts/#{fixture.cohort.id}", headers:, as: :json, params: { course_delivery: "self_paced" }
        assert_response :ok, response.body
      end
    end
    [ promoted_inst_row, promoted_admin_row, unassigned_inst_row, still_student_row ].each do |row|
      assert_equal "review_required", row.reload.state
      assert_equal deciding_rev.id, row.dispatch_timing["signer_cutoff_revision_id"]
    end
    assert_equal true, still_student_row.dispatch_timing["signer_review_ineligible"]
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: still_student_row.id)
    assert_equal snapshot_before_reapprove, occ.reload.message_snapshot

    # MaintenancePass adjudicates cutoff using deciding approval (required staff):
    # - assigned instructor & admin restore legitimate named cutoff alerts and clear stale hide flags;
    # - active student (inverse stale audience) and unassigned instructor skip privately with no cutoff alerts.
    CohortEmails::MaintenancePass.new(clock: -> { past_cutoff }, live_clock: -> { past_cutoff }).call(school_id: fixture.school.id)

    [ promoted_inst_row, promoted_admin_row ].each do |row|
      assert_equal [ "expired", "cutoff_expired" ], row.reload.values_at(:state, :reason_code)
      assert_nil row.dispatch_timing["signer_review_ineligible"]
      assert_nil row.dispatch_timing["signer_cutoff_revision_id"]
      assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: row.id, reason_code: "required_mail_at_cutoff")
    end

    [ still_student_row, unassigned_inst_row ].each do |row|
      assert_equal [ "skipped", "not_eligible_for_email" ], row.reload.values_at(:state, :reason_code)
      assert_equal true, row.dispatch_timing["signer_review_ineligible"]
      assert_nil row.dispatch_timing["signer_cutoff_revision_id"]
      assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: row.id)
    end

    as(fixture.admin, fixture) { |headers| get "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items", headers: }
    assert_response :ok
    visible_delivery_ids = response.parsed_body.fetch("items").filter_map { |item| item["delivery_id"] }
    assert_includes visible_delivery_ids, promoted_inst_row.id
    assert_includes visible_delivery_ids, promoted_admin_row.id
    assert_not_includes visible_delivery_ids, still_student_row.id
    assert_not_includes visible_delivery_ids, unassigned_inst_row.id
  end

  test "deferred unattempted signer cutoff binds pending invite rules to deciding approval in both directions" do
    pre_start_rules = CohortEmails::TemplateRules.normalize(RULES.merge(
      "trigger" => { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => -5 },
      "validity" => { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => -2 },
      "audience" => { "students" => true, "staff" => false, "include_pending_students" => true }
    ))
    disallow_pending_rules = CohortEmails::TemplateRules.normalize(pre_start_rules.merge(
      "audience" => { "students" => true, "staff" => false, "include_pending_students" => false }
    ))
    fixture = school("PendingFlipCutoff", rules: pre_start_rules)
    # Add second template starting with pending disallowed -> later flipped to pending allowed.
    disallow_tmpl = CohortEmailTemplateVersion.create!(school: fixture.school, template_key: "pre_b", version: 1,
      name: "Pre B", subject: "Pre B {first_name}", body: "Hello {first_name} from {sender_name}.",
      rules: disallow_pending_rules)
    cfg = CohortEmailConfiguration.find_by!(cohort: fixture.cohort)
    cfg.update!(sequence_overrides: cfg.sequence_overrides.merge(
      "entries" => cfg.sequence_overrides.fetch("entries") + [
        { "key" => "pre_b", "template_key" => "pre_b", "template_version_id" => disallow_tmpl.id, "variant_overrides" => {} }
      ]
    ))
    approve(fixture)
    rev = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort)
    entries = rev.schedule_snapshot.fetch("entries").index_by { |e| e["sequence_entry_key"] }

    occ_true_to_false = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort,
      schedule_revision: rev, template_version_id: entries.fetch("welcome").fetch("template_version_id"),
      template_key: "welcome", sequence_entry_key: "welcome", occurrence_key: "entry:welcome",
      source_kind: "fixed_schedule", source_key: "welcome", activation_version: rev.activation_version,
      state: "active", anchor_date: START - 5.days, message_snapshot: entries.fetch("welcome"),
      scheduled_at: NOW.change(min: 0), expires_at: (START - 1.day).in_time_zone("UTC"),
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)
    occ_false_to_true = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort,
      schedule_revision: rev, template_version_id: disallow_tmpl.id,
      template_key: "pre_b", sequence_entry_key: "pre_b", occurrence_key: "entry:pre_b",
      source_kind: "fixed_schedule", source_key: "pre_b", activation_version: rev.activation_version,
      state: "active", anchor_date: START - 5.days, message_snapshot: entries.fetch("pre_b"),
      scheduled_at: NOW.change(min: 0), expires_at: (START - 1.day).in_time_zone("UTC"),
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)

    pre_cutoff = (START - 4.days).in_time_zone("UTC").change(hour: 10)
    past_cutoff_pre_start = (START - 1.day).in_time_zone("UTC").change(hour: 10)

    pending_u = learner(fixture, "pending-flip")
    SchoolMembership.find_by!(school: fixture.school, user: pending_u).update_columns(
      state: "pending", invitation_sent_at: past_cutoff_pre_start, updated_at: past_cutoff_pre_start - 1.minute
    )

    row_true_to_false = delivery(occ_true_to_false, pending_u, resolved_cutoff_at: (START - 1.day).in_time_zone("UTC"))
    row_false_to_true = delivery(occ_false_to_true, pending_u, resolved_cutoff_at: (START - 1.day).in_time_zone("UTC"))

    travel_to(pre_cutoff) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end
    assert_nil row_true_to_false.reload.dispatch_timing["signer_review_ineligible"]
    assert_equal true, row_false_to_true.reload.dispatch_timing["signer_review_ineligible"]

    # Flip welcome -> disallow pending, and pre_b -> allow pending, then reapprove after entry cutoff (still before START!).
    welcome_v2 = CohortEmailTemplateVersion.create!(school: fixture.school, template_key: "welcome", version: 2,
      name: "Welcome no pending", subject: "Welcome {first_name}", body: "Hello {first_name} from {sender_name}.",
      rules: disallow_pending_rules)
    pre_b_v2 = CohortEmailTemplateVersion.create!(school: fixture.school, template_key: "pre_b", version: 2,
      name: "Pre B allow pending", subject: "Pre B {first_name}", body: "Hello {first_name} from {sender_name}.",
      rules: pre_start_rules)
    cfg.update!(sequence_overrides: cfg.sequence_overrides.merge(
      "entries" => [
        { "key" => "welcome", "template_key" => "welcome", "template_version_id" => welcome_v2.id, "variant_overrides" => {} },
        { "key" => "pre_b", "template_key" => "pre_b", "template_version_id" => pre_b_v2.id, "variant_overrides" => {} }
      ]
    ))

    travel_to(past_cutoff_pre_start) do
      remap(fixture, fixture.backup)
      approve(fixture)
    end

    CohortEmails::MaintenancePass.new(clock: -> { past_cutoff_pre_start }, live_clock: -> { past_cutoff_pre_start })
      .call(school_id: fixture.school.id)

    # True -> false: pending student skips privately without bogus cutoff alert.
    assert_equal [ "skipped", "not_eligible_for_email" ], row_true_to_false.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: row_true_to_false.id)

    # False -> true: pending student restores legitimate named cutoff alert and clears stale hide flag.
    assert_equal [ "expired", "cutoff_expired" ], row_false_to_true.reload.values_at(:state, :reason_code)
    assert_nil row_false_to_true.dispatch_timing["signer_review_ineligible"]
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: row_false_to_true.id, reason_code: "required_mail_at_cutoff")
  end

  test "mid-hour no-eligible-tick deferral keeps actionable pre-cutoff review for eligible required copies, hides private/paused/unknown-category, recovers on wider window, and cancels on school disable" do
    same_day_rules = CohortEmails::TemplateRules.normalize(RULES.merge(
      "validity" => { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 0 }
    ))
    optional_same_day_rules = CohortEmails::TemplateRules.normalize(same_day_rules.merge("category" => "optional"))
    progress_same_day_rules = CohortEmails::TemplateRules.normalize(same_day_rules.merge(
      "category" => "required_logistics",
      "variants" => [
        { "key" => "started", "progress_filter" => "started", "enabled" => true, "category" => "optional",
          "subject" => "Keep going {first_name}", "body" => "Hello {first_name} from {sender_name}." },
        { "key" => "not_started", "progress_filter" => "not_started", "enabled" => true, "category" => "required_logistics",
          "subject" => "Start soon {first_name}", "body" => "Hello {first_name} from {sender_name}." }
      ]
    ))

    fixture = school("MidHourReview", rules: same_day_rules)
    opt_tmpl = CohortEmailTemplateVersion.create!(school: fixture.school, template_key: "opt_same_day", version: 1,
      name: "Optional same day", subject: "Optional {first_name}", body: "Hello {first_name} from {sender_name}.",
      rules: optional_same_day_rules)
    prog_tmpl = CohortEmailTemplateVersion.create!(school: fixture.school, template_key: "prog_same_day", version: 1,
      name: "Progress same day", subject: "Progress {first_name}", body: "Hello {first_name} from {sender_name}.",
      rules: progress_same_day_rules)
    cfg = CohortEmailConfiguration.find_by!(cohort: fixture.cohort)
    cfg.update!(sequence_overrides: cfg.sequence_overrides.merge(
      "entries" => cfg.sequence_overrides.fetch("entries") + [
        { "key" => "opt_same_day", "template_key" => "opt_same_day", "template_version_id" => opt_tmpl.id, "variant_overrides" => {} },
        { "key" => "prog_same_day", "template_key" => "prog_same_day", "template_version_id" => prog_tmpl.id, "variant_overrides" => {} }
      ]
    ))
    approve(fixture)
    rev = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort)
    entries = rev.schedule_snapshot.fetch("entries").index_by { |e| e["sequence_entry_key"] }

    cutoff_midnight = (START + 1).in_time_zone("UTC")
    req_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort,
      schedule_revision: rev, template_version_id: entries.fetch("welcome").fetch("template_version_id"),
      template_key: "welcome", sequence_entry_key: "welcome", occurrence_key: "entry:welcome",
      source_kind: "fixed_schedule", source_key: "welcome", activation_version: rev.activation_version,
      state: "active", anchor_date: START, message_snapshot: entries.fetch("welcome"),
      scheduled_at: NOW.change(min: 0), expires_at: cutoff_midnight,
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)
    opt_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort,
      schedule_revision: rev, template_version_id: opt_tmpl.id,
      template_key: "opt_same_day", sequence_entry_key: "opt_same_day", occurrence_key: "entry:opt_same_day",
      source_kind: "fixed_schedule", source_key: "opt_same_day", activation_version: rev.activation_version,
      state: "active", anchor_date: START, message_snapshot: entries.fetch("opt_same_day"),
      scheduled_at: NOW.change(min: 0), expires_at: cutoff_midnight,
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)
    prog_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort,
      schedule_revision: rev, template_version_id: prog_tmpl.id,
      template_key: "prog_same_day", sequence_entry_key: "prog_same_day", occurrence_key: "entry:prog_same_day",
      source_kind: "fixed_schedule", source_key: "prog_same_day", activation_version: rev.activation_version,
      state: "active", anchor_date: START, message_snapshot: entries.fetch("prog_same_day"),
      scheduled_at: NOW.change(min: 0), expires_at: cutoff_midnight,
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)

    elig_u = learner(fixture, "mh-elig")
    resumed_u = learner(fixture, "mh-resumed")
    paused_u = learner(fixture, "mh-paused")
    newly_paused_u = learner(fixture, "mh-newly-paused")
    Enrollment.find_by!(cohort: fixture.cohort, user: resumed_u).update!(status: :paused)
    Enrollment.find_by!(cohort: fixture.cohort, user: paused_u).update!(status: :paused)

    elig_row = delivery(req_occ, elig_u, resolved_cutoff_at: cutoff_midnight)
    resumed_row = delivery(req_occ, resumed_u, resolved_cutoff_at: cutoff_midnight)
    paused_row = delivery(req_occ, paused_u, resolved_cutoff_at: cutoff_midnight)
    newly_paused_row = delivery(req_occ, newly_paused_u, resolved_cutoff_at: cutoff_midnight)
    opt_row = delivery(opt_occ, elig_u, resolved_cutoff_at: cutoff_midnight)
    prog_row = delivery(prog_occ, elig_u, resolved_cutoff_at: cutoff_midnight)

    travel_to(NOW) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end

    # Flip eligibility before mid-hour reapproval to prove fenced L4->L5->L6->L11 check during ScheduleApprover:
    # resumed_u becomes active; newly_paused_u becomes paused.
    Enrollment.find_by!(cohort: fixture.cohort, user: resumed_u).update!(status: :active)
    Enrollment.find_by!(cohort: fixture.cohort, user: newly_paused_u).update!(status: :paused)

    in_window_mid_hour = START.in_time_zone("UTC").change(hour: 11, min: 15)
    travel_to(in_window_mid_hour) do
      remap(fixture, fixture.backup)
      approve(fixture)
    end

    # All 6 stay cutoff-only review_required/no_eligible_tick with next_eligible_at=nil (never sendable).
    [ elig_row, resumed_row, paused_row, newly_paused_row, opt_row, prog_row ].each do |row|
      assert_equal [ "review_required", "no_eligible_tick", nil ], row.reload.values_at(:state, :reason_code, :next_eligible_at)
    end

    # Actionable pre-cutoff review items exist ONLY for eligible definite-required copies (elig_row, resumed_row).
    as(fixture.admin, fixture) { |headers| get "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items", headers: }
    assert_response :ok
    all_items = response.parsed_body.fetch("items")
    open_by_delivery = all_items.select { |item| item["delivery_id"] && item["resolved_at"].nil? }.index_by { |item| item["delivery_id"] }
    [ elig_row, resumed_row ].each do |row|
      item = open_by_delivery[row.id]
      assert item, "Expected actionable pre-cutoff review item for delivery #{row.id}"
      assert_equal "reapproval_required", item["reason_code"]
      assert_equal true, item["can_reapprove"]
      assert_equal true, item["can_resolve_separately"]
      assert_nil row.reload.dispatch_timing["signer_review_ineligible"]
    end
    [ paused_row, newly_paused_row, opt_row, prog_row ].each do |row|
      assert_nil open_by_delivery[row.id], "Unexpected open named alert for delivery #{row.id}"
      assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: row.id)
    end
    # Private/paused controls must have zero visible items (open or resolved history).
    visible_delivery_ids = all_items.filter_map { |item| item["delivery_id"] }
    assert_not_includes visible_delivery_ids, paused_row.id
    assert_not_includes visible_delivery_ids, newly_paused_row.id
    assert_equal true, paused_row.reload.dispatch_timing["signer_review_ineligible"]
    assert_equal true, newly_paused_row.reload.dispatch_timing["signer_review_ineligible"]

    # AttentionManager alerts admins ahead of cutoff (initial + pre_cutoff) for the eligible required copies only.
    notified = CohortEmails::AttentionManager.new(fixture.school, clock: -> { in_window_mid_hour }).call
    assert_operator notified, :>=, 2
    assert CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: elig_row.id).initial_notified_at.present?

    # Zero send path / zero SendBudget charge while cutoff-only.
    selector = CohortEmails::DueWorkSelector.new(school_id: fixture.school.id, clock: -> { in_window_mid_hour }, live_clock: -> { in_window_mid_hour })
    assert_empty selector.claim(token: SecureRandom.uuid, handled_ids: Set.new)
    assert_equal 0, SendBudget.usage(fixture.school.id, now: in_window_mid_hour).fetch("email")

    # Recovery path: widening the send window to 09:00-15:00 before cutoff recovers elig_row to planned at 12:00 UTC and resolves review.
    cfg.update!(send_window_override: WINDOW.merge("start_minute" => 540, "end_minute" => 900))
    travel_to(in_window_mid_hour + 5.minutes) { approve(fixture) }
    assert_equal [ "planned", nil, START.in_time_zone("UTC").change(hour: 12, min: 0) ],
      elig_row.reload.values_at(:state, :reason_code, :next_eligible_at)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: elig_row.id)
    assert CohortEmailAttentionItem.where(recipient_delivery_id: elig_row.id, resolution_code: "reapproved").exists?

    # Narrow window back to 09:00-12:00 and reapprove at 11:25 -> back into pre-cutoff review, then verify normal school disable cancels & closes.
    cfg.update!(send_window_override: WINDOW.merge("start_minute" => 540, "end_minute" => 720))
    travel_to(in_window_mid_hour + 10.minutes) { approve(fixture) }
    assert_equal [ "review_required", "no_eligible_tick" ], elig_row.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: elig_row.id, reason_code: "reapproval_required")

    travel_to(in_window_mid_hour + 12.minutes) do
      as(fixture.admin, fixture) do |headers|
        patch "/api/v1/feature_settings", headers:, as: :json, params: { features: { cohort_emails: false } }
      end
      assert_response :ok
    end
    assert_equal [ "cancelled", "school_disabled" ], elig_row.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: elig_row.id)
  end

  test "recheck-only TickRunner counts settled_writes without inflating would_expire and steady state performs zero delivery recheck scans" do
    fixture = school("RecheckMetrics")
    approve(fixture)
    setting = SchoolSetting.find_by!(school_id: fixture.school.id)
    admin_b = person("RecheckMetrics-admin-b", fixture.school, :admin)

    resumed_u = learner(fixture, "rcm-resumed")
    Enrollment.find_by!(cohort: fixture.cohort, user: resumed_u).update!(status: :paused)
    occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, created_by: fixture.signer,
      template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, occurrence_key: "one_off:rcm",
      source_kind: "manual", source_key: "one_off:rcm",
      activation_version: setting.cohort_email_activation_version, state: "active", anchor_date: START,
      scheduled_at: NOW.change(min: 0), expires_at: NOW + 7.days,
      message_snapshot: ad_hoc_snapshot(fixture, category: "required_logistics"))
    row = delivery(occ, resumed_u, resolved_cutoff_at: NOW + 7.days)

    travel_to(NOW) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end
    travel_to(NOW + 1.minute) do
      as(admin_b, fixture) do |headers|
        post "/api/v1/cohorts/#{fixture.cohort.id}/email_one_offs/#{occ.id}/confirm", headers:, as: :json,
          params: { signer_role_key: "school", activation_version: setting.cohort_email_activation_version,
            message_digest: occ.reload.message_snapshot.fetch("message_digest") }
        assert_response :ok
      end
    end
    Enrollment.find_by!(cohort: fixture.cohort, user: resumed_u).update!(status: :active)
    travel_to(NOW + 2.minutes) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{admin_b.id}", headers: }
      assert_response :ok
    end
    assert_equal true, row.reload.dispatch_timing["signer_review_recheck"]

    prev_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    begin
      ENV["ACTIVE_SCHOOL_SLUGS"] = fixture.school.slug
      tick_at = NOW + 3.minutes
      preview = CohortEmails::TickRunner.preview(now: tick_at, live_clock: -> { tick_at })
      assert_equal 0, preview[:would_expire], "would_expire must remain expiry-only"

      runner = CohortEmails::TickRunner.new(transport: refusing_transport, clock: -> { tick_at }, live_clock: -> { tick_at },
        monotonic: -> { 0.0 }, sleeper: ->(*) { })
      summary = runner.call
      assert_equal 0, summary[:expired]
      assert_operator summary[:settled_writes], :>=, 1, "recheck-only tick must record settled_writes"
      assert_not summary.key?(:maintenance_continuations)
      assert_nil row.reload.dispatch_timing["signer_review_recheck"]
      assert_nil row.dispatch_timing["signer_review_ineligible"]
      assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: row.id, reason_code: "signer_needs_reassignment")
    ensure
      ENV["ACTIVE_SCHOOL_SLUGS"] = prev_slugs
    end

    # Steady state: another school with future planned deliveries and zero pending rechecks
    # runs a single expiry_page query with zero follow-up recheck slice queries or occurrence scans.
    steady = school("SteadyZeroRecheck")
    approve(steady)
    steady_occ = occurrence(steady)
    5.times { |i| delivery(steady_occ, learner(steady, "steady-#{i}"), resolved_cutoff_at: NOW + 5.days) }
    sqls = capture_sql do
      res = CohortEmails::MaintenancePass.new(clock: -> { NOW }, live_clock: -> { NOW }).call(school_id: steady.school.id)
      assert_equal({ expired: 0, rechecked: 0, processed: 0, more: false }, res)
    end
    assert_equal 1, sqls.size, "Steady state must run only the single expiry_page query"
    assert_empty sqls.grep(/cohort_email_occurrences/i), "Steady state must not scan cohort_email_occurrences"
  end

  test "direct marker MaintenancePass recheck skips irrelevant future rows, preserves expiry priority, and does not starve behind locked rows" do
    fixture = school("BoundedRecheck")
    approve(fixture)
    setting = SchoolSetting.find_by!(school_id: fixture.school.id)
    occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, created_by: fixture.admin,
      template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, occurrence_key: "one_off:bounded-recheck",
      source_kind: "manual", source_key: "one_off:bounded-recheck",
      activation_version: setting.cohort_email_activation_version, state: "review_required", anchor_date: START,
      scheduled_at: NOW.change(min: 0), expires_at: NOW + 7.days,
      message_snapshot: ad_hoc_snapshot(fixture, category: "required_logistics"))

    # Create 250 irrelevant review_required deliveries followed by a locked recheck row and a trailing recheck row.
    users = (1..252).map { |i| learner(fixture, "br-#{i}") }.sort_by(&:id)
    key_ring = CohortEmails::RecipientKey.from_env
    irrelevant_users = users.first(250)
    locked_u, trailing_u = users.last(2)
    rows_to_insert = irrelevant_users.map do |u|
      {
        school_id: fixture.school.id, occurrence_id: occ.id, recipient_user_id: u.id,
        recipient_key: key_ring.current_for(school_id: fixture.school.id, user_id: u.id),
        state: "review_required", reason_code: "signer_needs_reassignment",
        resolved_cutoff_at: NOW + 7.days, dispatch_timing: TIMING.merge("signer_invalidated" => true)
      }
    end
    CohortEmailRecipientDelivery.insert_all!(rows_to_insert)

    locked_row = delivery(occ, locked_u, state: "review_required", reason_code: "signer_needs_reassignment",
      resolved_cutoff_at: NOW + 7.days,
      dispatch_timing: TIMING.merge("signer_invalidated" => true, "signer_review_ineligible" => true, "signer_review_recheck" => true))
    trailing_row = delivery(occ, trailing_u, state: "review_required", reason_code: "signer_needs_reassignment",
      resolved_cutoff_at: NOW + 7.days,
      dispatch_timing: TIMING.merge("signer_invalidated" => true, "signer_review_ineligible" => true, "signer_review_recheck" => true))

    # Also add one past-cutoff expiry row to prove expiry runs first before rechecks.
    exp_u = learner(fixture, "br-exp")
    exp_row = delivery(occ, exp_u, state: "planned", resolved_cutoff_at: NOW - 5.minutes)

    settlement = CohortEmails::Settlement.new(clock: -> { NOW }, live_clock: -> { NOW })
    original_recheck = settlement.method(:recheck_signer_review)
    recheck_after_expiry = ->(candidate) do
      assert_equal "expired", exp_row.reload.state, "The due row must expire before the first signer recheck"
      original_recheck.call(candidate)
    end
    mp = CohortEmails::Settlement.stub(:new, ->(**) { settlement }) do
      CohortEmails::MaintenancePass.new(clock: -> { NOW }, live_clock: -> { NOW })
    end

    # Lock locked_row during pass 1: exp_row expires first, trailing_row settles immediately despite 250 irrelevant rows,
    # and locked_row stays pending with more: true and no saved continuation cursor.
    held, release = Queue.new, Queue.new
    blocker = in_thread do
      ApplicationRecord.transaction do
        CohortEmailRecipientDelivery.lock("FOR NO KEY UPDATE").find(locked_row.id)
        held << true
        release.pop
      end
    end
    begin
      Timeout.timeout(10) { held.pop }
      # A single expiry fills the expiry-page budget for this pass. Candidate
      # rechecks have their own row budget and can use the remaining time.
      pass1 = stub_const(CohortEmails::MaintenancePass, :PAGE_SIZE, 1) do
        stub_const(CohortEmails::MaintenancePass, :MAX_PAGES, 1) do
          settlement.stub(:recheck_signer_review, recheck_after_expiry) { mp.call(school_id: fixture.school.id) }
        end
      end
    ensure
      release << true
      Timeout.timeout(10) { blocker.value }
    end

    assert_equal 1, pass1[:expired]
    assert_equal "expired", exp_row.reload.state
    assert_equal 1, pass1[:rechecked], "Trailing unlocked row behind locked row must settle without starvation"
    assert_equal true, pass1[:more]
    assert_not pass1.key?(:recheck_continuation)
    assert_nil trailing_row.reload.dispatch_timing["signer_review_recheck"]
    assert_nil trailing_row.dispatch_timing["signer_review_ineligible"]
    assert_equal true, locked_row.reload.dispatch_timing["signer_review_recheck"], "Locked row remains pending for retry"

    # Pass 2 selects the now-unlocked row directly by marker predicate and finishes cleanly.
    pass2 = mp.call(school_id: fixture.school.id)
    assert_equal 1, pass2[:rechecked]
    assert_equal false, pass2[:more]
    assert_not pass2.key?(:recheck_continuation)
    assert_nil locked_row.reload.dispatch_timing["signer_review_recheck"]
    assert_nil locked_row.dispatch_timing["signer_review_ineligible"]
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: locked_row.id, reason_code: "signer_needs_reassignment")
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: trailing_row.id, reason_code: "signer_needs_reassignment")
  end

  test "untimeable Update reconfirmation clears obsolete hide marker and alerts when paused learner resumed while keeping still-paused hidden" do
    fixture = school("ResumedUntimeableUpdate")
    narrow_window = WINDOW.merge("start_minute" => 540, "end_minute" => 570)
    CohortEmailConfiguration.find_by!(cohort: fixture.cohort).update!(send_window_override: narrow_window)

    utc_u = learner(fixture, "ruu-utc").tap { |u| u.update!(time_zone: "UTC") }
    km_resumed = learner(fixture, "ruu-km-resumed").tap { |u| u.update!(time_zone: "Asia/Kathmandu") }
    km_still_paused = learner(fixture, "ruu-km-paused").tap { |u| u.update!(time_zone: "Asia/Kathmandu") }

    announcement = Announcement.create!(school_id: fixture.school.id, cohort: fixture.cohort, author: fixture.signer,
      title: "Resume window update", body: "Details for cohort.", audience: :cohort, status: :published, published_at: NOW - 10.minutes)
    draft = CohortEmails::AdHocIntent::Draft.new(
      subject: announcement.title, body: announcement.body,
      category: "required_logistics", signer_role_key: "school", students: true, staff: false
    )
    snapshot = CohortEmails::AdHocIntent.snapshot(
      draft,
      signer: { role_key: "school", staff_user_id: nil, name: fixture.school.name, title: nil, signature: fixture.school.name },
      school_zone: fixture.school.time_zone, send_window: narrow_window, now: NOW, recipient_local: true
    )
    policy = CohortEmails::EnrollmentPolicy.new(snapshot, cohort: fixture.cohort, now: NOW)
    occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, created_by: fixture.signer,
      template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, occurrence_key: "announcement:#{announcement.id}",
      source_kind: CohortEmails::UpdateEmail::SOURCE_KIND, source_key: "announcement:#{announcement.id}",
      activation_version: SchoolSetting.find_by!(school_id: fixture.school.id).cohort_email_activation_version,
      state: "active", scheduled_at: NOW, expires_at: policy.cutoff_at, message_snapshot: snapshot)
    announcement.update_columns(cohort_email_options: {
      "enabled" => true, "consent" => true, "actor_id" => fixture.signer.id, "signer_user_id" => nil,
      "occurrence_id" => occ.id, "send_time" => "learner_local"
    })

    utc_timing = policy.timing(user: utc_u, learner: true, joined_at: NOW, approved_at: NOW, catch_up: false)
    km_timing = policy.untimeable_timing(user: km_resumed, learner: true, joined_at: NOW)
    delivery(occ, utc_u, **utc_timing, state: "planned", reason_code: nil)
    resumed_del = delivery(occ, km_resumed, **km_timing, state: "review_required", reason_code: "no_eligible_tick", next_eligible_at: nil)
    paused_del = delivery(occ, km_still_paused, **km_timing, state: "review_required", reason_code: "no_eligible_tick", next_eligible_at: nil)

    Enrollment.find_by!(cohort: fixture.cohort, user: km_resumed).update!(status: :paused)
    Enrollment.find_by!(cohort: fixture.cohort, user: km_still_paused).update!(status: :paused)

    travel_to(NOW) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end
    assert_equal true, resumed_del.reload.dispatch_timing["signer_review_ineligible"]
    assert_equal true, paused_del.reload.dispatch_timing["signer_review_ineligible"]

    # Resume first Kathmandu learner before reconfirm; second stays paused.
    Enrollment.find_by!(cohort: fixture.cohort, user: km_resumed).update!(status: :active)

    preview = travel_to(NOW + 1.minute) do
      as(fixture.admin, fixture) do |headers|
        post "/api/v1/cohorts/#{fixture.cohort.id}/update_email/preview", headers:, as: :json, params: {
          title: announcement.title, body: announcement.body, category: "required_logistics",
          signer_role_key: "school", send_time: "learner_local"
        }
        assert_response :ok, response.body
        response.parsed_body
      end
    end
    travel_to(NOW + 1.minute) do
      as(fixture.admin, fixture) do |headers|
        patch "/api/v1/announcements/#{announcement.id}", headers:, as: :json, params: {
          title: announcement.title, body: announcement.body,
          cohort_email: {
            enabled: true,
            category: preview.dig("preview", "category"),
            signer_role_key: preview.dig("preview", "signer", "role_key"),
            preview_digest: preview.fetch("preview_digest"),
            activation_version: preview.fetch("activation_version"),
            send_time: preview.fetch("send_time")
          }
        }
        assert_response :ok, response.body
      end
    end

    assert_equal [ "review_required", "no_eligible_tick" ], resumed_del.reload.values_at(:state, :reason_code)
    assert_equal true, resumed_del.dispatch_timing["signer_invalidated"]
    assert_nil resumed_del.dispatch_timing["signer_review_ineligible"]
    resumed_alert = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: resumed_del.id, reason_code: "reapproval_required")

    assert_equal [ "review_required", "no_eligible_tick" ], paused_del.reload.values_at(:state, :reason_code)
    assert_equal true, paused_del.dispatch_timing["signer_review_ineligible"]
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: paused_del.id)

    as(fixture.admin, fixture) { |headers| get "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items", headers: }
    assert_response :ok
    assert_includes response.parsed_body.fetch("items").map { |i| i.fetch("id") }, resumed_alert.id
  end

  test "one-off reconfirmation preserves signer provenance when a learner pauses before cutoff without dispatch while eligible control alerts" do
    fixture = school("OneOffReconfirmCutoff")
    approve(fixture)
    setting = SchoolSetting.find_by!(school_id: fixture.school.id)

    paused_u = learner(fixture, "oorc-paused")
    elig_u = learner(fixture, "oorc-elig")

    occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, created_by: fixture.signer,
      template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, occurrence_key: "one_off:reconfirm-cutoff",
      source_kind: "manual", source_key: "one_off:reconfirm-cutoff",
      activation_version: setting.cohort_email_activation_version, state: "active", anchor_date: START,
      scheduled_at: NOW.change(min: 0), expires_at: NOW + 7.days,
      message_snapshot: ad_hoc_snapshot(fixture, category: "required_logistics"))
    paused_row = delivery(occ, paused_u, resolved_cutoff_at: NOW + 7.days)
    elig_row = delivery(occ, elig_u, resolved_cutoff_at: NOW + 7.days)

    travel_to(NOW) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end

    travel_to(NOW + 1.minute) do
      as(fixture.admin, fixture) do |headers|
        post "/api/v1/cohorts/#{fixture.cohort.id}/email_one_offs/#{occ.id}/confirm", headers:, as: :json,
          params: {
            signer_role_key: "school",
            activation_version: setting.cohort_email_activation_version,
            message_digest: occ.reload.message_snapshot.fetch("message_digest")
          }
        assert_response :ok, response.body
      end
    end

    assert_equal [ "planned", true ], [ paused_row.reload.state, paused_row.dispatch_timing["signer_invalidated"] ]
    assert_equal [ "planned", true ], [ elig_row.reload.state, elig_row.dispatch_timing["signer_invalidated"] ]

    # Pause first learner after reconfirmation; run cutoff maintenance without dispatch.
    Enrollment.find_by!(cohort: fixture.cohort, user: paused_u).update!(status: :paused)
    past_cutoff = [ paused_row.resolved_cutoff_at, elig_row.resolved_cutoff_at ].max + 5.minutes
    CohortEmails::MaintenancePass.new(clock: -> { past_cutoff }, live_clock: -> { past_cutoff }).call(school_id: fixture.school.id)

    assert_equal [ "skipped", "not_eligible_for_email" ], paused_row.reload.values_at(:state, :reason_code)
    assert_equal true, paused_row.dispatch_timing["signer_review_ineligible"]
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: paused_row.id)

    assert_equal [ "expired", "cutoff_expired" ], elig_row.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: elig_row.id, reason_code: "required_mail_at_cutoff")
  end

  test "an admin whose deletion completed cannot pause, resume, resolve or author a template while their membership stays active" do
    fixture = school("North")
    approve(fixture, actor: fixture.backup)
    item = open_item(fixture)
    complete(processing_request(fixture.admin), operator: fixture.backup)
    assert SchoolMembership.find_by!(school: fixture.school, user: fixture.admin).active?

    as(fixture.admin, fixture) { |headers| post "/api/v1/cohorts/#{fixture.cohort.id}/email_schedule/pause", headers:, as: :json }
    assert_response :forbidden
    assert_nil CohortEmailDispatchControl.find_by(cohort: fixture.cohort)&.paused_at
    as(fixture.backup, fixture) { |headers| post "/api/v1/cohorts/#{fixture.cohort.id}/email_schedule/pause", headers:, as: :json }
    assert_response :ok
    as(fixture.admin, fixture) { |headers| post "/api/v1/cohorts/#{fixture.cohort.id}/email_schedule/resume", headers:, as: :json }
    assert_response :forbidden
    assert_equal fixture.backup.id, CohortEmailDispatchControl.find_by!(cohort: fixture.cohort).paused_by_id, "Still paused by the current admin"

    as(fixture.admin, fixture) do |headers|
      post "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items/#{item.id}/resolve", headers:, as: :json,
        params: { resolution_code: "resolved_separately" }
    end
    assert_response :forbidden
    assert_nil item.reload.resolved_at

    template = { name: "Reminder", subject: "Reminder", body: "See you in class.", rules: { trigger: { kind: "manual" } } }
    as(fixture.admin, fixture) { |headers| post "/api/v1/cohort_email_templates", headers:, as: :json, params: { cohort_email_template: template } }
    assert_response :forbidden
    as(fixture.backup, fixture) { |headers| post "/api/v1/cohort_email_templates", headers:, as: :json, params: { cohort_email_template: template } }
    assert_response :created, "A current admin still authors templates"

    assert_empty attributed_to(fixture.admin)
  end

  def test_deleted_admin_pause_resume_and_resolution_race_completion_in_both_orders
    actions = {
      pause: ->(fixture, _item) { change_pause(fixture, fixture.admin, pause: true) },
      resume: ->(fixture, _item) { change_pause(fixture, fixture.admin, pause: false) },
      resolve: ->(fixture, item) { resolve(fixture, fixture.admin, item) }
    }
    actions.each do |name, action|
      %i[completion_first actor_first].each do |order|
        label = "#{name} #{order}"
        fixture = school("Race#{@schools.size}")
        approve(fixture, actor: fixture.backup)
        item = open_item(fixture)
        change_pause(fixture, fixture.backup, pause: true) if name == :resume
        request = processing_request(fixture.admin)

        if order == :completion_first
          worker = nil
          race_transaction do
            complete(request, operator: fixture.backup)
            worker = in_thread do
              race_transaction { action.call(fixture, item) }
              :done
            rescue SchoolContext::Denied
              :denied
            end
            wait_until_blocked_or_done(worker)
            assert worker.alive?, "#{label}: the action waits for completion"
          end
          assert_equal :denied, Timeout.timeout(20) { worker.value }, label
          control = CohortEmailDispatchControl.find_by(cohort: fixture.cohort)
          if name == :resume
            assert_equal fixture.backup.id, control.paused_by_id, "#{label}: still paused by the current admin"
          else
            assert_nil control&.paused_at, "#{label}: not paused"
          end
          assert_nil item.reload.resolved_at, "#{label}: the item stays open"
        else
          locked, release = Queue.new, Queue.new
          worker = in_thread do
            race_transaction do
              action.call(fixture, item)
              locked << true
              release.pop
            end
            :done
          end
          Timeout.timeout(20) { locked.pop }
          writer = in_thread { race_transaction { complete(request, operator: fixture.backup) } }
          wait_until_blocked_or_done(writer)
          assert writer.alive?, "#{label}: completion waits for the action"
          release << true
          assert_equal :done, Timeout.timeout(20) { worker.value }, label
          Timeout.timeout(20) { writer.value }
          # The action committed first, and completion cleared its attribution.
          assert CohortEmailDispatchControl.find_by!(cohort: fixture.cohort).paused_at, label if name == :pause
          assert_equal "resolved_separately", item.reload.resolution_code, label if name == :resolve
        end
        assert DataDeletionRequest.find(request.id).status_completed?, label
        assert_empty attributed_to(fixture.admin), "#{label}: no cohort email row names the deleted admin"
      end
    end
  end

  test "ad-hoc cleanup bounds total lock wait across two contended attention rows within the remaining pass budget" do
    fixture = school("TwoRowContention")
    approve(fixture)
    setting = SchoolSetting.find_by!(school_id: fixture.school.id)

    paused_u = learner(fixture, "tworow-paused")
    Enrollment.find_by!(cohort: fixture.cohort, user: paused_u).update!(status: :paused)

    ad_hoc_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, created_by: fixture.admin,
      template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, occurrence_key: "one_off:two-row-contention",
      source_kind: "manual", source_key: "one_off:two-row-contention",
      activation_version: setting.cohort_email_activation_version, state: "active", anchor_date: START,
      scheduled_at: NOW.change(min: 0), expires_at: NOW + 2.days,
      message_snapshot: ad_hoc_snapshot(fixture, category: "required_logistics"))
    contended_row = delivery(ad_hoc_occ, paused_u, state: "planned", next_eligible_at: NOW, resolved_cutoff_at: NOW + 2.days)
    summary = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "signer_needs_reassignment:occurrence:#{ad_hoc_occ.id}", reason_code: "signer_needs_reassignment",
      occurrence_id: ad_hoc_occ.id, recipient_delivery_id: nil)
    delivery_alert = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
      dedupe_key: "signer_needs_reassignment:delivery:#{contended_row.id}", reason_code: "signer_needs_reassignment",
      occurrence_id: ad_hoc_occ.id, recipient_delivery_id: contended_row.id)
    assert_operator summary.id, :<, delivery_alert.id

    # Hold both L12 rows in separate connections. Release the first (summary) after ~250ms while
    # keeping delivery_alert held past 350ms: a per-lock 350ms lock_timeout alone would wait >= 600ms
    # and fail with lock timeout, whereas statement_timeout bounds total wait to ~350ms and cancels
    # via statement timeout (translated to LockWaitTimeout).
    locked1, locked2, release2 = Queue.new, Queue.new, Queue.new
    holder1 = in_thread do
      CohortEmailAttentionItem.transaction do
        CohortEmailAttentionItem.lock("FOR NO KEY UPDATE").find(summary.id)
        locked1 << true
        sleep 0.25
      end
    end
    holder2 = in_thread do
      CohortEmailAttentionItem.transaction do
        CohortEmailAttentionItem.lock("FOR NO KEY UPDATE").find(delivery_alert.id)
        locked2 << true
        release2.pop
      end
    end

    Timeout.timeout(5) { locked1.pop; locked2.pop }
    begin
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      error = assert_raises(ActiveRecord::LockWaitTimeout) do
        CohortEmailAttentionItem.transaction do
          CohortEmails::AdHocIntent.resolve_delivery_attention_and_summary!(contended_row, NOW, lock_timeout_ms: 350)
        end
      end
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      assert_match(/statement timeout/i, error.message)
      assert_operator elapsed, :<, 0.55, "Two contended attention rows must share one statement-level deadline (#{elapsed.round(3)}s)"

      # Also verify Dispatcher#call handles the statement-timeout cancellation cleanly without crashing or partially closing alerts.
      refusing_transport = Object.new
      refusing_transport.define_singleton_method(:post!) { |*| raise "must not send" }
      timeouts = []
      capture_timeout = ->(*, payload) do
        if payload[:sql].include?("cohort_email_attention_items") && payload[:sql].include?("FOR NO KEY UPDATE") &&
            payload[:exception]&.last&.match?(/(?:statement|lock) timeout/i)
          timeouts << payload[:sql]
        end
      end
      dispatcher = CohortEmails::Dispatcher.new(transport: refusing_transport, clock: -> { NOW }, live_clock: -> { NOW },
        monotonic: -> { 0.0 }, sleeper: ->(*) { })
      receipts = ActiveSupport::Notifications.subscribed(capture_timeout, "sql.active_record") do
        dispatcher.call(school_id: fixture.school.id, remaining: -> { 0.15 }, run_maintenance: false)
      end
      assert_not_empty timeouts, "Dispatcher must reach the contended L12 statement"
      assert_empty receipts
      assert_equal "planned", contended_row.reload.state
      assert_nil summary.reload.resolved_at
      assert_nil delivery_alert.reload.resolved_at
    ensure
      release2 << true
      Timeout.timeout(5) { holder1.value; holder2.value }
    end

    refusing_transport = Object.new
    refusing_transport.define_singleton_method(:post!) { |*| raise "must not send" }
    assert_empty CohortEmails::Dispatcher.new(transport: refusing_transport, clock: -> { NOW }, live_clock: -> { NOW },
      sleeper: ->(*) { }).call(school_id: fixture.school.id, run_maintenance: false)
    assert_equal [ "skipped", "not_eligible_for_email" ], contended_row.reload.values_at(:state, :reason_code)
    assert_equal "no_longer_applicable", delivery_alert.reload.resolution_code
    assert_equal "no_longer_applicable", summary.reload.resolution_code
  end

  test "maintenance pass reports pending rechecks when expiry discovery exhausts the time budget on a fresh sweep" do
    fixture = school("ExpiryBudgetRecheck")
    approve(fixture)
    setting = SchoolSetting.find_by!(school_id: fixture.school.id)

    student = learner(fixture, "ebr-student")
    occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, created_by: fixture.admin,
      template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, occurrence_key: "one_off:ebr",
      source_kind: "manual", source_key: "one_off:ebr",
      activation_version: setting.cohort_email_activation_version, state: "review_required", anchor_date: START,
      scheduled_at: NOW.change(min: 0), expires_at: NOW + 7.days,
      message_snapshot: ad_hoc_snapshot(fixture, category: "required_logistics"))
    recheck_row = delivery(occ, student, state: "review_required", reason_code: "signer_needs_reassignment",
      resolved_cutoff_at: NOW + 7.days,
      dispatch_timing: TIMING.merge("signer_invalidated" => true, "signer_review_ineligible" => true, "signer_review_recheck" => true))

    # Simulate expiry_page itself consuming the remaining budget on a fresh sweep (zero due expiries, 1 pending recheck).
    checks = 0
    exhaust_after_probe = -> { (checks += 1) <= 1 ? 1.0 : 0.0 }
    result = CohortEmails::MaintenancePass.new(clock: -> { NOW }, live_clock: -> { NOW })
      .call(school_id: fixture.school.id, remaining: exhaust_after_probe)

    assert_equal 0, result[:expired]
    assert_equal 0, result[:rechecked]
    assert_equal true, result[:more], "Discovered live pre-cutoff recheck must keep sweep pending when budget expires before rechecks"
    assert_not result.key?(:recheck_continuation)

    # Completed parent with a pending still-precutoff unattempted child MUST still report more: true.
    occ.update!(state: "completed")
    checks = 0
    completed_parent = CohortEmails::MaintenancePass.new(clock: -> { NOW }, live_clock: -> { NOW })
      .call(school_id: fixture.school.id, remaining: exhaust_after_probe)
    assert_equal true, completed_parent[:more], "Completed parent with pending pre-cutoff recheck child must still report pending work"
    assert_not completed_parent.key?(:recheck_continuation)

    # Control: once no live pre-cutoff recheck remains, exhausted budget after empty expiry_page reports more: false.
    recheck_row.update!(state: "expired", reason_code: "cutoff_expired", settled_at: NOW,
      dispatch_timing: TIMING.merge("signer_invalidated" => true, "signer_review_ineligible" => true))
    checks = 0
    control = CohortEmails::MaintenancePass.new(clock: -> { NOW }, live_clock: -> { NOW })
      .call(school_id: fixture.school.id, remaining: exhaust_after_probe)
    assert_equal false, control[:more]
    assert_not control.key?(:recheck_continuation)
  end

  test "maintenance pass keeps the review probe outside the 50-delivery expiry page limit" do
    fixture = school("ProbeLimit")
    approve(fixture)
    setting = SchoolSetting.find_by!(school_id: fixture.school.id)
    rev = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort)
    base_occ = occurrence(fixture)

    # Create 50 due cutoff-expiry deliveries + 1 separate due replay-expiry delivery (51 distinct expiry candidates).
    cutoff_past = NOW - 10.minutes
    50.times do |i|
      user = learner(fixture, "pl-cut-#{i}")
      delivery(base_occ, user, state: "planned", resolved_cutoff_at: cutoff_past + i.seconds)
    end
    replay_user = learner(fixture, "pl-replay")
    delivery(base_occ, replay_user, state: "retryable_uncertain", reason_code: "transport_error",
      first_attempted_at: NOW - 2.hours, attempt_number: 1, resolved_cutoff_at: NOW + 2.days,
      replay_body: { "subject" => "Retry", "html" => "<p>Retry</p>" }, replay_deadline_at: NOW - 1.minute)

    # Also create a review_required occurrence with a pending pre-cutoff recheck delivery.
    recheck_user = learner(fixture, "pl-recheck")
    review_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, created_by: fixture.admin,
      template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, occurrence_key: "one_off:pl-review",
      source_kind: "manual", source_key: "one_off:pl-review",
      activation_version: setting.cohort_email_activation_version, state: "review_required", anchor_date: START,
      scheduled_at: NOW.change(min: 0), expires_at: NOW + 7.days,
      message_snapshot: ad_hoc_snapshot(fixture, category: "required_logistics"))
    recheck_row = delivery(review_occ, recheck_user, state: "review_required", reason_code: "signer_needs_reassignment",
      resolved_cutoff_at: NOW + 7.days,
      dispatch_timing: TIMING.merge("signer_invalidated" => true, "signer_review_ineligible" => true, "signer_review_recheck" => true))

    pass = CohortEmails::MaintenancePass.new(clock: -> { NOW }, live_clock: -> { NOW })
    page, probe_result = pass.send(:expiry_page, fixture.school.id, NOW, NOW, seen: [], probe_rechecks: true)
    assert_equal CohortEmails::MaintenancePass::PAGE_SIZE, page.size, "Expiry page must stay capped at PAGE_SIZE (50)"
    assert_equal [ recheck_row.id ], probe_result.fetch(:candidates).map(&:id),
      "Review recheck candidate must remain discoverable outside the 50-delivery expiry page limit"

    result = pass.call(school_id: fixture.school.id)
    assert_equal 51, result[:expired]
    assert_equal 1, result[:rechecked]
    assert_equal false, result[:more]
    assert_nil recheck_row.reload.dispatch_timing["signer_review_ineligible"]
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: recheck_row.id, reason_code: "signer_needs_reassignment")
  end

  test "maintenance recheck pass retries earlier locked rows before clearing the sweep after a later lock" do
    fixture = school("EarlierLockRetry")
    approve(fixture)
    setting = SchoolSetting.find_by!(school_id: fixture.school.id)

    occ1 = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, created_by: fixture.admin,
      template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, occurrence_key: "one_off:elr-1",
      source_kind: "manual", source_key: "one_off:elr-1",
      activation_version: setting.cohort_email_activation_version, state: "review_required", anchor_date: START,
      scheduled_at: NOW.change(min: 0), expires_at: NOW + 7.days,
      message_snapshot: ad_hoc_snapshot(fixture, category: "required_logistics"))
    occ2 = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, created_by: fixture.admin,
      template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, occurrence_key: "one_off:elr-2",
      source_kind: "manual", source_key: "one_off:elr-2",
      activation_version: setting.cohort_email_activation_version, state: "review_required", anchor_date: START,
      scheduled_at: NOW.change(min: 0) + 1.hour, expires_at: NOW + 7.days,
      message_snapshot: ad_hoc_snapshot(fixture, category: "required_logistics"))

    user_a = learner(fixture, "elr-a")
    user_b = learner(fixture, "elr-b")
    row_a = delivery(occ1, user_a, state: "review_required", reason_code: "signer_needs_reassignment",
      resolved_cutoff_at: NOW + 7.days,
      dispatch_timing: TIMING.merge("signer_invalidated" => true, "signer_review_ineligible" => true, "signer_review_recheck" => true))
    row_b = delivery(occ2, user_b, state: "review_required", reason_code: "signer_needs_reassignment",
      resolved_cutoff_at: NOW + 7.days,
      dispatch_timing: TIMING.merge("signer_invalidated" => true, "signer_review_ineligible" => true, "signer_review_recheck" => true))

    # Pass 1: row_a is locked; after skipping row_a, budget exhausts before row_b -> returns more: true with no cursor.
    pass1_result = nil
    race_transaction do
      CohortEmailRecipientDelivery.lock("FOR UPDATE").find(row_a.id)
      worker = in_thread do
        pass1 = CohortEmails::MaintenancePass.new(clock: -> { NOW }, live_clock: -> { NOW })
        settlement = pass1.instance_variable_get(:@settlement)
        orig_recheck = settlement.method(:recheck_signer_review)
        budget_left = true
        settlement.define_singleton_method(:recheck_signer_review) do |candidate|
          outcome = orig_recheck.call(candidate)
          budget_left = false if candidate.id == row_a.id && outcome == :locked
          outcome
        end
        pass1.call(school_id: fixture.school.id, remaining: -> { budget_left ? 5.0 : 0.0 })
      end
      pass1_result = Timeout.timeout(10) { worker.value }
    end
    assert_equal 0, pass1_result[:rechecked]
    assert_equal true, pass1_result[:more]
    assert_not pass1_result.key?(:recheck_continuation)
    assert_equal true, row_a.reload.dispatch_timing["signer_review_ineligible"]

    # Pass 2: row_a's lock has released, while row_b is now locked; because each pass starts directly
    # from pending markers with no saved cursor, row_a settles immediately and row_b stays pending (more: true).
    pass2_result = nil
    race_transaction do
      CohortEmailRecipientDelivery.lock("FOR UPDATE").find(row_b.id)
      worker = in_thread do
        CohortEmails::MaintenancePass.new(clock: -> { NOW }, live_clock: -> { NOW })
          .call(school_id: fixture.school.id)
      end
      pass2_result = Timeout.timeout(10) { worker.value }
    end
    assert_equal 1, pass2_result[:rechecked]
    assert_equal true, pass2_result[:more]
    assert_not pass2_result.key?(:recheck_continuation)
    assert_nil row_a.reload.dispatch_timing["signer_review_ineligible"]
    assert_equal true, row_b.reload.dispatch_timing["signer_review_ineligible"]

    # Pass 3: row_b lock released; settles row_b and finishes cleanly.
    pass3_result = CohortEmails::MaintenancePass.new(clock: -> { NOW }, live_clock: -> { NOW })
      .call(school_id: fixture.school.id)
    assert_equal 1, pass3_result[:rechecked]
    assert_equal false, pass3_result[:more]
    assert_not pass3_result.key?(:recheck_continuation)
    assert_nil row_a.reload.dispatch_timing["signer_review_ineligible"]
    assert_nil row_b.reload.dispatch_timing["signer_review_ineligible"]
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: row_a.id, reason_code: "signer_needs_reassignment")
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: row_b.id, reason_code: "signer_needs_reassignment")
  end

  test "reapproval with a no-nominal-tick window rechecks fenced eligibility for both resumed and newly paused signer-review learners" do
    fixture = school("NoNominalTick")
    approve(fixture)
    occ = occurrence(fixture)

    resumed_u = learner(fixture, "nnt-resumed")
    newly_paused_u = learner(fixture, "nnt-newly-paused")
    Enrollment.find_by!(cohort: fixture.cohort, user: resumed_u).update!(status: :paused)

    resumed_row = delivery(occ, resumed_u)
    newly_paused_row = delivery(occ, newly_paused_u)

    # Signer loses authority while resumed_u is paused (gets hide marker) and newly_paused_u is active (no hide marker).
    travel_to(NOW) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end
    assert_equal true, resumed_row.reload.dispatch_timing["signer_review_ineligible"]
    assert_nil newly_paused_row.reload.dispatch_timing["signer_review_ineligible"]

    # Flip eligibility before reapproval: resumed_u becomes active; newly_paused_u becomes paused.
    Enrollment.find_by!(cohort: fixture.cohort, user: resumed_u).update!(status: :active)
    Enrollment.find_by!(cohort: fixture.cohort, user: newly_paused_u).update!(status: :paused)

    # Configure a Monday-only 09:01-09:10 UTC window (no nominal hourly tick -> revised_timing returns review_required/no_eligible_tick directly).
    CohortEmailConfiguration.find_by!(cohort: fixture.cohort).update!(
      send_window_override: { "weekdays" => %w[monday], "start_minute" => 541, "end_minute" => 550 }
    )
    travel_to(NOW + 1.minute) do
      remap(fixture, fixture.backup)
      approve(fixture)
    end
    rev = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort)

    # Both remain unsendable (review_required / no_eligible_tick, next_eligible_at nil).
    [ resumed_row, newly_paused_row ].each do |row|
      assert_equal [ "review_required", "no_eligible_tick", nil ], row.reload.values_at(:state, :reason_code, :next_eligible_at)
    end

    # Resumed learner clears hide marker and gets visible reapproval_required attention bound to the new revision.
    assert_nil resumed_row.dispatch_timing["signer_review_ineligible"]
    resumed_item = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: resumed_row.id, reason_code: "reapproval_required")
    assert_equal rev.id, resumed_item.schedule_revision_id

    # Newly paused learner gets hidden with zero visible alerts (open or resolved).
    assert_equal true, newly_paused_row.dispatch_timing["signer_review_ineligible"]
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: newly_paused_row.id)
    as(fixture.admin, fixture) { |headers| get "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items", headers: }
    assert_response :ok
    visible_delivery_ids = response.parsed_body.fetch("items").filter_map { |item| item["delivery_id"] }
    assert_includes visible_delivery_ids, resumed_row.id
    assert_not_includes visible_delivery_ids, newly_paused_row.id
  end

  test "reapproving a no-eligible-tick copy with another no-tick window rebinds the retained reapproval_required item to the new revision" do
    fixture = school("RebindRevision")
    approve(fixture)
    occ = occurrence(fixture)
    student = learner(fixture, "rebind-student")
    row = delivery(occ, student)

    # First reapproval: Monday-only 09:01-09:10 UTC (no hourly tick) -> opens reapproval_required bound to rev_1.
    cfg = CohortEmailConfiguration.find_by!(cohort: fixture.cohort)
    cfg.update!(send_window_override: { "weekdays" => %w[monday], "start_minute" => 541, "end_minute" => 550 })
    travel_to(NOW + 1.minute) { approve(fixture) }
    rev_1 = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort)
    item = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: row.id, reason_code: "reapproval_required")
    assert_equal rev_1.id, item.schedule_revision_id

    # Second reapproval: Monday-only 09:05-09:15 UTC (still no hourly tick) -> retains item and rebinds it to rev_2.
    cfg.update!(send_window_override: { "weekdays" => %w[monday], "start_minute" => 545, "end_minute" => 555 })
    travel_to(NOW + 2.minutes) { approve(fixture) }
    rev_2 = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort)
    assert_not_equal rev_1.id, rev_2.id

    open_items = CohortEmailAttentionItem.open.where(recipient_delivery_id: row.id, reason_code: "reapproval_required").to_a
    assert_equal [ item.id ], open_items.map(&:id), "Existing open reapproval_required item should be retained without duplication"
    assert_equal rev_2.id, open_items.sole.schedule_revision_id, "Retained item must be bound to the current schedule revision"
  end

  test "tick runner cutoff alerts skip membership locks for ordinary deliveries and restart in lock order if a stale candidate becomes signer-attributed" do
    fixture = school("OrdinaryCutoffNoMemLock")
    approve(fixture)
    occ = occurrence(fixture)

    ordinary_u = learner(fixture, "ord-cutoff")
    stale_u = learner(fixture, "stale-signer-cutoff")
    phase_cutoff = (START + 8).in_time_zone("UTC")
    tick_now = phase_cutoff - 28.minutes

    ordinary_row = delivery(occ, ordinary_u, state: "planned", next_eligible_at: tick_now - 32.minutes, resolved_cutoff_at: phase_cutoff)
    stale_row = delivery(occ, stale_u, state: "planned", next_eligible_at: tick_now - 32.minutes, resolved_cutoff_at: phase_cutoff)

    refusing_transport = Object.new
    refusing_transport.define_singleton_method(:post!) { |*| raise "must not send" }
    runner = CohortEmails::TickRunner.new(transport: refusing_transport, clock: -> { tick_now }, live_clock: -> { tick_now })

    # 1. Ordinary delivery MUST NOT lock school_memberships, and still opens required_mail_at_cutoff while membership is locked FOR UPDATE.
    ord_membership = SchoolMembership.find_by!(school: fixture.school, user: ordinary_u)
    ord_sqls = nil
    race_transaction do
      ord_membership.lock!("FOR UPDATE")
      worker = in_thread do
        captured = capture_sql do
          assert runner.send(:open_at_cutoff_attention, ordinary_row, tick_hour_end: phase_cutoff)
        end
        captured
      end
      ord_sqls = Timeout.timeout(10) { worker.value }
    end
    assert_empty ord_sqls.grep(/FROM "school_memberships".*FOR /i), "Ordinary cutoff alert must not acquire a membership lock"
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: ordinary_row.id, reason_code: "required_mail_at_cutoff")

    # 2. Stale ordinary in-memory candidate whose DB row concurrently became signer-attributed restarts in strict L4->L5->L6->L11->L12 order.
    stale_snapshot = CohortEmailRecipientDelivery.includes(:occurrence).find(stale_row.id)
    stale_row.update!(dispatch_timing: stale_row.dispatch_timing.merge("signer_invalidated" => true, "signer_review_ineligible" => true))

    lock_tables = []
    restart_sqls = capture_sql do
      assert runner.send(:open_at_cutoff_attention, stale_snapshot, tick_hour_end: phase_cutoff)
    end
    restart_sqls.each do |sql|
      next unless sql.match?(/FOR (?:SHARE|NO KEY UPDATE|UPDATE)/i)

      table = sql[/FROM "(\w+)"/, 1]
      lock_tables << table if table
    end
    # First attempt locked users -> cohorts -> deliveries (no membership after delivery!), exited, then restarted with users -> school_memberships -> cohorts -> deliveries.
    fenced_idx = lock_tables.index("school_memberships")
    assert_not_nil fenced_idx, "Expected restarted transaction to acquire L5 school_memberships lock in #{lock_tables.inspect}"
    assert_equal %w[users school_memberships cohorts cohort_email_recipient_deliveries],
      lock_tables[(fenced_idx - 1)..(fenced_idx + 2)]
    assert_nil stale_row.reload.dispatch_timing["signer_review_ineligible"]
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: stale_row.id, reason_code: "required_mail_at_cutoff")
  end

  test "reapproving a different schedule entry rechecks unchanged scheduled and manual cutoff-only signer rows while preserving progress retry and other rows" do
    fixture = school("UnchangedDifferentEntry")
    add_manual(fixture)
    other_v1 = CohortEmailTemplateVersion.create!(school: fixture.school, template_key: "other_notice", version: 1,
      name: "Other v1", subject: "Other {first_name}", body: "Initial other notice.",
      rules: CohortEmails::TemplateRules.normalize(RULES.merge("signer_role_key" => "school")))
    cfg = CohortEmailConfiguration.find_by!(cohort: fixture.cohort)
    overrides = cfg.sequence_overrides.deep_dup
    overrides.fetch("entries") << { "key" => "other_notice", "template_key" => "other_notice",
      "template_version_id" => other_v1.id, "variant_overrides" => {} }
    cfg.update!(sequence_overrides: overrides)

    # First approval creates rev 1 with welcome (scheduled, signed by program_lead), blockers (manual, signed by school),
    # and other_notice (different entry we will later update via real adopt_template).
    approve(fixture)
    rev_1 = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort)
    entries = rev_1.schedule_snapshot.fetch("entries").index_by { |e| e["sequence_entry_key"] }

    sched_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, schedule_revision: rev_1,
      template_version_id: entries.fetch("welcome").fetch("template_version_id"),
      template_key: "welcome", sequence_entry_key: "welcome", occurrence_key: "entry:welcome",
      source_kind: "fixed_schedule", source_key: "welcome", activation_version: rev_1.activation_version,
      state: "active", anchor_date: START, message_snapshot: entries.fetch("welcome"),
      scheduled_at: NOW.change(min: 0), expires_at: (START + 8).in_time_zone("UTC"),
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)
    manual_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, schedule_revision: rev_1,
      created_by: fixture.signer, template_version_id: entries.fetch("blockers").fetch("template_version_id"),
      template_key: "blockers", sequence_entry_key: "blockers", occurrence_key: "entry:blockers:manual:1",
      source_kind: "manual", source_key: "blockers", activation_version: rev_1.activation_version,
      state: "active", anchor_date: nil, message_snapshot: entries.fetch("blockers"),
      scheduled_at: NOW.change(min: 0), expires_at: (START + 8).in_time_zone("UTC"),
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)

    elig_u = learner(fixture, "ude-elig")
    newly_paused_u = learner(fixture, "ude-newly-paused")
    resumed_u = learner(fixture, "ude-resumed")
    still_paused_u = learner(fixture, "ude-still-paused")
    progress_u = learner(fixture, "ude-progress")
    planned_ctrl_u = learner(fixture, "ude-planned-ctrl")
    auth_ctrl_u = learner(fixture, "ude-auth-ctrl")
    replay_ctrl_u = learner(fixture, "ude-replay-ctrl")
    Enrollment.find_by!(cohort: fixture.cohort, user: resumed_u).update!(status: :paused)
    Enrollment.find_by!(cohort: fixture.cohort, user: still_paused_u).update!(status: :paused)

    sched_elig = delivery(sched_occ, elig_u)
    sched_newly_paused = delivery(sched_occ, newly_paused_u)
    sched_resumed = delivery(sched_occ, resumed_u)
    sched_still_paused = delivery(sched_occ, still_paused_u)

    manual_elig = delivery(manual_occ, elig_u)
    manual_newly_paused = delivery(manual_occ, newly_paused_u)
    manual_resumed = delivery(manual_occ, resumed_u)
    manual_still_paused = delivery(manual_occ, still_paused_u)

    # Signer loses authority (both program_lead signer on welcome AND confirming admin on manual blockers).
    travel_to(NOW) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end

    # First reapproval after signer loss with a Monday-only 09:01-09:10 UTC no-nominal-tick window puts
    # both occurrences back into planned/active while putting signer-review children into no_eligible_tick.
    cfg.update!(send_window_override: { "weekdays" => %w[monday], "start_minute" => 541, "end_minute" => 550 })
    travel_to(NOW + 1.minute) do
      remap(fixture, fixture.backup)
      tl = timeline(fixture, fixture.admin)
      as(fixture.admin, fixture) do |headers|
        post "/api/v1/cohorts/#{fixture.cohort.id}/email_schedule/approve", headers:, as: :json,
          params: { draft_fingerprint: tl.fetch("draft_fingerprint"),
            activation_version: tl.fetch("activation_version"), acknowledge_date_shift_warnings: true }
      end
      assert_response :ok, response.body
    end

    rev_2 = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort)
    assert_equal "planned", sched_occ.reload.state
    assert_equal "active", manual_occ.reload.state
    sched_elig_item = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: sched_elig.id, reason_code: "reapproval_required")
    manual_elig_item = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: manual_elig.id, reason_code: "reapproval_required")
    assert_equal rev_2.id, sched_elig_item.schedule_revision_id
    assert_equal rev_2.id, manual_elig_item.schedule_revision_id
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: sched_newly_paused.id, reason_code: "reapproval_required")
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: manual_newly_paused.id, reason_code: "reapproval_required")
    assert_equal true, sched_resumed.reload.dispatch_timing["signer_review_ineligible"]
    assert_equal true, manual_resumed.reload.dispatch_timing["signer_review_ineligible"]

    # Add sibling controls on the unchanged occurrences (progress_unavailable hold for #823, planned, authorized, replay).
    sched_progress = delivery(sched_occ, progress_u, state: "review_required", reason_code: "progress_unavailable",
      next_eligible_at: nil, resolved_cutoff_at: NOW + 7.days)
    sched_planned_ctrl = delivery(sched_occ, planned_ctrl_u, state: "planned", next_eligible_at: NOW + 1.day, resolved_cutoff_at: NOW + 7.days)
    sched_auth_ctrl = delivery(sched_occ, auth_ctrl_u, state: "authorized", first_attempted_at: NOW - 5.minutes,
      attempt_number: 1, attempt_token: SecureRandom.uuid, attempt_lease_expires_at: NOW + 2.minutes,
      replay_body: '{"to":"auth@example.test"}', replay_deadline_at: NOW + 20.hours, resolved_cutoff_at: NOW + 7.days)
    sched_replay_ctrl = delivery(sched_occ, replay_ctrl_u, state: "retryable_uncertain", ever_ambiguous: true,
      first_attempted_at: NOW - 5.minutes, attempt_number: 1,
      replay_body: '{"to":"replay@example.test"}', replay_deadline_at: NOW + 20.hours, resolved_cutoff_at: NOW + 7.days)
    manual_auth_ctrl = delivery(manual_occ, auth_ctrl_u, state: "authorized", first_attempted_at: NOW - 5.minutes,
      attempt_number: 1, attempt_token: SecureRandom.uuid, attempt_lease_expires_at: NOW + 2.minutes,
      replay_body: '{"to":"mauth@example.test"}', replay_deadline_at: NOW + 20.hours, resolved_cutoff_at: NOW + 7.days)
    ctrl_snapshots = [ sched_planned_ctrl, sched_auth_ctrl, sched_replay_ctrl, manual_auth_ctrl ].to_h do |row|
      [ row.id, row.reload.attributes.slice("state", "reason_code", "next_eligible_at", "replay_body", "attempt_token", "dispatch_timing") ]
    end

    # All-no-change approval is rejected as expected (draft_changed).
    travel_to(NOW + 2.minutes) do
      tl = timeline(fixture, fixture.admin)
      assert_equal false, tl.fetch("can_approve")
      as(fixture.admin, fixture) do |headers|
        post "/api/v1/cohorts/#{fixture.cohort.id}/email_schedule/approve", headers:, as: :json,
          params: { draft_fingerprint: tl.fetch("draft_fingerprint"),
            activation_version: tl.fetch("activation_version"), acknowledge_date_shift_warnings: true }
      end
      assert_response :conflict
      assert_equal "draft_changed", response.parsed_body["code"]
    end

    # Flip eligibility controls and adopt a new version on the DIFFERENT entry (other_notice) through real ScheduleApprover!
    Enrollment.find_by!(cohort: fixture.cohort, user: newly_paused_u).update!(status: :paused)
    Enrollment.find_by!(cohort: fixture.cohort, user: resumed_u).update!(status: :active)
    other_v2 = CohortEmailTemplateVersion.create!(school: fixture.school, template_key: "other_notice", version: 2,
      name: "Other v2", subject: "Updated other {first_name}", body: "Updated body for different entry.",
      rules: CohortEmails::TemplateRules.normalize(RULES.merge("signer_role_key" => "school")))

    travel_to(NOW + 3.minutes) do
      tl = timeline(fixture, fixture.admin)
      as(fixture.admin, fixture) do |headers|
        patch "/api/v1/cohorts/#{fixture.cohort.id}/email_schedule/template", headers:, as: :json,
          params: { draft_fingerprint: tl.fetch("draft_fingerprint"), activation_version: tl.fetch("activation_version"),
            entry_key: "other_notice", template_version_id: other_v2.id }
      end
      assert_response :ok, response.body
      adopted = response.parsed_body
      assert_equal true, adopted.fetch("can_approve")

      as(fixture.admin, fixture) do |headers|
        post "/api/v1/cohorts/#{fixture.cohort.id}/email_schedule/approve", headers:, as: :json,
          params: { draft_fingerprint: adopted.fetch("draft_fingerprint"),
            activation_version: adopted.fetch("activation_version"), acknowledge_date_shift_warnings: true }
      end
      assert_response :ok, response.body
    end

    rev_3 = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort)
    assert_not_equal rev_2.id, rev_3.id

    as(fixture.admin, fixture) { |headers| get "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items", headers: }
    assert_response :ok
    visible_items = response.parsed_body.fetch("items")
    visible_delivery_ids = visible_items.filter_map { |item| item["delivery_id"] }

    # Both scheduled AND manual unchanged subjects rechecked their cutoff-only signer rows:
    [ [ sched_elig, sched_elig_item, sched_newly_paused, sched_resumed, sched_still_paused ],
      [ manual_elig, manual_elig_item, manual_newly_paused, manual_resumed, manual_still_paused ] ].each do |elig_r, elig_item, paused_r, resumed_r, still_r|
      [ elig_r, paused_r, resumed_r, still_r ].each do |row|
        assert_equal [ "review_required", "no_eligible_tick", nil ], row.reload.values_at(:state, :reason_code, :next_eligible_at)
      end
      # Eligible retained item stays deduplicated and rebinds to rev_3.
      assert_equal [ elig_item.id ], CohortEmailAttentionItem.open.where(recipient_delivery_id: elig_r.id, reason_code: "reapproval_required").ids
      assert_equal rev_3.id, elig_item.reload.schedule_revision_id
      assert_includes visible_delivery_ids, elig_r.id

      # Newly paused learner is now hidden with prior item closed and zero visible history.
      assert_equal true, paused_r.dispatch_timing["signer_review_ineligible"]
      assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: paused_r.id)
      assert_not_includes visible_delivery_ids, paused_r.id

      # Resumed learner clears hide flag and exposes open reapproval_required item bound to rev_3.
      assert_nil resumed_r.dispatch_timing["signer_review_ineligible"]
      resumed_item = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: resumed_r.id, reason_code: "reapproval_required")
      assert_equal rev_3.id, resumed_item.schedule_revision_id
      assert_includes visible_delivery_ids, resumed_r.id

      # Still-paused control stays hidden.
      assert_equal true, still_r.dispatch_timing["signer_review_ineligible"]
      assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: still_r.id)
      assert_not_includes visible_delivery_ids, still_r.id
    end

    # #823 progress hold on unchanged scheduled occurrence recovered; planned/auth/replay siblings untouched.
    assert_equal [ "planned", nil ], sched_progress.reload.values_at(:state, :reason_code)
    [ sched_planned_ctrl, sched_auth_ctrl, sched_replay_ctrl, manual_auth_ctrl ].each do |row|
      assert_equal ctrl_snapshots.fetch(row.id),
        row.reload.attributes.slice("state", "reason_code", "next_eligible_at", "replay_body", "attempt_token", "dispatch_timing")
    end
  end

  test "plan-state review_required from adopting a first_enrollment template gates signer delivery attention by fenced eligibility and hides ineligible controls" do
    fixture = school("PlanStateReviewGate")
    approve(fixture)
    occ = occurrence(fixture)

    elig_u = learner(fixture, "psrg-elig")
    paused_u = learner(fixture, "psrg-paused")
    dropped_u = learner(fixture, "psrg-dropped")
    resumed_u = learner(fixture, "psrg-resumed")
    excluded_u = learner(fixture, "psrg-excluded")
    Enrollment.find_by!(cohort: fixture.cohort, user: resumed_u).update!(status: :paused)

    elig_row = delivery(occ, elig_u)
    paused_row = delivery(occ, paused_u)
    dropped_row = delivery(occ, dropped_u)
    resumed_row = delivery(occ, resumed_u)
    excluded_row = delivery(occ, excluded_u)

    # Signer loses authority: active controls receive open signer_needs_reassignment items; paused resumed_u is hidden.
    travel_to(NOW) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end
    [ elig_row, paused_row, dropped_row, excluded_row ].each do |row|
      assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: row.id, reason_code: "signer_needs_reassignment")
    end
    assert_equal true, resumed_row.reload.dispatch_timing["signer_review_ineligible"]

    # Change learner eligibility before adopting a same-key first_enrollment template in place of fixed date.
    Enrollment.find_by!(cohort: fixture.cohort, user: paused_u).update!(status: :paused)
    Enrollment.find_by!(cohort: fixture.cohort, user: dropped_u).update!(status: :dropped)
    Enrollment.find_by!(cohort: fixture.cohort, user: resumed_u).update!(status: :active)
    DataDeletionRequest.create!(user: excluded_u, status: :pending)

    first_enroll_rules = CohortEmails::TemplateRules.normalize(RULES.merge(
      "trigger" => { "kind" => "first_enrollment" },
      "validity" => { "kind" => "first_eligible_day" },
      "category" => "required_logistics"
    ))
    welcome_v2 = CohortEmailTemplateVersion.create!(school: fixture.school, template_key: "welcome", version: 2,
      name: "Welcome on enrollment", subject: "Welcome {first_name}", body: "Hello {first_name} from {sender_name}.",
      rules: first_enroll_rules)

    # Full production approval path: remap -> adopt_template -> approve.
    travel_to(NOW + 2.minutes) do
      remap(fixture, fixture.backup)
      tl = timeline(fixture, fixture.admin)
      as(fixture.admin, fixture) do |headers|
        patch "/api/v1/cohorts/#{fixture.cohort.id}/email_schedule/template", headers:, as: :json,
          params: { draft_fingerprint: tl.fetch("draft_fingerprint"), activation_version: tl.fetch("activation_version"),
            entry_key: "welcome", template_version_id: welcome_v2.id }
      end
      assert_response :ok, response.body
      adopted = response.parsed_body

      as(fixture.admin, fixture) do |headers|
        post "/api/v1/cohorts/#{fixture.cohort.id}/email_schedule/approve", headers:, as: :json,
          params: { draft_fingerprint: adopted.fetch("draft_fingerprint"),
            activation_version: adopted.fetch("activation_version"), acknowledge_date_shift_warnings: true }
      end
      assert_response :ok, response.body
    end

    rev_2 = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort)
    assert_equal "review_required", occ.reload.state

    # Occurrence-level non-identifying review item is kept.
    occ_item = CohortEmailAttentionItem.open.find_by!(occurrence_id: occ.id, recipient_delivery_id: nil, reason_code: "reapproval_required")
    assert_equal rev_2.id, occ_item.schedule_revision_id

    as(fixture.admin, fixture) { |headers| get "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items", headers: }
    assert_response :ok
    all_items = response.parsed_body.fetch("items")
    visible_delivery_ids = all_items.filter_map { |item| item["delivery_id"] }
    assert_includes all_items.map { |item| item["id"] }, occ_item.id

    # Eligible & resumed controls get visible reapproval_required delivery items bound to rev_2; prior signer items closed.
    [ elig_row, resumed_row ].each do |row|
      assert_equal [ "review_required", "schedule_entry_invalid", nil ], row.reload.values_at(:state, :reason_code, :next_eligible_at)
      assert_nil row.dispatch_timing["signer_review_ineligible"]
      assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: row.id, reason_code: "signer_needs_reassignment")
      item = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: row.id, reason_code: "reapproval_required")
      assert_equal rev_2.id, item.schedule_revision_id
      assert_includes visible_delivery_ids, row.id
    end

    # Paused & dropped learners close prior named items, mark hidden, and expose ZERO items (open or resolved).
    [ paused_row, dropped_row ].each do |row|
      assert_equal [ "review_required", "schedule_entry_invalid", nil ], row.reload.values_at(:state, :reason_code, :next_eligible_at)
      assert_equal true, row.dispatch_timing["signer_review_ineligible"]
      assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: row.id)
      assert_not_includes visible_delivery_ids, row.id
    end

    # Excluded deletion-request learner has prior items closed and zero visible items.
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: excluded_row.id)
    assert_not_includes visible_delivery_ids, excluded_row.id

    # Paused-only occurrence retains non-identifying occurrence-level review while exposing zero delivery-level items.
    paused_only = school("PlanStatePausedOnly")
    approve(paused_only)
    po_occ = occurrence(paused_only)
    po_learner = learner(paused_only, "po-paused")
    po_row = delivery(po_occ, po_learner)
    travel_to(NOW) do
      as(paused_only.admin, paused_only) { |headers| delete "/api/v1/users/#{paused_only.signer.id}", headers: }
      assert_response :ok
    end
    Enrollment.find_by!(cohort: paused_only.cohort, user: po_learner).update!(status: :paused)
    po_v2 = CohortEmailTemplateVersion.create!(school: paused_only.school, template_key: "welcome", version: 2,
      name: "Welcome event", subject: "Welcome {first_name}", body: "Hello {first_name} from {sender_name}.",
      rules: first_enroll_rules)
    travel_to(NOW + 2.minutes) do
      remap(paused_only, paused_only.backup)
      tl = timeline(paused_only, paused_only.admin)
      as(paused_only.admin, paused_only) do |headers|
        patch "/api/v1/cohorts/#{paused_only.cohort.id}/email_schedule/template", headers:, as: :json,
          params: { draft_fingerprint: tl.fetch("draft_fingerprint"), activation_version: tl.fetch("activation_version"),
            entry_key: "welcome", template_version_id: po_v2.id }
        assert_response :ok
        adopted = response.parsed_body
        post "/api/v1/cohorts/#{paused_only.cohort.id}/email_schedule/approve", headers:, as: :json,
          params: { draft_fingerprint: adopted.fetch("draft_fingerprint"),
            activation_version: adopted.fetch("activation_version"), acknowledge_date_shift_warnings: true }
        assert_response :ok
      end
    end
    assert_equal true, po_row.reload.dispatch_timing["signer_review_ineligible"]
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: po_row.id)
    po_occ_item = CohortEmailAttentionItem.open.find_by!(occurrence_id: po_occ.id, recipient_delivery_id: nil, reason_code: "reapproval_required")
    as(paused_only.admin, paused_only) { |headers| get "/api/v1/cohorts/#{paused_only.cohort.id}/email_attention_items", headers: }
    assert_response :ok
    po_items = response.parsed_body.fetch("items")
    assert_empty po_items.filter_map { |item| item["delivery_id"] }
    assert po_items.any? { |item| item["id"] == po_occ_item.id && item["delivery_id"].nil? && item["reason_code"] == "reapproval_required" }

    # Already-reapproved planned signer-attributed delivery whose learner later pauses before adopting
    # a first_enrollment template is also gated and hidden; hard-private-only occurrence suppresses occurrence alert.
    reapp_plan = school("PlanStateAfterReapprove")
    approve(reapp_plan)
    rp_occ = occurrence(reapp_plan)
    rp_paused = learner(reapp_plan, "rp-paused")
    rp_row = delivery(rp_occ, rp_paused)
    travel_to(NOW) do
      as(reapp_plan.admin, reapp_plan) { |headers| delete "/api/v1/users/#{reapp_plan.signer.id}", headers: }
      assert_response :ok
    end
    travel_to(NOW + 1.minute) do
      remap(reapp_plan, reapp_plan.backup)
      approve(reapp_plan)
    end
    assert_equal [ "planned", true ], [ rp_row.reload.state, rp_row.dispatch_timing["signer_invalidated"] ]
    Enrollment.find_by!(cohort: reapp_plan.cohort, user: rp_paused).update!(status: :paused)
    rp_v2 = CohortEmailTemplateVersion.create!(school: reapp_plan.school, template_key: "welcome", version: 2,
      name: "Welcome event", subject: "Welcome {first_name}", body: "Hello {first_name} from {sender_name}.",
      rules: first_enroll_rules)
    travel_to(NOW + 2.minutes) do
      tl = timeline(reapp_plan, reapp_plan.admin)
      as(reapp_plan.admin, reapp_plan) do |headers|
        patch "/api/v1/cohorts/#{reapp_plan.cohort.id}/email_schedule/template", headers:, as: :json,
          params: { draft_fingerprint: tl.fetch("draft_fingerprint"), activation_version: tl.fetch("activation_version"),
            entry_key: "welcome", template_version_id: rp_v2.id }
        assert_response :ok
        adopted = response.parsed_body
        post "/api/v1/cohorts/#{reapp_plan.cohort.id}/email_schedule/approve", headers:, as: :json,
          params: { draft_fingerprint: adopted.fetch("draft_fingerprint"),
            activation_version: adopted.fetch("activation_version"), acknowledge_date_shift_warnings: true }
        assert_response :ok
      end
    end
    assert_equal [ "review_required", "schedule_entry_invalid" ], rp_row.reload.values_at(:state, :reason_code)
    assert_equal true, rp_row.dispatch_timing["signer_review_ineligible"]
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: rp_row.id)
    assert CohortEmailAttentionItem.open.exists?(occurrence_id: rp_occ.id, recipient_delivery_id: nil, reason_code: "reapproval_required")

    # Hard-private-only occurrence (only DataDeletionRequest learner) keeps occurrence-level review suppressed.
    priv_only = school("PlanStatePrivateOnly")
    approve(priv_only)
    priv_occ = occurrence(priv_only)
    priv_learner = learner(priv_only, "priv-excluded")
    delivery(priv_occ, priv_learner)
    travel_to(NOW) do
      as(priv_only.admin, priv_only) { |headers| delete "/api/v1/users/#{priv_only.signer.id}", headers: }
      assert_response :ok
    end
    DataDeletionRequest.create!(user: priv_learner, status: :pending)
    priv_v2 = CohortEmailTemplateVersion.create!(school: priv_only.school, template_key: "welcome", version: 2,
      name: "Welcome event", subject: "Welcome {first_name}", body: "Hello {first_name} from {sender_name}.",
      rules: first_enroll_rules)
    travel_to(NOW + 2.minutes) do
      remap(priv_only, priv_only.backup)
      tl = timeline(priv_only, priv_only.admin)
      as(priv_only.admin, priv_only) do |headers|
        patch "/api/v1/cohorts/#{priv_only.cohort.id}/email_schedule/template", headers:, as: :json,
          params: { draft_fingerprint: tl.fetch("draft_fingerprint"), activation_version: tl.fetch("activation_version"),
            entry_key: "welcome", template_version_id: priv_v2.id }
        assert_response :ok
        adopted = response.parsed_body
        post "/api/v1/cohorts/#{priv_only.cohort.id}/email_schedule/approve", headers:, as: :json,
          params: { draft_fingerprint: adopted.fetch("draft_fingerprint"),
            activation_version: adopted.fetch("activation_version"), acknowledge_date_shift_warnings: true }
        assert_response :ok
      end
    end
    assert_empty CohortEmailAttentionItem.open.where(occurrence_id: priv_occ.id)
  end

  test "maintenance recheck selects directly by marker predicate across 12020 markerless future rows in one quiet probe and immediately picks up late markers behind former scan position" do
    future_rules = CohortEmails::TemplateRules.normalize(RULES.merge(
      "trigger" => { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 10 },
      "validity" => { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 15 }
    ))
    fixture = school("DirectMarkerRecheck", rules: future_rules)
    approve(fixture)
    setting = SchoolSetting.find_by!(school_id: fixture.school.id)

    # 1. Populate large terminal history (1,600 rows across 80 expired/completed parents) PLUS
    #    12,020 markerless future ordinary deliveries (matching lead's f24 backlog reproduction).
    hist_users = 20.times.map { |i| learner(fixture, "dmr-u-#{i}") }
    hist_occ_rows = 80.times.map do |i|
      {
        school_id: fixture.school.id, cohort_id: fixture.cohort.id, created_by_id: fixture.admin.id,
        template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY,
        occurrence_key: "one_off:dmr-hist-#{i}", source_kind: "manual", source_key: "one_off:dmr-hist-#{i}",
        activation_version: setting.cohort_email_activation_version,
        state: i < 40 ? "review_required" : "completed",
        anchor_date: START - 30.days,
        scheduled_at: NOW - (30 + i).days, expires_at: NOW - (20 + i).days,
        message_snapshot: ad_hoc_snapshot(fixture, category: "required_logistics"),
        created_at: NOW - 40.days, updated_at: NOW - 40.days
      }
    end
    inserted_hist_occs = CohortEmailOccurrence.insert_all!(hist_occ_rows, returning: %w[id])
    terminal_states = %w[accepted expired cancelled skipped]
    terminal_rows = inserted_hist_occs.rows.map(&:first).each_with_index.flat_map do |occ_id, idx|
      hist_users.each_with_index.map do |user, j|
        {
          school_id: fixture.school.id, occurrence_id: occ_id, recipient_user_id: user.id,
          recipient_key: "dmr-hist:#{idx}:#{j}",
          state: terminal_states[(idx + j) % terminal_states.size],
          reason_code: "cutoff_expired",
          resolved_cutoff_at: NOW - (15 + j).days,
          settled_at: NOW - (15 + j).days,
          dispatch_timing: TIMING,
          created_at: NOW - 35.days, updated_at: NOW - 15.days
        }
      end
    end
    CohortEmailRecipientDelivery.insert_all!(terminal_rows)

    future_occ_rows = 601.times.map do |i|
      {
        school_id: fixture.school.id, cohort_id: fixture.cohort.id, created_by_id: fixture.admin.id,
        template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY,
        occurrence_key: "one_off:dmr-future-#{i}", source_kind: "manual", source_key: "one_off:dmr-future-#{i}",
        activation_version: setting.cohort_email_activation_version,
        state: "completed",
        anchor_date: START - 5.days, scheduled_at: NOW - 5.days, expires_at: NOW + 7.days,
        message_snapshot: ad_hoc_snapshot(fixture, category: "required_logistics"),
        created_at: NOW - 5.days, updated_at: NOW - 5.days
      }
    end
    future_occ_ids = CohortEmailOccurrence.insert_all!(future_occ_rows, returning: %w[id]).rows.map(&:first)
    completed_parent = CohortEmailOccurrence.find(future_occ_ids.last)
    future_rows = []
    future_occ_ids.each_with_index do |occ_id, occ_idx|
      hist_users.each_with_index do |user, u_idx|
        row_idx = (occ_idx * hist_users.size) + u_idx
        future_rows << {
          school_id: fixture.school.id, occurrence_id: occ_id, recipient_user_id: user.id,
          recipient_key: "dmr-future:#{occ_idx}:#{u_idx}",
          state: "planned", reason_code: nil,
          next_eligible_at: NOW + 6.days,
          resolved_cutoff_at: NOW + 2.days + row_idx.seconds,
          dispatch_timing: TIMING,
          created_at: NOW, updated_at: NOW
        }
      end
    end
    assert_equal 12_020, future_rows.size
    future_rows.each_slice(3_000) { |slice| CohortEmailRecipientDelivery.insert_all!(slice) }
    ActiveRecord::Base.connection.execute("ANALYZE cohort_email_occurrences, cohort_email_recipient_deliveries")

    # 2. With 12,020 markerless future ordinary deliveries + 1,600 terminal rows and ZERO pending markers:
    #    MaintenancePass executes ONE quiet probe query with the agreed planner-visible literal predicate
    #    before ORDER BY/LIMIT, returns 0 rechecks and more: false, and TickRunner completes in 1 pass
    #    with zero false backlog (without requiring any extra partial index).
    mp = CohortEmails::MaintenancePass.new(clock: -> { NOW }, live_clock: -> { NOW })
    probe_sqls = []
    probe_cb = ->(*, payload) { probe_sqls << payload[:sql] if payload[:sql].include?("cohort_email_") }
    quiet_res = ActiveSupport::Notifications.subscribed(probe_cb, "sql.active_record") do
      mp.call(school_id: fixture.school.id)
    end
    assert_equal({ expired: 0, rechecked: 0, processed: 0, more: false }, quiet_res)
    assert_equal 1, probe_sqls.size, "12,020 markerless future rows must run exactly 1 quiet probe query"
    assert_empty probe_sqls.grep(/cohort_email_occurrences/i)
    assert_includes probe_sqls.sole, CohortEmails::MaintenancePass::RECHECK_PREDICATE_SQL
    assert_match(
      /#{Regexp.escape(CohortEmails::MaintenancePass::RECHECK_PREDICATE_SQL)} AND resolved_cutoff_at > .*?ORDER BY resolved_cutoff_at ASC, id ASC LIMIT 51/,
      probe_sqls.sole
    )

    prev_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    begin
      ENV["ACTIVE_SCHOOL_SLUGS"] = fixture.school.slug
      runner = CohortEmails::TickRunner.new(transport: refusing_transport, clock: -> { NOW }, live_clock: -> { NOW },
        monotonic: -> { 0.0 }, sleeper: ->(*) { })
      tick_summary = runner.call
      assert_equal 1, tick_summary[:passes], "12,020 markerless future rows must complete in 1 TickRunner pass without false backlog"
      assert_equal false, tick_summary[:backlog_remaining]
      assert_equal 0, tick_summary[:expired]
      assert_not tick_summary.key?(:maintenance_continuations)
    ensure
      ENV["ACTIVE_SCHOOL_SLUGS"] = prev_slugs
    end

    # 3. Completed parent holding a pending recheck row behind all 12,020 markerless future rows
    #    is immediately selected and settled in a single pass with no saved cursor.
    completed_u = learner(fixture, "dmr-completed-resumed")
    completed_recheck = delivery(completed_parent, completed_u, state: "review_required", reason_code: "signer_needs_reassignment",
      resolved_cutoff_at: NOW + 6.days,
      dispatch_timing: TIMING.merge("signer_invalidated" => true, "signer_review_ineligible" => true, "signer_review_recheck" => true))

    single_pass = mp.call(school_id: fixture.school.id)
    assert_equal 1, single_pass[:rechecked]
    assert_equal false, single_pass[:more]
    assert_equal "completed", completed_parent.reload.state
    assert_nil completed_recheck.reload.dispatch_timing["signer_review_recheck"]
    assert_nil completed_recheck.dispatch_timing["signer_review_ineligible"]
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: completed_recheck.id, reason_code: "signer_needs_reassignment")

    # 4. Regression: a late marker appearing behind the old cursor position (earlier resolved_cutoff_at AND
    #    earlier id than the rows already settled in pass 1) is immediately selected on pass 2 without
    #    requiring any new index. Also verify bounded settlement cap and full-page lock non-starvation.
    late_u = learner(fixture, "dmr-late-behind")
    late_row = delivery(completed_parent, late_u, state: "review_required", reason_code: "signer_needs_reassignment",
      resolved_cutoff_at: NOW + 1.day,
      dispatch_timing: TIMING.merge("signer_invalidated" => true, "signer_review_ineligible" => true))

    ordered_users = 4.times.map { |i| learner(fixture, "dmr-ord-#{i}") }
    ordered_rows = ordered_users.each_with_index.map do |u, idx|
      delivery(completed_parent, u, state: "review_required", reason_code: "signer_needs_reassignment",
        resolved_cutoff_at: NOW + (3 + idx).days,
        dispatch_timing: TIMING.merge("signer_invalidated" => true, "signer_review_ineligible" => true, "signer_review_recheck" => true))
    end
    assert_operator late_row.id, :<, ordered_rows.first.id

    original_cap = CohortEmails::MaintenancePass::MAX_RECHECK_SETTLEMENTS
    CohortEmails::MaintenancePass.send(:remove_const, :MAX_RECHECK_SETTLEMENTS)
    CohortEmails::MaintenancePass.const_set(:MAX_RECHECK_SETTLEMENTS, 2)
    begin
      # Pass 1 settles ordered_rows[0..1] (hitting cap 2) and leaves ordered_rows[2..3] pending.
      pass1 = mp.call(school_id: fixture.school.id)
      assert_equal 2, pass1[:rechecked]
      assert_equal true, pass1[:more]
      assert_nil ordered_rows[0].reload.dispatch_timing["signer_review_recheck"]
      assert_nil ordered_rows[1].reload.dispatch_timing["signer_review_recheck"]
      assert_equal true, ordered_rows[2].reload.dispatch_timing["signer_review_recheck"]
      assert_equal true, ordered_rows[3].reload.dispatch_timing["signer_review_recheck"]

      # Now late_row gains signer_review_recheck = true STRICTLY BEHIND pass 1's former cursor position.
      late_row.update!(dispatch_timing: late_row.dispatch_timing.merge("signer_review_recheck" => true))

      # Pass 2 starts directly from the marker predicate and MUST immediately pick up late_row first
      # (plus ordered_rows[2]), while ordered_rows[3] waits for pass 3.
      pass2 = mp.call(school_id: fixture.school.id)
      assert_equal 2, pass2[:rechecked]
      assert_equal true, pass2[:more]
      assert_nil late_row.reload.dispatch_timing["signer_review_recheck"], "Late marker behind old cursor position must be picked up immediately"
      assert_nil late_row.dispatch_timing["signer_review_ineligible"]
      assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: late_row.id, reason_code: "signer_needs_reassignment")
      assert_nil ordered_rows[2].reload.dispatch_timing["signer_review_recheck"]
      assert_equal true, ordered_rows[3].reload.dispatch_timing["signer_review_recheck"]

      # Pass 3 settles ordered_rows[3] and finishes cleanly.
      pass3 = mp.call(school_id: fixture.school.id)
      assert_equal 1, pass3[:rechecked]
      assert_equal false, pass3[:more]
      assert_nil ordered_rows[3].reload.dispatch_timing["signer_review_recheck"]

      # Whole-page lock non-starvation: lock both rows of the 2-row first page so in-pass exclusion
      # advances to page 2 and settles the unlocked 3rd row in the same pass without saving a cursor.
      lock_rows = 3.times.map do |i|
        u = learner(fixture, "dmr-lock-#{i}")
        delivery(completed_parent, u, state: "review_required", reason_code: "signer_needs_reassignment",
          resolved_cutoff_at: NOW + (4 + i).days,
          dispatch_timing: TIMING.merge("signer_invalidated" => true, "signer_review_ineligible" => true, "signer_review_recheck" => true))
      end
      locked_pass = nil
      race_transaction do
        CohortEmailRecipientDelivery.where(id: [ lock_rows[0].id, lock_rows[1].id ]).order(:id).lock("FOR UPDATE").load
        worker = in_thread { mp.call(school_id: fixture.school.id) }
        locked_pass = Timeout.timeout(10) { worker.value }
      end
      assert_equal 1, locked_pass[:rechecked]
      assert_equal true, locked_pass[:more]
      assert_equal true, lock_rows[0].reload.dispatch_timing["signer_review_recheck"]
      assert_equal true, lock_rows[1].reload.dispatch_timing["signer_review_recheck"]
      assert_nil lock_rows[2].reload.dispatch_timing["signer_review_recheck"]

      # After locks release, the next pass settles both previously locked rows and finishes cleanly.
      final_pass = mp.call(school_id: fixture.school.id)
      assert_equal 2, final_pass[:rechecked]
      assert_equal false, final_pass[:more]
      assert_nil lock_rows[0].reload.dispatch_timing["signer_review_recheck"]
      assert_nil lock_rows[1].reload.dispatch_timing["signer_review_recheck"]
    ensure
      CohortEmails::MaintenancePass.send(:remove_const, :MAX_RECHECK_SETTLEMENTS)
      CohortEmails::MaintenancePass.const_set(:MAX_RECHECK_SETTLEMENTS, original_cap)
    end
  end

  test "ScheduleReconciler uses one governing approval in evaluate_fenced_signer_review so optional learner event or fixed to required replacement keeps active learner unalerted while genuine controls alert" do
    optional_student_event_rules = CohortEmails::TemplateRules.normalize(RULES.merge(
      "trigger" => { "kind" => "first_enrollment" },
      "validity" => { "kind" => "first_eligible_day" },
      "category" => "optional",
      "audience" => { "students" => true, "staff" => false, "include_pending_students" => false }
    ))
    optional_student_fixed_rules = CohortEmails::TemplateRules.normalize(RULES.merge(
      "category" => "optional",
      "audience" => { "students" => true, "staff" => false, "include_pending_students" => false }
    ))
    required_staff_fixed_rules = CohortEmails::TemplateRules.normalize(RULES.merge(
      "category" => "required_logistics",
      "audience" => { "students" => false, "staff" => true, "include_pending_students" => false }
    ))
    required_student_event_rules = CohortEmails::TemplateRules.normalize(RULES.merge(
      "trigger" => { "kind" => "first_enrollment" },
      "validity" => { "kind" => "first_eligible_day" },
      "category" => "required_logistics",
      "audience" => { "students" => true, "staff" => false, "include_pending_students" => false }
    ))

    # 1. Optional learner event occurrence (first_enrollment) -> replaced by supported required staff-only fixed template.
    #    The frozen occurrence remains optional learner; active learner stays unalerted while paused learner is hidden.
    fixture = school("OptEventToReqStaffFixed", rules: optional_student_event_rules)
    approve(fixture)
    rev_1 = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort)
    entry_1 = rev_1.schedule_snapshot.fetch("entries").sole
    active_u = learner(fixture, "orsi-active")
    paused_u = learner(fixture, "orsi-paused")
    key_ring = CohortEmails::RecipientKey.from_env
    trigger_event = CohortEmailTriggerEvent.create!(
      school_id: fixture.school.id, cohort_id: fixture.cohort.id, recipient_user_id: active_u.id,
      recipient_key: key_ring.current_for(school_id: fixture.school.id, user_id: active_u.id),
      kind: "first_enrollment", source_key: "enroll:#{active_u.id}", occurred_at: NOW - 1.hour,
      capture_seq: Cohort.transaction { CohortEmails::OrderSequence.next_value }, planned: true, planned_revision: rev_1.revision,
      planned_through_entry_key: "welcome"
    )
    occ = CohortEmailOccurrence.create!(
      school: fixture.school, cohort: fixture.cohort, schedule_revision: rev_1,
      template_version_id: entry_1.fetch("template_version_id"), template_key: "welcome",
      sequence_entry_key: "welcome", occurrence_key: "entry:welcome:trigger:#{trigger_event.id}",
      source_kind: "event_trigger", source_key: "welcome", activation_version: rev_1.activation_version,
      state: "active", anchor_date: nil, message_snapshot: entry_1,
      scheduled_at: trigger_event.occurred_at, expires_at: NOW + 7.days,
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW
    )
    active_row = delivery(occ, active_u)
    paused_row = delivery(occ, paused_u)

    travel_to(NOW) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: [ active_row.id, paused_row.id ])

    Enrollment.find_by!(cohort: fixture.cohort, user: paused_u).update!(status: :paused)
    staff_fixed_v2 = CohortEmailTemplateVersion.create!(school: fixture.school, template_key: "welcome", version: 2,
      name: "Required staff fixed", subject: "Staff alert {first_name}", body: "Hello {first_name} from {sender_name}.",
      rules: required_staff_fixed_rules)

    travel_to(NOW + 2.minutes) do
      remap(fixture, fixture.backup)
      tl = timeline(fixture, fixture.admin)
      as(fixture.admin, fixture) do |headers|
        patch "/api/v1/cohorts/#{fixture.cohort.id}/email_schedule/template", headers:, as: :json,
          params: { draft_fingerprint: tl.fetch("draft_fingerprint"), activation_version: tl.fetch("activation_version"),
            entry_key: "welcome", template_version_id: staff_fixed_v2.id }
        assert_response :ok, response.body
        adopted = response.parsed_body
        post "/api/v1/cohorts/#{fixture.cohort.id}/email_schedule/approve", headers:, as: :json,
          params: { draft_fingerprint: adopted.fetch("draft_fingerprint"),
            activation_version: adopted.fetch("activation_version"), acknowledge_date_shift_warnings: true }
        assert_response :ok, response.body
      end
    end

    assert_equal "review_required", occ.reload.state
    assert_equal "optional", occ.message_snapshot.dig("rules", "category")
    assert_equal [ "review_required", "schedule_entry_invalid", nil ], active_row.reload.values_at(:state, :reason_code, :next_eligible_at)
    assert_nil active_row.dispatch_timing["signer_review_ineligible"]
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: active_row.id),
      "Active learner on frozen optional learner occurrence must stay unalerted when replacement template is required staff-only"

    assert_equal [ "review_required", "schedule_entry_invalid", nil ], paused_row.reload.values_at(:state, :reason_code, :next_eligible_at)
    assert_equal true, paused_row.dispatch_timing["signer_review_ineligible"]
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: paused_row.id)

    occ_item = CohortEmailAttentionItem.open.find_by!(occurrence_id: occ.id, recipient_delivery_id: nil, reason_code: "reapproval_required")
    as(fixture.admin, fixture) { |headers| get "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items", headers: }
    assert_response :ok
    items = response.parsed_body.fetch("items")
    assert_empty items.filter_map { |item| item["delivery_id"] }
    assert_includes items.map { |item| item["id"] }, occ_item.id

    # 2. Optional learner fixed occurrence -> replaced by supported required learner first_enrollment event template.
    #    Frozen occurrence remains optional learner; active learner stays unalerted while paused learner is hidden.
    opt_fixed = school("OptFixedToReqEvent", rules: optional_student_fixed_rules)
    approve(opt_fixed)
    of_occ = occurrence(opt_fixed)
    of_active_u = learner(opt_fixed, "of-active")
    of_paused_u = learner(opt_fixed, "of-paused")
    of_active_row = delivery(of_occ, of_active_u)
    of_paused_row = delivery(of_occ, of_paused_u)
    travel_to(NOW) do
      as(opt_fixed.admin, opt_fixed) { |headers| delete "/api/v1/users/#{opt_fixed.signer.id}", headers: }
      assert_response :ok
    end
    Enrollment.find_by!(cohort: opt_fixed.cohort, user: of_paused_u).update!(status: :paused)
    of_v2 = CohortEmailTemplateVersion.create!(school: opt_fixed.school, template_key: "welcome", version: 2,
      name: "Required student on enrollment", subject: "Welcome {first_name}", body: "Hello {first_name} from {sender_name}.",
      rules: required_student_event_rules)
    travel_to(NOW + 2.minutes) do
      remap(opt_fixed, opt_fixed.backup)
      tl = timeline(opt_fixed, opt_fixed.admin)
      as(opt_fixed.admin, opt_fixed) do |headers|
        patch "/api/v1/cohorts/#{opt_fixed.cohort.id}/email_schedule/template", headers:, as: :json,
          params: { draft_fingerprint: tl.fetch("draft_fingerprint"), activation_version: tl.fetch("activation_version"),
            entry_key: "welcome", template_version_id: of_v2.id }
        assert_response :ok, response.body
        adopted = response.parsed_body
        post "/api/v1/cohorts/#{opt_fixed.cohort.id}/email_schedule/approve", headers:, as: :json,
          params: { draft_fingerprint: adopted.fetch("draft_fingerprint"),
            activation_version: adopted.fetch("activation_version"), acknowledge_date_shift_warnings: true }
        assert_response :ok, response.body
      end
    end
    assert_equal [ "review_required", "schedule_entry_invalid", nil ], of_active_row.reload.values_at(:state, :reason_code, :next_eligible_at)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: of_active_row.id)
    assert_equal true, of_paused_row.reload.dispatch_timing["signer_review_ineligible"]
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: of_paused_row.id)

    # 3. Eligible genuine controls:
    #    (a) Required learner event occurrence -> replaced by supported required staff-only fixed template:
    #        frozen occurrence is required learner, so active learner gets visible alert while paused learner hides.
    req_event_ctrl = school("ReqEventCtrl", rules: required_student_event_rules)
    approve(req_event_ctrl)
    re_rev = CohortEmailScheduleRevision.active.find_by!(cohort: req_event_ctrl.cohort)
    re_entry = re_rev.schedule_snapshot.fetch("entries").sole
    re_active_u = learner(req_event_ctrl, "re-active")
    re_paused_u = learner(req_event_ctrl, "re-paused")
    re_event = CohortEmailTriggerEvent.create!(
      school_id: req_event_ctrl.school.id, cohort_id: req_event_ctrl.cohort.id, recipient_user_id: re_active_u.id,
      recipient_key: key_ring.current_for(school_id: req_event_ctrl.school.id, user_id: re_active_u.id),
      kind: "first_enrollment", source_key: "enroll:#{re_active_u.id}", occurred_at: NOW - 1.hour,
      capture_seq: Cohort.transaction { CohortEmails::OrderSequence.next_value }, planned: true, planned_revision: re_rev.revision,
      planned_through_entry_key: "welcome"
    )
    re_occ = CohortEmailOccurrence.create!(
      school: req_event_ctrl.school, cohort: req_event_ctrl.cohort, schedule_revision: re_rev,
      template_version_id: re_entry.fetch("template_version_id"), template_key: "welcome",
      sequence_entry_key: "welcome", occurrence_key: "entry:welcome:trigger:#{re_event.id}",
      source_kind: "event_trigger", source_key: "welcome", activation_version: re_rev.activation_version,
      state: "active", anchor_date: nil, message_snapshot: re_entry,
      scheduled_at: re_event.occurred_at, expires_at: NOW + 7.days,
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW
    )
    re_active_row = delivery(re_occ, re_active_u)
    re_paused_row = delivery(re_occ, re_paused_u)
    travel_to(NOW) do
      as(req_event_ctrl.admin, req_event_ctrl) { |headers| delete "/api/v1/users/#{req_event_ctrl.signer.id}", headers: }
      assert_response :ok
    end
    Enrollment.find_by!(cohort: req_event_ctrl.cohort, user: re_paused_u).update!(status: :paused)
    re_v2 = CohortEmailTemplateVersion.create!(school: req_event_ctrl.school, template_key: "welcome", version: 2,
      name: "Required staff fixed", subject: "Staff {first_name}", body: "Hello {first_name} from {sender_name}.",
      rules: required_staff_fixed_rules)
    travel_to(NOW + 2.minutes) do
      remap(req_event_ctrl, req_event_ctrl.backup)
      tl = timeline(req_event_ctrl, req_event_ctrl.admin)
      as(req_event_ctrl.admin, req_event_ctrl) do |headers|
        patch "/api/v1/cohorts/#{req_event_ctrl.cohort.id}/email_schedule/template", headers:, as: :json,
          params: { draft_fingerprint: tl.fetch("draft_fingerprint"), activation_version: tl.fetch("activation_version"),
            entry_key: "welcome", template_version_id: re_v2.id }
        assert_response :ok, response.body
        adopted = response.parsed_body
        post "/api/v1/cohorts/#{req_event_ctrl.cohort.id}/email_schedule/approve", headers:, as: :json,
          params: { draft_fingerprint: adopted.fetch("draft_fingerprint"),
            activation_version: adopted.fetch("activation_version"), acknowledge_date_shift_warnings: true }
        assert_response :ok, response.body
      end
    end
    re_alert = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: re_active_row.id, reason_code: "reapproval_required")
    assert_equal true, re_paused_row.reload.dispatch_timing["signer_review_ineligible"]
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: re_paused_row.id)
    as(req_event_ctrl.admin, req_event_ctrl) { |headers| get "/api/v1/cohorts/#{req_event_ctrl.cohort.id}/email_attention_items", headers: }
    assert_response :ok
    assert_includes response.parsed_body.fetch("items").map { |item| item["id"] }, re_alert.id
    assert_not_includes response.parsed_body.fetch("items").filter_map { |item| item["delivery_id"] }, re_paused_row.id

    #    (b) Required learner fixed occurrence -> replaced by supported required learner first_enrollment template:
    #        active learner gets visible alert while paused learner hides.
    student_ctrl = school("ReqStudentCtrl")
    approve(student_ctrl)
    sc_occ = occurrence(student_ctrl)
    sc_active_u = learner(student_ctrl, "sc-active")
    sc_paused_u = learner(student_ctrl, "sc-paused")
    sc_active_row = delivery(sc_occ, sc_active_u)
    sc_paused_row = delivery(sc_occ, sc_paused_u)
    travel_to(NOW) do
      as(student_ctrl.admin, student_ctrl) { |headers| delete "/api/v1/users/#{student_ctrl.signer.id}", headers: }
      assert_response :ok
    end
    Enrollment.find_by!(cohort: student_ctrl.cohort, user: sc_paused_u).update!(status: :paused)
    sc_v2 = CohortEmailTemplateVersion.create!(school: student_ctrl.school, template_key: "welcome", version: 2,
      name: "Required student on enrollment", subject: "Welcome {first_name}", body: "Hello {first_name} from {sender_name}.",
      rules: required_student_event_rules)
    travel_to(NOW + 2.minutes) do
      remap(student_ctrl, student_ctrl.backup)
      tl = timeline(student_ctrl, student_ctrl.admin)
      as(student_ctrl.admin, student_ctrl) do |headers|
        patch "/api/v1/cohorts/#{student_ctrl.cohort.id}/email_schedule/template", headers:, as: :json,
          params: { draft_fingerprint: tl.fetch("draft_fingerprint"), activation_version: tl.fetch("activation_version"),
            entry_key: "welcome", template_version_id: sc_v2.id }
        assert_response :ok, response.body
        adopted = response.parsed_body
        post "/api/v1/cohorts/#{student_ctrl.cohort.id}/email_schedule/approve", headers:, as: :json,
          params: { draft_fingerprint: adopted.fetch("draft_fingerprint"),
            activation_version: adopted.fetch("activation_version"), acknowledge_date_shift_warnings: true }
        assert_response :ok, response.body
      end
    end
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: sc_active_row.id, reason_code: "reapproval_required")
    assert_equal true, sc_paused_row.reload.dispatch_timing["signer_review_ineligible"]
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: sc_paused_row.id)
  end

  test "UpdateEmail reconfirmation applies fenced eligibility to untimeable signer-reviewed learners paused after signer loss while preserving eligible and ordinary controls" do
    fixture = school("PostLossPausedUntimeableUpdate")
    narrow_window = WINDOW.merge("start_minute" => 540, "end_minute" => 570)
    CohortEmailConfiguration.find_by!(cohort: fixture.cohort).update!(send_window_override: narrow_window)

    # Timeable eligible UTC learner allows reconfirmation to commit (replanned non-empty).
    utc_u = learner(fixture, "plpu-utc").tap { |u| u.update!(time_zone: "UTC") }
    # Untimeable Kathmandu learners:
    # - newly_paused: eligible at signer loss (no preexisting hidden flag!), paused before reconfirm
    # - eligible_ctrl: eligible at signer loss and still active at reconfirm
    # - resumed_ctrl: paused at signer loss, resumed before reconfirm
    km_newly_paused = learner(fixture, "plpu-km-newly-paused").tap { |u| u.update!(time_zone: "Asia/Kathmandu") }
    km_eligible = learner(fixture, "plpu-km-eligible").tap { |u| u.update!(time_zone: "Asia/Kathmandu") }
    km_resumed = learner(fixture, "plpu-km-resumed").tap { |u| u.update!(time_zone: "Asia/Kathmandu") }

    announcement = Announcement.create!(school_id: fixture.school.id, cohort: fixture.cohort, author: fixture.signer,
      title: "Post-loss pause window update", body: "Details for cohort.", audience: :cohort, status: :published, published_at: NOW - 10.minutes)
    draft = CohortEmails::AdHocIntent::Draft.new(
      subject: announcement.title, body: announcement.body,
      category: "required_logistics", signer_role_key: "school", students: true, staff: false
    )
    snapshot = CohortEmails::AdHocIntent.snapshot(
      draft,
      signer: { role_key: "school", staff_user_id: nil, name: fixture.school.name, title: nil, signature: fixture.school.name },
      school_zone: fixture.school.time_zone, send_window: narrow_window, now: NOW, recipient_local: true
    )
    policy = CohortEmails::EnrollmentPolicy.new(snapshot, cohort: fixture.cohort, now: NOW)
    occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, created_by: fixture.signer,
      template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, occurrence_key: "announcement:#{announcement.id}",
      source_kind: CohortEmails::UpdateEmail::SOURCE_KIND, source_key: "announcement:#{announcement.id}",
      activation_version: SchoolSetting.find_by!(school_id: fixture.school.id).cohort_email_activation_version,
      state: "active", scheduled_at: NOW, expires_at: policy.cutoff_at, message_snapshot: snapshot)
    announcement.update_columns(cohort_email_options: {
      "enabled" => true, "consent" => true, "actor_id" => fixture.signer.id, "signer_user_id" => nil,
      "occurrence_id" => occ.id, "send_time" => "learner_local"
    })

    utc_timing = policy.timing(user: utc_u, learner: true, joined_at: NOW, approved_at: NOW, catch_up: false)
    km_timing = policy.untimeable_timing(user: km_newly_paused, learner: true, joined_at: NOW)
    utc_del = delivery(occ, utc_u, **utc_timing, state: "planned", reason_code: nil)
    newly_paused_del = delivery(occ, km_newly_paused, **km_timing, state: "review_required", reason_code: "no_eligible_tick", next_eligible_at: nil)
    eligible_del = delivery(occ, km_eligible, **km_timing, state: "review_required", reason_code: "no_eligible_tick", next_eligible_at: nil)
    resumed_del = delivery(occ, km_resumed, **km_timing, state: "review_required", reason_code: "no_eligible_tick", next_eligible_at: nil)

    Enrollment.find_by!(cohort: fixture.cohort, user: km_resumed).update!(status: :paused)

    # Signer loses authority while km_newly_paused and km_eligible are active (no hidden flag on either).
    travel_to(NOW) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end
    assert_nil newly_paused_del.reload.dispatch_timing["signer_review_ineligible"]
    assert_nil eligible_del.reload.dispatch_timing["signer_review_ineligible"]
    assert_equal true, resumed_del.reload.dispatch_timing["signer_review_ineligible"]
    prior_newly_paused_item = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: newly_paused_del.id, reason_code: "signer_needs_reassignment")
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: eligible_del.id, reason_code: "signer_needs_reassignment")

    # Pause km_newly_paused and resume km_resumed before admin reconfirms the Update email.
    Enrollment.find_by!(cohort: fixture.cohort, user: km_newly_paused).update!(status: :paused)
    Enrollment.find_by!(cohort: fixture.cohort, user: km_resumed).update!(status: :active)

    preview = travel_to(NOW + 1.minute) do
      as(fixture.admin, fixture) do |headers|
        post "/api/v1/cohorts/#{fixture.cohort.id}/update_email/preview", headers:, as: :json, params: {
          title: announcement.title, body: announcement.body, category: "required_logistics",
          signer_role_key: "school", send_time: "learner_local"
        }
        assert_response :ok, response.body
        response.parsed_body
      end
    end
    travel_to(NOW + 1.minute) do
      as(fixture.admin, fixture) do |headers|
        patch "/api/v1/announcements/#{announcement.id}", headers:, as: :json, params: {
          title: announcement.title, body: announcement.body,
          cohort_email: {
            enabled: true,
            category: preview.dig("preview", "category"),
            signer_role_key: preview.dig("preview", "signer", "role_key"),
            preview_digest: preview.fetch("preview_digest"),
            activation_version: preview.fetch("activation_version"),
            send_time: preview.fetch("send_time")
          }
        }
        assert_response :ok, response.body
      end
    end

    # Timeable UTC recipient replanned, allowing commit.
    assert_equal "planned", utc_del.reload.state

    # Newly paused signer-reviewed learner is hidden with zero open alerts and zero visible items (open or resolved).
    assert_equal [ "review_required", "no_eligible_tick" ], newly_paused_del.reload.values_at(:state, :reason_code)
    assert_equal true, newly_paused_del.dispatch_timing["signer_invalidated"]
    assert_equal true, newly_paused_del.dispatch_timing["signer_review_ineligible"]
    assert_equal "no_longer_applicable", prior_newly_paused_item.reload.resolution_code
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: newly_paused_del.id)

    # Observable eligible controls (always-active and resumed) keep visible reapproval_required alerts.
    [ eligible_del, resumed_del ].each do |row|
      assert_equal [ "review_required", "no_eligible_tick" ], row.reload.values_at(:state, :reason_code)
      assert_equal true, row.dispatch_timing["signer_invalidated"]
      assert_nil row.dispatch_timing["signer_review_ineligible"]
    end
    eligible_alert = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: eligible_del.id, reason_code: "reapproval_required")
    resumed_alert = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: resumed_del.id, reason_code: "reapproval_required")

    as(fixture.admin, fixture) { |headers| get "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items", headers: }
    assert_response :ok
    visible_items = response.parsed_body.fetch("items")
    visible_ids = visible_items.map { |item| item.fetch("id") }
    visible_delivery_ids = visible_items.filter_map { |item| item["delivery_id"] }
    assert_includes visible_ids, eligible_alert.id
    assert_includes visible_ids, resumed_alert.id
    assert_not_includes visible_delivery_ids, newly_paused_del.id

    # Ordinary non-signer-reviewed Update reconfirmation path remains unchanged (no signer flags added, untimeable alerts).
    ord_announcement = Announcement.create!(school_id: fixture.school.id, cohort: fixture.cohort, author: fixture.admin,
      title: "Ordinary update", body: "Initial words.", audience: :cohort, status: :published, published_at: NOW - 5.minutes)
    ord_draft = CohortEmails::AdHocIntent::Draft.new(
      subject: ord_announcement.title, body: ord_announcement.body,
      category: "required_logistics", signer_role_key: "school", students: true, staff: false
    )
    ord_snapshot = CohortEmails::AdHocIntent.snapshot(
      ord_draft,
      signer: { role_key: "school", staff_user_id: nil, name: fixture.school.name, title: nil, signature: fixture.school.name },
      school_zone: fixture.school.time_zone, send_window: narrow_window, now: NOW, recipient_local: true
    )
    ord_policy = CohortEmails::EnrollmentPolicy.new(ord_snapshot, cohort: fixture.cohort, now: NOW)
    ord_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, created_by: fixture.admin,
      template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, occurrence_key: "announcement:#{ord_announcement.id}",
      source_kind: CohortEmails::UpdateEmail::SOURCE_KIND, source_key: "announcement:#{ord_announcement.id}",
      activation_version: SchoolSetting.find_by!(school_id: fixture.school.id).cohort_email_activation_version,
      state: "review_required", scheduled_at: NOW, expires_at: ord_policy.cutoff_at, message_snapshot: ord_snapshot)
    ord_announcement.update_columns(cohort_email_options: {
      "enabled" => true, "consent" => true, "actor_id" => fixture.admin.id, "signer_user_id" => nil,
      "occurrence_id" => ord_occ.id, "send_time" => "learner_local"
    })
    ord_utc_del = delivery(ord_occ, utc_u, **utc_timing, state: "review_required", reason_code: "reapproval_required", next_eligible_at: nil)
    ord_km_del = delivery(ord_occ, km_eligible, **km_timing, state: "review_required", reason_code: "reapproval_required", next_eligible_at: nil)

    ord_preview = travel_to(NOW + 2.minutes) do
      as(fixture.admin, fixture) do |headers|
        post "/api/v1/cohorts/#{fixture.cohort.id}/update_email/preview", headers:, as: :json, params: {
          title: "Ordinary update edited", body: "Updated words.", category: "required_logistics",
          signer_role_key: "school", send_time: "learner_local"
        }
        assert_response :ok, response.body
        response.parsed_body
      end
    end
    travel_to(NOW + 2.minutes) do
      as(fixture.admin, fixture) do |headers|
        patch "/api/v1/announcements/#{ord_announcement.id}", headers:, as: :json, params: {
          title: "Ordinary update edited", body: "Updated words.",
          cohort_email: {
            enabled: true,
            category: ord_preview.dig("preview", "category"),
            signer_role_key: ord_preview.dig("preview", "signer", "role_key"),
            preview_digest: ord_preview.fetch("preview_digest"),
            activation_version: ord_preview.fetch("activation_version"),
            send_time: ord_preview.fetch("send_time")
          }
        }
        assert_response :ok, response.body
      end
    end
    assert_equal "planned", ord_utc_del.reload.state
    assert_equal [ "review_required", "no_eligible_tick" ], ord_km_del.reload.values_at(:state, :reason_code)
    assert_nil ord_km_del.dispatch_timing["signer_invalidated"]
    assert_nil ord_km_del.dispatch_timing["signer_review_ineligible"]
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: ord_km_del.id, reason_code: "reapproval_required")
  end

  test "optional Update reconfirm hides paused replans and untimeable access that expires after the lock prefix clock" do
    fixture = school("OptionalUpdateReconfirmPrivacy")
    window = WINDOW.merge("start_minute" => 540, "end_minute" => 570)
    CohortEmailConfiguration.find_by!(cohort: fixture.cohort).update!(send_window_override: window)
    utc_control = learner(fixture, "utc-control")
    paused = learner(fixture, "paused-after-signer-loss")
    expiring = learner(fixture, "access-expiring-during-reconfirm")
    untimeable_control = learner(fixture, "untimeable-control")
    [ utc_control, paused ].each { |user| user.update!(time_zone: "UTC") }
    [ expiring, untimeable_control ].each { |user| user.update!(time_zone: "Asia/Kathmandu") }

    announcement = Announcement.create!(school_id: fixture.school.id, cohort: fixture.cohort, author: fixture.signer,
      title: "Class plans", body: "Details for cohort.", audience: :cohort, status: :published, published_at: NOW - 10.minutes)
    draft = CohortEmails::AdHocIntent::Draft.new(subject: announcement.title, body: announcement.body,
      category: "required_logistics", signer_role_key: "school", students: true, staff: false)
    snapshot = CohortEmails::AdHocIntent.snapshot(draft,
      signer: { role_key: "school", staff_user_id: nil, name: fixture.school.name, title: nil, signature: fixture.school.name },
      school_zone: fixture.school.time_zone, send_window: window, now: NOW, recipient_local: true)
    policy = CohortEmails::EnrollmentPolicy.new(snapshot, cohort: fixture.cohort, now: NOW)
    key = CohortEmails::UpdateEmail.occurrence_key(announcement.id)
    occurrence = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, created_by: fixture.signer,
      template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, occurrence_key: key,
      source_kind: CohortEmails::UpdateEmail::SOURCE_KIND, source_key: key,
      activation_version: SchoolSetting.find_by!(school_id: fixture.school.id).cohort_email_activation_version,
      state: "active", scheduled_at: NOW, expires_at: policy.cutoff_at, message_snapshot: snapshot)
    announcement.update_columns(cohort_email_options: { "enabled" => true, "consent" => true, "actor_id" => fixture.signer.id,
      "signer_user_id" => nil, "occurrence_id" => occurrence.id, "send_time" => "learner_local" })
    timed_rows = [ utc_control, paused ].map do |user|
      timing = policy.timing(user:, learner: true, joined_at: NOW, approved_at: NOW, catch_up: false)
      delivery(occurrence, user, **timing)
    end
    untimeable_rows = [ expiring, untimeable_control ].map do |user|
      timing = policy.untimeable_timing(user:, learner: true, joined_at: NOW)
      delivery(occurrence, user, **timing, state: "review_required", reason_code: "no_eligible_tick", next_eligible_at: nil)
    end
    control_row, paused_row, expiring_row, untimeable_control_row = timed_rows + untimeable_rows
    travel_to(NOW) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end
    original_reviews = [ paused_row, expiring_row, untimeable_control_row ].to_h do |row|
      assert_nil row.reload.dispatch_timing["signer_review_ineligible"]
      item = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: row.id, reason_code: "signer_needs_reassignment")
      [ row.id, item ]
    end
    Enrollment.find_by!(cohort: fixture.cohort, user: paused).update!(status: :paused)
    Enrollment.find_by!(cohort: fixture.cohort, user: expiring).update!(access_expires_at: NOW + 90.seconds)

    travel_to(NOW + 1.minute) do
      as(fixture.admin, fixture) do |headers|
        post "/api/v1/cohorts/#{fixture.cohort.id}/update_email/preview", headers:, as: :json, params: {
          title: announcement.title, body: announcement.body, category: "optional",
          signer_role_key: "school", send_time: "learner_local"
        }
        assert_response :ok, response.body
        preview = response.parsed_body
        original = CohortEmails::UpdateEmail.method(:new)
        prefix_locks = []
        capture_fence = ->(*, payload) do
          sql = payload.fetch(:sql)
          table = sql[/FROM "(users|school_memberships|cohorts)"/, 1]
          prefix_locks << table if table && sql.include?("FOR SHARE")
        end
        clock = -> { prefix_locks.include?("cohorts") ? NOW + 2.minutes : NOW + 1.minute }
        with_clock = ->(**attrs) { original.call(**attrs, clock:) }
        ActiveSupport::Notifications.subscribed(capture_fence, "sql.active_record") do
          CohortEmails::UpdateEmail.stub(:new, with_clock) do
            patch "/api/v1/announcements/#{announcement.id}", headers:, as: :json, params: {
              title: announcement.title, body: announcement.body,
              cohort_email: { enabled: true, category: "optional", signer_role_key: "school",
                preview_digest: preview.fetch("preview_digest"), activation_version: preview.fetch("activation_version"),
                send_time: preview.fetch("send_time") }
            }
            assert_response :ok, response.body
          end
        end
        assert_equal %w[users school_memberships cohorts], prefix_locks.first(3)
      end
    end

    assert_equal "planned", control_row.reload.state
    assert_equal "planned", paused_row.reload.state
    assert_equal true, paused_row.dispatch_timing["signer_review_ineligible"]
    assert_equal [ "skipped", "not_eligible_for_email" ], expiring_row.reload.values_at(:state, :reason_code)
    assert_equal [ "expired", "no_eligible_tick" ], untimeable_control_row.reload.values_at(:state, :reason_code)
    assert_nil untimeable_control_row.dispatch_timing["signer_review_ineligible"]

    hidden_ids = [ paused_row.id, expiring_row.id ]
    hidden_ids.each do |id|
      item = original_reviews.fetch(id).reload
      assert_equal "no_longer_applicable", item.resolution_code
      assert_equal NOW + 1.minute, item.resolved_at
      assert_nil item.resolved_by_id
    end
    visible = CohortEmails::AttentionManager.visible_scope(fixture.cohort)
    assert_empty visible.where(recipient_delivery_id: hidden_ids)
    assert visible.exists?(id: original_reviews.fetch(untimeable_control_row.id).id)
  end

  test "one-off reconfirm prelocks L4/L5 before L6, retries uncovered ids, hides paused named history privately, and preserves eligible, resumed, and replay controls" do
    fixture = school("OneOffReconfirmPrivacy")
    paused_u = learner(fixture, "oo-paused")
    resumed_u = learner(fixture, "oo-resumed")
    elig_u = learner(fixture, "oo-elig")
    expiring_u = learner(fixture, "oo-expiring")
    Enrollment.find_by!(cohort: fixture.cohort, user: resumed_u).update!(status: :active)

    setting = SchoolSetting.find_by!(school_id: fixture.school.id)
    draft_params = {
      subject: "Class location update",
      body: "Hello {first_name}, see you in room 2.",
      category: "required_logistics",
      signer_role_key: "program_lead",
      audience: { students: true, staff: false }
    }
    occ_id = nil
    travel_to(NOW) do
      as(fixture.signer, fixture) do |headers|
        post "/api/v1/cohorts/#{fixture.cohort.id}/email_one_offs/preview", headers:, as: :json, params: draft_params
        assert_response :ok, response.body
        preview_digest = response.parsed_body.fetch("preview_digest")

        post "/api/v1/cohorts/#{fixture.cohort.id}/email_one_offs", headers:, as: :json, params: draft_params.merge(
          client_request_id: SecureRandom.hex(16),
          activation_version: setting.cohort_email_activation_version,
          preview_digest:
        )
        assert_response :created, response.body
        occ_id = response.parsed_body.dig("one_off", "id")
      end
    end

    occ = CohortEmailOccurrence.find(occ_id)
    paused_row = CohortEmailRecipientDelivery.find_by!(occurrence: occ, recipient_user: paused_u)
    resumed_row = CohortEmailRecipientDelivery.find_by!(occurrence: occ, recipient_user: resumed_u)
    elig_row = CohortEmailRecipientDelivery.find_by!(occurrence: occ, recipient_user: elig_u)
    expiring_row = CohortEmailRecipientDelivery.find_by!(occurrence: occ, recipient_user: expiring_u)

    # Pause resumed_u BEFORE signer loss so it gets hidden at signer loss, then resumes before reconfirm.
    Enrollment.find_by!(cohort: fixture.cohort, user: resumed_u).update!(status: :paused)

    travel_to(NOW) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end
    assert_operator CohortEmails::AttentionManager.new(fixture.school, clock: -> { NOW }).call, :>=, 1

    paused_alert = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: paused_row.id, reason_code: "signer_needs_reassignment")
    elig_alert = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: elig_row.id, reason_code: "signer_needs_reassignment")
    expiring_alert = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: expiring_row.id, reason_code: "signer_needs_reassignment")
    assert_equal true, resumed_row.reload.dispatch_timing["signer_review_ineligible"]
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: resumed_row.id)

    # Now pause paused_u, resume resumed_u, and set expiring_u to expire between L10 and L11 decision time.
    Enrollment.find_by!(cohort: fixture.cohort, user: paused_u).update!(status: :paused)
    Enrollment.find_by!(cohort: fixture.cohort, user: resumed_u).update!(status: :active)
    Enrollment.find_by!(cohort: fixture.cohort, user: expiring_u).update!(access_expires_at: NOW + 90.seconds)

    # 1. Bounded retry when an uncovered recipient appears after initial discovery -> retries and succeeds under L4->L5->L6->L10->L11->L12.
    lock_events = []
    l11_locked = false
    capture_locks = lambda do |*, payload|
      sql = payload.fetch(:sql)
      if sql.match?(/FOR (?:SHARE|NO KEY UPDATE|UPDATE)/i)
        table = sql[/FROM "(users|school_memberships|cohorts|cohort_email_occurrences|cohort_email_recipient_deliveries|cohort_email_attention_items)"/, 1]
        if table
          lock_events << table
          l11_locked = true if table == "cohort_email_recipient_deliveries"
        end
      end
    end

    original_new = CohortEmails::OneOffEmail.method(:new)
    live_clock = -> { l11_locked ? NOW + 2.minutes : NOW + 1.minute }
    discovery_calls = 0
    original_discover = CohortEmails::AdHocIntent.method(:signer_reconfirm_recipient_ids)
    discover_stub = lambda do |**kwargs|
      discovery_calls += 1
      l11_locked = false
      original_discover.call(**kwargs) - [ paused_u.id ]
    end

    travel_to(NOW + 1.minute) do
      as(fixture.admin, fixture) do |headers|
        ActiveSupport::Notifications.subscribed(capture_locks, "sql.active_record") do
          CohortEmails::AdHocIntent.stub(:signer_reconfirm_recipient_ids, discover_stub) do
            CohortEmails::OneOffEmail.stub(:new, ->(*args, **kwargs) { original_new.call(*args, **kwargs, clock: live_clock) }) do
              post "/api/v1/cohorts/#{fixture.cohort.id}/email_one_offs/#{occ.id}/confirm", headers:, as: :json, params: {
                signer_role_key: "school",
                activation_version: setting.cohort_email_activation_version,
                message_digest: occ.reload.message_snapshot.fetch("message_digest")
              }
              assert_response :ok, response.body
              assert_equal false, response.parsed_body.fetch("replayed")
            end
          end
        end

        # Verify retry happened and final transaction acquired L4->L5->L6->L10->L11->L12 strictly in order.
        assert_equal 2, discovery_calls
        final_tx_start = lock_events.rindex("users")
        final_order = lock_events[final_tx_start..].uniq
        assert_equal %w[users school_memberships cohorts cohort_email_occurrences cohort_email_recipient_deliveries cohort_email_attention_items],
          final_order

        # Replay remains usable.
        post "/api/v1/cohorts/#{fixture.cohort.id}/email_one_offs/#{occ.id}/confirm", headers:, as: :json, params: {
          signer_role_key: "school",
          activation_version: setting.cohort_email_activation_version,
          message_digest: occ.reload.message_snapshot.fetch("message_digest")
        }
        assert_response :ok, response.body
        assert_equal true, response.parsed_body.fetch("replayed")

        # Visible-history API readback hides paused_u & expiring_u while showing eligible_u.
        get "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items", headers: headers
        assert_response :ok, response.body
        visible_item_ids = response.parsed_body.fetch("items").map { |item| item.fetch("id") }
        refute_includes visible_item_ids, paused_alert.id
        refute_includes visible_item_ids, expiring_alert.id
        assert_includes visible_item_ids, elig_alert.id
      end
    end

    # Planned copies stay recoverable with private markers for paused & expiring, cleared for resumed/eligible.
    assert_equal "planned", paused_row.reload.state
    assert_equal true, paused_row.dispatch_timing["signer_invalidated"]
    assert_equal true, paused_row.dispatch_timing["signer_review_ineligible"]
    assert_equal "planned", expiring_row.reload.state
    assert_equal true, expiring_row.dispatch_timing["signer_review_ineligible"]
    assert_equal "planned", elig_row.reload.state
    assert_nil elig_row.dispatch_timing["signer_review_ineligible"]
    assert_equal "planned", resumed_row.reload.state
    assert_nil resumed_row.dispatch_timing["signer_review_ineligible"]

    # Closed review items: private = no_longer_applicable + no actor; eligible = reapproved + admin actor.
    assert_equal [ "no_longer_applicable", nil ], paused_alert.reload.values_at(:resolution_code, :resolved_by_id)
    assert_equal [ "no_longer_applicable", nil ], expiring_alert.reload.values_at(:resolution_code, :resolved_by_id)
    assert_equal [ "reapproved", fixture.admin.id ], elig_alert.reload.values_at(:resolution_code, :resolved_by_id)

    ctx = admin_context(fixture)
    refute Notification.visible_to(fixture.admin, context: ctx).exists?(notifiable_type: "CohortEmailAttentionItem", notifiable_id: paused_alert.id)
    refute Notification.visible_to(fixture.admin, context: ctx).exists?(notifiable_type: "CohortEmailAttentionItem", notifiable_id: expiring_alert.id)
    assert Notification.visible_to(fixture.admin, context: ctx).exists?(notifiable_type: "CohortEmailAttentionItem", notifiable_id: elig_alert.id)

    # Recoverability proof: resumed paused_u dispatches and sends once.
    Enrollment.find_by!(cohort: fixture.cohort, user: paused_u).update!(status: :active)
    sent = []
    dispatch(fixture, sent, at: paused_row.next_eligible_at)
    assert_includes sent.map { |msg| msg.fetch("to") }, paused_u.email
    assert_equal "accepted", paused_row.reload.state

    # Bounded retry exhaustion returns 409 Conflict without mutating the occurrence.
    exhaust_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, created_by: fixture.admin,
      template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, occurrence_key: "one_off:#{SecureRandom.hex(16)}",
      source_kind: "manual", source_key: "one_off:exhaust", activation_version: setting.cohort_email_activation_version,
      state: "review_required", scheduled_at: NOW, expires_at: NOW + 7.days,
      message_snapshot: ad_hoc_snapshot(fixture, category: "required_logistics"))
    exhaust_del = delivery(exhaust_occ, paused_u, state: "review_required", reason_code: "signer_needs_reassignment",
      next_eligible_at: nil, dispatch_timing: TIMING.merge("signer_invalidated" => true))
    exhaust_attempts = 0
    always_missing = lambda do |*, **|
      exhaust_attempts += 1
      raise CohortEmails::ScheduleApprover::MissingRecipientLocks.new([ paused_u.id ])
    end
    travel_to(NOW + 2.minutes) do
      as(fixture.admin, fixture) do |headers|
        CohortEmails::AdHocIntent.stub(:reconfirm_signer_ineligible, always_missing) do
          post "/api/v1/cohorts/#{fixture.cohort.id}/email_one_offs/#{exhaust_occ.id}/confirm", headers:, as: :json, params: {
            signer_role_key: "school",
            activation_version: setting.cohort_email_activation_version,
            message_digest: exhaust_occ.message_snapshot.fetch("message_digest")
          }
          assert_response :conflict, response.body
          assert_equal "preview_changed", response.parsed_body.fetch("code")
        end
      end
    end
    assert_equal CohortEmails::ScheduleApprover::MAX_LOCK_RETRIES, exhaust_attempts
    assert_equal "review_required", exhaust_occ.reload.state
    assert_equal "review_required", exhaust_del.reload.state
  end

  test "schedule reapproval keeps paused valid-timeable scheduled, manual, progress-held, and deferred-expiry signer reviews private under L4/L5->L6->L11->L12" do
    # --- Part A: valid-timeable scheduled + manual recovery + live decision time ---
    fixture = school("ScheduleReconcilePrivacy")
    add_manual(fixture)
    approve(fixture)
    sched_occ = occurrence(fixture)
    confirm_manual(fixture, fixture.signer)
    manual_occ = CohortEmailOccurrence.find_by!(cohort: fixture.cohort, source_kind: "manual")

    paused_u = learner(fixture, "sr-paused")
    resumed_u = learner(fixture, "sr-resumed")
    elig_u = learner(fixture, "sr-elig")
    expiring_u = learner(fixture, "sr-expiring")

    sched_rows = [ paused_u, resumed_u, elig_u, expiring_u ].map { |u| delivery(sched_occ, u) }
    manual_rows = [ paused_u, resumed_u, elig_u ].map { |u| delivery(manual_occ, u) }
    sched_paused, sched_resumed, sched_elig, sched_expiring = sched_rows
    man_paused, man_resumed, man_elig = manual_rows

    Enrollment.find_by!(cohort: fixture.cohort, user: resumed_u).update!(status: :paused)

    travel_to(NOW) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end
    assert_operator CohortEmails::AttentionManager.new(fixture.school, clock: -> { NOW }).call, :>=, 1

    sched_paused_alert = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: sched_paused.id, reason_code: "signer_needs_reassignment")
    sched_elig_alert = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: sched_elig.id, reason_code: "signer_needs_reassignment")
    sched_expiring_alert = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: sched_expiring.id, reason_code: "signer_needs_reassignment")
    man_paused_alert = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: man_paused.id, reason_code: "signer_needs_reassignment")
    man_elig_alert = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: man_elig.id, reason_code: "signer_needs_reassignment")
    assert_equal true, sched_resumed.reload.dispatch_timing["signer_review_ineligible"]
    assert_equal true, man_resumed.reload.dispatch_timing["signer_review_ineligible"]

    Enrollment.find_by!(cohort: fixture.cohort, user: paused_u).update!(status: :paused)
    Enrollment.find_by!(cohort: fixture.cohort, user: resumed_u).update!(status: :active)
    Enrollment.find_by!(cohort: fixture.cohort, user: expiring_u).update!(access_expires_at: NOW + 90.seconds)

    remap(fixture, fixture.backup)

    lock_events = []
    l11_locked = false
    capture_locks = lambda do |*, payload|
      sql = payload.fetch(:sql)
      if sql.match?(/FOR (?:SHARE|NO KEY UPDATE|UPDATE)/i)
        table = sql[/FROM "(users|school_memberships|cohorts|cohort_email_recipient_deliveries|cohort_email_attention_items)"/, 1]
        if table
          lock_events << table
          l11_locked = true if table == "cohort_email_recipient_deliveries"
        end
      end
    end
    original_reconciler = CohortEmails::ScheduleReconciler.method(:new)
    live_clock = -> { l11_locked ? NOW + 2.minutes : NOW + 1.minute }

    travel_to(NOW + 1.minute) do
      tl = timeline(fixture, fixture.admin)
      as(fixture.admin, fixture) do |headers|
        ActiveSupport::Notifications.subscribed(capture_locks, "sql.active_record") do
          CohortEmails::ScheduleReconciler.stub(:new, ->(*args, **kwargs) { original_reconciler.call(*args, **kwargs, clock: live_clock) }) do
            post "/api/v1/cohorts/#{fixture.cohort.id}/email_schedule/approve", headers:, as: :json, params: {
              draft_fingerprint: tl.fetch("draft_fingerprint"),
              activation_version: tl.fetch("activation_version"),
              acknowledge_date_shift_warnings: true
            }
            assert_response :ok, response.body
          end
        end

        order = lock_events.uniq
        assert_equal %w[users school_memberships cohorts cohort_email_recipient_deliveries cohort_email_attention_items], order

        get "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items", headers: headers
        assert_response :ok, response.body
        visible_ids = response.parsed_body.fetch("items").map { |item| item.fetch("id") }
        refute_includes visible_ids, sched_paused_alert.id
        refute_includes visible_ids, sched_expiring_alert.id
        refute_includes visible_ids, man_paused_alert.id
        assert_includes visible_ids, sched_elig_alert.id
        assert_includes visible_ids, man_elig_alert.id
      end
    end

    [ sched_paused, sched_expiring, man_paused ].each do |row|
      assert_equal "planned", row.reload.state
      assert_equal true, row.dispatch_timing["signer_invalidated"]
      assert_equal true, row.dispatch_timing["signer_review_ineligible"]
    end
    [ sched_elig, sched_resumed, man_elig, man_resumed ].each do |row|
      assert_equal "planned", row.reload.state
      assert_nil row.dispatch_timing["signer_review_ineligible"]
    end
    [ sched_paused_alert, sched_expiring_alert, man_paused_alert ].each do |item|
      assert_equal [ "no_longer_applicable", nil ], item.reload.values_at(:resolution_code, :resolved_by_id)
    end
    [ sched_elig_alert, man_elig_alert ].each do |item|
      assert_equal [ "reapproved", fixture.admin.id ], item.reload.values_at(:resolution_code, :resolved_by_id)
    end

    ctx = admin_context(fixture)
    [ sched_paused_alert, sched_expiring_alert, man_paused_alert ].each do |item|
      refute Notification.visible_to(fixture.admin, context: ctx).exists?(notifiable_type: "CohortEmailAttentionItem", notifiable_id: item.id)
    end
    [ sched_elig_alert, man_elig_alert ].each do |item|
      assert Notification.visible_to(fixture.admin, context: ctx).exists?(notifiable_type: "CohortEmailAttentionItem", notifiable_id: item.id)
    end

    # Recoverability proof: resumed paused_u dispatches and sends once.
    Enrollment.find_by!(cohort: fixture.cohort, user: paused_u).update!(status: :active)
    sent = []
    dispatch(fixture, sent, at: sched_paused.next_eligible_at)
    assert_equal "accepted", sched_paused.reload.state
    assert_equal "accepted", man_paused.reload.state

    # --- Part B: #823 progress-held replan carrying signer attribution vs ordinary control ---
    prog_rules = CohortEmails::TemplateRules.normalize(RULES.merge(
      "variants" => [
        { "key" => "started", "progress_filter" => "started", "enabled" => true, "category" => "required_logistics",
          "subject" => "Catch up {first_name}", "body" => "Hi {first_name}." }
      ]
    ))
    prog_fixture = school("ProgressSignerReplan", rules: prog_rules)
    approve(prog_fixture)
    prog_occ = occurrence(prog_fixture)
    prog_paused_u = learner(prog_fixture, "prog-paused")
    prog_elig_u = learner(prog_fixture, "prog-elig")
    prog_ord_u = learner(prog_fixture, "prog-ord")

    # Signer-attributed rows held as progress_unavailable after an earlier signer recovery + ordinary #823 control.
    prog_paused_row = delivery(prog_occ, prog_paused_u, state: "review_required", reason_code: "progress_unavailable",
      next_eligible_at: nil, dispatch_timing: TIMING.merge("signer_invalidated" => true))
    prog_elig_row = delivery(prog_occ, prog_elig_u, state: "review_required", reason_code: "progress_unavailable",
      next_eligible_at: nil, dispatch_timing: TIMING.merge("signer_invalidated" => true))
    prog_ord_row = delivery(prog_occ, prog_ord_u, state: "review_required", reason_code: "progress_unavailable",
      next_eligible_at: nil, dispatch_timing: TIMING)

    prog_alerts = [ prog_paused_row, prog_elig_row, prog_ord_row ].to_h do |row|
      item = CohortEmailAttentionItem.create_or_find_open!(cohort: prog_fixture.cohort,
        dedupe_key: "reapproval_required:delivery:#{row.id}", reason_code: "reapproval_required",
        schedule_revision_id: prog_occ.schedule_revision_id, occurrence_id: prog_occ.id, recipient_delivery_id: row.id)
      [ row.id, item ]
    end
    CohortEmails::AttentionManager.new(prog_fixture.school, clock: -> { NOW }).call
    Enrollment.find_by!(cohort: prog_fixture.cohort, user: prog_paused_u).update!(status: :paused)

    # Trigger unchanged reapproval (e.g. adding an unrelated manual entry so `welcome`'s
    # material_digest stays unchanged and ScheduleReconciler takes the #823 progress_retry path).
    add_manual(prog_fixture)
    travel_to(NOW + 2.minutes) do
      tl = timeline(prog_fixture, prog_fixture.admin)
      as(prog_fixture.admin, prog_fixture) do |headers|
        post "/api/v1/cohorts/#{prog_fixture.cohort.id}/email_schedule/approve", headers:, as: :json, params: {
          draft_fingerprint: tl.fetch("draft_fingerprint"),
          activation_version: tl.fetch("activation_version"),
          acknowledge_date_shift_warnings: true
        }
        assert_response :ok, response.body

        get "/api/v1/cohorts/#{prog_fixture.cohort.id}/email_attention_items", headers: headers
        assert_response :ok, response.body
        vis_ids = response.parsed_body.fetch("items").map { |i| i.fetch("id") }
        refute_includes vis_ids, prog_alerts.fetch(prog_paused_row.id).id
        assert_includes vis_ids, prog_alerts.fetch(prog_elig_row.id).id
        assert_includes vis_ids, prog_alerts.fetch(prog_ord_row.id).id
      end
    end

    assert_equal "planned", prog_paused_row.reload.state
    assert_equal true, prog_paused_row.dispatch_timing["signer_review_ineligible"]
    assert_equal [ "no_longer_applicable", nil ], prog_alerts.fetch(prog_paused_row.id).reload.values_at(:resolution_code, :resolved_by_id)
    assert_equal "planned", prog_elig_row.reload.state
    assert_nil prog_elig_row.dispatch_timing["signer_review_ineligible"]
    assert_equal [ "reapproved", prog_fixture.admin.id ], prog_alerts.fetch(prog_elig_row.id).reload.values_at(:resolution_code, :resolved_by_id)
    assert_equal "planned", prog_ord_row.reload.state
    assert_nil prog_ord_row.dispatch_timing["signer_invalidated"]
    assert_equal [ "reapproved", prog_fixture.admin.id ], prog_alerts.fetch(prog_ord_row.id).reload.values_at(:resolution_code, :resolved_by_id)

    # --- Part C: deferred-expiry privacy checks the SAME deciding approval entity used by cutoff settlement ---
    cutoff_fixture = school(
      "DeferredExpiryApprovalEntity",
      rules: CohortEmails::TemplateRules.normalize(RULES.merge(
        "audience" => { "students" => true, "staff" => true, "include_pending_students" => false }
      ))
    )
    approve(cutoff_fixture)
    cutoff_occ = occurrence(cutoff_fixture)
    student_u = learner(cutoff_fixture, "de-student")
    staff_u = cutoff_fixture.backup
    student_row = delivery(cutoff_occ, student_u)
    staff_row = delivery(cutoff_occ, staff_u)

    travel_to(NOW) do
      as(cutoff_fixture.admin, cutoff_fixture) { |headers| delete "/api/v1/users/#{cutoff_fixture.signer.id}", headers: }
      assert_response :ok
    end
    CohortEmails::AttentionManager.new(cutoff_fixture.school, clock: -> { NOW }).call
    student_alert = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: student_row.id, reason_code: "signer_needs_reassignment")
    staff_alert = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: staff_row.id, reason_code: "signer_needs_reassignment")

    # Rev 2 removes students from audience (staff-only) AND sets cutoff in the past relative to reapproval time.
    remap(cutoff_fixture, cutoff_fixture.backup)
    rev2_tpl = CohortEmailTemplateVersion.create!(school: cutoff_fixture.school, template_key: "welcome", version: 2,
      name: "Welcome Staff", subject: "Welcome {first_name}", body: "Staff brief.",
      rules: CohortEmails::TemplateRules.normalize(RULES.merge(
        "audience" => { "students" => false, "staff" => true, "include_pending_students" => false }
      )))
    cfg = CohortEmailConfiguration.find_by!(cohort: cutoff_fixture.cohort)
    cfg.update!(sequence_overrides: { "mode" => "custom", "omitted_keys" => [], "entries" => [
      { "key" => "welcome", "template_key" => "welcome", "template_version_id" => rev2_tpl.id, "variant_overrides" => {} }
    ] })

    past_cutoff_time = (START + 9).in_time_zone("UTC")
    travel_to(past_cutoff_time) do
      tl = timeline(cutoff_fixture, cutoff_fixture.admin)
      as(cutoff_fixture.admin, cutoff_fixture) do |headers|
        post "/api/v1/cohorts/#{cutoff_fixture.cohort.id}/email_schedule/approve", headers:, as: :json, params: {
          draft_fingerprint: tl.fetch("draft_fingerprint"),
          activation_version: tl.fetch("activation_version"),
          acknowledge_date_shift_warnings: true
        }
        assert_response :ok, response.body

        # BEFORE MaintenancePass runs, student_u (ineligible under Rev 2 deciding approval!) is ALREADY hidden!
        get "/api/v1/cohorts/#{cutoff_fixture.cohort.id}/email_attention_items", headers: headers
        assert_response :ok, response.body
        vis_ids = response.parsed_body.fetch("items").map { |i| i.fetch("id") }
        refute_includes vis_ids, student_alert.id
        assert_includes vis_ids, staff_alert.id
      end
    end

    rev2 = CohortEmailScheduleRevision.active.find_by!(cohort: cutoff_fixture.cohort)
    assert_equal rev2.id, student_row.reload.dispatch_timing["signer_cutoff_revision_id"]
    assert_equal true, student_row.dispatch_timing["signer_review_ineligible"]
    assert_equal [ "no_longer_applicable", nil ], student_alert.reload.values_at(:resolution_code, :resolved_by_id)
    assert_equal rev2.id, staff_row.reload.dispatch_timing["signer_cutoff_revision_id"]
    assert_nil staff_row.dispatch_timing["signer_review_ineligible"]

    # Cutoff settlement agrees with Rev 2 deciding approval: student skips privately, staff expires with cutoff alert.
    CohortEmails::MaintenancePass.new(clock: -> { past_cutoff_time }, live_clock: -> { past_cutoff_time })
      .call(school_id: cutoff_fixture.school.id)
    assert_equal [ "skipped", "not_eligible_for_email" ], student_row.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: student_row.id)
    assert_equal [ "expired", "cutoff_expired" ], staff_row.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: staff_row.id, reason_code: "required_mail_at_cutoff")
  end

  test "cohort lifecycle review prelocks L4/L5 before L6 across course delivery and effective date shifts, hides paused signer reviews, and preserves eligible and ordinary controls" do
    # --- Part A: real PATCH /api/v1/cohorts/:id course_delivery change ---
    fixture = school("LifecycleCourseDelivery")
    approve(fixture)
    occ = occurrence(fixture)

    # Ordinary school-signed occurrence unaffected by signer loss.
    ord_rules = CohortEmails::TemplateRules.normalize(RULES.merge("signer_role_key" => "school"))
    ord_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort,
      schedule_revision: occ.schedule_revision, template_version_id: occ.template_version_id,
      template_key: "welcome", sequence_entry_key: "welcome-ordinary", occurrence_key: "entry:welcome-ordinary",
      source_kind: "fixed_schedule", source_key: "welcome-ordinary", activation_version: occ.activation_version,
      state: "active", anchor_date: START,
      message_snapshot: occ.message_snapshot.merge("rules" => ord_rules,
        "signer_inputs" => [ { "role_key" => "school", "staff_user_id" => nil } ]),
      scheduled_at: NOW.change(min: 0), expires_at: (START + 8).in_time_zone("UTC"),
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)

    paused_u = learner(fixture, "lc-paused")
    resumed_u = learner(fixture, "lc-resumed")
    elig_u = learner(fixture, "lc-elig")
    ord_u = learner(fixture, "lc-ord")

    paused_row = delivery(occ, paused_u)
    resumed_row = delivery(occ, resumed_u)
    elig_row = delivery(occ, elig_u)
    ord_row = delivery(ord_occ, ord_u)

    Enrollment.find_by!(cohort: fixture.cohort, user: resumed_u).update!(status: :paused)

    travel_to(NOW) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end
    assert_operator CohortEmails::AttentionManager.new(fixture.school, clock: -> { NOW }).call, :>=, 1

    paused_signer_alert = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: paused_row.id, reason_code: "signer_needs_reassignment")
    elig_signer_alert = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: elig_row.id, reason_code: "signer_needs_reassignment")
    assert_equal true, resumed_row.reload.dispatch_timing["signer_review_ineligible"]

    # Learner pauses AFTER signer loss; resumed_u resumes active.
    Enrollment.find_by!(cohort: fixture.cohort, user: paused_u).update!(status: :paused)
    Enrollment.find_by!(cohort: fixture.cohort, user: resumed_u).update!(status: :active)

    lock_events = []
    capture_locks = lambda do |*, payload|
      sql = payload.fetch(:sql)
      if sql.match?(/FOR (?:SHARE|NO KEY UPDATE|UPDATE)/i)
        table = sql[/FROM "(curriculums|users|school_memberships|cohorts|cohort_email_schedule_revisions|cohort_email_occurrences|cohort_email_recipient_deliveries|cohort_email_attention_items)"/, 1]
        lock_events << table if table
      end
    end

    travel_to(NOW + 1.minute) do
      as(fixture.admin, fixture) do |headers|
        ActiveSupport::Notifications.subscribed(capture_locks, "sql.active_record") do
          patch "/api/v1/cohorts/#{fixture.cohort.id}", headers:, as: :json, params: { course_delivery: "self_paced" }
          assert_response :ok, response.body
        end

        # Verify genuine L3 -> L4 -> L5 -> L6 -> L9 -> L10 -> L11 -> L12 order (never L4/L5 behind L6 or L9).
        first_idx = ->(t) { lock_events.index(t) }
        last_idx = ->(t) { lock_events.rindex(t) }
        assert first_idx.call("users") && first_idx.call("school_memberships") && first_idx.call("cohorts")
        assert_operator last_idx.call("users"), :<, first_idx.call("school_memberships")
        assert_operator last_idx.call("school_memberships"), :<, first_idx.call("cohorts")
        assert_operator last_idx.call("cohorts"), :<, first_idx.call("cohort_email_recipient_deliveries")
        assert_operator last_idx.call("cohort_email_recipient_deliveries"), :<, first_idx.call("cohort_email_attention_items")

        get "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items", headers: headers
        assert_response :ok, response.body
        items = response.parsed_body.fetch("items")
        visible_delivery_ids = items.filter_map { |i| i["delivery_id"] }
        refute_includes visible_delivery_ids, paused_row.id
        assert_includes visible_delivery_ids, elig_row.id
        assert_includes visible_delivery_ids, resumed_row.id
        assert_includes visible_delivery_ids, ord_row.id
      end
    end

    # Paused learner: recoverable review_required, NO new public named alert, old alert closed privately & hidden.
    assert_equal [ "review_required", "reapproval_required" ], paused_row.reload.values_at(:state, :reason_code)
    assert_equal true, paused_row.dispatch_timing["signer_invalidated"]
    assert_equal true, paused_row.dispatch_timing["signer_review_ineligible"]
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: paused_row.id)
    assert_equal [ "no_longer_applicable", nil ], paused_signer_alert.reload.values_at(:resolution_code, :resolved_by_id)
    refute Notification.visible_to(fixture.admin, context: admin_context(fixture))
      .exists?(notifiable_type: "CohortEmailAttentionItem", notifiable_id: paused_signer_alert.id)

    # Eligible & resumed controls get public named reapproval_required alerts; ordinary control stays untagged.
    assert_equal [ "review_required", "reapproval_required" ], elig_row.reload.values_at(:state, :reason_code)
    assert_nil elig_row.dispatch_timing["signer_review_ineligible"]
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: elig_row.id, reason_code: "reapproval_required")
    assert_equal "no_longer_applicable", elig_signer_alert.reload.resolution_code

    assert_equal [ "review_required", "reapproval_required" ], resumed_row.reload.values_at(:state, :reason_code)
    assert_nil resumed_row.dispatch_timing["signer_review_ineligible"]
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: resumed_row.id, reason_code: "reapproval_required")

    assert_equal [ "review_required", "reapproval_required" ], ord_row.reload.values_at(:state, :reason_code)
    assert_nil ord_row.dispatch_timing["signer_invalidated"]
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: ord_row.id, reason_code: "reapproval_required")

    # Actionable occurrence/cohort reviews exist, and resuming paused_u + reapproving recovers the copy!
    assert CohortEmailAttentionItem.open.exists?(cohort_id: fixture.cohort.id, occurrence_id: nil, recipient_delivery_id: nil,
      reason_code: "reapproval_required")
    assert CohortEmailAttentionItem.open.exists?(cohort_id: fixture.cohort.id, occurrence_id: occ.id, recipient_delivery_id: nil,
      reason_code: "reapproval_required")

    Enrollment.find_by!(cohort: fixture.cohort, user: paused_u).update!(status: :active)
    remap(fixture, fixture.backup)
    travel_to(NOW + 2.minutes) { approve(fixture) }
    assert_equal "planned", paused_row.reload.state
    assert_nil paused_row.dispatch_timing["signer_review_ineligible"]

    # --- Part B: effective date shift via LearningSkipDateBatchService -> EffectiveDateObserver -> CohortLifecycleHandler#review! ---
    skip_fixture = school("LifecycleEffectiveDate")
    SchoolSetting.find_by!(school_id: skip_fixture.school.id).update!(
      features: { "cohort_emails" => true, "learning_skip_dates" => true }
    )
    skip_fixture.cohort.update!(course_delivery: "program", end_date: START + 30)
    mod = skip_fixture.cohort.curriculum.modules.create!(school_id: skip_fixture.school.id,
      name: "Week 1", position: 0, day_offset: 0, schedule_days: "weekdays")
    mod.lessons.create!(school_id: skip_fixture.school.id, curriculum_id: skip_fixture.cohort.curriculum_id,
      title: "Day 1", position: 0, release_day: 0, published: true)
    mod.lessons.create!(school_id: skip_fixture.school.id, curriculum_id: skip_fixture.cohort.curriculum_id,
      title: "Day 3", position: 1, release_day: 2, published: true)
    CohortModuleSchedule.create!(school_id: skip_fixture.school.id, curriculum_id: skip_fixture.cohort.curriculum_id,
      cohort: skip_fixture.cohort, curriculum_module: mod, start_date: START)
    skip_fixture.cohort.update!(content_defaults: { mod.id.to_s => { "assigned" => true, "unlocked" => false } })
    skip_fixture.cohort.reload
    CohortEmailConfiguration.find_by!(cohort: skip_fixture.cohort).update!(
      phase_bindings: {
        "live" => {
          "label" => "Live class",
          "start_anchor" => { "kind" => "module_start", "module_id" => mod.id },
          "end_anchor" => { "kind" => "module_end", "module_id" => mod.id }
        }
      }
    )
    approve(skip_fixture)
    skip_occ = occurrence(skip_fixture)
    skip_paused_u = learner(skip_fixture, "skip-paused")
    skip_elig_u = learner(skip_fixture, "skip-elig")
    skip_paused_row = delivery(skip_occ, skip_paused_u)
    skip_elig_row = delivery(skip_occ, skip_elig_u)

    travel_to(NOW) do
      as(skip_fixture.admin, skip_fixture) { |headers| delete "/api/v1/users/#{skip_fixture.signer.id}", headers: }
      assert_response :ok
    end
    CohortEmails::AttentionManager.new(skip_fixture.school, clock: -> { NOW }).call
    skip_paused_alert = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: skip_paused_row.id,
      reason_code: "signer_needs_reassignment")
    Enrollment.find_by!(cohort: skip_fixture.cohort, user: skip_paused_u).update!(status: :paused)

    skip_locks = []
    capture_skip_locks = lambda do |*, payload|
      sql = payload.fetch(:sql)
      if sql.match?(/FOR (?:SHARE|NO KEY UPDATE|UPDATE)/i)
        table = sql[/FROM "(users|school_memberships|cohorts|cohort_email_recipient_deliveries|cohort_email_attention_items)"/, 1]
        skip_locks << table if table
      end
    end
    travel_to(NOW - 2.days) do
      service = LearningSkipDateBatchService.new(context: admin_context(skip_fixture))
      preview = service.preview(cohort_id: skip_fixture.cohort.id, add: [ { skip_on: START.iso8601, label: "Holiday" } ])
      ActiveSupport::Notifications.subscribed(capture_skip_locks, "sql.active_record") do
        service.apply!(cohort_id: skip_fixture.cohort.id, add: [ { skip_on: START.iso8601, label: "Holiday" } ],
          fingerprint: preview.fetch(:fingerprint), confirm_conflicts: true, confirm_shortening: true, actor: skip_fixture.admin)
      end

      assert_operator skip_locks.rindex("users"), :<, skip_locks.index("school_memberships")
      assert_operator skip_locks.rindex("school_memberships"), :<, skip_locks.index("cohorts")
      assert_operator skip_locks.rindex("cohorts"), :<, skip_locks.index("cohort_email_recipient_deliveries")
      assert_operator skip_locks.rindex("cohort_email_recipient_deliveries"), :<, skip_locks.index("cohort_email_attention_items")

      as(skip_fixture.admin, skip_fixture) do |headers|
        get "/api/v1/cohorts/#{skip_fixture.cohort.id}/email_attention_items", headers: headers
        assert_response :ok, response.body
        vis_del_ids = response.parsed_body.fetch("items").filter_map { |i| i["delivery_id"] }
        refute_includes vis_del_ids, skip_paused_row.id
        assert_includes vis_del_ids, skip_elig_row.id
      end
    end

    assert_equal [ "review_required", "reapproval_required" ], skip_paused_row.reload.values_at(:state, :reason_code)
    assert_equal true, skip_paused_row.dispatch_timing["signer_review_ineligible"]
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: skip_paused_row.id)
    assert_equal [ "no_longer_applicable", nil ], skip_paused_alert.reload.values_at(:resolution_code, :resolved_by_id)
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: skip_elig_row.id, reason_code: "reapproval_required")
  end

  test "earlier disable, cohort archive, or update archive followed by signer or approver loss records signer_invalidated, preserves attempt metadata, keeps post-loss drops private on 422 and 2xx, and leaves unrelated rows untagged" do
    # --- Order 1: School disable FIRST -> Signer loss SECOND ---
    fixture = school("DisableFirstSignerLoss")
    approve(fixture)
    occ = occurrence(fixture)

    # Unrelated school-signed occurrence NOT relying on the lost signer.
    ord_rules = CohortEmails::TemplateRules.normalize(RULES.merge("signer_role_key" => "school"))
    unrelated_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort,
      schedule_revision: occ.schedule_revision, template_version_id: occ.template_version_id,
      template_key: "welcome", sequence_entry_key: "welcome-unrelated", occurrence_key: "entry:welcome-unrelated",
      source_kind: "fixed_schedule", source_key: "welcome-unrelated", activation_version: occ.activation_version,
      state: "active", anchor_date: START,
      message_snapshot: occ.message_snapshot.merge("rules" => ord_rules,
        "signer_inputs" => [ { "role_key" => "school", "staff_user_id" => nil } ]),
      scheduled_at: NOW.change(min: 0), expires_at: (START + 8).in_time_zone("UTC"),
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)

    drop_422_u = learner(fixture, "df-drop422")
    drop_2xx_u = learner(fixture, "df-drop2xx")
    ambig_drop_u = learner(fixture, "df-ambigdrop")
    elig_422_u = learner(fixture, "df-elig422")
    elig_2xx_u = learner(fixture, "df-elig2xx")
    sticky_u = learner(fixture, "df-sticky")
    scrub_u = learner(fixture, "df-scrub")
    unrelated_u = learner(fixture, "df-unrelated")

    make_auth = ->(target_occ, user) {
      delivery(target_occ, user,
        state: "authorized", reason_code: nil, attempt_number: 1, attempt_token: SecureRandom.uuid,
        first_attempted_at: NOW - 2.minutes, attempt_lease_expires_at: NOW + 2.minutes,
        replay_deadline_at: NOW + 22.hours, attempt_approval_digest: "a" * 64,
        attempt_required_logistics: true,
        replay_body: JSON.generate(to: user.email, subject: "Welcome", html: "<p>Hi</p>"))
    }
    row_drop_422 = make_auth.call(occ, drop_422_u)
    row_drop_2xx = make_auth.call(occ, drop_2xx_u)
    row_ambig_drop = make_auth.call(occ, ambig_drop_u)
    row_elig_422 = make_auth.call(occ, elig_422_u)
    row_elig_2xx = make_auth.call(occ, elig_2xx_u)
    row_sticky = make_auth.call(occ, sticky_u)
    row_scrub = make_auth.call(occ, scrub_u)
    row_unrelated = make_auth.call(unrelated_occ, unrelated_u)

    # Prior named held alerts + notifications on 2xx rows to verify history visibility after late 2xx.
    make_resolved_hold = ->(row) {
      item = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
        dedupe_key: "required_mail_held:delivery:#{row.id}", reason_code: "required_mail_held",
        schedule_revision_id: occ.schedule_revision_id, occurrence_id: occ.id, recipient_delivery_id: row.id)
      CohortEmails::AttentionManager.new(fixture.school, clock: -> { NOW - 5.minutes }).call
      item.update!(resolved_at: NOW - 3.minutes, resolution_code: "cleared_automatically")
      item
    }
    hold_drop_2xx = make_resolved_hold.call(row_drop_2xx)
    hold_elig_2xx = make_resolved_hold.call(row_elig_2xx)

    pending_sticky = processing_request(sticky_u)

    # Snapshot frozen attempt metadata before school disable + signer loss.
    meta_keys = %w[attempt_token attempt_lease_expires_at replay_body attempt_approval_digest attempt_required_logistics first_attempted_at attempt_number]
    frozen_before = [ row_drop_422, row_drop_2xx, row_ambig_drop, row_elig_422, row_elig_2xx ].to_h do |row|
      [ row.id, row.attributes.slice(*meta_keys) ]
    end

    # Step 1: School disable FIRST via real settings endpoint.
    travel_to(NOW) do
      as(fixture.admin, fixture) do |headers|
        patch "/api/v1/cohort_email_settings", headers:, as: :json, params: { enabled: false }
        assert_response :ok, response.body
      end
    end
    [ row_drop_422, row_drop_2xx, row_ambig_drop, row_elig_422, row_elig_2xx, row_unrelated ].each do |row|
      assert_equal [ "authorized", "school_disabled" ], row.reload.values_at(:state, :reason_code)
    end

    # Step 2: Signer loss SECOND via real user removal endpoint.
    travel_to(NOW + 30.seconds) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end

    # Every proven affected still-authorized row records signer_invalidated while preserving school_disabled & frozen attempt metadata!
    [ row_drop_422, row_drop_2xx, row_ambig_drop, row_elig_422, row_elig_2xx ].each do |row|
      row.reload
      assert_equal [ "authorized", "school_disabled" ], row.values_at(:state, :reason_code)
      assert_equal true, row.dispatch_timing["signer_invalidated"]
      assert_nil row.dispatch_timing["signer_review_ineligible"]
      assert_equal frozen_before.fetch(row.id), row.attributes.slice(*meta_keys)
    end
    # Sticky deletion row becomes not_eligible_for_email + private signer timing; unrelated ordinary row stays UNTAGGED!
    assert_equal [ "authorized", "not_eligible_for_email" ], row_sticky.reload.values_at(:state, :reason_code)
    assert_equal true, row_sticky.dispatch_timing["signer_invalidated"]
    assert_equal true, row_sticky.dispatch_timing["signer_review_ineligible"]
    assert_nil row_unrelated.reload.dispatch_timing["signer_invalidated"]
    assert_nil row_unrelated.dispatch_timing["signer_review_ineligible"]

    # Step 3: Post-signer-loss pauses/drops + scrub completion.
    Enrollment.find_by!(cohort: fixture.cohort, user: drop_422_u).update!(status: :paused)
    Enrollment.find_by!(cohort: fixture.cohort, user: drop_2xx_u).update!(status: :dropped)
    Enrollment.find_by!(cohort: fixture.cohort, user: ambig_drop_u).update!(status: :dropped)
    Enrollment.find_by!(cohort: fixture.cohort, user: unrelated_u).update!(status: :dropped)
    scrub_att = row_scrub.dup.tap { |d| d.id = row_scrub.id }
    complete(processing_request(scrub_u), operator: fixture.backup)
    assert_equal [ true, "uncertain" ], row_scrub.reload.values_at(:scrubbed, :state)

    reject_422 = CohortEmails::Transport::Response.new(status: 422, body: JSON.generate(message: "invalid"), headers: "")
    ok_2xx = ->(pid) { CohortEmails::Transport::Response.new(status: 200, body: JSON.generate(id: pid), headers: "") }
    settlement = CohortEmails::Settlement.new(clock: -> { NOW + 1.minute }, live_clock: -> { NOW + 1.minute })

    # Late definitive 422: post-loss paused learner skips privately (no alert); ambiguous post-loss drop stays uncertain privately.
    assert_nil settlement.call(row_drop_422.dup.tap { |d| d.id = row_drop_422.id }, reject_422)
    assert_equal [ "skipped", "not_eligible_for_email" ], row_drop_422.reload.values_at(:state, :reason_code)
    assert_equal true, row_drop_422.dispatch_timing["signer_review_ineligible"]
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: row_drop_422.id)

    late_ambig_settlement = CohortEmails::Settlement.new(clock: -> { NOW + 5.minutes }, live_clock: -> { NOW + 5.minutes })
    assert_nil late_ambig_settlement.call(row_ambig_drop.dup.tap { |d| d.id = row_ambig_drop.id }, reject_422)
    assert_equal [ "uncertain", "not_eligible_for_email" ], row_ambig_drop.reload.values_at(:state, :reason_code)
    assert_equal true, row_ambig_drop.dispatch_timing["signer_review_ineligible"]
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: row_ambig_drop.id)

    # Eligible control & unrelated ordinary row settle publicly with required_mail_failed (no broadening!).
    assert_nil settlement.call(row_elig_422.dup.tap { |d| d.id = row_elig_422.id }, reject_422)
    assert_equal [ "failed", "provider_rejected" ], row_elig_422.reload.values_at(:state, :reason_code)
    assert_nil row_elig_422.dispatch_timing["signer_invalidated"]
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: row_elig_422.id, reason_code: "required_mail_failed")

    assert_nil settlement.call(row_unrelated.dup.tap { |d| d.id = row_unrelated.id }, reject_422)
    assert_equal [ "failed", "provider_rejected" ], row_unrelated.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: row_unrelated.id, reason_code: "required_mail_failed")

    # Late accepted 2xx: honors receipt & idempotency while hiding post-loss drop named history; keeps eligible history visible.
    att_drop_2xx = row_drop_2xx.dup.tap { |d| d.id = row_drop_2xx.id }
    att_elig_2xx = row_elig_2xx.dup.tap { |d| d.id = row_elig_2xx.id }
    assert_equal "re_df_drop_1", settlement.call(att_drop_2xx, ok_2xx.call("re_df_drop_1"))
    assert_equal [ "accepted", nil, "re_df_drop_1" ], row_drop_2xx.reload.values_at(:state, :reason_code, :provider_id)
    assert_equal true, row_drop_2xx.dispatch_timing["signer_review_ineligible"]
    # Duplicate 2xx is idempotent.
    assert_nil settlement.call(att_drop_2xx, ok_2xx.call("re_df_drop_dup"))
    assert_equal "re_df_drop_1", row_drop_2xx.reload.provider_id

    assert_equal "re_df_elig_1", settlement.call(att_elig_2xx, ok_2xx.call("re_df_elig_1"))
    assert_equal [ "accepted", nil, "re_df_elig_1" ], row_elig_2xx.reload.values_at(:state, :reason_code, :provider_id)
    assert_nil row_elig_2xx.dispatch_timing["signer_invalidated"]
    assert_nil row_elig_2xx.dispatch_timing["signer_review_ineligible"]

    # Scrubbed late 2xx keeps scrub intact and transitions state to accepted.
    assert_nil settlement.call(scrub_att, ok_2xx.call("re_df_scrub"))
    assert_equal [ true, "accepted", nil ], row_scrub.reload.values_at(:scrubbed, :state, :provider_id)

    ctx = admin_context(fixture)
    refute Notification.visible_to(fixture.admin, context: ctx).exists?(notifiable_type: "CohortEmailAttentionItem", notifiable_id: hold_drop_2xx.id)
    assert Notification.visible_to(fixture.admin, context: ctx).exists?(notifiable_type: "CohortEmailAttentionItem", notifiable_id: hold_elig_2xx.id)
    as(fixture.admin, fixture) do |headers|
      get "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items", headers: headers
      assert_response :ok, response.body
      vis_ids = response.parsed_body.fetch("items").map { |i| i.fetch("id") }
      refute_includes vis_ids, hold_drop_2xx.id
      assert_includes vis_ids, hold_elig_2xx.id
    end
    pending_sticky.update!(status: :declined, resolved_by: fixture.admin, resolved_at: NOW, retention_note: "Cleanup")

    # --- Order 2: Cohort archive FIRST -> Approver loss SECOND (school-signed schedule whose revision was superseded by stop!) ---
    arch_fixture = school("ArchiveFirstApproverLoss", rules: ord_rules)
    approve(arch_fixture, actor: arch_fixture.signer)
    arch_occ = occurrence(arch_fixture)
    arch_drop_u = learner(arch_fixture, "af-drop")
    arch_row = make_auth.call(arch_occ, arch_drop_u)
    arch_frozen = arch_row.attributes.slice(*meta_keys)

    travel_to(NOW) do
      as(arch_fixture.admin, arch_fixture) do |headers|
        patch "/api/v1/cohorts/#{arch_fixture.cohort.id}", headers:, as: :json, params: { status: "archived" }
        assert_response :ok, response.body
      end
    end
    assert_equal [ "authorized", "cohort_archived" ], arch_row.reload.values_at(:state, :reason_code)
    assert arch_occ.schedule_revision.reload.superseded_at.present?

    # Demote the approving admin AFTER cohort archive superseded the revision.
    travel_to(NOW + 30.seconds) do
      as(arch_fixture.admin, arch_fixture) do |headers|
        patch "/api/v1/users/#{arch_fixture.signer.id}", headers:, as: :json, params: { role: "instructor" }
        assert_response :ok, response.body
      end
    end
    assert_equal [ "authorized", "cohort_archived" ], arch_row.reload.values_at(:state, :reason_code)
    assert_equal true, arch_row.dispatch_timing["signer_invalidated"]
    assert_equal arch_frozen, arch_row.attributes.slice(*meta_keys)

    Enrollment.find_by!(cohort: arch_fixture.cohort, user: arch_drop_u).update!(status: :dropped)
    assert_nil settlement.call(arch_row.dup.tap { |d| d.id = arch_row.id }, reject_422)
    assert_equal [ "skipped", "not_eligible_for_email" ], arch_row.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: arch_row.id)

    # --- Order 3: Update archive FIRST -> Confirmer loss SECOND ---
    upd_fixture = school("UpdateArchiveFirst")
    upd_u = learner(upd_fixture, "ua-drop")
    ann = Announcement.create!(school_id: upd_fixture.school.id, cohort: upd_fixture.cohort, author: upd_fixture.signer,
      title: "Archive notice", body: "Details.", audience: :cohort, status: :published, published_at: NOW - 5.minutes)
    upd_key = CohortEmails::UpdateEmail.occurrence_key(ann.id)
    upd_occ = CohortEmailOccurrence.create!(school: upd_fixture.school, cohort: upd_fixture.cohort, created_by: upd_fixture.signer,
      template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, occurrence_key: upd_key,
      source_kind: CohortEmails::UpdateEmail::SOURCE_KIND, source_key: upd_key,
      activation_version: SchoolSetting.find_by!(school_id: upd_fixture.school.id).cohort_email_activation_version,
      state: "active", scheduled_at: NOW, expires_at: NOW + 7.days,
      message_snapshot: ad_hoc_snapshot(upd_fixture, category: "required_logistics"))
    ann.update_columns(cohort_email_options: { "enabled" => true, "consent" => true,
      "actor_id" => upd_fixture.signer.id, "signer_user_id" => nil, "occurrence_id" => upd_occ.id })
    upd_row = make_auth.call(upd_occ, upd_u)
    upd_frozen = upd_row.attributes.slice(*meta_keys)

    travel_to(NOW) do
      as(upd_fixture.admin, upd_fixture) do |headers|
        delete "/api/v1/announcements/#{ann.id}", headers: headers
        assert_response :ok, response.body
      end
    end
    assert_equal [ "authorized", "update_archived" ], upd_row.reload.values_at(:state, :reason_code)

    travel_to(NOW + 30.seconds) do
      as(upd_fixture.admin, upd_fixture) { |headers| delete "/api/v1/users/#{upd_fixture.signer.id}", headers: }
      assert_response :ok
    end
    assert_equal [ "authorized", "update_archived" ], upd_row.reload.values_at(:state, :reason_code)
    assert_equal true, upd_row.dispatch_timing["signer_invalidated"]
    assert_equal upd_frozen, upd_row.attributes.slice(*meta_keys)

    Enrollment.find_by!(cohort: upd_fixture.cohort, user: upd_u).update!(status: :paused)
    assert_nil settlement.call(upd_row.dup.tap { |d| d.id = upd_row.id }, reject_422)
    assert_equal [ "skipped", "not_eligible_for_email" ], upd_row.reload.values_at(:state, :reason_code)
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: upd_row.id)
  end

  test "school disable and cohort archive close a learner paused after signer loss privately under L4/L5 before L6 while eligible and ordinary closures stay visible" do
    %i[disable archive].each do |mode|
      fixture = school("StopPaused#{mode.to_s.camelize}")
      approve(fixture)
      occ = occurrence(fixture)
      ord_rules = CohortEmails::TemplateRules.normalize(RULES.merge("signer_role_key" => "school"))
      ord_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort,
        schedule_revision: occ.schedule_revision, template_version_id: occ.template_version_id,
        template_key: "welcome", sequence_entry_key: "welcome-ordinary", occurrence_key: "entry:welcome-ordinary",
        source_kind: "fixed_schedule", source_key: "welcome-ordinary", activation_version: occ.activation_version,
        state: "active", anchor_date: START,
        message_snapshot: occ.message_snapshot.merge("rules" => ord_rules,
          "signer_inputs" => [ { "role_key" => "school", "staff_user_id" => nil } ]),
        scheduled_at: NOW.change(min: 0), expires_at: (START + 8).in_time_zone("UTC"),
        initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)

      paused_u = learner(fixture, "stop-paused")
      elig_u = learner(fixture, "stop-elig")
      ord_u = learner(fixture, "stop-ord")
      paused_row = delivery(occ, paused_u)
      elig_row = delivery(occ, elig_u)
      ord_row = delivery(ord_occ, ord_u, state: "review_required", reason_code: "reapproval_required", next_eligible_at: nil)
      ord_alert = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
        dedupe_key: "reapproval_required:delivery:#{ord_row.id}", reason_code: "reapproval_required",
        occurrence_id: ord_occ.id, recipient_delivery_id: ord_row.id)

      travel_to(NOW) do
        as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
        assert_response :ok
      end
      paused_alert = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: paused_row.id, reason_code: "signer_needs_reassignment")
      elig_alert = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: elig_row.id, reason_code: "signer_needs_reassignment")
      CohortEmails::AttentionManager.new(fixture.school, clock: -> { NOW }).call
      assert Notification.exists?(notifiable_type: "CohortEmailAttentionItem", notifiable_id: paused_alert.id)

      # Eligible at signer loss, paused afterwards. A recipient added between
      # discovery and locking (simulated by an empty first discovery) rolls
      # back and retries in lock order.
      Enrollment.find_by!(cohort: fixture.cohort, user: paused_u).update!(status: :paused)
      original = CohortEmails::CohortLifecycleHandler.method(:signer_review_recipient_ids)
      discoveries = 0
      discover = lambda do |**kwargs|
        discoveries += 1
        discoveries == 1 ? [] : original.call(**kwargs)
      end
      lock_events = []
      capture_locks = lambda do |*, payload|
        sql = payload.fetch(:sql)
        next unless sql.match?(/FOR (?:SHARE|NO KEY UPDATE|UPDATE)/i)

        table = sql[/FROM "(users|school_memberships|cohorts|cohort_email_recipient_deliveries|cohort_email_attention_items)"/, 1]
        lock_events << table if table
      end
      travel_to(NOW + 1.minute) do
        as(fixture.admin, fixture) do |headers|
          CohortEmails::CohortLifecycleHandler.stub(:signer_review_recipient_ids, discover) do
            ActiveSupport::Notifications.subscribed(capture_locks, "sql.active_record") do
              if mode == :disable
                patch "/api/v1/cohort_email_settings", headers:, as: :json, params: { enabled: false }
              else
                patch "/api/v1/cohorts/#{fixture.cohort.id}", headers:, as: :json, params: { status: "archived" }
              end
              assert_response :ok, response.body
            end
          end
        end
      end
      assert_equal 2, discoveries
      # The final attempt locks users, then memberships, then cohorts, deliveries and attention.
      final = lock_events[(lock_events.rindex("users"))..]
      assert_equal "users", final.first
      assert_operator final.index("school_memberships"), :<, final.index("cohorts")
      assert_operator final.rindex("school_memberships"), :<, final.index("cohorts")
      assert_operator final.rindex("cohorts"), :<, final.index("cohort_email_recipient_deliveries")
      assert_operator final.rindex("cohort_email_recipient_deliveries"), :<, final.index("cohort_email_attention_items")

      reason = mode == :disable ? "school_disabled" : "cohort_archived"
      # The paused learner keeps the cancel (reactivatable) but closes privately.
      assert_equal [ "cancelled", reason ], paused_row.reload.values_at(:state, :reason_code)
      assert_equal true, paused_row.dispatch_timing["signer_invalidated"]
      assert_equal true, paused_row.dispatch_timing["signer_review_ineligible"]
      assert_equal [ "no_longer_applicable", nil ], paused_alert.reload.values_at(:resolution_code, :resolved_by_id)
      # Eligible and ordinary controls keep their visible closures.
      assert_equal [ "cancelled", reason ], elig_row.reload.values_at(:state, :reason_code)
      assert_nil elig_row.dispatch_timing["signer_review_ineligible"]
      assert_equal [ "cancelled", reason ], ord_row.reload.values_at(:state, :reason_code)
      assert_nil ord_row.dispatch_timing["signer_review_ineligible"]
      [ elig_alert, ord_alert ].each { |item| assert_equal "no_longer_applicable", item.reload.resolution_code }

      ctx = admin_context(fixture)
      refute Notification.visible_to(fixture.admin, context: ctx).exists?(notifiable_type: "CohortEmailAttentionItem", notifiable_id: paused_alert.id)
      assert Notification.visible_to(fixture.admin, context: ctx).exists?(notifiable_type: "CohortEmailAttentionItem", notifiable_id: elig_alert.id)
      as(fixture.admin, fixture) { |headers| get "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items", headers: }
      assert_response :ok
      returned_ids = response.parsed_body.fetch("items").map { |item| item.fetch("id") }
      assert_not_includes returned_ids, paused_alert.id
      assert_includes returned_ids, elig_alert.id
      assert_includes returned_ids, ord_alert.id
    end

    # Default path with no signer-reviewed recipient: neither disable nor
    # archive takes a recipient membership lock.
    %i[disable archive].each do |mode|
      fixture = school("StopNoCandidate#{mode.to_s.camelize}")
      approve(fixture)
      delivery(occurrence(fixture), learner(fixture, "plain"))
      locks = []
      watch = lambda do |*, payload|
        sql = payload.fetch(:sql)
        table = sql[/FROM "(users|school_memberships)"/, 1] if sql.match?(/FOR (?:SHARE|NO KEY UPDATE|UPDATE)/i)
        locks << table if table
      end
      travel_to(NOW + 1.minute) do
        as(fixture.admin, fixture) do |headers|
          ActiveSupport::Notifications.subscribed(watch, "sql.active_record") do
            if mode == :disable
              patch "/api/v1/cohort_email_settings", headers:, as: :json, params: { enabled: false }
            else
              patch "/api/v1/cohorts/#{fixture.cohort.id}", headers:, as: :json, params: { status: "archived" }
            end
            assert_response :ok, response.body
          end
        end
      end
      # Only the existing actor users lock: no recipient membership locks.
      refute_includes locks, "school_memberships"
    end

    # Bounded: a disable whose recipients never cover rolls back with no write.
    fixture = school("StopBounded")
    approve(fixture)
    delivery(occurrence(fixture), learner(fixture, "bounded"), state: "review_required", reason_code: "signer_needs_reassignment",
      next_eligible_at: nil, dispatch_timing: TIMING.merge("signer_invalidated" => true))
    empty_fence = ->(**) { { locked_users: { fixture.admin.id => fixture.admin }, locked_memberships: {}, locked_user_ids: Set.new } }
    travel_to(NOW + 1.minute) do
      as(fixture.admin, fixture) do |headers|
        CohortEmails::CohortLifecycleHandler.stub(:lock_signer_review_recipients!, empty_fence) do
          patch "/api/v1/cohort_email_settings", headers:, as: :json, params: { enabled: false }
        end
        assert_response :conflict
      end
    end
    assert_equal true, SchoolSetting.find_by!(school_id: fixture.school.id).features["cohort_emails"]
    assert_equal "active", CohortEmailRecipientDelivery.where(school_id: fixture.school.id).sole.occurrence.state
  end

  test "posted Update edit, email turn-off and archive keep a learner paused after signer loss private while eligible and ordinary controls stay actionable" do
    fixture = school("UpdateStopPaused")
    paused_u = learner(fixture, "usp-paused")
    elig_u = learner(fixture, "usp-elig")
    setting = SchoolSetting.find_by!(school_id: fixture.school.id)
    make_update = lambda do |label, confirmer|
      announcement = Announcement.create!(school_id: fixture.school.id, cohort: fixture.cohort, author: confirmer,
        title: "#{label} update", body: "Words for #{label}.", audience: :cohort, status: :published, published_at: NOW - 10.minutes)
      draft = CohortEmails::AdHocIntent::Draft.new(subject: announcement.title, body: announcement.body,
        category: "required_logistics", signer_role_key: "school", students: true, staff: false)
      snapshot = CohortEmails::AdHocIntent.snapshot(draft,
        signer: { role_key: "school", staff_user_id: nil, name: fixture.school.name, title: nil, signature: fixture.school.name },
        school_zone: fixture.school.time_zone, send_window: WINDOW, now: NOW)
      occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, created_by: confirmer,
        template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, occurrence_key: "announcement:#{announcement.id}",
        source_kind: CohortEmails::UpdateEmail::SOURCE_KIND, source_key: "announcement:#{announcement.id}",
        activation_version: setting.cohort_email_activation_version, state: "active", scheduled_at: NOW,
        expires_at: NOW + 6.days, message_snapshot: snapshot)
      announcement.update_columns(cohort_email_options: {
        "enabled" => true, "consent" => true, "actor_id" => confirmer.id, "signer_user_id" => nil, "occurrence_id" => occ.id,
        "fingerprint" => CohortEmails::UpdateEmail.fingerprint_of(announcement)
      })
      [ announcement, occ ]
    end
    updates = %i[edit off archive].to_h do |action|
      announcement, occ = make_update.call(action, fixture.signer)
      [ action, { announcement:, occ:, paused: delivery(occ, paused_u, resolved_cutoff_at: NOW + 6.days),
        elig: delivery(occ, elig_u, resolved_cutoff_at: NOW + 6.days) } ]
    end
    ord_announcement, ord_occ = make_update.call(:ordinary, fixture.admin)
    ord_row = delivery(ord_occ, paused_u, resolved_cutoff_at: NOW + 6.days)

    travel_to(NOW) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end
    updates.each_value do |entry|
      entry[:paused_alert] = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: entry[:paused].id,
        reason_code: "signer_needs_reassignment")
      entry[:elig_alert] = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: entry[:elig].id,
        reason_code: "signer_needs_reassignment")
    end
    assert_equal "planned", ord_row.reload.state
    CohortEmails::AttentionManager.new(fixture.school, clock: -> { NOW }).call
    Enrollment.find_by!(cohort: fixture.cohort, user: paused_u).update!(status: :paused)

    travel_to(NOW + 1.minute) do
      as(fixture.admin, fixture) do |headers|
        patch "/api/v1/announcements/#{updates[:edit][:announcement].id}", headers:, as: :json,
          params: { title: "Edited update", body: "New words." }
        assert_response :ok, response.body
        patch "/api/v1/announcements/#{updates[:off][:announcement].id}", headers:, as: :json,
          params: { cohort_email: { enabled: false } }
        assert_response :ok, response.body
        delete "/api/v1/announcements/#{updates[:archive][:announcement].id}", headers: headers
        assert_response :ok, response.body
        # The ordinary Update's edit still holds its learner publicly.
        patch "/api/v1/announcements/#{ord_announcement.id}", headers:, as: :json,
          params: { title: "Edited ordinary update", body: "Other new words." }
        assert_response :ok, response.body
      end
    end

    edit = updates[:edit]
    # The edit hold stays recoverable; the paused learner's is private.
    assert_equal [ "review_required", "reapproval_required" ], edit[:paused].reload.values_at(:state, :reason_code)
    assert_equal true, edit[:paused].dispatch_timing["signer_invalidated"]
    assert_equal true, edit[:paused].dispatch_timing["signer_review_ineligible"]
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: edit[:paused].id)
    assert_equal [ "review_required", "reapproval_required" ], edit[:elig].reload.values_at(:state, :reason_code)
    assert_nil edit[:elig].dispatch_timing["signer_review_ineligible"]
    edit_elig_hold = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: edit[:elig].id, reason_code: "reapproval_required")
    assert_equal [ "review_required", "reapproval_required" ], ord_row.reload.values_at(:state, :reason_code)
    ord_hold = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: ord_row.id, reason_code: "reapproval_required")

    %i[off archive].each do |action|
      entry = updates[action]
      assert_equal [ "cancelled", "update_archived" ], entry[:paused].reload.values_at(:state, :reason_code)
      assert_equal true, entry[:paused].dispatch_timing["signer_review_ineligible"]
      assert_equal [ "cancelled", "update_archived" ], entry[:elig].reload.values_at(:state, :reason_code)
      assert_nil entry[:elig].dispatch_timing["signer_review_ineligible"]
      assert_equal "cancelled", entry[:occ].reload.state
    end
    updates.each_value do |entry|
      assert_equal [ "no_longer_applicable", nil ], entry[:paused_alert].reload.values_at(:resolution_code, :resolved_by_id)
      assert_not_nil entry[:elig_alert].reload.resolved_at
    end

    ctx = admin_context(fixture)
    visible = Notification.visible_to(fixture.admin, context: ctx).where(notifiable_type: "CohortEmailAttentionItem")
    updates.each_value do |entry|
      refute visible.exists?(notifiable_id: entry[:paused_alert].id)
      assert visible.exists?(notifiable_id: entry[:elig_alert].id)
    end
    as(fixture.admin, fixture) { |headers| get "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items", headers: }
    assert_response :ok
    returned = response.parsed_body.fetch("items")
    returned_ids = returned.map { |item| item.fetch("id") }
    returned_delivery_ids = returned.filter_map { |item| item["delivery_id"] }
    updates.each_value do |entry|
      assert_not_includes returned_delivery_ids, entry[:paused].id
      assert_includes returned_ids, entry[:elig_alert].id
    end
    assert_includes returned_ids, edit_elig_hold.id
    assert_includes returned_ids, ord_hold.id
  end

  test "signer-attributed attempts keep provenance through signer loss, reclaim and expiry quarantine so a late 2xx after a pause settles privately" do
    fixture = school("ReceiptProvenance")
    approve(fixture)
    occ = occurrence(fixture)
    reclaim_u = learner(fixture, "rp-reclaim")
    expire_u = learner(fixture, "rp-expire")
    elig_u = learner(fixture, "rp-elig")
    scrub_u = learner(fixture, "rp-scrub")
    plain_u = learner(fixture, "rp-plain")
    retry_u = learner(fixture, "rp-retry")
    auth = lambda do |user, cutoff: (NOW + 2.days)|
      { state: "authorized", reason_code: nil, attempt_number: 1, attempt_token: SecureRandom.uuid,
        first_attempted_at: NOW - 2.minutes, attempt_lease_expires_at: NOW + 2.minutes, replay_deadline_at: NOW + 22.hours,
        attempt_required_logistics: true, resolved_cutoff_at: cutoff,
        replay_body: JSON.generate(to: user.email, subject: "Welcome", html: "<p>Hi</p>") }
    end
    reclaim_row = delivery(occ, reclaim_u, **auth.call(reclaim_u))
    expire_row = delivery(occ, expire_u, **auth.call(expire_u, cutoff: NOW + 10.minutes))
    elig_row = delivery(occ, elig_u, **auth.call(elig_u))
    scrub_row = delivery(occ, scrub_u, **auth.call(scrub_u))
    retry_row = delivery(occ, retry_u, **auth.call(retry_u))
    outstanding_retry = retry_row.dup
    outstanding_retry.id = retry_row.id
    retry_row.update!(state: "retryable_uncertain", ever_ambiguous: true, attempt_token: nil, attempt_lease_expires_at: nil)

    travel_to(NOW) do
      as(fixture.admin, fixture) { |headers| delete "/api/v1/users/#{fixture.signer.id}", headers: }
      assert_response :ok
    end
    [ reclaim_row, expire_row, elig_row, scrub_row ].each do |row|
      assert_equal [ "authorized", "reapproval_required", true ], row.reload.values_at(:state, :reason_code).push(row.dispatch_timing["signer_invalidated"])
    end
    assert_equal [ "uncertain", "signer_needs_reassignment" ], retry_row.reload.values_at(:state, :reason_code)
    assert_equal true, retry_row.dispatch_timing["signer_invalidated"]
    assert_nil retry_row.dispatch_timing["signer_review_ineligible"]

    # A non-signer control on a school-signed occasion.
    ord_rules = CohortEmails::TemplateRules.normalize(RULES.merge("signer_role_key" => "school"))
    plain_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort,
      schedule_revision: CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort), template_version_id: occ.template_version_id,
      template_key: "welcome", sequence_entry_key: "welcome-plain", occurrence_key: "entry:welcome-plain",
      source_kind: "fixed_schedule", source_key: "welcome-plain", activation_version: occ.activation_version,
      state: "active", anchor_date: START, message_snapshot: occ.message_snapshot.merge("rules" => ord_rules,
        "signer_inputs" => [ { "role_key" => "school", "staff_user_id" => nil } ]),
      scheduled_at: NOW.change(min: 0), expires_at: (START + 8).in_time_zone("UTC"),
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)
    plain_row = delivery(plain_occ, plain_u, **auth.call(plain_u), reason_code: "reapproval_required")
    attempts = [ reclaim_row, expire_row, elig_row, scrub_row, plain_row ].to_h { |row| [ row.id, row.dup.tap { |copy| copy.id = row.id } ] }
    attempts[retry_row.id] = outstanding_retry
    frozen_keys = %w[attempt_approval_digest attempt_required_logistics first_attempted_at attempt_number]
    frozen = [ reclaim_row, expire_row, retry_row ].to_h { |row| [ row.id, row.reload.attributes.slice(*frozen_keys) ] }

    # Reclaim and expiry quarantine eligible learners as uncertain with a
    # required alert, keeping durable signer provenance.
    reclaim_now = NOW + 5.minutes
    [ reclaim_row, elig_row, plain_row ].each do |row|
      candidate = CohortEmailRecipientDelivery.includes(:occurrence).find(row.id)
      assert_nil CohortEmails::DeliveryAttempt.new(transport: refusing_transport, clock: -> { reclaim_now }, live_clock: -> { reclaim_now })
        .call(candidate, body: body_for(row), signer_ids: {}) { true }
    end
    expire_now = NOW + 15.minutes
    CohortEmails::MaintenancePass.new(clock: -> { expire_now }, live_clock: -> { expire_now }).call(school_id: fixture.school.id)
    [ reclaim_row, expire_row, elig_row ].each do |row|
      assert_equal "uncertain", row.reload.state
      assert_equal true, row.dispatch_timing["signer_invalidated"]
      assert_nil row.dispatch_timing["signer_review_ineligible"]
      assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: row.id, reason_code: "required_mail_uncertain")
    end
    assert_equal "uncertain", plain_row.reload.state
    assert_nil plain_row.dispatch_timing["signer_invalidated"]
    alerts = [ reclaim_row, expire_row, retry_row, elig_row, plain_row ].to_h do |row|
      [ row.id, CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: row.id, reason_code: "required_mail_uncertain") ]
    end
    CohortEmails::AttentionManager.new(fixture.school, clock: -> { expire_now }).call

    # The learners pause; the scrubbed learner's deletion completes.
    [ reclaim_u, expire_u, retry_u, plain_u ].each { |user| Enrollment.find_by!(cohort: fixture.cohort, user:).update!(status: :paused) }
    complete(processing_request(scrub_u), operator: fixture.backup)

    ok = ->(id) { CohortEmails::Transport::Response.new(status: 200, body: JSON.generate(id:), headers: "") }
    settlement = CohortEmails::Settlement.new(clock: -> { expire_now + 1.minute }, live_clock: -> { expire_now + 1.minute })
    [ reclaim_row, expire_row, retry_row ].each do |row|
      assert_equal "late-#{row.id}", settlement.call(attempts.fetch(row.id), ok.call("late-#{row.id}"))
      assert_equal [ "accepted", nil, "late-#{row.id}" ], row.reload.values_at(:state, :reason_code, :provider_id)
      assert_equal true, row.dispatch_timing["signer_review_ineligible"]
      assert_equal frozen.fetch(row.id), row.attributes.slice(*frozen_keys)
      assert_equal [ "cleared_automatically", nil ], alerts.fetch(row.id).reload.values_at(:resolution_code, :resolved_by_id)
      # Idempotent on a repeat receipt.
      assert_nil settlement.call(attempts.fetch(row.id), ok.call("late-#{row.id}-again"))
      assert_equal "late-#{row.id}", row.reload.provider_id
    end
    # Eligible control: accepted with flags cleared and the closure visible.
    assert_equal "late-#{elig_row.id}", settlement.call(attempts.fetch(elig_row.id), ok.call("late-#{elig_row.id}"))
    assert_equal [ "accepted", nil ], elig_row.reload.values_at(:state, :reason_code)
    assert_nil elig_row.dispatch_timing["signer_invalidated"]
    assert_nil elig_row.dispatch_timing["signer_review_ineligible"]
    # Non-signer control keeps the fast path.
    assert_equal "late-#{plain_row.id}", settlement.call(attempts.fetch(plain_row.id), ok.call("late-#{plain_row.id}"))
    assert_equal "accepted", plain_row.reload.state
    assert_nil plain_row.dispatch_timing["signer_review_ineligible"]
    # Scrubbed control: accepted without tracking.
    assert_nil settlement.call(attempts.fetch(scrub_row.id), ok.call("late-#{scrub_row.id}"))
    assert_equal [ true, "accepted", nil ], scrub_row.reload.values_at(:scrubbed, :state, :provider_id)

    ctx = admin_context(fixture)
    visible = Notification.visible_to(fixture.admin, context: ctx).where(notifiable_type: "CohortEmailAttentionItem")
    refute visible.exists?(notifiable_id: alerts.fetch(reclaim_row.id).id)
    refute visible.exists?(notifiable_id: alerts.fetch(expire_row.id).id)
    refute visible.exists?(notifiable_id: alerts.fetch(retry_row.id).id)
    assert visible.exists?(notifiable_id: alerts.fetch(elig_row.id).id)
    as(fixture.admin, fixture) { |headers| get "/api/v1/cohorts/#{fixture.cohort.id}/email_attention_items", headers: }
    assert_response :ok
    returned_ids = response.parsed_body.fetch("items").map { |item| item.fetch("id") }
    assert_not_includes returned_ids, alerts.fetch(reclaim_row.id).id
    assert_not_includes returned_ids, alerts.fetch(expire_row.id).id
    assert_not_includes returned_ids, alerts.fetch(retry_row.id).id
    assert_includes returned_ids, alerts.fetch(elig_row.id).id
    assert_includes returned_ids, alerts.fetch(plain_row.id).id
  end

  test "unchanged reapproval targets signer-held rows on scheduled and manual occasions while ordinary siblings, progress retry and fan-out stay as they were" do
    fixture = school("TargetedSignerHold")
    add_manual(fixture)
    other_v1 = CohortEmailTemplateVersion.create!(school: fixture.school, template_key: "other_notice", version: 1,
      name: "Other v1", subject: "Other {first_name}", body: "Initial other notice.",
      rules: CohortEmails::TemplateRules.normalize(RULES.merge("signer_role_key" => "school")))
    cfg = CohortEmailConfiguration.find_by!(cohort: fixture.cohort)
    overrides = cfg.sequence_overrides.deep_dup
    overrides.fetch("entries") << { "key" => "other_notice", "template_key" => "other_notice",
      "template_version_id" => other_v1.id, "variant_overrides" => {} }
    cfg.update!(sequence_overrides: overrides)
    approve(fixture)
    rev_1 = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort)
    entries = rev_1.schedule_snapshot.fetch("entries").index_by { |entry| entry["sequence_entry_key"] }
    fanout = { initial_fanout_last_enrollment_id: 7, initial_fanout_completed_at: NOW - 1.day, staff_fanout_completed_at: NOW - 1.day }
    sched_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, schedule_revision: rev_1,
      template_version_id: entries.fetch("welcome").fetch("template_version_id"), template_key: "welcome",
      sequence_entry_key: "welcome", occurrence_key: "entry:welcome", source_kind: "fixed_schedule", source_key: "welcome",
      activation_version: rev_1.activation_version, state: "active", anchor_date: START, message_snapshot: entries.fetch("welcome"),
      scheduled_at: NOW.change(min: 0), expires_at: (START + 8).in_time_zone("UTC"), **fanout)
    manual_occ = CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, schedule_revision: rev_1,
      created_by: fixture.admin, template_version_id: entries.fetch("blockers").fetch("template_version_id"),
      template_key: "blockers", sequence_entry_key: "blockers", occurrence_key: "entry:blockers:manual:1",
      source_kind: "manual", source_key: "blockers", activation_version: rev_1.activation_version, state: "active",
      anchor_date: nil, message_snapshot: entries.fetch("blockers"), scheduled_at: NOW.change(min: 0),
      expires_at: (START + 8).in_time_zone("UTC"), **fanout)

    signer_timing = TIMING.merge("signer_invalidated" => true)
    rows = {}
    [ [ :sched, sched_occ ], [ :manual, manual_occ ] ].each do |kind, occ|
      held_u = learner(fixture, "tsh-#{kind}-held")
      paused_u = learner(fixture, "tsh-#{kind}-paused")
      rows[kind] = {
        held: delivery(occ, held_u, state: "review_required", reason_code: "signer_needs_reassignment", next_eligible_at: nil,
          resolved_cutoff_at: NOW + 7.days, dispatch_timing: signer_timing),
        paused: delivery(occ, paused_u, state: "review_required", reason_code: "signer_needs_reassignment", next_eligible_at: nil,
          resolved_cutoff_at: NOW + 7.days, dispatch_timing: signer_timing),
        planned: delivery(occ, learner(fixture, "tsh-#{kind}-planned"), state: "planned", next_eligible_at: NOW + 1.day,
          queue_lease_token: SecureRandom.uuid, queue_lease_expires_at: NOW + 1.day, resolved_cutoff_at: NOW + 7.days),
        heldsend: delivery(occ, learner(fixture, "tsh-#{kind}-heldsend"), state: "held", next_eligible_at: NOW + 2.days,
          resolved_cutoff_at: NOW + 7.days),
        retry: delivery(occ, learner(fixture, "tsh-#{kind}-retry"), state: "retryable_uncertain", ever_ambiguous: true,
          first_attempted_at: NOW - 5.minutes, attempt_number: 1, next_eligible_at: NOW + 3.hours,
          replay_body: '{"to":"retry@example.test"}', replay_deadline_at: NOW + 20.hours, resolved_cutoff_at: NOW + 7.days),
        progress: delivery(occ, learner(fixture, "tsh-#{kind}-progress"), state: "review_required", reason_code: "progress_unavailable",
          next_eligible_at: nil, resolved_cutoff_at: NOW + 7.days)
      }
      rows[kind][:alert] = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
        dedupe_key: "signer_needs_reassignment:delivery:#{rows[kind][:held].id}", reason_code: "signer_needs_reassignment",
        schedule_revision_id: rev_1.id, occurrence_id: occ.id, recipient_delivery_id: rows[kind][:held].id)
      rows[kind][:paused_alert] = CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort,
        dedupe_key: "signer_needs_reassignment:delivery:#{rows[kind][:paused].id}", reason_code: "signer_needs_reassignment",
        schedule_revision_id: rev_1.id, occurrence_id: occ.id, recipient_delivery_id: rows[kind][:paused].id)
      Enrollment.find_by!(cohort: fixture.cohort, user: paused_u).update!(status: :paused)
    end
    sibling_keys = %w[state reason_code next_eligible_at queue_lease_token queue_lease_expires_at replay_body dispatch_timing]
    sibling_snapshots = rows.values.flat_map { |set| set.values_at(:planned, :heldsend, :retry) }
      .to_h { |row| [ row.id, row.reload.attributes.slice(*sibling_keys) ] }
    occurrence_keys = %w[state scheduled_at initial_fanout_last_enrollment_id initial_fanout_completed_at staff_fanout_completed_at message_snapshot]
    occurrence_snapshots = [ sched_occ, manual_occ ].to_h { |occ| [ occ.id, occ.reload.attributes.slice(*occurrence_keys) ] }

    other_v2 = CohortEmailTemplateVersion.create!(school: fixture.school, template_key: "other_notice", version: 2,
      name: "Other v2", subject: "Updated other {first_name}", body: "Updated body for a different entry.",
      rules: CohortEmails::TemplateRules.normalize(RULES.merge("signer_role_key" => "school")))
    travel_to(NOW + 3.minutes) do
      tl = timeline(fixture, fixture.admin)
      as(fixture.admin, fixture) do |headers|
        patch "/api/v1/cohorts/#{fixture.cohort.id}/email_schedule/template", headers:, as: :json,
          params: { draft_fingerprint: tl.fetch("draft_fingerprint"), activation_version: tl.fetch("activation_version"),
            entry_key: "other_notice", template_version_id: other_v2.id }
        assert_response :ok, response.body
        adopted = response.parsed_body
        post "/api/v1/cohorts/#{fixture.cohort.id}/email_schedule/approve", headers:, as: :json,
          params: { draft_fingerprint: adopted.fetch("draft_fingerprint"), activation_version: adopted.fetch("activation_version"),
            acknowledge_date_shift_warnings: true }
        assert_response :ok, response.body
      end
    end
    rev_2 = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort)
    assert_not_equal rev_1.id, rev_2.id

    rows.each do |kind, set|
      # Signer-held rows replan with fresh timing and keep provenance; the
      # eligible review resolves and the paused learner's stays private.
      held = set[:held].reload
      assert_equal [ "planned", nil ], held.values_at(:state, :reason_code), kind
      assert_not_nil held.next_eligible_at
      assert_equal true, held.dispatch_timing["signer_invalidated"]
      assert_nil held.dispatch_timing["signer_review_ineligible"]
      assert_equal [ "reapproved", fixture.admin.id ], set[:alert].reload.values_at(:resolution_code, :resolved_by_id)
      paused = set[:paused].reload
      assert_equal "planned", paused.state
      assert_equal true, paused.dispatch_timing["signer_review_ineligible"]
      assert_equal [ "no_longer_applicable", nil ], set[:paused_alert].reload.values_at(:resolution_code, :resolved_by_id)
      # #823: the unattempted progress hold retries before cutoff.
      assert_equal [ "planned", nil ], set[:progress].reload.values_at(:state, :reason_code)
      # Ordinary planned, held and retry siblings keep leases and timing.
      set.values_at(:planned, :heldsend, :retry).each do |row|
        assert_equal sibling_snapshots.fetch(row.id), row.reload.attributes.slice(*sibling_keys), "#{kind} sibling #{row.state}"
      end
    end
    [ sched_occ, manual_occ ].each do |occ|
      assert_equal rev_2.id, occ.reload.schedule_revision_id
      assert_equal occurrence_snapshots.fetch(occ.id).except("message_snapshot"), occ.attributes.slice(*occurrence_keys).except("message_snapshot")
    end
    assert_equal occurrence_snapshots.fetch(sched_occ.id)["message_snapshot"], sched_occ.message_snapshot

    # Changed timing control: a new send window replans ordinary rows too.
    planned = rows[:sched][:planned]
    widen_window(fixture)
    travel_to(NOW + 4.minutes) do
      tl = timeline(fixture, fixture.admin)
      as(fixture.admin, fixture) do |headers|
        post "/api/v1/cohorts/#{fixture.cohort.id}/email_schedule/approve", headers:, as: :json,
          params: { draft_fingerprint: tl.fetch("draft_fingerprint"), activation_version: tl.fetch("activation_version"),
            acknowledge_date_shift_warnings: true }
        assert_response :ok, response.body
      end
    end
    assert_nil planned.reload.queue_lease_token
    assert_not_equal sibling_snapshots.fetch(planned.id)["dispatch_timing"], planned.dispatch_timing
  end

  test "cohort PATCH retry after a missing recipient lock keeps the request's curriculum baseline and refuses a moved copy with no write" do
    fixture = school("PatchBaseline")
    approve(fixture)
    occ = occurrence(fixture)
    row = delivery(occ, person("PatchBaseline-unenrolled", fixture.school, :student), state: "review_required", reason_code: "signer_needs_reassignment",
      next_eligible_at: nil, dispatch_timing: TIMING.merge("signer_invalidated" => true))
    other_curriculum = Curriculum.create!(school_id: fixture.school.id, name: "PatchBaseline copy")
    original_curriculum_id = fixture.cohort.curriculum_id
    original_discover = CohortEmails::CohortLifecycleHandler.method(:signer_review_recipient_ids)
    original_new = CohortEmails::ScheduleApprover::MissingRecipientLocks.method(:new)

    run_patch = lambda do |move:|
      discoveries = 0
      discover = lambda do |**kwargs|
        discoveries += 1
        discoveries == 1 ? [] : original_discover.call(**kwargs)
      end
      # The copy commits after the first attempt rolls back and before the retry reloads the cohort.
      missing = lambda do |ids|
        original_new.call(ids).tap do |error|
          next unless move

          error.define_singleton_method(:user_ids) do
            Cohort.where(id: fixture.cohort.id).update_all(curriculum_id: other_curriculum.id)
            super()
          end
        end
      end
      travel_to(NOW + 1.minute) do
        as(fixture.admin, fixture) do |headers|
          CohortEmails::CohortLifecycleHandler.stub(:signer_review_recipient_ids, discover) do
            CohortEmails::ScheduleApprover::MissingRecipientLocks.stub(:new, missing) do
              patch "/api/v1/cohorts/#{fixture.cohort.id}", headers:, as: :json, params: { course_delivery: "self_paced" }
            end
          end
        end
      end
      discoveries
    end

    revision_before = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort)
    run_patch.call(move: true)
    assert_response :conflict
    assert_equal "content_moved", response.parsed_body["code"]
    cohort = Cohort.find(fixture.cohort.id)
    assert_equal other_curriculum.id, cohort.curriculum_id
    assert_not_equal "self_paced", cohort.course_delivery
    assert_nil revision_before.reload.superseded_at
    assert_equal [ "review_required", "signer_needs_reassignment" ], row.reload.values_at(:state, :reason_code)

    # Control: the same retry with an unchanged curriculum saves.
    Cohort.where(id: fixture.cohort.id).update_all(curriculum_id: original_curriculum_id)
    assert_equal 2, run_patch.call(move: false)
    assert_response :ok, response.body
    assert_equal "self_paced", Cohort.find(fixture.cohort.id).course_delivery
    assert_not_nil revision_before.reload.superseded_at
  end

  private

  def school(name, signer: nil, signer_role: :admin, rules: RULES)
    school = School.create!(name: "#{name} School", slug: "#{@prefix}-#{@schools.size}", time_zone: "UTC")
    @schools << school
    ENV["ACTIVE_SCHOOL_SLUGS"] = @schools.map(&:slug).join(",")
    SchoolSetting.create!(school_id: school.id, features: { "cohort_emails" => true }, cohort_email_reply_to: "help@example.test")
    curriculum = Curriculum.create!(school_id: school.id, name: "#{name} curriculum")
    cohort = Cohort.create!(school_id: school.id, curriculum:, name: "#{name} cohort", start_date: START, end_date: START + 7, status: :active)
    admin = person("#{name}-admin", school, :admin)
    backup = person("#{name}-backup", school, :admin)
    signer ||= person("#{name}-signer", nil, nil)
    school.school_memberships.create!(user: signer, role: signer_role, state: :active)
    CohortInstructorAssignment.create!(cohort:, user: signer) if signer_role == :instructor
    template = CohortEmailTemplateVersion.create!(school:, template_key: "welcome", version: 1, name: "Welcome",
      subject: "Welcome {first_name}", body: "See you in class.", rules:)
    CohortEmailConfiguration.create!(school:, cohort:,
      phase_bindings: { "live" => { "label" => "Live class", "start_anchor" => { "kind" => "cohort_start" },
        "end_anchor" => { "kind" => "cohort_end" } } },
      send_window_override: { "weekdays" => WINDOW.fetch("weekdays"), "start_minute" => 540, "end_minute" => 720 },
      sequence_overrides: { "mode" => "custom", "omitted_keys" => [], "entries" => [
        { "key" => "welcome", "template_key" => "welcome", "template_version_id" => template.id, "variant_overrides" => {} }
      ] })
    CohortEmailRoleAssignment.create!(school:, cohort:, role_key: "program_lead", staff_user: signer)
    Fixture.new(school:, cohort:, admin:, backup:, signer:)
  end

  def person(name, school, role)
    identity = "#{@prefix}-#{name.parameterize}"
    first, last = name.split("-", 2).map(&:capitalize)
    user = User.create!(clerk_id: identity, email: "#{identity}@example.test", role: :student, first_name: first, last_name: last)
    @users << user
    school.school_memberships.create!(user:, role:, state: :active) if school
    user
  end

  def learner(fixture, name)
    person("#{fixture.school.name.split.first}-#{name}", fixture.school, :student).tap do |user|
      Enrollment.create!(school_id: fixture.school.id, cohort: fixture.cohort, user:, status: :active)
    end
  end

  def assign_as_prior_instructor(school, cohort, user)
    membership = SchoolMembership.find_by!(school:, user:)
    membership.update!(role: :instructor)
    CohortInstructorAssignment.create!(cohort:, user:)
    membership.update!(role: :admin)
  end

  def admin_context(fixture, user = fixture.admin)
    SchoolContext.from_membership(SchoolMembership.find_by!(school: fixture.school, user:))
  end

  def as(user, fixture)
    ClerkAuth.stub(:verify, { "sub" => user.clerk_id, "email" => user.email }) do
      yield({ "Authorization" => "Bearer test_token", "X-School-Slug" => fixture.school.slug })
    end
  end

  # The admin's own approval, from the timeline they reviewed.
  def approve(fixture, actor: fixture.admin)
    context = admin_context(fixture, actor)
    setting = SchoolSetting.find_by!(school_id: fixture.school.id)
    timeline = CohortEmails::TimelineBuilder.new(Cohort.find(fixture.cohort.id), school: fixture.school, setting:, context:, admin: true)
    CohortEmails::ScheduleApprover.new(fixture.cohort.id, actor:, context:)
      .approve!(fingerprint: timeline.fingerprint, activation_version: setting.cohort_email_activation_version, acknowledge: true)
  end

  # A manual entry the School signs, after the dated welcome entry.
  def add_manual(fixture)
    template = CohortEmailTemplateVersion.create!(school: fixture.school, template_key: "blockers", version: 1, name: "Blockers",
      subject: "Blockers notice", body: "Hello {first_name}.", rules: { "trigger" => { "kind" => "manual" },
        "signer_role_key" => "school", "recipient_local_send_window" => false })
    configuration = CohortEmailConfiguration.find_by!(cohort: fixture.cohort)
    overrides = configuration.sequence_overrides.deep_dup
    overrides.fetch("entries") << { "key" => "blockers", "template_key" => "blockers", "template_version_id" => template.id,
      "variant_overrides" => {} }
    configuration.update!(sequence_overrides: overrides)
  end

  def confirm_manual(fixture, actor)
    revision = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort).revision
    CohortEmails::ManualOccasion.new(fixture.cohort.id, actor:, context: admin_context(fixture, actor), clock: -> { NOW })
      .confirm!(entry_key: "blockers", client_request_id: SecureRandom.hex(16), revision:,
        activation_version: SchoolSetting.find_by!(school_id: fixture.school.id).cohort_email_activation_version)
  end

  # A material change, so the schedule can be approved again.
  def widen_window(fixture)
    CohortEmailConfiguration.find_by!(cohort: fixture.cohort)
      .update!(send_window_override: { "weekdays" => WINDOW.fetch("weekdays"), "start_minute" => 540, "end_minute" => 660 })
  end

  def timeline(fixture, user)
    as(user, fixture) { |headers| get "/api/v1/cohorts/#{fixture.cohort.id}/email_timeline", headers: }
    assert_response :ok
    response.parsed_body
  end

  def plan(fixture) = CohortEmails::Planner.new(clock: -> { NOW }).call(school_id: fixture.school.id)

  # An open "Signer needs reassignment" item on a held learner delivery.
  def open_item(fixture)
    occurrence = occurrence(fixture)
    row = delivery(occurrence, learner(fixture, "held"), state: "review_required", reason_code: "signer_needs_reassignment")
    CohortEmailAttentionItem.create_or_find_open!(cohort: fixture.cohort, dedupe_key: "signer_needs_reassignment:delivery:#{row.id}",
      reason_code: "signer_needs_reassignment", schedule_revision_id: occurrence.schedule_revision_id, occurrence_id: occurrence.id,
      recipient_delivery_id: row.id)
  end

  # The pause and resolution controllers' lock order: school, settings, then the service.
  def with_admin_write(fixture)
    ApplicationRecord.transaction do
      school = School.lock("FOR NO KEY UPDATE").find(fixture.school.id)
      setting = SchoolSetting.find_by!(school_id: school.id)
      setting.lock!("FOR SHARE")
      yield school, setting, Cohort.find(fixture.cohort.id)
    end
  end

  def change_pause(fixture, actor, pause:)
    with_admin_write(fixture) do |school, setting, cohort|
      CohortEmails::DispatchControl.new(cohort, actor:, school:).change!(pause:, setting:)
    end
  end

  def resolve(fixture, actor, item)
    with_admin_write(fixture) do |school, setting, cohort|
      CohortEmails::AttentionResolution.call(cohort:, school:, setting:, item_id: item.id, actor:, outcome: "resolved_separately",
        reviewed_outcome: nil, reconciled: nil, acknowledge: nil)
    end
  end

  # Cohort email rows that record the person as the acting staff member.
  def attributed_to(user)
    {
      paused: CohortEmailDispatchControl.where(paused_by_id: user.id).ids,
      resolved: CohortEmailAttentionItem.where(resolved_by_id: user.id).ids,
      approved: CohortEmailScheduleRevision.where(approved_by_id: user.id).ids,
      confirmed: CohortEmailOccurrence.where(created_by_id: user.id).ids,
      authored: CohortEmailTemplateVersion.where(created_by_id: user.id).ids
    }.reject { |_, ids| ids.empty? }
  end

  def remap(fixture, user)
    revision = as(fixture.admin, fixture) do |headers|
      get "/api/v1/cohorts/#{fixture.cohort.id}/email_role_assignments", headers: headers
      assert_response :ok, response.body
      response.parsed_body.fetch("revision")
    end
    as(fixture.admin, fixture) do |headers|
      patch "/api/v1/cohorts/#{fixture.cohort.id}/email_role_assignments", headers:, as: :json,
        params: { revision:, assignments: { program_lead: { staff_user_id: user.id } } }
    end
    assert_response :ok
  end

  def timeline_errors(fixture)
    as(fixture.admin, fixture) { |headers| get "/api/v1/cohorts/#{fixture.cohort.id}/email_timeline", headers: }
    assert_response :ok
    response.parsed_body.fetch("validation_errors").map { |error| error.slice("code", "message") }
  end

  # The same cohort setup with the role never mapped.
  def unmapped_role_errors
    fixture = school("Unmapped")
    CohortEmailRoleAssignment.where(cohort: fixture.cohort).delete_all
    timeline_errors(fixture)
  end

  def send_log(fixture)
    CohortEmails::SendLogQuery.new(fixture.cohort).call.fetch(:deliveries)
  end

  def occurrence(fixture, entry_key: "welcome")
    revision = CohortEmailScheduleRevision.active.find_by!(cohort: fixture.cohort)
    entry = revision.schedule_snapshot.fetch("entries").find { |item| item["sequence_entry_key"] == entry_key } ||
      revision.schedule_snapshot.fetch("entries").sole
    CohortEmailOccurrence.create!(school: fixture.school, cohort: fixture.cohort, schedule_revision: revision,
      template_version_id: entry.fetch("template_version_id"), template_key: entry.fetch("template_key"),
      sequence_entry_key: entry.fetch("sequence_entry_key"), occurrence_key: "entry:#{entry.fetch('sequence_entry_key')}",
      source_kind: "fixed_schedule", source_key: entry.fetch("sequence_entry_key"),
      activation_version: revision.activation_version, state: "active", anchor_date: START, message_snapshot: entry,
      scheduled_at: NOW.change(min: 0), expires_at: (START + 8).in_time_zone("UTC"),
      initial_fanout_last_enrollment_id: 0, initial_fanout_completed_at: NOW, staff_fanout_completed_at: NOW)
  end

  def delivery(occurrence, user, **attributes)
    CohortEmailRecipientDelivery.create!({ school_id: occurrence.school_id, occurrence:, recipient_user: user,
      recipient_key: "k1:#{SecureRandom.hex(32)}", state: "planned", next_eligible_at: NOW.change(min: 0),
      resolved_cutoff_at: occurrence.expires_at, dispatch_timing: TIMING }.merge(attributes))
  end

  def attempted(state)
    { state:, variant_key: "default", attempt_token: SecureRandom.uuid, attempt_number: 1, first_attempted_at: NOW - 1.hour,
      replay_deadline_at: NOW + 22.hours, replay_body: JSON.generate(to: "replay@example.test", html: "Old signer"),
      attempt_approval_digest: "d" * 64, attempt_required_logistics: true, next_eligible_at: NOW }
  end

  def processing_request(user)
    DataDeletionRequest.create!(user:).tap { |request| request.update!(status: :processing) }
  end

  def complete(request, operator:)
    DataDeletionRequest.find(request.id).update!(status: :completed, resolved_by: operator, resolved_at: Time.current,
      retention_note: "Synthetic deletion completed")
  end

  def dispatch(fixture, sent, transport: accepting_transport(sent), at: NOW)
    CohortEmails::Dispatcher.new(transport:, clock: -> { at }, monotonic: -> { @elapsed },
      sleeper: ->(seconds) { @elapsed += seconds }).call(school_id: fixture.school.id)
  end

  def body_for(row) = JSON.generate(to: row.recipient_user.email, subject: "Synthetic notice")

  def attempt(row, transport:, signer_ids: {}, &authorize)
    authorize ||= proc { true }
    candidate = CohortEmailRecipientDelivery.includes(:occurrence).find(row.id)
    CohortEmails::DeliveryAttempt.new(transport:, clock: -> { NOW })
      .call(candidate, body: body_for(row), signer_ids:, approved_signer_ids: signer_ids.values, &authorize)
  end

  # Leaves the delivery authorized with the provider's answer in hand, as a worker holds it before settling.
  def in_flight(row, fixture)
    pending = Object.new.tap { |stub| stub.define_singleton_method(:post!) { |*, **| :pending } }
    result = attempt(row, transport: pending, signer_ids: { "program_lead" => fixture.signer.id })
    assert_equal "authorized", row.reload.state
    result.with(response: CohortEmails::Transport::Response.new(status: 200, body: JSON.generate(id: "late-#{row.id}"), headers: ""))
  end

  def accepting_transport(sent)
    Object.new.tap do |stub|
      stub.define_singleton_method(:post!) do |attempt, **|
        CohortEmails::Transport.require_committed_transaction!
        sent << JSON.parse(attempt.replay_body)
        CohortEmails::Transport::Response.new(status: 200, body: JSON.generate(id: "sent-#{attempt.id}-#{attempt.attempt_number}"), headers: "")
      end
    end
  end

  def refusing_transport
    Object.new.tap { |stub| stub.define_singleton_method(:post!) { |*, **| raise "No provider call is expected" } }
  end

  # The signer whose deletion or revocation completed is gone from stored copy.
  def assert_not_named(user, school: nil)
    scope = ->(model) { school ? model.where(school_id: school.id) : model.all }
    copies = scope.call(CohortEmailScheduleRevision).pluck(:schedule_snapshot) + scope.call(CohortEmailOccurrence).pluck(:message_snapshot)
    refute_empty copies
    copies.each do |copy|
      refute_includes copy.to_json, user.full_name
      refute_includes copy.to_json, %("staff_user_id":#{user.id})
    end
  end

  def prepare_blocker(name, fixture)
    case name
    when :reapprove
      # A material change the admin approves while dispatch authorizes.
      CohortEmailConfiguration.find_by!(cohort: fixture.cohort)
        .update!(send_window_override: { "weekdays" => WINDOW.fetch("weekdays"), "start_minute" => 540, "end_minute" => 660 })
    when :approver_demotion
      nil
    end
  end

  def race_transaction(&)
    ApplicationRecord.transaction do
      ApplicationRecord.connection.execute("SET LOCAL lock_timeout = '#{RACE_LOCK_TIMEOUT}'")
      yield
    end
  end

  def capture_sql
    queries = []
    callback = lambda do |*, event|
      queries << self.class.binds(event.fetch(:sql).gsub(/\s+/, " ").strip) unless event[:name] == "SCHEMA" || event[:cached]
    end
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
    queries
  end

  def capture_attention_locks(&)
    capture_sql(&).select { |sql| sql.include?("cohort_email_attention_items") && sql.match?(/FOR NO KEY UPDATE|FOR UPDATE/i) }
  end

  def capture_cohort_lock_ids
    ids = []
    callback = lambda do |*, event|
      next if event[:name] == "SCHEMA" || event[:cached]

      sql = event.fetch(:sql).gsub(/\s+/, " ").strip
      next unless sql.match?(/FROM "cohorts".* FOR /i)

      binds = Array(event[:type_casted_binds]).presence || Array(event[:binds]).map(&:value_for_database)
      if binds.any?
        ids.concat(binds.filter_map { |value| Integer(value, exception: false) })
      else
        where_clause = sql[/WHERE (.+?)(?:ORDER BY|LIMIT|FOR )/i, 1].to_s
        ids.concat(where_clause.scan(/\b\d+\b/).map(&:to_i))
      end
    end
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
    ids.uniq
  end

  def ad_hoc_snapshot(fixture, category: "optional")
    draft = CohortEmails::AdHocIntent::Draft.new(
      subject: "Quick update",
      body: "Hello {first_name}",
      category:,
      signer_role_key: CohortEmails::SignerResolver::SCHOOL_ROLE,
      students: true,
      staff: false
    )
    CohortEmails::AdHocIntent.snapshot(
      draft,
      signer: { role_key: CohortEmails::SignerResolver::SCHOOL_ROLE, staff_user_id: nil, name: fixture.school.name, title: nil, signature: fixture.school.name },
      school_zone: fixture.school.time_zone,
      send_window: WINDOW,
      now: NOW
    )
  end
end
