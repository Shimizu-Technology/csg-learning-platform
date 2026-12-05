require "test_helper"
require "minitest/mock"
require_relative "../../support/row_lock_race_helpers"

module CohortEmails
  class DispatcherTest < ActiveSupport::TestCase
    self.use_transactional_tests = false
    include NonTransactionalTestCleanup
    include RowLockRaceHelpers

    ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS RESEND_FROM_EMAIL SCHOOL_SEND_BUDGETS].freeze

    setup do
      @threads, @users = [], []
      @env = ENV.to_h.slice(*ENV_KEYS)
      @now = Time.utc(2027, 3, 15, 9)
      @elapsed = 0
      @school = School.create!(slug: "dated-dispatch-#{SecureRandom.hex(5)}", name: "Synthetic School", time_zone: "UTC")
      ENV["ACTIVE_SCHOOL_SLUGS"] = @school.slug
      ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
      ENV.delete("SCHOOL_SEND_BUDGETS")
      @setting = SchoolSetting.create!(school_id: @school.id, features: { "cohort_emails" => true },
        cohort_email_reply_to: "help@example.test")
      @curriculum = Curriculum.create!(school_id: @school.id, name: "Synthetic curriculum")
      @cohort = Cohort.create!(school_id: @school.id, curriculum: @curriculum, name: "Synthetic cohort", start_date: @now.to_date)
      @revision = CohortEmailScheduleRevision.create!(school: @school, cohort: @cohort, revision: 1,
        activation_version: @setting.cohort_email_activation_version, approved_at: @now - 1.day,
        approval_seq: 1, epoch_first_approval_seq: 1, draft_fingerprint: "synthetic")
      @occurrence = create_occurrence("welcome")
      @delivery, @membership = plan(@occurrence, 1)
      @transport = Object.new
      @transport.define_singleton_method(:post!) do |attempt, **|
        Transport.require_committed_transaction!
        [ attempt.reload.replay_body, attempt.id, attempt.attempt_token ]
      end
      @dispatcher = Dispatcher.new(transport: @transport, clock: -> { @now },
        monotonic: -> { @elapsed }, sleeper: ->(seconds) { @elapsed += seconds })
    end

    teardown do
      finish_test_threads(@threads)
      ENV_KEYS.each { |key| ENV[key] = @env[key] } if @env
      if @school
        [ CohortEmailAttentionItem, CohortEmailRecipientDelivery, CohortEmailOccurrence, CohortEmailScheduleRevision,
          CohortEmailDispatchControl, CohortEmailRoleAssignment, CohortEmailTemplateVersion, PendingSchoolMailAcceptance, SchoolMailDelivery, Enrollment,
          SchoolMembership, SchoolAuditEvent, SchoolDeliveryAlert ].each { |model| model.where(school_id: @school.id).delete_all }
        SchoolSetting.where(school_id: @school.id).delete_all
        DeliveryCounter.where(key: SendBudget.key_for(@school.id, "email")).delete_all
        SchoolSendHold.where(school_id: @school.id).delete_all
      end
      ResendMailEvent.where(provider_id: "dispatcher-bounced").delete_all
      DataDeletionRequest.where(user_id: @users.map(&:id)).delete_all
      delete_test_users(*@users)
      @cohort&.destroy!
      @curriculum&.destroy!
      @school&.destroy!
    end

    test "eligible approval sends individual copy after commit, live lease and settled rows suppress repetition" do
      first = run_pass.sole
      assert_equal "authorized", first.attempt.state
      assert_equal @now + 2.minutes, first.attempt.attempt_lease_expires_at
      assert_equal @now + 23.hours, first.attempt.replay_deadline_at
      assert_equal "recipient-1@example.test", JSON.parse(first.response.first)["to"]
      assert_equal "Hello Learner", JSON.parse(first.response.first)["subject"]
      assert_equal 1, charges
      assert_empty run_pass

      # Synthetic receipt settlement. Production settlement belongs to #543.
      @delivery.reload.update!(state: "accepted", provider_id: "fixture-receipt", replay_body: nil, settled_at: @now,
        attempt_token: nil, attempt_lease_expires_at: nil)
      @now += 3.minutes
      assert_empty run_pass
      assert_equal 1, charges
    end

    test "expired authorization replays exact bytes and identity and retains the original deadline" do
      first = run_pass.sole
      @now += 2.minutes
      second = run_pass.sole
      assert_equal first.response.first(2), second.response.first(2)
      refute_equal first.response.last, second.response.last
      assert_equal first.attempt.replay_deadline_at, second.attempt.replay_deadline_at
      assert second.attempt.ever_ambiguous?
      assert_equal 2, charges
    end

    test "stale approved bytes never reach budget or transport" do
      run_pass.sole
      @now += 2.minutes
      @occurrence.update!(message_snapshot: @occurrence.message_snapshot.merge("message_digest" => "a" * 64))

      assert_empty run_pass
      assert_equal [ "uncertain", nil, 1 ], @delivery.reload.values_at(:state, :replay_body, :attempt_number)
      assert_equal 1, charges
    end

    test "hold arriving during eligibility charges zero and makes required work held" do
      check = SchoolMailDelivery.method(:suppressed_for_cohort_email?)
      SchoolMailDelivery.stub(:suppressed_for_cohort_email?, ->(*args) {
        SchoolSendHold.trip!(@school.id, "email_budget", {})
        check.call(*args)
      }) do
        assert_empty run_pass
      end
      assert_equal [ "held", "email_budget", nil ], @delivery.reload.values_at(:state, :reason_code, :first_attempted_at)
      item = CohortEmailAttentionItem.open.where(recipient_delivery: @delivery).sole
      assert_equal [ "required_mail_held", "required_mail_held:delivery:#{@delivery.id}" ], item.values_at(:reason_code, :dedupe_key)
      assert_equal 0, charges
    end

    test "hold arriving after the budget read rolls back the scheduled charge" do
      actual = SendBudget.method(:consume)
      SendBudget.stub(:consume, ->(*args, **kwargs) {
        decision = actual.call(*args, **kwargs)
        assert decision.allowed?
        worker = in_thread { SchoolSendHold.trip!(@school.id, "email_budget", {}) }
        assert Timeout.timeout(5) { worker.value }
        decision
      }) { assert_empty run_pass }

      assert_equal [ "held", "email_budget", nil ], @delivery.reload.values_at(:state, :reason_code, :first_attempted_at)
      item = CohortEmailAttentionItem.open.where(recipient_delivery: @delivery).sole
      assert_equal [ "required_mail_held", "required_mail_held:delivery:#{@delivery.id}" ], item.values_at(:reason_code, :dedupe_key)
      assert_equal 0, charges
    end

    [ :cutoff, :window ].each do |gate|
      test "closing #{gate} after the budget callback discards the registered charge" do
        @delivery.update!(resolved_cutoff_at: @now + 1.second) if gate == :cutoff
        actual = SendBudget.method(:consume)
        SendBudget.stub(:consume, ->(*args, **kwargs) {
          decision = actual.call(*args, **kwargs)
          assert decision.allowed?
          @now += (gate == :cutoff ? 1.second : 3.hours)
          decision
        }) { assert_empty run_pass }

        assert_equal(gate == :cutoff ? "expired" : "planned", @delivery.reload.state)
        assert_nil @delivery.first_attempted_at
        assert_equal 0, charges
      end
    end

    test "cutoff, pause, revoked recipient, deletion and pending acceptance suppression never reach transport" do
      @delivery.update!(resolved_cutoff_at: @now)
      assert_empty run_pass
      assert_equal "expired", @delivery.reload.state

      paused, = plan(@occurrence, 2)
      control = CohortEmailDispatchControl.create!(school: @school, cohort: @cohort, paused_at: @now)
      assert_empty run_pass
      assert_nil paused.reload.first_attempted_at
      control.destroy!
      DataDeletionRequest.create!(user: paused.recipient_user, status: :pending)
      assert_empty run_pass
      assert_equal "not_eligible_for_email", paused.reload.reason_code

      revoked, revoked_membership = plan(@occurrence, 3)
      revoked_membership.update!(state: "revoked")
      assert_empty run_pass
      assert_equal "not_eligible_for_email", revoked.reload.reason_code

      suppressed, = plan(@occurrence, 4)
      address = suppressed.recipient_user.email
      PendingSchoolMailAcceptance.enqueue!(@school.id, address, "dispatcher-bounced")
      ResendMailEvent.create!(webhook_id: "dispatcher-webhook", provider_id: "dispatcher-bounced", recipient_digest: SchoolMailDelivery.recipient_digest(address),
        kind: "email.bounced", suppress: true, created_at: @now)
      assert_empty run_pass
      assert_equal [ "failed", "suppressed" ], suppressed.reload.values_at(:state, :reason_code)
      assert_equal "required_mail_suppressed", CohortEmailAttentionItem.open.where(recipient_delivery: suppressed).sole.reason_code
      assert_equal 0, charges
    end

    test "disabled switch, wrong activation, superseded revision, lost signer and opt out block dispatch" do
      original_epoch = @setting.cohort_email_activation_version
      @setting.update_columns(features: {})
      assert_empty run_pass
      @setting.update_columns(features: { "cohort_emails" => true })
      @occurrence.update!(activation_version: original_epoch + 1)
      assert_empty run_pass
      @occurrence.update!(activation_version: original_epoch)
      @revision.update!(superseded_at: @now)
      assert_empty run_pass
      @revision.update!(superseded_at: nil)

      optional = create_occurrence("optional", "category" => "optional")
      skipped, preference = plan(optional, 2)
      preference.update!(optional_cohort_email_enabled: false)
      signer = create_occurrence("mapped", "signer_role_key" => "lead_instructor", "category" => "optional")
      review, = plan(signer, 3)
      @delivery.update!(state: "skipped")
      assert_empty run_pass
      assert_equal "optional_opt_out", skipped.reload.reason_code
      assert_empty CohortEmailAttentionItem.open.where(recipient_delivery: skipped)
      assert_equal "signer_needs_reassignment", review.reload.reason_code
      item = CohortEmailAttentionItem.open.where(recipient_delivery: review).sole
      assert_equal [ "signer_needs_reassignment", "signer_needs_reassignment:delivery:#{review.id}" ],
        item.values_at(:reason_code, :dedupe_key)
      assert_equal 0, charges
    end

    [ true, false ].each do |opted_in|
      test "missing optional preferences URL respects optional opt-in #{opted_in}" do
        optional = create_occurrence("optional", "category" => "optional")
        delivery, membership = plan(optional, 2)
        membership.update!(optional_cohort_email_enabled: opted_in)
        @delivery.update!(state: "skipped")

        FrontendUrlResolver.stub(:safe_deep_link, ->(*) { raise ArgumentError, "unconfigured origin" }) { assert_empty run_pass }

        expected = opted_in ? [ "review_required", "missing_required_field" ] : [ "skipped", "optional_opt_out" ]
        assert_equal expected, delivery.reload.values_at(:state, :reason_code)
        assert_equal 0, charges
      end
    end

    test "revoked membership after a known unstarted transport remains a private skip" do
      @transport.stub(:post!, ->(*, **) { raise Transport::NotStarted }) { assert_empty run_pass }
      assert_equal "planned", @delivery.reload.state
      assert @delivery.first_attempted_at
      refute @delivery.ever_ambiguous?
      @membership.update!(state: "revoked")
      @now = @delivery.next_eligible_at

      assert_empty run_pass
      assert_equal [ "skipped", "not_eligible_for_email", nil ], @delivery.reload.values_at(:state, :reason_code, :replay_body)
      assert_empty CohortEmailAttentionItem.open.where(recipient_delivery: @delivery)
    end

    [ :changed_address, :non_object_body ].each do |change|
      test "incompatible replay after #{change} keeps required uncertainty visible" do
        run_pass.sole
        @now += 2.minutes
        if change == :changed_address
          @delivery.recipient_user.update!(email: "learner-changed@example.test")
        else
          @delivery.update!(replay_body: "[]")
        end

        assert_empty run_pass
        assert_equal [ "uncertain", "reapproval_required", nil, true ],
          @delivery.reload.values_at(:state, :reason_code, :replay_body, :ever_ambiguous)
        assert_equal "required_mail_uncertain", CohortEmailAttentionItem.open.where(recipient_delivery: @delivery).sole.reason_code
        assert_equal 1, charges
      end
    end

    test "a current mapped signer sends and quiet hours defer through the ordinary window guard" do
      signer = User.create!(email: "dated-test-signer@example.test", clerk_id: "dated-test-signer",
        first_name: "Synthetic", last_name: "Signer")
      @users << signer
      SchoolMembership.create!(school: @school, user: signer, role: :admin, state: :active)
      CohortEmailRoleAssignment.create!(school: @school, cohort: @cohort, role_key: "lead_instructor", staff_user: signer)
      signed = create_occurrence("signed", "signer_role_key" => "lead_instructor")
      signer_inputs = SignerResolver.new(@cohort, school: @school, setting: @setting).resolve([ "lead_instructor" ])
      signed.update!(message_snapshot: signed.message_snapshot.merge("signer_inputs" => signer_inputs.map { |item| item.except(:issue) }))
      @delivery.update!(state: "skipped")
      mapped, = plan(signed, 2)
      @cohort.update!(settings: { "quiet_window" => { "days" => [ 1 ], "start_time" => "09:00",
        "end_time" => "09:59", "ends_next_day" => false } })

      assert_empty run_pass
      assert_equal 0, charges
      assert_equal @now + 1.hour, mapped.reload.next_eligible_at
      @now += 1.hour
      assert_includes JSON.parse(run_pass.sole.attempt.replay_body).fetch("html"), "Synthetic Signer"
      assert_equal 1, charges
    end

    test "parallel selectors skip row locks, respect lease expiry, and do not release a replacement token" do
      selector = DueWorkSelector.new(school_id: @school.id, clock: -> { @now })
      worker = nil
      ApplicationRecord.transaction do
        CohortEmailRecipientDelivery.lock("FOR NO KEY UPDATE").find(@delivery.id)
        worker = in_thread { selector.claim(token: SecureRandom.uuid, handled_ids: Set.new) }
        assert_empty Timeout.timeout(5) { worker.value }
      end
      old_token, new_token = SecureRandom.uuid, SecureRandom.uuid
      assert_equal [ @delivery.id ], selector.claim(token: old_token, handled_ids: Set.new).map(&:id)
      assert_empty selector.claim(token: new_token, handled_ids: Set.new)
      @now += 90.seconds
      assert_equal [ @delivery.id ], selector.claim(token: new_token, handled_ids: Set.new).map(&:id)
      selector.release(token: old_token)
      assert_equal new_token, @delivery.reload.queue_lease_token
      assert_nil DeliveryAttempt.new(transport: @transport, clock: -> { @now }).call(@delivery, queue_token: old_token) {
        flunk "stale worker reached authorization"
      }
      assert_equal 0, charges
    end

    test "selector orders null eligibility first, null cutoff last and excludes deferrals and handled IDs" do
      unspecified_time, = plan(@occurrence, 2)
      unspecified_cutoff, = plan(@occurrence, 3)
      future, = plan(@occurrence, 4)
      handled, = plan(@occurrence, 5)
      @delivery.update!(next_eligible_at: @now)
      unspecified_cutoff.update!(resolved_cutoff_at: nil)
      future.update!(next_eligible_at: @now + 1.hour)
      handled.update!(resolved_cutoff_at: @now + 1.minute)

      selector = DueWorkSelector.new(school_id: @school.id, clock: -> { @now })
      claimed = selector.claim(token: SecureRandom.uuid, handled_ids: Set[handled.id])
      assert_equal [ unspecified_time.id, @delivery.id, unspecified_cutoff.id ], claimed.map(&:id)
    end

    test "cap releases untouched leases and the next pass reselects earlier cutoff" do
      42.times { |index| plan(@occurrence, index + 2) }
      handled = Set.new
      @transport.stub(:post!, ->(attempt, **) {
        @elapsed += 29.5
        attempt.id
      }) { assert_equal @delivery.id, run_pass(handled_ids: handled).sole.response }
      assert_equal Set[@delivery.id], handled
      assert_empty CohortEmailRecipientDelivery.where(school: @school).where.not(queue_lease_token: nil)
      new_first, = plan(@occurrence, 50)
      new_first.update!(resolved_cutoff_at: @now + 5.minutes)
      receipts = run_pass(handled_ids: handled)
      assert_equal new_first.id, receipts.first.attempt.id
      assert_equal 40, receipts.size
    end

    test "healthy overlapping unit admissions overshoot by one" do
      ENV["SCHOOL_SEND_BUDGETS"] = { @school.slug => { "email" => 1 } }.to_json
      second, = plan(@occurrence, 2)
      @delivery.update!(queue_lease_token: SecureRandom.uuid, queue_lease_expires_at: @now + 90.seconds)
      barrier, release = Queue.new, Queue.new
      actual = SendBudget.method(:consume)
      SendBudget.stub(:consume, ->(*args, **kwargs) {
        decision = actual.call(*args, **kwargs)
        barrier << true
        Timeout.timeout(5) { release.pop }
        decision
      }) do
        first = in_thread do
          DeliveryAttempt.new(transport: @transport, clock: -> { @now }).call(@delivery,
            body: "{}", queue_token: @delivery.queue_lease_token,
            admit: ->(*) { SendBudget.consume(@school.id, :email, now: @now, charge_on: :commit).allowed? }) { true }
        end
        other = in_thread { run_pass }
        2.times { Timeout.timeout(5) { barrier.pop } }
        2.times { release << true }
        assert first.value
        assert_equal second.id, other.value.sole.attempt.id
      end
      assert_equal 2, charges
      assert_equal "email_budget", SchoolSendHold.active_for(@school.id).reason
    end

    test "post-commit accounting failure leaves committed authorization intact" do
      DeliveryCounter.stub(:increment!, ->(*) { raise ActiveRecord::StatementInvalid }) do
        assert_equal "authorized", run_pass.sole.attempt.state
      end
      assert_equal 0, charges
    end

    test "an accounting read error fails open for an otherwise authorized delivery" do
      DeliveryCounter.stub(:write, ->(*) { raise ActiveRecord::StatementInvalid }) do
        assert_equal "authorized", run_pass.sole.attempt.state
      end
      assert_equal 0, charges
    end

    private

    def run_pass(**options)
      @dispatcher.call(school_id: @school.id, **options)
    end

    def charges
      SendBudget.usage(@school.id, now: @now).fetch("email")
    end

    def create_occurrence(key, rules = {})
      template = CohortEmailTemplateVersion.create!(school: @school, template_key: key, version: 1,
        name: key, subject: "Hello {first_name}", body: "Welcome to {cohort_name}.", rules:)
      CohortEmailOccurrence.create!(school: @school, cohort: @cohort, schedule_revision: @revision, template_version: template,
        template_key: key, sequence_entry_key: key, occurrence_key: "entry:#{key}", source_kind: "fixed_schedule",
        source_key: key, activation_version: @revision.activation_version, state: "planned",
        message_snapshot: { "rules" => template.rules, "message_digest" => Digest::SHA256.hexdigest(key) })
    end

    def plan(occurrence, index)
      user = User.create!(email: "recipient-#{index}@example.test", clerk_id: "dated-dispatch-recipient-#{index}",
        first_name: "Learner", role: :student)
      @users << user
      member = SchoolMembership.create!(school: @school, user:, role: :student, state: :active)
      Enrollment.create!(school_id: @school.id, user:, cohort: @cohort, status: :active)
      delivery = CohortEmailRecipientDelivery.create!(school: @school, occurrence:, recipient_user: user,
        recipient_key: "dispatch-key-#{index}", state: "planned", resolved_cutoff_at: @now + 2.days,
        dispatch_timing: { "send_zone" => "UTC", "local_target_date" => "2027-03-15", "first_eligible_utc_at" => @now.iso8601,
          "window_rule" => { "start_minute" => 540, "end_minute" => 720, "weekdays" => TemplateRules::WEEKDAYS } })
      [ delivery, member ]
    end
  end
end
