require "test_helper"
require "minitest/mock"
require_relative "../support/row_lock_race_helpers"

# A requester's own cohort email stops while their deletion request is open, and
# completing the request scrubs them from cohort email records in every school.
class CohortEmailDeletionScrubTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup
  include RowLockRaceHelpers

  KEY_ENV = CohortEmails::RecipientKey::ENV_NAME
  ENV_KEYS = [ "ACTIVE_SCHOOL_SLUGS", "RESEND_FROM_EMAIL", "SCHOOL_SEND_BUDGETS", KEY_ENV ].freeze
  NOW = Time.utc(2027, 3, 15, 9) # a Monday, inside the 09:00-12:00 UTC window
  WINDOW = { "start_minute" => 540, "end_minute" => 720, "weekdays" => CohortEmails::TemplateRules::WEEKDAYS }.freeze
  EMAIL_WRITE = /\b(?:INSERT\s+INTO|UPDATE|DELETE\s+FROM)\s+"?cohort_email_/i
  RACE_LOCK_TIMEOUT = "5s".freeze
  LOCK_FAILURES = [ PG::TRDeadlockDetected, PG::LockNotAvailable, ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout ].freeze
  # Columns a scrubbed delivery keeps. Everything else is back to its empty value.
  DELIVERY_KEPT = %w[id school_id occurrence_id recipient_key state scrubbed].freeze
  TRIGGER_KEPT = %w[id school_id cohort_id recipient_key kind source_key planned scrubbed].freeze

  # With prepared statements off (the transaction-pooler CI mode), binds arrive as literals.
  def self.binds(sql) = sql.gsub(/\$\d+|(?<=[=(,\s])\d+(?=[),\s]|\z)/, "?")

  setup do
    @threads = []
    @users = []
    @prefix = "deletion-scrub-#{SecureRandom.hex(4)}"
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    @created_csg = School.create!(id: School::CSG_ID, name: School::CSG_NAME, slug: School::CSG_SLUG, time_zone: "UTC") unless School.csg
    @school = School.create!(name: "Scrub School", slug: "#{@prefix}-a", time_zone: "UTC")
    @other = School.create!(name: "Second Scrub School", slug: "#{@prefix}-b", time_zone: "UTC")
    ENV["ACTIVE_SCHOOL_SLUGS"] = [ @school.slug, @other.slug ].join(",")
    ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
    ENV[KEY_ENV] = { current: "k1", keys: { k1: "cd" * 32 } }.to_json
    ENV.delete("SCHOOL_SEND_BUDGETS")
    @cohorts = [ @school, @other ].to_h do |school|
      SchoolSetting.create!(school_id: school.id, features: { "cohort_emails" => true }, cohort_email_reply_to: "help@example.test")
      curriculum = Curriculum.create!(school_id: school.id, name: "Scrub course")
      [ school.id, Cohort.create!(school_id: school.id, curriculum:, name: "Scrub cohort", start_date: Date.new(2027, 1, 4)) ]
    end
    @operator = person("operator", :admin)
    @learner = person("learner", :student, schools: [ @school, @other ])
    @classmate = person("classmate", :student)
  end

  teardown do
    finish_test_threads(@threads)
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] } if @original_env
    [ @school, @other ].compact.each do |school|
      cohort_ids = Cohort.where(school_id: school.id).ids
      provider_ids = CohortEmailRecipientDelivery.where(school_id: school.id).where.not(provider_id: nil).pluck(:provider_id)
      ResendMailEvent.where(provider_id: provider_ids + %w[late kept settled].map { |key| "#{key}-#{@prefix}" }).delete_all
      [
        CohortEmailAttentionItem, CohortEmailRecipientDelivery, CohortEmailOccurrence, CohortEmailScheduleRevision,
        CohortEmailDispatchControl, CohortEmailTriggerEvent, CohortEmailTemplateVersion, LearningSkipDate,
        PendingSchoolMailAcceptance, SchoolMailDelivery, Enrollment, SchoolMembership, SchoolAuditEvent, SchoolSetting
      ].each { |model| model.where(school_id: school.id).delete_all }
      Cohort.where(id: cohort_ids).delete_all
      Curriculum.where(school_id: school.id).delete_all
    end
    DataDeletionRequest.where(user_id: @users.map(&:id)).delete_all
    DataDeletionRequest.where(resolved_by_id: @users.map(&:id)).delete_all
    CalendarSubscription.where(user_id: @users.map(&:id)).delete_all
    delete_test_users(*@users)
    [ @school, @other ].compact.each(&:delete)
    if @created_csg
      SchoolAuditEvent.where(school_id: @created_csg.id).delete_all
      @created_csg.delete
    end
    NonTransactionalTestCleanup.clean_delivery_signals!
  end

  test "completion scrubs the requester's deliveries and triggers in every school and cancels queued mail" do
    welcome, reminder = occurrence(@school, "welcome"), occurrence(@school, "reminder")
    kickoff, wrap_up, summary = occurrence(@other, "kickoff"), occurrence(@other, "wrap-up"), occurrence(@other, "summary")
    fallback_timing = timing.merge("send_zone" => "UTC", "school_fallback" => true, "school_zone" => "UTC")
    queued = delivery(welcome, @learner, dispatch_timing: fallback_timing, next_eligible_at: NOW + 1.hour)
    in_flight = delivery(reminder, @learner, **attempted("authorized"))
    held = delivery(kickoff, @learner, state: "held")
    retrying = delivery(wrap_up, @learner, **attempted("retryable_uncertain"), ever_ambiguous: true, next_eligible_at: NOW + 1.hour)
    skipped = delivery(summary, @learner, state: "skipped", reason_code: "not_eligible_for_email", settled_at: NOW)
    accepted = delivery(occurrence(@school, "thanks"), @learner, **attempted("accepted"), replay_body: nil, provider_id: "kept-#{@prefix}",
      school_mail_delivery: SchoolMailDelivery.create!(school: @school, provider_id: "kept-#{@prefix}", recipient_digest: "a" * 64))
    classmate = delivery(welcome, @classmate)
    in_flight_item = attention(in_flight, "required_mail_uncertain")
    retrying_item = attention(retrying, "required_mail_uncertain")
    classmate_item = attention(classmate, "required_mail_held")
    enrollment_fact = trigger(@school, @learner, "first_enrollment", planned: false)
    certificate_fact = trigger(@other, @learner, "certificate_issued", planned: true)
    classmate_fact = trigger(@school, @classmate, "first_enrollment", planned: false)
    audit_events = SchoolAuditEvent.count
    keys = [ queued, in_flight, held, retrying, skipped, accepted ].map(&:recipient_key)

    request = open_request(@learner)
    statements = capture_sql { complete(request) }

    assert_equal "completed", request.reload.status
    assert_equal "Synthetic deletion completed", request.retention_note
    assert_equal audit_events, SchoolAuditEvent.count
    expected = { queued => "cancelled", in_flight => "uncertain", held => "cancelled", retrying => "uncertain",
      skipped => "skipped", accepted => "accepted" }
    expected.each do |row, state|
      row.reload
      assert row.scrubbed?, row.inspect
      assert_equal state, row.state
      assert_scrubbed_delivery(row)
    end
    assert_equal({}, queued.dispatch_timing, "The school fallback and recipient timing are gone")
    assert_equal [ nil, nil ], in_flight.values_at(:attempt_approval_digest, :attempt_required_logistics)
    assert_equal keys, expected.keys.map { |row| row.reload.recipient_key }, "The opaque dedupe key stays"
    assert SchoolMailDelivery.exists?(provider_id: "kept-#{@prefix}"), "Suppression records stay separate"

    # One UPDATE marks every requester row scrubbed and clears the attempt binding with it.
    updates = statements.grep(/\AUPDATE "cohort_email_recipient_deliveries"/)
    assert_equal 1, updates.size, updates.inspect
    %w[scrubbed attempt_approval_digest attempt_required_logistics dispatch_timing recipient_user_id].each do |column|
      assert_includes updates.first, %("#{column}" =)
    end

    [ enrollment_fact, certificate_fact ].each do |fact|
      fact.reload
      assert fact.scrubbed?
      assert fact.planned?
      fact.attributes.except(*TRIGGER_KEPT).each { |column, value| assert_nil value, "trigger #{column}" }
    end
    refute CohortEmails::CertificateOccasion.new(certificate_fact).eligible?

    [ in_flight_item, retrying_item ].each do |item|
      item.reload
      assert_equal [ "no_longer_applicable", nil ], item.values_at(:resolution_code, :resolved_by_id)
      assert item.resolved_at
    end
    assert_nil classmate_item.reload.resolved_at
    classmate.reload
    assert_equal [ false, @classmate.id, "planned" ], classmate.values_at(:scrubbed, :recipient_user_id, :state)
    assert_equal [ false, @classmate.id ], classmate_fact.reload.values_at(:scrubbed, :recipient_user_id)

    history = CohortEmails::SendLogQuery.new(@cohorts.fetch(@school.id)).call.fetch(:deliveries)
    assert_equal [ { scrubbed: true, state: "accepted" }, { scrubbed: true, state: "uncertain" }, { scrubbed: true, state: "cancelled" } ],
      history.select { |row| row[:scrubbed] }
    refute_includes history.to_json, @learner.email

    # Queued mail never goes out and nothing is left for dispatch to pick up.
    [ queued, held, retrying, in_flight ].each { |row| assert_nil attempt(row, transport: refusing_transport) }
    assert_empty CohortEmailRecipientDelivery.where(recipient_user_id: @learner.id)
    assert_empty CohortEmailTriggerEvent.where(recipient_user_id: @learner.id)
    assert_empty CohortEmailTriggerEvent.pending.where(id: [ enrollment_fact.id, certificate_fact.id ])

    # The users rows first (here the operator's id is lower, so it is locked FOR SHARE before the
    # requester), then every affected cohort in one ascending pass, then each lower table.
    assert_operator @operator.id, :<, @learner.id
    order = [
      /\ASELECT "users"\.\* FROM "users" WHERE "users"\."id" = \? LIMIT \? FOR SHARE\z/,
      /\ASELECT "users"\.\* FROM "users" WHERE "users"\."id" = \? LIMIT \? FOR NO KEY UPDATE\z/,
      /\ASELECT occurrence\.cohort_id FROM cohort_email_recipient_deliveries/,
      /\ASELECT "cohorts"\.\* FROM "cohorts" WHERE "cohorts"\."id" IN \(\?, \?\) ORDER BY "cohorts"\."id" ASC FOR NO KEY UPDATE\z/,
      /FROM "cohort_email_dispatch_controls" .*FOR NO KEY UPDATE\z/,
      /FROM "cohort_email_schedule_revisions" .*FOR NO KEY UPDATE\z/,
      /FROM "cohort_email_occurrences" .*FOR NO KEY UPDATE\z/,
      /FROM "cohort_email_trigger_events" .*FOR NO KEY UPDATE\z/,
      /FROM "cohort_email_recipient_deliveries" .*FOR NO KEY UPDATE\z/,
      /FROM "cohort_email_attention_items" .*FOR NO KEY UPDATE\z/,
      /FROM "learning_skip_dates" .*FOR NO KEY UPDATE\z/
    ].map { |pattern| statements.index { |sql| sql.match?(pattern) } }
    assert order.all?, statements.grep(/FOR |cohort_id FROM/).inspect
    assert_equal order.sort, order
  end

  test "completion clears the person's staff attribution and withdraws their approval" do
    staff = person("staff", :admin)
    cohort = @cohorts.fetch(@school.id)
    control = CohortEmailDispatchControl.create!(school: @school, cohort:, paused_at: NOW, paused_by: staff)
    revision = CohortEmailScheduleRevision.create!(school_id: @school.id, cohort:, revision: 1, draft_fingerprint: "a" * 64,
      activation_version: activation_version(@school), approved_at: NOW, approval_seq: 1, epoch_first_approval_seq: 1, approved_by: staff)
    manual = occurrence(@school, "manual-note", created_by: staff)
    skip_date = LearningSkipDate.create!(school: @school, cohort:, skip_on: Date.new(2027, 3, 19), label: "Break", created_by: staff)
    resolved = CohortEmailAttentionItem.create!(school_id: @school.id, cohort:, dedupe_key: "reapproval_required:cohort",
      reason_code: "reapproval_required", resolved_by: staff, resolved_at: NOW, resolution_code: "reapproved")
    template = CohortEmailTemplateVersion.create!(school: @school, created_by: staff, template_key: "welcome", version: 1,
      name: "Welcome", subject: "Welcome", body: "Welcome to class")
    attributed = %w[cohort_email_dispatch_controls.paused_by_id cohort_email_schedule_revisions.approved_by_id
      cohort_email_occurrences.created_by_id learning_skip_dates.created_by_id cohort_email_attention_items.resolved_by_id]
    assert_empty attributed - staff.hard_delete_blockers

    complete(open_request(staff))

    assert_empty attributed & staff.hard_delete_blockers
    assert_empty restricting_references(staff), "Nothing in cohort email or skip dates can block deleting the users row"
    assert_equal [ nil, NOW ], control.reload.values_at(:paused_by_id, :paused_at)
    # Their approval no longer authorizes mail; a current admin approves again.
    assert_equal [ nil, NOW ], revision.reload.values_at(:approved_by_id, :approved_at)
    assert revision.superseded_at
    assert_equal [ "signer_needs_reassignment", revision.id ],
      CohortEmailAttentionItem.open.find_by!(cohort:, dedupe_key: "signer_needs_reassignment:cohort").values_at(:reason_code, :schedule_revision_id)
    # The send they confirmed waits for a current admin's review.
    assert_equal [ nil, "review_required" ], manual.reload.values_at(:created_by_id, :state)
    assert_equal [ nil, Date.new(2027, 3, 19) ], skip_date.reload.values_at(:created_by_id, :skip_on)
    assert_equal [ nil, "reapproved", NOW ], resolved.reload.values_at(:resolved_by_id, :resolution_code, :resolved_at)
    # A school library authoring record; its foreign key nullifies if the users row is ever removed.
    assert_equal staff.id, template.reload.created_by_id
  end

  test "a late provider result after the scrub refines only to anonymous acceptance and cannot reattach the person" do
    accepted_receipt, rejected, timed_out, settled = %w[late-receipt rejected timeout settled].map do |key|
      delivery(occurrence(@school, key), @learner, dispatch_timing: timing)
    end
    receipt = in_flight(accepted_receipt, response(200, id: "late-#{@prefix}"))
    rejection = in_flight(rejected, response(422, name: "validation_error"))
    timeout = in_flight(timed_out, :ambiguous)
    earlier = in_flight(settled, response(200, id: "settled-#{@prefix}"))
    settlement = CohortEmails::Settlement.new(clock: -> { NOW })
    assert_equal "settled-#{@prefix}", settlement.call(earlier.attempt, earlier.response, drain_acceptance: false)
    assert PendingSchoolMailAcceptance.exists?(provider_id: "settled-#{@prefix}")

    complete(open_request(@learner))
    assert_equal %w[uncertain uncertain uncertain accepted], [ accepted_receipt, rejected, timed_out, settled ].map { |row| row.reload.state }

    assert_nil settlement.call(receipt.attempt, receipt.response)
    assert_nil settlement.call(receipt.attempt, receipt.response), "A repeated receipt changes nothing"
    assert_nil settlement.call(rejection.attempt, rejection.response)
    assert_nil settlement.call(timeout.attempt, timeout.response)
    assert_equal %w[accepted uncertain uncertain], [ accepted_receipt, rejected, timed_out ].map { |row| row.reload.state }
    [ accepted_receipt, rejected, timed_out, settled ].each { |row| assert_scrubbed_delivery(row.reload) }
    refute PendingSchoolMailAcceptance.exists?(provider_id: "late-#{@prefix}"), "No acceptance is tracked for a scrubbed row"

    # Tracking committed before the scrub still records the address for suppression, never the person.
    SchoolMailAcceptanceRecorder.drain_one!("settled-#{@prefix}")
    assert SchoolMailDelivery.exists?(provider_id: "settled-#{@prefix}")
    assert_nil settled.reload.school_mail_delivery_id
    ResendMailEvent.create!(webhook_id: SecureRandom.uuid, provider_id: "settled-#{@prefix}", recipient_digest: "b" * 64,
      kind: "email.bounced", suppress: true)
    history = CohortEmails::SendLogQuery.new(@cohorts.fetch(@school.id)).call.fetch(:deliveries)
    assert history.all? { |row| row == { scrubbed: true, state: row[:state] } }, history.inspect
    assert_empty CohortEmails::AttentionManager.visible_in_school(@school.id).open

    # Nothing replays: a later tick finds no claimable row.
    [ accepted_receipt, rejected, timed_out ].each { |row| assert_nil attempt(row, transport: refusing_transport) }
  end

  test "an open request skips the requester's own mail in every school and a decline restores only future mail" do
    first = delivery(occurrence(@school, "first"), @learner)
    later = delivery(occurrence(@other, "later"), @learner)
    item = attention(first, "required_mail_held")
    request = DataDeletionRequest.create!(user: @learner)

    refute_includes CohortEmails::AttentionManager.visible_scope(@cohorts.fetch(@school.id)).ids, item.id
    assert_nil attempt(first, transport: refusing_transport)
    request.update!(status: :processing)
    assert_nil attempt(later, transport: refusing_transport)
    [ first, later ].each do |row|
      assert_equal [ "skipped", "not_eligible_for_email", false ], row.reload.values_at(:state, :reason_code, :scrubbed)
    end
    assert_equal "no_longer_applicable", item.reload.resolution_code
    row = CohortEmails::SendLogQuery.new(@cohorts.fetch(@school.id)).call.fetch(:deliveries).sole
    assert_equal [ "skipped", "Not eligible for email" ], row.values_at(:state, :reason_label)

    request.update!(status: :declined, resolved_by: @operator, resolved_at: Time.current, retention_note: "Synthetic decline")
    future = delivery(occurrence(@school, "future"), @learner)
    sent = []
    assert attempt(future, transport: accepting_transport(sent))
    assert_equal 1, sent.size
    assert_nil attempt(first, transport: refusing_transport), "Skipped mail is not backfilled"
    assert_equal "skipped", first.reload.state
    assert_equal [ false, @learner.id ], future.reload.values_at(:scrubbed, :recipient_user_id)
  end

  test "with cohort email off everywhere, completing a request with no email rows writes nothing and locks no cohort" do
    SchoolSetting.where(school_id: [ @school.id, @other.id ]).update_all(features: { "cohort_emails" => false })
    request = open_request(@classmate)

    statements = capture_sql { complete(request) }

    assert_equal "completed", request.reload.status
    assert_empty statements.grep(EMAIL_WRITE)
    assert_empty statements.grep(/FROM "cohorts".* FOR /)
    assert_empty statements.grep(/learning_skip_dates.* FOR |UPDATE "learning_skip_dates"/)
    assert_equal 1, statements.grep(/cohort_email_/).size, "Only the single reference probe reads cohort email tables"

    # Rows that already exist are still scrubbed with the switch off.
    old = delivery(occurrence(@school, "old"), @learner, state: "skipped", reason_code: "not_eligible_for_email", settled_at: NOW)
    complete(open_request(@learner))
    assert old.reload.scrubbed?
  end

  test "a staff member's own mail is skipped while their request is open, resumes after a decline and is scrubbed on completion" do
    staff = person("staff-recipient", :instructor)
    first = delivery(occurrence(@school, "staff-first"), staff)
    later = delivery(occurrence(@school, "staff-later"), staff)
    request = DataDeletionRequest.create!(user: staff)

    assert_nil attempt(first, transport: refusing_transport, user: staff), "pending"
    request.update!(status: :processing)
    assert_nil attempt(later, transport: refusing_transport, user: staff), "processing"
    [ first, later ].each do |row|
      assert_equal [ "skipped", "not_eligible_for_email", false ], row.reload.values_at(:state, :reason_code, :scrubbed)
    end

    request.update!(status: :declined, resolved_by: @operator, resolved_at: Time.current, retention_note: "Synthetic decline")
    resumed = delivery(occurrence(@school, "staff-resumed"), staff)
    sent = []
    result = attempt(resumed, transport: accepting_transport(sent), user: staff)
    assert_equal 1, sent.size, "Mail to the staff member resumes after the decline"
    CohortEmails::Settlement.new(clock: -> { NOW }).call(result.attempt, result.response, drain_acceptance: false)
    assert_equal [ "accepted", staff.id ], resumed.reload.values_at(:state, :recipient_user_id)
    assert_nil attempt(first, transport: refusing_transport, user: staff), "Skipped mail is not backfilled"
    assert_equal "skipped", first.reload.state
    queued = delivery(occurrence(@school, "staff-queued"), staff)

    complete(open_request(staff))

    assert_empty CohortEmailRoleAssignment.where(staff_user_id: staff.id), "A mail recipient, not a signer"
    expected = { first => "skipped", later => "skipped", resumed => "accepted", queued => "cancelled" }
    expected.each do |row, state|
      row.reload
      assert row.scrubbed?, row.inspect
      assert_equal state, row.state
      assert_scrubbed_delivery(row)
    end
    assert_nil attempt(queued, transport: refusing_transport, user: staff), "Queued mail never goes out"
    assert_empty CohortEmailRecipientDelivery.where(recipient_user_id: staff.id)
    refute_includes CohortEmails::SendLogQuery.new(@cohorts.fetch(@school.id)).call.to_json, staff.email
  end

  test "a failure partway through the scrub rolls the request back to processing with nothing scrubbed" do
    cohort = @cohorts.fetch(@school.id)
    in_flight = delivery(occurrence(@school, "rollback"), @learner, **attempted("authorized"))
    item = attention(in_flight, "required_mail_uncertain")
    fact = trigger(@school, @learner, "first_enrollment", planned: false)
    control = CohortEmailDispatchControl.create!(school: @school, cohort:, paused_at: NOW, paused_by: @learner)
    request = open_request(@learner)
    records = [ in_flight, item, fact, control ]
    before = records.map { |record| record.reload.attributes }

    # The last step (L12) raises after the attribution, trigger and delivery writes have run.
    build = CohortEmails::DeletionHandler.method(:new)
    failing = lambda do |*args, **kwargs|
      build.call(*args, **kwargs).tap { |handler| handler.define_singleton_method(:attention) { |*| raise "Synthetic scrub failure" } }
    end
    statements = capture_sql do
      CohortEmails::DeletionHandler.stub(:new, failing) do
        assert_equal "Synthetic scrub failure", assert_raises(RuntimeError) { complete(request) }.message
      end
    end
    assert statements.any? { |sql| sql.start_with?(%(UPDATE "cohort_email_recipient_deliveries")) }, "The delivery scrub ran before the failure"
    assert statements.any? { |sql| sql.start_with?(%(UPDATE "cohort_email_trigger_events")) }

    assert_equal [ "processing", nil, nil, nil ], request.reload.values_at(:status, :resolved_by_id, :resolved_at, :retention_note)
    assert_equal before, records.map { |record| record.reload.attributes }, "No partial scrub survives"

    complete(request)
    assert_equal "completed", request.reload.status
    assert in_flight.reload.scrubbed?
    assert_equal [ "uncertain", nil ], in_flight.values_at(:state, :recipient_user_id)
    assert_equal "no_longer_applicable", item.reload.resolution_code
    assert fact.reload.scrubbed?
    assert_nil control.reload.paused_by_id
  end

  test "the request locks only the requester when no operator resolves it or the requester resolves it" do
    user_locks = ->(statements) { statements.grep(/\ASELECT "users"\.\* FROM "users" .*FOR /) }
    lock = ->(mode) { %(SELECT "users".* FROM "users" WHERE "users"."id" = ? LIMIT ? #{mode}) }
    request = DataDeletionRequest.create!(user: @classmate)

    assert_equal [ lock.("FOR NO KEY UPDATE") ], user_locks.(capture_sql { request.update!(status: :processing) })
    assert_equal [ lock.("FOR NO KEY UPDATE") ], user_locks.(capture_sql { complete(request, operator: @classmate) }),
      "One lock in the stronger mode when the requester is also the operator"
    assert_equal "completed", request.reload.status
  end

  # Completion takes the requester and the resolving operator at L4 in id order, so a scoped
  # bulk enrollment run by that operator (which locks the operator and its learners FOR UPDATE
  # in id order) waits instead of deadlocking on the resolved_by_id foreign key check.
  def test_a2_11_deletion_completion_vs_operator_bulk_enrollment_in_both_orders
    cohort = @cohorts.fetch(@school.id)
    lock_errors = Queue.new
    watch = lambda do |*, payload|
      error = payload[:exception_object]
      if [ error, error&.cause ].any? { |raised| LOCK_FAILURES.any? { |kind| raised.is_a?(kind) } }
        lock_errors << "#{Thread.current[:a2_11_role]}: #{error.class}: #{error.message.lines.first}"
      end
      pause = Thread.current[:a2_11_pause]
      next unless pause && payload[:sql].match?(pause.fetch(:after))

      Thread.current[:a2_11_pause] = nil
      pause.fetch(:paused) << true
      pause.fetch(:release).pop
    end

    ActiveSupport::Notifications.subscribed(watch, "sql.active_record") do
      %i[operator_lower operator_higher].product(%i[deletion_first enrollment_first]).each do |ids, order|
        label = "#{ids}/#{order}"
        tag = label.tr("_/", "--")
        operator, learner = if ids == :operator_lower
          [ person("op-#{tag}", :admin), person("learner-#{tag}", :student) ]
        else
          person("learner-#{tag}", :student).then { |created| [ person("op-#{tag}", :admin), created ] }
        end
        assert_equal ids == :operator_lower, operator.id < learner.id, label
        request = open_request(learner)
        triggers = CohortEmailTriggerEvent.where(cohort_id: cohort.id).count
        completion = -> { race_transaction { complete(request, operator:) } }
        enrollment = lambda do
          session = open_session
          session.post "/api/v1/cohorts/#{cohort.id}/enrollments/bulk", params: { rows: [ { email: learner.email } ] },
            headers: { "Authorization" => "Bearer #{operator.clerk_id}", "X-School-Slug" => @school.slug }, as: :json
          [ session.response.status, session.response.parsed_body ]
        end
        roles = { completion => "completion", enrollment => "enrollment" }
        # Completion pauses once its L4 locks are held; enrollment pauses once it holds the operator and learner.
        after, first, second = if order == :deletion_first
          [ /\ASELECT "data_deletion_requests"\."status" FROM/, completion, enrollment ]
        else
          [ /FROM "users" WHERE .* ORDER BY "users"\."id" ASC FOR UPDATE\z/, enrollment, completion ]
        end
        paused, release = Queue.new, Queue.new

        ClerkAuth.stub(:verify, { "sub" => operator.clerk_id, "email" => operator.email }) do
          leader = in_thread do
            Thread.current[:a2_11_role] = roles.fetch(first)
            Thread.current[:a2_11_pause] = { after:, paused:, release: }
            first.call
          end
          Timeout.timeout(20) { paused.pop }
          follower = in_thread do
            Thread.current[:a2_11_role] = roles.fetch(second)
            second.call
          end
          wait_until_blocked_or_done(follower)
          assert follower.alive?, "#{label}: the #{roles.fetch(second)} waits at L4"
          release << true
          outcomes = [ leader, follower ].map do |thread|
            thread.join(25) ? thread.value : flunk("#{label}: a worker did not finish")
          rescue StandardError => error
            error
          end

          errors = []
          errors << lock_errors.pop until lock_errors.empty?
          assert_empty errors, "#{label}: no deadlock or lock timeout"
          assert_empty outcomes.grep(Exception), label
          status, body = outcomes.fetch(first == enrollment ? 0 : 1)
          assert_equal 200, status, "#{label}: #{body.inspect}"
          assert_equal [ "enrolled" ], body.fetch("results").pluck("status"), label
        end

        assert_equal [ "completed", operator.id ], request.reload.values_at(:status, :resolved_by_id), label
        assert cohort.enrollments.exists?(user_id: learner.id), label
        assert_equal triggers, CohortEmailTriggerEvent.where(cohort_id: cohort.id).count, "#{label}: an open or completed request records no trigger"
        assert_empty CohortEmailTriggerEvent.where(recipient_user_id: learner.id), label
      end
    end
  end

  def test_r2_h1_dispatch_authorization_and_deletion_completion_in_both_orders
    %i[authorization_first deletion_first].each do |order|
      learner = person("race-#{order}", :student)
      row = delivery(occurrence(@school, "race-#{order}"), learner, dispatch_timing: timing)
      sent = Queue.new
      if order == :authorization_first
        locked, release, scrubbed = Queue.new, Queue.new, Queue.new
        transport = Object.new
        transport.define_singleton_method(:post!) do |attempt, **|
          CohortEmails::Transport.require_committed_transaction!
          sent << attempt.id
          scrubbed.pop # the provider answers after the scrub committed
          CohortEmails::Transport::Response.new(status: 200, body: JSON.generate(id: "late-#{order}-#{attempt.id}"), headers: "")
        end
        dispatcher = in_thread do
          CohortEmails::DeliveryAttempt.new(transport:, clock: -> { NOW }).call(fresh(row), body: body_for(learner)) do
            locked << true
            release.pop
            true
          end
        end
        Timeout.timeout(20) { locked.pop }
        # An open request would skip the row, so the request opens and completes while authorization holds its locks.
        deletion = in_thread { race_transaction { open_request(learner).tap { |opened| complete(opened) } } }
        wait_until_blocked_or_done(deletion)
        assert deletion.alive?, "#{order}: the request waits for the authorized recipient's users row"
        release << true
        request = Timeout.timeout(20) { deletion.value }
        scrubbed << true
        result = Timeout.timeout(20) { dispatcher.value }
        assert_equal "uncertain", row.reload.state
        assert_nil CohortEmails::Settlement.new(clock: -> { NOW }).call(result.attempt, result.response)
        assert_equal "accepted", row.reload.state
      else
        worker = nil
        request = open_request(learner)
        race_transaction do
          complete(request)
          worker = in_thread do
            CohortEmails::DeliveryAttempt.new(transport: refusing_transport, clock: -> { NOW }).call(fresh(row), body: body_for(learner)) { true }
          end
          wait_until_blocked_or_done(worker)
          assert worker.alive?, "#{order}: authorization waits for the completing request's users row"
        end
        assert_nil Timeout.timeout(20) { worker.value }
        assert_equal "cancelled", row.reload.state
      end
      assert_equal (order == :authorization_first ? 1 : 0), sent.size, order
      assert row.scrubbed?, order
      assert_scrubbed_delivery(row)
      assert_equal "completed", request.reload.status
    end
  end

  def test_r2_h1_deletion_completion_vs_cohort_archive_no_lock_inversion
    %i[archive_first deletion_first].each do |order|
      cohort = Cohort.create!(school_id: @school.id, curriculum: @cohorts.fetch(@school.id).curriculum, name: "Archive #{order}",
        start_date: Date.new(2027, 1, 4))
      learner = person("archive-#{order}", :student)
      mine = delivery(occurrence(@school, "archive-#{order}", cohort:), learner)
      theirs = delivery(mine.occurrence, @classmate, recipient_key: "k1:#{SecureRandom.hex(32)}")
      request = open_request(learner)
      archive = lambda do
        School.lock("FOR NO KEY UPDATE").find(@school.id)
        locked = Cohort.lock("FOR NO KEY UPDATE").find(cohort.id)
        locked.update!(status: :archived)
        CohortEmails::CohortLifecycleHandler.new(locked).stop!("cohort_archived")
      end
      first, second, waiter = order == :archive_first ? [ archive, -> { complete(request) }, "completion" ] : [ -> { complete(request) }, archive, "archive" ]

      worker = nil
      race_transaction do
        first.call
        worker = in_thread { race_transaction { second.call } }
        wait_until_blocked_or_done(worker)
        assert worker.alive?, "#{order}: the #{waiter} waits on the cohort"
      end
      Timeout.timeout(20) { worker.value }

      # Archiving first settles the requester's row as a private skip; the scrub keeps that coarse outcome.
      assert_equal [ true, order == :archive_first ? "skipped" : "cancelled", nil ], mine.reload.values_at(:scrubbed, :state, :reason_code), order
      assert_equal [ false, "cancelled", "cohort_archived" ], theirs.reload.values_at(:scrubbed, :state, :reason_code), order
      assert_equal "completed", request.reload.status
    end
  end

  def test_l2_pending_invite_hard_delete_waits_for_a_writer_holding_the_user_row
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    admin = person("legacy-admin", :admin, schools: [])
    invite = User.create!(clerk_id: "pending_#{SecureRandom.uuid}", email: "#{@prefix}-invite@example.test", role: :instructor)
    @users << invite
    locked, release = Queue.new, Queue.new
    writer = in_thread do
      ApplicationRecord.transaction do
        # Cohort email writers share the users row before adding a reference.
        User.lock("FOR SHARE").find(invite.id)
        trigger(@school, invite, "first_enrollment", planned: false)
        locked << true
        release.pop
      end
    end
    Timeout.timeout(20) { locked.pop }

    ClerkAuth.stub(:verify, { "sub" => admin.clerk_id, "email" => admin.email }) do
      destroy = in_thread do
        session = open_session
        session.delete "/api/v1/users/#{invite.id}", headers: { "Authorization" => "Bearer #{admin.clerk_id}" }
        [ session.response.status, session.response.parsed_body ]
      end
      wait_until_blocked_or_done(destroy)
      assert destroy.alive?, "The delete waits for the writer's users row lock"
      release << true
      Timeout.timeout(20) { writer.value }
      status, body = Timeout.timeout(20) { destroy.value }
      assert_equal 200, status, body.inspect
      assert_equal "archived", body.fetch("action")
    end
    assert invite.reload.archived?
  end

  test "signer deletion clears retained retry copy and closes old alerts for an excluded recipient" do
    signer = person("signer-excluded", :instructor)
    CohortEmailRoleAssignment.create!(school_id: @school.id, cohort: @cohorts.fetch(@school.id), role_key: "program_lead",
      staff_user: signer, title_override: "Lead")
    occ = occurrence(@school, "excluded-retry", created_by: @operator)
    occ.update!(message_snapshot: occ.message_snapshot.merge(
      "signer_inputs" => [ { "role_key" => "program_lead", "staff_user_id" => signer.id, "title_override" => "Lead",
        "signature" => { "name" => signer.full_name, "title" => "Lead" } } ]
    ))
    row = delivery(occ, @learner, **attempted("retryable_uncertain"), ever_ambiguous: true,
      replay_body: JSON.generate(to: @learner.email, subject: "Notice", html: "<p>Signed by #{signer.full_name}</p>"))
    old_alert = attention(row, "required_mail_held")
    deletion = DataDeletionRequest.create!(user: @learner, status: :pending)

    complete(open_request(signer))

    row.reload
    assert_equal "uncertain", row.state
    assert_nil row.replay_body
    assert_not_nil row.settled_at
    assert_equal "no_longer_applicable", old_alert.reload.resolution_code
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: row.id)
    assert_equal "not_eligible_for_email", row.reason_code

    deletion.update!(status: :declined, resolved_by: @operator, resolved_at: Time.current, retention_note: "Synthetic decline")
    refute CohortEmails::AttentionManager.visible_scope(@cohorts.fetch(@school.id)).exists?(id: old_alert.id)
  end

  private

  def person(suffix, role, schools: [ @school ])
    identity = "#{@prefix}-#{suffix}"
    user = User.create!(clerk_id: identity, email: "#{identity}@example.test", role:, first_name: suffix.split("-").first.capitalize,
      last_name: "Synthetic")
    @users << user
    schools.each { |school| school.school_memberships.create!(user:, role:, state: :active) }
    user
  end

  def activation_version(school) = SchoolSetting.find_by!(school_id: school.id).cohort_email_activation_version

  def occurrence(school, key, created_by: nil, cohort: @cohorts.fetch(school.id))
    CohortEmailOccurrence.create!(school:, cohort:, template_key: "notice", occurrence_key: "manual:#{key}",
      sequence_entry_key: key, source_kind: "manual", source_key: key, activation_version: activation_version(school),
      state: "active", created_by_id: created_by&.id, message_snapshot: { "rules" => { "category" => "required_logistics" } })
  end

  def timing
    { "send_zone" => "UTC", "local_target_date" => "2027-03-15", "first_eligible_utc_at" => NOW.iso8601, "window_rule" => WINDOW }
  end

  def delivery(occurrence, user, recipient_key: "k1:#{SecureRandom.hex(32)}", **attributes)
    CohortEmailRecipientDelivery.create!({ school_id: occurrence.school_id, occurrence:, recipient_user: user, recipient_key:,
      state: "planned", resolved_cutoff_at: NOW + 2.days, dispatch_timing: timing }.merge(attributes))
  end

  def attempted(state)
    { state:, variant_key: "default", attempt_token: SecureRandom.uuid, attempt_number: 1, first_attempted_at: NOW,
      replay_deadline_at: NOW + 23.hours, attempt_lease_expires_at: NOW + 2.minutes, replay_body: body_for(@learner),
      attempt_approval_digest: "d" * 64, attempt_required_logistics: true, queue_lease_token: nil }
  end

  def attention(delivery, code)
    occurrence = delivery.occurrence
    CohortEmailAttentionItem.create!(school_id: delivery.school_id, cohort_id: occurrence.cohort_id, dedupe_key: "#{code}:delivery:#{delivery.id}",
      reason_code: code, occurrence:, recipient_delivery: delivery)
  end

  def trigger(school, user, kind, planned:)
    CohortEmailTriggerEvent.create!(school:, cohort: @cohorts.fetch(school.id), recipient_user: user, kind:,
      recipient_key: "k1:#{SecureRandom.hex(32)}", source_key: "k1:#{SecureRandom.hex(32)}", occurred_at: NOW,
      capture_seq: 1, planned:)
  end

  def open_request(user)
    DataDeletionRequest.create!(user:).tap { |request| request.update!(status: :processing) }
  end

  def complete(request, operator: @operator)
    DataDeletionRequest.find(request.id).update!(status: :completed, resolved_by: operator, resolved_at: Time.current,
      retention_note: "Synthetic deletion completed")
  end

  def race_transaction(&)
    ApplicationRecord.transaction do
      ApplicationRecord.connection.execute("SET LOCAL lock_timeout = '#{RACE_LOCK_TIMEOUT}'")
      yield
    end
  end

  def fresh(row) = CohortEmailRecipientDelivery.includes(:occurrence).find(row.id)

  def body_for(user) = JSON.generate(to: user.email, subject: "Synthetic notice")

  def attempt(row, transport:, user: @learner)
    CohortEmails::DeliveryAttempt.new(transport:, clock: -> { NOW }).call(fresh(row), body: body_for(user)) { true }
  end

  # Leaves the delivery authorized with the provider's answer in hand, as a worker holds it before settling.
  def in_flight(row, response)
    pending = Object.new.tap { |stub| stub.define_singleton_method(:post!) { |*, **| :pending } }
    result = CohortEmails::DeliveryAttempt.new(transport: pending, clock: -> { NOW }).call(fresh(row), body: body_for(@learner)) { true }
    assert_equal "authorized", row.reload.state
    result.with(response:)
  end

  def response(status, payload)
    CohortEmails::Transport::Response.new(status:, body: JSON.generate(payload), headers: "")
  end

  def refusing_transport
    Object.new.tap { |stub| stub.define_singleton_method(:post!) { |*, **| raise "No provider call is expected" } }
  end

  def accepting_transport(sent)
    Object.new.tap do |stub|
      stub.define_singleton_method(:post!) do |attempt, **|
        sent << attempt.id
        CohortEmails::Transport::Response.new(status: 200, body: JSON.generate(id: "sent-#{attempt.id}"), headers: "")
      end
    end
  end

  def assert_scrubbed_delivery(row)
    row.attributes.except(*DELIVERY_KEPT).each do |column, value|
      assert_includes [ nil, {}, 0, false ], value, "delivery #{column}"
    end
    assert_nil row.recipient_user_id
  end

  # Foreign keys into users from cohort email and skip-date tables that would refuse a users row delete.
  def restricting_references(user)
    conn = ActiveRecord::Base.connection
    conn.select_rows(<<~SQL).select do |table, column|
      SELECT child.relname, attribute.attname
      FROM pg_constraint fk
      JOIN pg_class child ON child.oid = fk.conrelid
      JOIN pg_attribute attribute ON attribute.attrelid = fk.conrelid AND attribute.attnum = fk.conkey[1]
      WHERE fk.contype = 'f' AND fk.confrelid = 'users'::regclass AND array_length(fk.conkey, 1) = 1
        AND fk.confdeltype IN ('r', 'a') AND (child.relname LIKE 'cohort_email%' OR child.relname = 'learning_skip_dates')
    SQL
      conn.select_value("SELECT 1 FROM #{conn.quote_table_name(table)} WHERE #{conn.quote_column_name(column)} = #{conn.quote(user.id)} LIMIT 1")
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
end
