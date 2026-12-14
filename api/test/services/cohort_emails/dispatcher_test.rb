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
        Transport::Response.new(status: 200, body: JSON.generate(id: "dispatch-#{attempt.id}"), headers: "")
      end
      @dispatcher = Dispatcher.new(transport: @transport, clock: -> { @now },
        monotonic: -> { @elapsed }, sleeper: ->(seconds) { @elapsed += seconds })
    end

    teardown do
      finish_test_threads(@threads)
      ENV_KEYS.each { |key| ENV[key] = @env[key] } if @env
      if @school
        [ CohortEmailAttentionItem, CohortEmailRecipientDelivery, CohortEmailOccurrence, CohortEmailScheduleRevision,
          CohortEmailDispatchControl, CohortEmailConfiguration, CohortEmailRoleAssignment, CohortEmailTemplateVersion, PendingSchoolMailAcceptance, SchoolMailDelivery, ModuleAssignment, Enrollment,
          SchoolMembership, SchoolAuditEvent, SchoolDeliveryAlert ].each { |model| model.where(school_id: @school.id).delete_all }
        SchoolSetting.where(school_id: @school.id).delete_all
        DeliveryCounter.where(key: SendBudget.key_for(@school.id, "email")).delete_all
        SchoolSendHold.where(school_id: @school.id).delete_all
      end
      ResendMailEvent.where(provider_id: [ "dispatcher-bounced", @extra_feedback_id ].compact).delete_all
      DeliveryCounter.where(key: DeliverySignals.key_for(@school.id, "email")).delete_all if @school
      DataDeletionRequest.where(user_id: @users.map(&:id)).delete_all
      delete_test_users(*@users)
      @cohort&.destroy!
      @curriculum&.destroy!
      @school&.destroy!
      if @other_school
        SchoolMailDelivery.where(school: @other_school).delete_all
        SchoolAuditEvent.where(school_id: @other_school.id).delete_all
        @other_school.destroy!
      end
    end

    test "eligible approval sends individual copy after commit, live lease and settled rows suppress repetition" do
      first = run_pass.sole
      assert_equal "authorized", first.attempt.state
      assert_equal @now + 2.minutes, first.attempt.attempt_lease_expires_at
      assert_equal @now + 23.hours, first.attempt.replay_deadline_at
      assert_equal "recipient-1@example.test", JSON.parse(first.attempt.replay_body)["to"]
      assert_equal "Hello Learner", JSON.parse(first.attempt.replay_body)["subject"]
      assert_equal 1, charges
      assert_empty run_pass

      assert_equal [ "accepted", "dispatch-#{@delivery.id}", nil ],
        @delivery.reload.values_at(:state, :provider_id, :replay_body)
      assert @delivery.school_mail_delivery
      @now += 3.minutes
      assert_empty run_pass
      assert_equal 1, charges
    end

    test "expired authorization replays exact bytes and identity and retains the original deadline" do
      first = lose_receipt
      @now += 2.minutes
      second = run_pass.sole
      assert_equal first.values_at(:replay_body, :id), second.attempt.values_at(:replay_body, :id)
      refute_equal first.attempt_token, second.attempt.attempt_token
      assert_equal first.replay_deadline_at, second.attempt.replay_deadline_at
      assert second.attempt.ever_ambiguous?
      assert_equal 2, charges
    end

    test "required logistics retry with opt-out and optional copy stops at the school choice" do
      @membership.update!(optional_cohort_email_enabled: false)
      optional = create_occurrence("optional", "category" => "optional")
      optional_delivery, optional_membership = plan(optional, 2)
      optional_membership.update!(optional_cohort_email_enabled: false)

      @transport.stub(:post!, response(429)) { run_pass.sole }
      assert_equal "optional_opt_out", optional_delivery.reload.reason_code
      @delivery.reload
      assert_equal "planned", @delivery.state
      assert_includes JSON.parse(@delivery.replay_body).fetch("html"), "You receive it even if optional email is off."
      @now = @delivery.next_eligible_at
      assert_equal @delivery.replay_body, run_pass.sole.attempt.replay_body
      assert_equal "accepted", @delivery.reload.state
    end

    test "authorized optional mail includes the recipient school preference link" do
      @delivery.update!(state: "skipped")
      optional = create_occurrence("optional", "category" => "optional")
      _, membership = plan(optional, 2)
      membership.update!(optional_cohort_email_enabled: true)
      mail = JSON.parse(run_pass.sole.attempt.replay_body)
      assert_includes mail.fetch("html"), %(/profile?school_slug=#{@school.slug}#cohort-email-preference")
    end

    test "rate limit defers to a permitted tick and replays only the original bytes" do
      @transport.stub(:post!, response(429, "", "Retry-After: 3700\r\n")) { run_pass.sole }
      @delivery.reload
      original = @delivery.replay_body
      original_deadline = @delivery.replay_deadline_at
      assert_equal [ "planned", false, @now + 2.hours ],
        @delivery.values_at(:state, :ever_ambiguous, :next_eligible_at)

      @now += 1.hour
      assert_empty run_pass
      @now += 1.hour
      replay = run_pass.sole.attempt
      assert_equal original, replay.replay_body
      assert_equal original_deadline, replay.replay_deadline_at
      assert_equal [ "accepted", nil, 2 ], @delivery.reload.values_at(:state, :replay_body, :attempt_number)
      assert_empty run_pass
    end

    [ [ 409, '{"name":"concurrent_idempotent_requests"}' ], [ 502, "" ], [ 408, "" ],
      [ 200, '{"id":null}' ], [ 200, '{"id":" "}' ] ].each_with_index do |(status, body), index|
      test "ambiguous response #{status} (#{index}) stays uncertain after a rejection" do
        @transport.stub(:post!, response(status, body)) { run_pass.sole }
        assert_equal [ "retryable_uncertain", true ], @delivery.reload.values_at(:state, :ever_ambiguous)
        @now = @delivery.next_eligible_at

        @transport.stub(:post!, response(422)) { run_pass.sole }
        assert_equal [ "uncertain", true, nil ], @delivery.reload.values_at(:state, :ever_ambiguous, :replay_body)
        assert_equal "required_mail_uncertain", CohortEmailAttentionItem.open.where(recipient_delivery: @delivery).sole.reason_code
        assert_empty run_pass
      end
    end

    test "a retry after the exact cutoff is rejected even with a rate limit response" do
      @delivery.update!(resolved_cutoff_at: @now + 1.hour)
      retry_at = (@now + 1.hour).httpdate
      @transport.stub(:post!, response(429, "", "retry-after: #{retry_at}\r\n")) { run_pass.sole }
      assert_equal [ "failed", false, nil, nil ],
        @delivery.reload.values_at(:state, :ever_ambiguous, :replay_body, :next_eligible_at)
      @now += 1.hour
      assert_empty run_pass
    end

    [ 200, 422 ].each do |status|
      test "maintenance at cutoff preserves an in-flight #{status} response" do
        @delivery.update!(resolved_cutoff_at: @now + 1.minute)
        @transport.stub(:post!, ->(attempt, **) {
          @now = attempt.resolved_cutoff_at
          assert_empty run_pass
          assert_equal [ "authorized", attempt.attempt_token, attempt.replay_body ],
            @delivery.reload.values_at(:state, :attempt_token, :replay_body)
          response(status, '{"id":"after-cutoff"}')
        }) { run_pass.sole }

        state, reason, failures, attention = status == 200 ?
          [ "accepted", nil, 0, [] ] : [ "failed", "provider_rejected", 1, [ "required_mail_failed" ] ]
        assert_equal [ state, reason, false, nil ], @delivery.reload.values_at(:state, :reason_code, :ever_ambiguous, :replay_body)
        assert_equal failures, DeliverySignals.current(@school.id, now: @now).fetch("email")
        assert_equal attention, CohortEmailAttentionItem.where(recipient_delivery: @delivery).pluck(:reason_code)
      end
    end

    test "cutoff maintenance quarantines authorization only once its lease expires" do
      @delivery.update!(resolved_cutoff_at: @now + 1.minute)
      candidate = CohortEmailRecipientDelivery.find(@delivery.id)
      attempt = lose_receipt
      settler = Settlement.new(clock: -> { @now })
      @setting.update!(features: { "cohort_emails" => false })
      @now = attempt.attempt_lease_expires_at - Rational(1, 1_000_000)
      assert_empty run_pass
      assert_equal "authorized", @delivery.reload.state
      refute settler.expire(candidate)
      @now = attempt.attempt_lease_expires_at
      assert_empty run_pass
      assert_equal [ "uncertain", true, nil, nil, "cutoff_expired_after_attempt" ],
        @delivery.reload.values_at(:state, :ever_ambiguous, :attempt_token, :replay_body, :reason_code)
      settler.call(attempt, response(422))
      assert_equal 0, DeliverySignals.current(@school.id, now: @now).fetch("email")
    end

    [ false, true ].each do |cutoff_elapsed|
      test "zero bytes at lease expiry with cutoff elapsed #{cutoff_elapsed}" do
        @delivery.update!(resolved_cutoff_at: @now + 2.minutes) if cutoff_elapsed
        @transport.stub(:post!, ->(attempt, **) {
          @now = attempt.attempt_lease_expires_at
          raise Transport::NotStarted
        }) { assert_empty run_pass }

        assert_equal [ cutoff_elapsed ? "expired" : "planned", false, nil ],
          @delivery.reload.values_at(:state, :ever_ambiguous, :attempt_token)
        if cutoff_elapsed
          assert_nil @delivery.next_eligible_at
          assert_nil @delivery.replay_body
          assert_equal "cutoff_expired_after_attempt", @delivery.reason_code
        else
          assert_equal @now.beginning_of_hour + 1.hour, @delivery.next_eligible_at
          assert_predicate @delivery.replay_body, :present?
        end
        assert_equal 0, DeliverySignals.current(@school.id, now: @now).fetch("email")
      end
    end

    test "zero bytes at a reclaimed attempt's lease expiry preserves earlier ambiguity" do
      lose_receipt
      @now += 2.minutes
      @transport.stub(:post!, ->(attempt, **) {
        @now = attempt.attempt_lease_expires_at
        raise Transport::NotStarted
      }) { assert_empty run_pass }
      assert_equal [ "retryable_uncertain", true, nil, @now.beginning_of_hour + 1.hour ],
        @delivery.reload.values_at(:state, :ever_ambiguous, :attempt_token, :next_eligible_at)
      assert_equal 0, DeliverySignals.current(@school.id, now: @now).fetch("email")
    end

    test "an older valid receipt can settle a live replacement attempt" do
      old = lose_receipt
      @now = old.attempt_lease_expires_at
      replacement = lose_receipt
      assert_equal old.attempt_number + 1, replacement.attempt_number
      settler = Settlement.new(clock: -> { @now })
      settler.call(old, response(200, '{"id":"earlier-acceptance"}'))
      settler.call(replacement, response(422))
      assert_equal [ "accepted", "earlier-acceptance", nil ], @delivery.reload.values_at(:state, :provider_id, :attempt_token)
      assert_equal 0, DeliverySignals.current(@school.id, now: @now).fetch("email")
    end

    test "settlement rejects the wrong school occurrence and live same-number token" do
      attempt = lose_receipt
      settler = Settlement.new(clock: -> { @now })
      receipt = response(200, '{"id":"checked-receipt"}')
      other_occurrence = create_occurrence("other-scope")
      [
        { school_id: @school.id + 1 },
        { occurrence_id: other_occurrence.id },
        { attempt_token: SecureRandom.uuid }
      ].each do |attributes|
        stale = attempt.dup.tap { |candidate| candidate.id = attempt.id; candidate.assign_attributes(attributes) }
        settler.call(stale, receipt)
        assert_equal [ "authorized", attempt.attempt_token ], @delivery.reload.values_at(:state, :attempt_token)
        assert_not PendingSchoolMailAcceptance.exists?(provider_id: "checked-receipt")
        assert_not SchoolMailDelivery.exists?(provider_id: "checked-receipt")
      end
      settler.call(attempt, receipt)
      assert_equal "accepted", @delivery.reload.state
    end

    test "a rejection reported at lease expiry keeps acceptance uncertain" do
      @transport.stub(:post!, ->(attempt, **) {
        @now = attempt.attempt_lease_expires_at
        response(422)
      }) { run_pass.sole }
      assert_equal [ "uncertain", true, nil ], @delivery.reload.values_at(:state, :ever_ambiguous, :replay_body)
    end

    test "a payload conflict quarantines without another request" do
      @transport.stub(:post!, response(409, '{"name":"invalid_idempotent_request"}')) { run_pass.sole }
      assert_equal [ "uncertain", true, nil, "idempotency_payload_mismatch" ],
        @delivery.reload.values_at(:state, :ever_ambiguous, :replay_body, :reason_code)
      @now += 1.hour
      assert_empty run_pass
    end

    test "exact replay deadline purges every replay-bearing state while paused and disabled" do
      states = %w[planned held review_required authorized retryable_uncertain]
      deliveries = states.each_with_index.map do |state, index|
        delivery, = plan(@occurrence, index + 2)
        delivery.update!(state:, replay_body: "{}", replay_deadline_at: @now, first_attempted_at: @now - 23.hours,
          attempt_lease_expires_at: (@now if state == "authorized"))
        delivery
      end
      CohortEmailDispatchControl.create!(school: @school, cohort: @cohort, paused_at: @now)
      @setting.update!(features: { "cohort_emails" => false })

      @now -= Rational(1, 1_000_000)
      MaintenancePass.new(clock: -> { @now }).call(school_id: @school.id)
      assert deliveries.all? { |delivery| delivery.reload.replay_body == "{}" }
      @now += Rational(1, 1_000_000)
      @transport.stub(:post!, ->(*) { flunk "expired authorization must not reach transport" }) { assert_empty run_pass }
      assert_equal %w[failed failed failed uncertain uncertain], deliveries.map { |delivery| delivery.reload.state }
      deliveries.each do |delivery|
        assert_nil delivery.replay_body
        assert_equal "replay_deadline_expired", delivery.reason_code
      end
    end

    test "late authoritative receipt wins over a reclaimed rejection and resolves uncertainty once" do
      old = lose_receipt
      @now += 2.minutes
      replacement = @transport.stub(:post!, response(422)) { run_pass.sole.attempt }
      assert_equal [ "uncertain", true, nil ], @delivery.reload.values_at(:state, :ever_ambiguous, :replay_body)

      other_delivery, = plan(@occurrence, 2)
      other_delivery.update!(state: "review_required")
      [ @delivery, other_delivery, nil ].each do |delivery|
        CohortEmailAttentionItem.create!(school: @school, cohort: @cohort, occurrence: @occurrence,
          recipient_delivery: delivery, dedupe_key: "test-held-#{delivery&.id}", reason_code: "required_mail_held")
      end

      settler = Settlement.new(clock: -> { @now })
      receipt = response(200, '{"id":"late-receipt"}')
      workers = [ old, replacement ].map { |attempt| in_thread { settler.call(attempt, receipt) } }
      workers.each { |worker| Timeout.timeout(10) { worker.value } }
      settler.call(replacement, response(422))

      assert_equal [ "accepted", "late-receipt", nil ], @delivery.reload.values_at(:state, :provider_id, :replay_body)
      assert_equal 1, SchoolMailDelivery.where(school: @school, provider_id: "late-receipt").count
      items = CohortEmailAttentionItem.where(occurrence: @occurrence)
      assert_equal [ "cleared_automatically" ] * 2, items.where(recipient_delivery: @delivery).pluck(:resolution_code)
      assert_equal [ nil, other_delivery.id ], items.open.pluck(:recipient_delivery_id).sort_by(&:to_i)
      assert_empty run_pass
    end

    [ false, true ].each do |scrubbed|
      test "immediate and batch drains race with pending suppression and scrub #{scrubbed}" do
        provider_id = "dispatch-#{@delivery.id}"
        SchoolMailAcceptanceRecorder.stub(:drain_one!, ->(*) { raise "post-commit crash" }) do
          assert_equal "post-commit crash", assert_raises(RuntimeError) { run_pass }.message
        end
        assert_equal [ "accepted", provider_id, nil, nil ],
          @delivery.reload.values_at(:state, :provider_id, :school_mail_delivery_id, :replay_body)
        intent = PendingSchoolMailAcceptance.find_by!(provider_id:)
        @extra_feedback_id = provider_id
        ResendMailEvent.create!(webhook_id: SecureRandom.uuid, provider_id:, recipient_digest: intent.recipient_digest,
          kind: "email.bounced", suppress: true)
        occurrence = create_occurrence("next-welcome")
        blocked = CohortEmailRecipientDelivery.create!(school: @school, occurrence:, recipient_user_id: @delivery.recipient_user_id,
          recipient_key: @delivery.recipient_key, state: "planned", resolved_cutoff_at: @delivery.resolved_cutoff_at,
          dispatch_timing: @delivery.dispatch_timing)

        assert_empty run_pass
        assert_equal [ "failed", "suppressed" ], blocked.reload.values_at(:state, :reason_code)
        assert_equal "bounced", SendLogQuery.new(@cohort).call.fetch(:deliveries).find { |row| row[:state] == "accepted" }.fetch(:provider_feedback)

        @other_school = School.create!(slug: "other-dispatch-#{SecureRandom.hex(5)}", name: "Other synthetic school", time_zone: "UTC")
        refute SchoolMailDelivery.suppressed_for_cohort_email?(@other_school.id, intent.recipient_digest)
        mismatched = [
          [ @other_school, intent.recipient_digest ],
          [ @school, SchoolMailDelivery.recipient_digest("different@example.test") ]
        ].each_with_index.map do |(tracking_school, tracking_digest), index|
          delivery, = plan(@occurrence, index + 2)
          conflicting_id = "#{provider_id}-conflict-#{index}"
          delivery.update!(state: "accepted", provider_id: conflicting_id)
          SchoolMailDelivery.create!(school: tracking_school, provider_id: conflicting_id, recipient_digest: tracking_digest)
          PendingSchoolMailAcceptance.create!(school: @school, provider_id: conflicting_id, recipient_digest: intent.recipient_digest)
          delivery
        end

        metrics = {}
        workers = []
        Cohort.transaction do
          User.lock("FOR NO KEY UPDATE").find(@delivery.recipient_user_id)
          Cohort.lock("FOR NO KEY UPDATE").find(@cohort.id)
          workers << in_thread { SchoolMailAcceptanceRecorder.drain_one!(provider_id) }
          workers << in_thread { PendingSchoolMailAcceptance.drain!(metrics:) }
          workers.each do |worker|
            wait_until_blocked_or_done(worker)
            assert worker.alive?
          end
          scrub(@delivery, state: "accepted") if scrubbed
        end
        workers.each { |worker| Timeout.timeout(10) { worker.value } }
        assert_equal 3, metrics.fetch(:reconciled)
        assert_empty PendingSchoolMailAcceptance.where(school: @school)
        assert mismatched.all? { |delivery| delivery.reload.school_mail_delivery_id.nil? }
        tracking = SchoolMailDelivery.where(provider_id:).sole
        assert_equal [ @school.id, intent.recipient_digest ], tracking.values_at(:school_id, :recipient_digest)
        assert_not PendingSchoolMailAcceptance.exists?(provider_id:)
        assert SchoolMailDelivery.suppressed_for_cohort_email?(@school.id, intent.recipient_digest)
        if scrubbed
          assert_equal [ nil, nil, nil ], @delivery.reload.values_at(:provider_id, :school_mail_delivery_id, :updated_at)
          assert_includes SendLogQuery.new(@cohort).call.fetch(:deliveries), { scrubbed: true, state: "accepted" }
        else
          assert_equal tracking.id, @delivery.reload.school_mail_delivery_id
        end
      end
    end

    test "a late receipt after scrub refines anonymous state only" do
      old = lose_receipt
      scrub(@delivery, state: "uncertain")
      settler = Settlement.new(clock: -> { @now })
      settler.call(old, response(422))
      assert_equal "uncertain", @delivery.reload.state
      settler.call(old, response(200, '{"id":"anonymous-receipt"}'))
      assert_equal [ "accepted", nil, nil, nil ], @delivery.reload.values_at(:state, :provider_id, :settled_at, :updated_at)
      assert_not PendingSchoolMailAcceptance.exists?(provider_id: "anonymous-receipt")
      assert_not SchoolMailDelivery.exists?(provider_id: "anonymous-receipt")
    end

    test "stale approved bytes never reach budget or transport" do
      lose_receipt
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

    test "suppression discovered after signer recovery access expires settles privately" do
      Enrollment.find_by!(cohort: @cohort, user_id: @delivery.recipient_user_id).update!(access_expires_at: @now + 1.second)
      @delivery.update!(dispatch_timing: @delivery.dispatch_timing.merge("signer_invalidated" => true))
      handled = Set.new
      SchoolMailDelivery.stub(:suppressed_for_cohort_email?, ->(*) { @now += 2.seconds; true }) do
        assert_empty run_pass(handled_ids: handled)
      end

      assert_equal [ "skipped", "not_eligible_for_email", nil, 0 ],
        @delivery.reload.values_at(:state, :reason_code, :queue_lease_token, :attempt_number)
      assert_equal true, @delivery.dispatch_timing["signer_review_ineligible"]
      assert_empty CohortEmailAttentionItem.open.where(recipient_delivery: @delivery)
      assert_equal Set[@delivery.id], handled
      assert_equal 0, charges
    end

    test "over-budget denial after signer recovery cutoff expires preserves the school hold and settles privately" do
      ENV["SCHOOL_SEND_BUDGETS"] = { @school.slug => { "email" => 1 } }.to_json
      DeliveryCounter.increment!(SendBudget.key_for(@school.id, "email"), window: SendBudget::WINDOW, now: @now)
      Enrollment.find_by!(cohort: @cohort, user_id: @delivery.recipient_user_id).update!(access_expires_at: @now + 1.second)
      @delivery.update!(resolved_cutoff_at: @now + 1.second,
        dispatch_timing: @delivery.dispatch_timing.merge("signer_invalidated" => true))
      actual = SendBudget.method(:consume)
      handled = Set.new
      SendBudget.stub(:consume, ->(*args, **kwargs) {
        actual.call(*args, **kwargs).tap do |decision|
          refute decision.allowed?
          @now += 2.seconds
        end
      }) { assert_empty run_pass(handled_ids: handled) }

      assert_equal [ "skipped", "not_eligible_for_email", nil, 0 ],
        @delivery.reload.values_at(:state, :reason_code, :queue_lease_token, :attempt_number)
      assert_equal true, @delivery.dispatch_timing["signer_review_ineligible"]
      assert_empty CohortEmailAttentionItem.open.where(recipient_delivery: @delivery)
      assert_equal Set[@delivery.id], handled
      assert_equal "email_budget", SchoolSendHold.active_for(@school.id).reason
      assert_equal 1, charges
    end

    test "hold arriving after an allowed budget read rolls back its charge when signer recovery access expires" do
      Enrollment.find_by!(cohort: @cohort, user_id: @delivery.recipient_user_id).update!(access_expires_at: @now + 1.second)
      @delivery.update!(dispatch_timing: @delivery.dispatch_timing.merge("signer_invalidated" => true))
      actual = SendBudget.method(:consume)
      handled = Set.new
      SendBudget.stub(:consume, ->(*args, **kwargs) {
        actual.call(*args, **kwargs).tap do |decision|
          assert decision.allowed?
          assert on_second_connection { SchoolSendHold.trip!(@school.id, "email_budget", {}) }
          @now += 2.seconds
        end
      }) { assert_empty run_pass(handled_ids: handled) }

      assert_equal [ "skipped", "not_eligible_for_email", nil, 0 ],
        @delivery.reload.values_at(:state, :reason_code, :queue_lease_token, :attempt_number)
      assert_equal true, @delivery.dispatch_timing["signer_review_ineligible"]
      assert_empty CohortEmailAttentionItem.open.where(recipient_delivery: @delivery)
      assert_equal Set[@delivery.id], handled
      assert_equal "email_budget", SchoolSendHold.active_for(@school.id).reason
      assert_equal 0, charges
    end

    test "an invitation that expires during admission rolls back the charge and settles signer review privately" do
      @cohort.update!(start_date: @now.to_date + 1)
      pre_start = create_occurrence("pending-expiry-admit", target_date: @now.to_date,
        "audience" => { "staff" => false, "students" => true, "include_pending_students" => true })
      @delivery.update!(state: "skipped")
      pending, member = plan(pre_start, 2)
      sent_at = @now - User::INVITE_LINK_LIFETIME + 1.second
      member.update_columns(state: "pending", updated_at: sent_at, invitation_sent_at: sent_at)
      pending.update!(dispatch_timing: pending.dispatch_timing.merge("signer_invalidated" => true))

      actual = SendBudget.method(:consume)
      admissions = 0
      crossing_expiry = lambda do |*args, **kwargs|
        actual.call(*args, **kwargs).tap do |decision|
          assert decision.allowed?
          admissions += 1
          @now += 2.seconds
        end
      end
      SendBudget.stub(:consume, crossing_expiry) { assert_empty run_pass }

      assert_equal 1, admissions
      assert_equal [ "skipped", "not_eligible_for_email", nil, 0 ],
        pending.reload.values_at(:state, :reason_code, :queue_lease_token, :attempt_number)
      assert_equal true, pending.dispatch_timing["signer_review_ineligible"]
      assert_empty CohortEmailAttentionItem.open.where(recipient_delivery: pending)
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
        lose_receipt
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

    test "all approved people roles lock before the revision and a secondary remap requires review" do
      secondary = signing_admin("Secondary").user
      primary = signing_admin("Primary").user
      replacement = signing_admin("Replacement").user
      assign_signer("lead_instructor", primary)
      assignment = assign_signer("program_lead", secondary)
      signed = create_occurrence("secondary-remap", body: "Contact {program_lead_name}.", "signer_role_key" => "lead_instructor")
      @delivery.update!(state: "skipped")
      delivery, = plan(signed, 2)

      statements = []
      capture = lambda do |*, payload|
        sql = payload[:sql]
        if sql.end_with?("FOR SHARE", "FOR NO KEY UPDATE")
          binds = payload.fetch(:binds).map(&:value_for_database)
          # With prepared statements off, Rails interpolates the locked IDs.
          ids = sql[/WHERE "users"\."id" IN \(([^)]*)\)/, 1]
          binds = ids.scan(/\d+/).map(&:to_i) if binds.empty? && ids
          statements << [ sql, binds ]
        end
      end
      prefetch = @dispatcher.method(:prefetch_signers)
      change_after_prefetch = ->(*args) do
        matches = prefetch.call(*args)
        if assignment.staff_user_id == secondary.id
          worker = in_thread { assignment.update!(staff_user: replacement) }
          assert Timeout.timeout(5) { worker.value }
        end
        matches
      end
      ActiveSupport::Notifications.subscribed(capture, "sql.active_record") do
        @dispatcher.stub(:prefetch_signers, change_after_prefetch) { assert_empty run_pass }
      end
      expected = %w[schools school_settings users school_memberships cohorts cohort_email_dispatch_controls
        cohort_email_configurations cohort_email_role_assignments cohort_email_schedule_revisions cohort_email_occurrences
        cohort_email_recipient_deliveries]
      assert_equal expected * 2, statements.map { |sql, _| sql[/FROM "(\w+)"/, 1] }
      users = statements.select { |sql, _| sql.include?('FROM "users"') }
      assert_equal [ primary.id, secondary.id, delivery.recipient_user_id ].sort, users.first.last.sort
      assert_equal [ primary.id, secondary.id, replacement.id, delivery.recipient_user_id ].sort, users.last.last.sort
      { 2 => "users", 3 => "school_memberships", 7 => "cohort_email_role_assignments" }.each do |index, table|
        assert_includes statements.fetch(index).first, %(ORDER BY "#{table}"."id" ASC FOR SHARE)
      end
      assert_equal [ "review_required", "signer_needs_reassignment", 0 ], delivery.reload.values_at(:state, :reason_code, :attempt_number)
      assert_equal "signer_needs_reassignment", CohortEmailAttentionItem.open.where(recipient_delivery: delivery).sole.reason_code
      assert_equal 0, charges
    end

    test "repeated preauthorization remaps leave the untouched row available to a follow-up pass" do
      original = signing_admin("Original").user
      replacement = signing_admin("Replacement").user
      later = signing_admin("Later").user
      assignment = assign_signer("program_lead", original)
      signed = create_occurrence("secondary-remaps", body: "Contact {program_lead_name}.")
      @delivery.update!(state: "skipped")
      delivery, = plan(signed, 2)

      remaps = [ replacement, later ]
      prefetch = @dispatcher.method(:prefetch_signers)
      handled = Set.new
      @dispatcher.stub(:prefetch_signers, ->(*args) {
        matches = prefetch.call(*args)
        assignment.update!(staff_user: remaps.shift)
        matches
      }) { assert_empty run_pass(handled_ids: handled) }

      assert_empty remaps
      assert_empty handled
      assert_equal [ "planned", 0, nil ], delivery.reload.values_at(:state, :attempt_number, :queue_lease_token)
      assert_empty run_pass(handled_ids: handled)
      assert_equal Set[delivery.id], handled
      assert_equal "signer_needs_reassignment", delivery.reload.reason_code
      assert_equal 0, charges
    end

    test "dated copy links the assigned published lesson before release and counts only released lessons" do
      mod = @curriculum.modules.create!(name: "First week", position: 1, day_offset: 0, schedule_days: "daily")
      mod.all_lessons.create!(title: "Unpublished", release_day: 0, position: 1, published: false)
      lesson = mod.all_lessons.create!(title: "First lesson", release_day: 3, position: 2, published: true)
      lesson.content_blocks.create!(block_type: :text, body: "Read these notes.")
      signed = create_occurrence("dated-lesson", body: "Open {first_lesson_link}. Released: {released_lessons_count}.")
      @delivery.update!(state: "skipped")
      delivery, = plan(signed, 2)
      enrollment = Enrollment.find_by!(cohort: @cohort, user: delivery.recipient_user)
      enrollment.module_assignments.find_or_create_by!(curriculum_module: mod) { |assignment| assignment.unlocked = true }

      copy = JSON.parse(run_pass.sole.attempt.replay_body).fetch("html")
      assert_includes copy, "/lessons/#{lesson.id}?"
      assert_includes copy, "Released: 0."
    end

    test "approval rejects a changed resource URL on the first send" do
      admin = signing_admin("Approver")
      template = CohortEmailTemplateVersion.create!(school: @school, template_key: "approved-link", version: 1,
        name: "Assigned resource", subject: "Read this", body: "{resource.guide.link}",
        rules: { "trigger" => { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 0 } })
      resource = { "key" => "guide", "label" => "Guide", "url" => "https://example.test/original",
        "allowed_audiences" => [ "students" ] }
      configuration = CohortEmailConfiguration.create!(school: @school, cohort: @cohort,
        approved_resource_links: [ resource ], sequence_overrides: { "mode" => "custom", "omitted_keys" => [], "entries" => [
          { "key" => template.template_key, "template_key" => template.template_key,
            "template_version_id" => template.id, "variant_overrides" => {} }
        ] })
      @revision.update!(superseded_at: @now - 1.day)
      context = SchoolContext.from_membership(admin)
      travel_to @now - 1.hour do
        timeline = TimelineBuilder.new(@cohort, school: @school, setting: @setting, context:, admin: true)
        ScheduleApprover.new(@cohort.id, actor: admin.user, context:).approve!(
          fingerprint: timeline.fingerprint, activation_version: @setting.cohort_email_activation_version, acknowledge: true)
      end
      revision = CohortEmailScheduleRevision.active.find_by!(cohort_id: @cohort.id)
      entry = revision.schedule_snapshot.fetch("entries").sole
      occurrence = CohortEmailOccurrence.create!(school: @school, cohort: @cohort, schedule_revision: revision,
        template_version: template, template_key: template.template_key, sequence_entry_key: template.template_key,
        occurrence_key: "entry:approved-link", source_kind: "fixed_schedule", source_key: "approved-link",
        activation_version: revision.activation_version, state: "planned", message_snapshot: entry)
      original, = plan(occurrence, 2)
      changed, = plan(occurrence, 3)
      changed.update!(next_eligible_at: @now + 1.minute)
      first = lose_receipt(original)
      assert_includes first.replay_body, resource.fetch("url")
      assert_equal 1, original.reload.attempt_number

      configuration.update!(approved_resource_links: [ resource.merge("url" => "https://example.test/changed") ])
      @now += 1.minute
      assert_empty run_pass
      assert_equal [ "review_required", "reapproval_required", 0 ], changed.reload.values_at(:state, :reason_code, :attempt_number)
      assert_equal 1, charges

      @now += 1.minute
      assert_equal first.values_at(:replay_body, :id), run_pass.sole.attempt.values_at(:replay_body, :id)
      assert_equal 2, charges
    end

    test "submillisecond pass time after preparation leaves the row for the next pass" do
      handled = Set.new
      suppression = SchoolMailDelivery.method(:suppressed_for_cohort_email?)
      SchoolMailDelivery.stub(:suppressed_for_cohort_email?, ->(*args) {
        @elapsed = 29.9995
        suppression.call(*args)
      }) { assert_empty run_pass(handled_ids: handled) }

      assert_empty handled
      assert_equal [ "planned", 0, nil ], @delivery.reload.values_at(:state, :attempt_number, :queue_lease_token)
      assert_equal 0, charges
      assert_equal @delivery.id, run_pass(handled_ids: handled).sole.attempt.id
      assert_equal Set[@delivery.id], handled
    end

    test "pass deadline crossing in the budget read rolls back the charge and allows another pass" do
      handled = Set.new
      consume = SendBudget.method(:consume)
      SendBudget.stub(:consume, ->(*args, **kwargs) {
        result = consume.call(*args, **kwargs)
        @elapsed = 30
        result
      }) { assert_empty run_pass(handled_ids: handled) }

      assert_empty handled
      assert_equal [ "planned", 0, nil ], @delivery.reload.values_at(:state, :attempt_number, :queue_lease_token)
      assert_equal 0, charges
      assert_equal @delivery.id, run_pass(handled_ids: handled).sole.attempt.id
    end

    test "losing the queue lease does not mark the row handled or release the replacement lease" do
      replacement = SecureRandom.uuid
      handled = Set.new
      prefetch = @dispatcher.method(:prefetch_signers)
      @dispatcher.stub(:prefetch_signers, ->(*args) {
        @delivery.update!(queue_lease_token: replacement, queue_lease_expires_at: @now + 90.seconds)
        prefetch.call(*args)
      }) { assert_empty run_pass(handled_ids: handled) }

      assert_empty handled
      assert_equal [ replacement, 0 ], @delivery.reload.values_at(:queue_lease_token, :attempt_number)
      assert_equal 0, charges
      @now += 90.seconds
      assert_equal @delivery.id, run_pass(handled_ids: handled).sole.attempt.id
    end

    test "a revision-only change does not invalidate an identical committed request" do
      first = lose_receipt
      @revision.update!(superseded_at: @now)
      revision = CohortEmailScheduleRevision.create!(school: @school, cohort: @cohort, revision: 2,
        activation_version: @revision.activation_version, approved_at: @now, approval_seq: 2, epoch_first_approval_seq: 1,
        draft_fingerprint: "same-copy", schedule_snapshot: @revision.schedule_snapshot)
      @occurrence.update!(schedule_revision: revision)
      @now += 2.minutes

      assert_equal first.values_at(:replay_body, :id), run_pass.sole.attempt.values_at(:replay_body, :id)
    end

    test "an incomplete approval returns unattempted mail to review" do
      @occurrence.update!(message_snapshot: @occurrence.message_snapshot.except("progress_modules"))

      assert_empty run_pass
      assert_equal [ "review_required", "reapproval_required", 0 ], @delivery.reload.values_at(:state, :reason_code, :attempt_number)
      assert_equal 0, charges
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
      post = @transport.method(:post!)
      @transport.stub(:post!, ->(attempt, **options) {
        @elapsed += 29.5
        post.call(attempt, **options)
      }) { assert_equal @delivery.id, run_pass(handled_ids: handled).sole.attempt.id }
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

    test "an accounting read error still respects a readable active hold" do
      SchoolSendHold.trip!(@school.id, "complaint_rate", {})
      DeliveryCounter.stub(:write, ->(*) { raise ActiveRecord::StatementInvalid }) { assert_empty run_pass }

      assert_equal [ "held", "complaint_rate", 0 ], @delivery.reload.values_at(:state, :reason_code, :attempt_number)
      assert_equal "required_mail_held", CohortEmailAttentionItem.open.where(recipient_delivery: @delivery).sole.reason_code
      assert_equal 0, charges
    end

    test "receipts can be settled before a later candidate raises" do
      second, = plan(@occurrence, 2)
      receipts = []
      transport = @transport.method(:post!)
      @transport.stub(:post!, ->(attempt, **options) {
        raise "later transport error" if attempt.id == second.id

        transport.call(attempt, **options)
      }) do
        error = assert_raises(RuntimeError) do
          @dispatcher.call(school_id: @school.id) do |receipt|
            Transport.require_committed_transaction!
            receipts << receipt
          end
        end
        assert_equal "later transport error", error.message
      end

      assert_equal [ @delivery.id ], receipts.map { |receipt| receipt.attempt.id }
      assert_equal "accepted", @delivery.reload.state
      assert_equal "authorized", second.reload.state
    end

    [ :archived, :paused, :inactive ].each do |blocker|
      test "selector skips never-attempted #{blocker} rows while preserving attempted cleanup" do
        case blocker
        when :archived then @cohort.update!(status: :archived)
        when :paused then CohortEmailDispatchControl.create!(school: @school, cohort: @cohort, paused_at: @now)
        when :inactive then @occurrence.update!(state: "cancelled")
        end

        selector = DueWorkSelector.new(school_id: @school.id, clock: -> { @now })
        assert_empty selector.claim(token: SecureRandom.uuid, handled_ids: Set.new)
        @delivery.update!(first_attempted_at: @now - 1.minute, replay_deadline_at: @now + 1.hour)
        token = SecureRandom.uuid
        assert_equal [ @delivery.id ], selector.claim(token:, handled_ids: Set.new).map(&:id)
        selector.release(token:)
      end
    end

    [ :pause, :inactive_approval ].each do |blocker|
      test "a #{blocker} after selection clears the lease and marks the row handled" do
        handled = Set.new
        prefetch = @dispatcher.method(:prefetch_signers)
        prefetch_calls = 0
        @dispatcher.stub(:prefetch_signers, ->(*args) {
          prefetch_calls += 1
          if prefetch_calls == 1
            if blocker == :pause
              CohortEmailDispatchControl.create!(school: @school, cohort: @cohort, paused_at: @now)
            else
              @revision.update!(superseded_at: @now)
            end
          end
          prefetch.call(*args)
        }) { assert_empty run_pass(handled_ids: handled) }

        assert_equal 1, prefetch_calls
        assert_equal Set[@delivery.id], handled
        assert_nil @delivery.reload.queue_lease_token
        assert_equal 0, @delivery.attempt_number
      end
    end

    test "a pending invitation cannot authorize after the pre-start period even with a later saved cutoff" do
      welcome = create_occurrence("pending-after-start", target_date: @cohort.start_date - 1,
        "audience" => { "staff" => false, "students" => true, "include_pending_students" => true })
      @delivery.update!(state: "skipped")
      pending, membership = plan(welcome, 2)
      membership.update_columns(state: "pending", updated_at: @now - 1.minute, invitation_sent_at: @now)

      assert_empty run_pass
      assert_equal [ "skipped", "not_eligible_for_email", nil ], pending.reload.values_at(:state, :reason_code, :first_attempted_at)
    end

    test "staff and pending learners get a cohort link when there is no learner projection" do
      @cohort.update!(start_date: @now.to_date + 1)
      welcome = create_occurrence("cohort-destination", target_date: @now.to_date, body: "Start at {first_lesson_link}.",
        "audience" => { "staff" => true, "students" => true, "include_pending_students" => true })
      @delivery.update!(state: "skipped")
      staff = signing_admin("Staff-Recipient").user
      staff_delivery, = plan(welcome, 2)
      staff_delivery.update!(recipient_user: staff)
      pending, membership = plan(welcome, 3)
      membership.update_columns(state: "pending", updated_at: @now - 1.minute, invitation_sent_at: @now)

      receipts = run_pass
      assert_equal [ staff_delivery.id, pending.id ], receipts.map { |receipt| receipt.attempt.id }
      receipts.each { |receipt| assert_includes JSON.parse(receipt.attempt.replay_body).fetch("html"), "/dashboard?cohort_id=#{@cohort.id}" }
    end

    test "an accounting read error fails open for an otherwise authorized delivery" do
      DeliveryCounter.stub(:write, ->(*) { raise ActiveRecord::StatementInvalid }) do
        assert_equal "authorized", run_pass.sole.attempt.state
      end
      assert_equal 0, charges
    end

    test "pending pre-start delivery is excluded if school-local midnight crosses cohort start before final authorization" do
      @cohort.update!(start_date: Date.new(2027, 3, 16))
      @now = Time.utc(2027, 3, 15, 23, 59, 59)
      pre_start = create_occurrence("pre-start-midnight", target_date: Date.new(2027, 3, 15),
        "audience" => { "staff" => false, "students" => true, "include_pending_students" => true })
      @delivery.update!(state: "skipped")

      pending_delivery, pending_member = plan(pre_start, 2)
      pending_member.update_columns(state: "pending", updated_at: @now - 1.minute, invitation_sent_at: @now)
      # Saved cutoff is after cohort start and send window is open across UTC midnight in the learner's zone.
      pending_delivery.update!(resolved_cutoff_at: Time.utc(2027, 3, 18, 0),
        dispatch_timing: { "send_zone" => "Australia/Brisbane", "local_target_date" => "2027-03-16",
          "first_eligible_utc_at" => @now.iso8601,
          "window_rule" => { "start_minute" => 540, "end_minute" => 720, "weekdays" => TemplateRules::WEEKDAYS } })

      # Cross midnight right after prepare reads the clock (before DeliveryAttempt's final auth clock read).
      reads = 0
      advancing_clock = lambda do
        reads += 1
        # MaintenancePass (1) + DueWorkSelector claim (1) + DeliveryAttempt claim (1) + Dispatcher#prepare (1) = 4 reads before midnight.
        reads <= 4 ? Time.utc(2027, 3, 15, 23, 59, 59) : Time.utc(2027, 3, 16, 0, 0, 1)
      end
      dispatcher = Dispatcher.new(transport: @transport, clock: advancing_clock,
        monotonic: -> { @elapsed }, sleeper: ->(seconds) { @elapsed += seconds })

      receipts = dispatcher.call(school_id: @school.id)
      assert_empty receipts
      assert_equal [ "skipped", "not_eligible_for_email" ], pending_delivery.reload.values_at(:state, :reason_code)
      assert_equal 0, charges
    end

    test "pending pre-start delivery rolls back budget charge and is excluded if midnight crosses during admission" do
      @cohort.update!(start_date: Date.new(2027, 3, 16))
      @now = Time.utc(2027, 3, 15, 23, 59, 59)
      pre_start = create_occurrence("pre-start-admit-midnight", target_date: Date.new(2027, 3, 15),
        "audience" => { "staff" => false, "students" => true, "include_pending_students" => true })
      @delivery.update!(state: "skipped")

      pending_delivery, pending_member = plan(pre_start, 2)
      pending_member.update_columns(state: "pending", updated_at: @now - 1.minute, invitation_sent_at: @now)
      pending_delivery.update!(resolved_cutoff_at: Time.utc(2027, 3, 18, 0),
        dispatch_timing: { "send_zone" => "Australia/Brisbane", "local_target_date" => "2027-03-16",
          "first_eligible_utc_at" => @now.iso8601,
          "window_rule" => { "start_minute" => 540, "end_minute" => 720, "weekdays" => TemplateRules::WEEKDAYS } })

      admissions = 0
      consume = SendBudget.method(:consume)
      crossing_midnight = ->(*args, **kwargs) do
        consume.call(*args, **kwargs).tap { admissions += 1 }
      end
      advancing_clock = -> { admissions.zero? ? @now : @now + 2.seconds }
      dispatcher = Dispatcher.new(transport: @transport, clock: advancing_clock,
        monotonic: -> { @elapsed }, sleeper: ->(seconds) { @elapsed += seconds })

      receipts = SendBudget.stub(:consume, crossing_midnight) { dispatcher.call(school_id: @school.id) }
      assert_equal 1, admissions
      assert_empty receipts
      assert_equal [ "skipped", "not_eligible_for_email" ], pending_delivery.reload.values_at(:state, :reason_code)
      assert_equal 0, charges
    end

    private

    def response(status, body = "", headers = "")
      Transport::Response.new(status:, body:, headers:)
    end

    def scrub(delivery, state:)
      retained = %w[id school_id occurrence_id recipient_key]
      scrubbed = delivery.attributes.except(*retained).transform_values { nil }
      delivery.update_columns(scrubbed.merge("scrubbed" => true, "state" => state, "attempt_number" => 0,
        "ever_ambiguous" => false, "dispatch_timing" => {}))
    end

    def lose_receipt(delivery = @delivery)
      SchoolMailAcceptanceRecorder.stub(:enqueue_in_transaction!, ->(**) { raise "lost receipt" }) do
        assert_equal "lost receipt", assert_raises(RuntimeError) { run_pass }.message
      end
      assert_equal "authorized", delivery.reload.state
      delivery.dup.tap { |attempt| attempt.id = delivery.id }
    end

    def run_pass(**options)
      @dispatcher.call(school_id: @school.id, **options)
    end

    def charges
      SendBudget.usage(@school.id, now: @now).fetch("email")
    end

    def signing_admin(name)
      user = User.create!(email: "#{name.downcase}-#{@school.id}@example.test", clerk_id: "dispatch-staff-#{@school.id}-#{name}", first_name: name)
      @users << user
      SchoolMembership.create!(school: @school, user:, role: :admin, state: :active)
    end

    def assign_signer(key, user)
      CohortEmailRoleAssignment.create!(school: @school, cohort: @cohort, role_key: key, staff_user: user)
    end

    def create_occurrence(key, body: "Welcome to {cohort_name}.", target_date: @cohort.start_date, **rules)
      offset = (target_date - @cohort.start_date).to_i
      rules = { "trigger" => { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => offset } }.merge(rules)
      context = SchoolContext.from_membership(@fixture_admin ||= signing_admin("Fixture-Approver"))
      inputs = ApprovedInputs.new(@cohort, school: @school, setting: @setting, configuration: nil, context:, now: @now)
      template = CohortEmailTemplateVersion.create!(school: @school, template_key: key, version: 1,
        name: key, subject: "Hello {first_name}", body:, rules:)
      rules = template.rules
      fields = inputs.field_names(template, rules)
      signers = SignerResolver.new(@cohort, school: @school, setting: @setting).resolve(inputs.role_keys(fields, rules))
        .map { |signer| signer.except(:issue) }
      base = inputs.base_message_digest(template, rules, signers, inputs.field_inputs(template, fields, rules, signers:))
      snapshot = { name: key, template_key: key, sequence_entry_key: key, template_version_id: template.id,
        rules:, signer_inputs: signers, target_date: target_date.iso8601, cutoff_date: nil,
        cohort_delivery: @cohort.course_delivery, progress_modules: nil, school_time_zone: inputs.school_zone,
        message_digest: ApprovedInputs.progress_message_digest(base, rules["progress_scope"], nil) }
      entries = @revision.schedule_snapshot.fetch("entries", []) + [ snapshot ]
      @revision.update!(schedule_snapshot: { entries: entries })
      CohortEmailOccurrence.create!(school: @school, cohort: @cohort, schedule_revision: @revision, template_version: template,
        template_key: key, sequence_entry_key: key, occurrence_key: "entry:#{key}", source_kind: "fixed_schedule",
        source_key: key, activation_version: @revision.activation_version, state: "planned",
        anchor_date: target_date, message_snapshot: snapshot)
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
