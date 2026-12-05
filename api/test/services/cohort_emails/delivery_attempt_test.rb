require "test_helper"
require "minitest/mock"
require_relative "../../support/row_lock_race_helpers"

module CohortEmails
  class DeliveryAttemptTest < ActiveSupport::TestCase
    self.use_transactional_tests = false
    include NonTransactionalTestCleanup
    include RowLockRaceHelpers

    setup do
      @threads = []
      @requests = Queue.new
      @now = Time.utc(2027, 3, 15, 9)
      @school = School.create!(slug: "attempt-deadlines", name: "Attempt Deadline School", time_zone: "UTC")
      @env = ENV.to_h.slice("ACTIVE_SCHOOL_SLUGS", "RESEND_FROM_EMAIL")
      ENV["ACTIVE_SCHOOL_SLUGS"] = @school.slug
      ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
      @setting = SchoolSetting.create!(school_id: @school.id, features: { "cohort_emails" => true },
        cohort_email_reply_to: "help@example.test")
      @curriculum = Curriculum.create!(school_id: @school.id, name: "Attempt curriculum")
      @cohort = Cohort.create!(school_id: @school.id, curriculum: @curriculum, name: "Attempt cohort", start_date: Date.current)
      @occurrence = CohortEmailOccurrence.create!(school: @school, cohort: @cohort, template_key: "welcome",
        occurrence_key: "entry:welcome", source_kind: "manual", source_key: "request",
        activation_version: @setting.cohort_email_activation_version, state: "active",
        message_snapshot: { "rules" => { "category" => "required_logistics" } })
      @recipient = User.create!(email: "attempt-deadlines@example.test", clerk_id: "attempt-deadlines")
      @delivery = CohortEmailRecipientDelivery.create!(school: @school, occurrence: @occurrence, recipient_user: @recipient,
        recipient_key: "stub-key", state: "planned", resolved_cutoff_at: @now + 2.days,
        dispatch_timing: { "send_zone" => "UTC", "local_target_date" => "2027-03-15", "first_eligible_utc_at" => @now.iso8601,
          "window_rule" => { "start_minute" => 540, "end_minute" => 720, "weekdays" => TemplateRules::WEEKDAYS } })
      @transport = Object.new
      @service = DeliveryAttempt.new(transport: @transport, clock: -> { @now })
    end

    teardown do
      finish_test_threads(@threads)
      %w[ACTIVE_SCHOOL_SLUGS RESEND_FROM_EMAIL].each { |key| ENV[key] = @env[key] } if @env
      if @school
        [ CohortEmailAttentionItem, CohortEmailRecipientDelivery, CohortEmailOccurrence, CohortEmailScheduleRevision,
          CohortEmailRoleAssignment, SchoolMembership, SchoolAuditEvent, SchoolSetting ].each do |model|
          model.where(school_id: @school.id).delete_all
        end
      end
      if @recipient
        DataDeletionRequest.where(user_id: @recipient.id).delete_all
        delete_test_users(@recipient)
      end
      delete_test_users(@signer) if @signer
      @cohort&.destroy!
      @curriculum&.destroy!
      @school&.destroy!
    end

    test "unstarted required delivery at cutoff expires and opens one attention item" do
      @delivery.update!(resolved_cutoff_at: @now)
      2.times { assert_nil send_attempt }
      assert_equal "expired", @delivery.reload.state
      assert_equal "cutoff_expired", @delivery.reason_code
      assert_nil @delivery.first_attempted_at
      assert_equal "required_mail_at_cutoff", attention.reason_code
    end

    test "held mail is checked again at cutoff when a hold clears" do
      @delivery.update!(state: "held", resolved_cutoff_at: @now + 1.minute)
      assert_nil @service.call(@delivery, body: "{}") { false }
      assert_equal "held", @delivery.reload.state

      @now += 1.minute
      assert_nil send_attempt
      assert_equal "expired", @delivery.reload.state
      assert_equal "required_mail_at_cutoff", attention.reason_code
    end

    test "optional mail expires without staff attention" do
      @occurrence.update!(message_snapshot: { "rules" => { "category" => "required_logistics",
        "variants" => [ { "key" => "optional", "category" => "optional" } ] } })
      @delivery.update!(variant_key: "optional", resolved_cutoff_at: @now)
      assert_nil send_attempt
      assert_equal "expired", @delivery.reload.state
      assert_empty CohortEmailAttentionItem.where(recipient_delivery: @delivery)
    end

    test "timeout permits identical replay on a later tick and quarantines it after the safe deadline" do
      body = %({ "text" : "Håfa" }\n)
      request_queue = @requests
      @transport.define_singleton_method(:post!) do |attempt, quiet_window:|
        request_queue << attempt.replay_body
        raise Transport::DeadlineExceeded
      end
      assert_nil send_attempt(body)
      @delivery.reload
      assert @delivery.ever_ambiguous?
      assert_equal "retryable_uncertain", @delivery.state
      assert_nil @delivery.provider_id
      deadline = @delivery.replay_deadline_at

      @now = @delivery.next_eligible_at
      assert_nil send_attempt('{"replacement":"never used"}')
      @delivery.reload
      assert_equal 2, @delivery.attempt_number
      assert_equal deadline, @delivery.replay_deadline_at
      assert_equal [ body, body ], 2.times.map { @requests.pop(true) }
      assert_equal "retryable_uncertain", @delivery.state

      @now = deadline
      assert_nil send_attempt
      assert @requests.empty?
      @delivery.reload
      assert_equal "uncertain", @delivery.state
      assert_equal "replay_deadline_expired", @delivery.reason_code
      assert_nil @delivery.replay_body
      assert_equal "required_mail_uncertain", attention.reason_code
    end

    test "a timeout with no valid retry tick stays uncertain and moves to attention" do
      @delivery.update!(resolved_cutoff_at: @now + 30.seconds)
      @transport.define_singleton_method(:post!) { |*, **| raise Transport::DeadlineExceeded }
      assert_nil send_attempt
      @delivery.reload
      assert_equal "uncertain", @delivery.state
      assert @delivery.ever_ambiguous?
      assert_nil @delivery.replay_body
      assert_equal "required_mail_uncertain", attention.reason_code
    end

    test "a worker stalled after authorization cannot start an HTTP request at cutoff" do
      @delivery.update!(resolved_cutoff_at: @now + 1.second)
      transport = Transport.new(url: "http://127.0.0.1:1/emails", api_key: "stub", clock: -> { @now += 1.second })
      @service = DeliveryAttempt.new(transport:, clock: -> { @now })

      assert_nil send_attempt
      @delivery.reload
      assert_equal "expired", @delivery.state
      assert_equal "cutoff_expired_after_attempt", @delivery.reason_code
      refute @delivery.ever_ambiguous?
      assert_equal "required_mail_at_cutoff", attention.reason_code
    end

    test "switch off blocks claim and provider access even within the window" do
      @setting.update!(features: {})
      assert_nil send_attempt
      assert_nil @delivery.reload.attempt_token
    end

    test "claim defers a closed local window and releases its queue lease" do
      lease_delivery
      @now = Time.utc(2027, 3, 15, 12)
      assert_nil claim_leased_delivery
      assert_equal "planned", @delivery.reload.state
      assert_equal Time.utc(2027, 3, 16, 9), @delivery.next_eligible_at
      assert_nil @delivery.first_attempted_at
      assert_queue_released
    end

    test "claim rechecks the window after the final authorization predicate" do
      lease_delivery
      assert_nil @service.call(@delivery, body: "{}", queue_token: @delivery.queue_lease_token) {
        @now += 3.hours
        true
      }
      assert_equal "planned", @delivery.reload.state
      assert_equal Time.utc(2027, 3, 16, 9), @delivery.next_eligible_at
      assert_nil @delivery.first_attempted_at
      assert_queue_released
    end

    test "claim defers across the school's quiet window" do
      lease_delivery
      @cohort.update!(settings: { "quiet_window" => { "days" => [ 1 ], "start_time" => "09:00", "end_time" => "09:59", "ends_next_day" => false } })
      assert_nil claim_leased_delivery
      assert_equal @now + 1.hour, @delivery.reload.next_eligible_at
      assert_queue_released
    end

    test "claim expires unstarted required mail when the closed window has no tick before cutoff" do
      @now += 3.hours
      lease_delivery
      @delivery.update!(resolved_cutoff_at: Time.utc(2027, 3, 16, 9))
      assert_nil claim_leased_delivery
      assert_equal "expired", @delivery.reload.state
      assert_equal "no_eligible_tick", @delivery.reason_code
      assert_nil @delivery.first_attempted_at
      assert_equal "required_mail_at_cutoff", attention.reason_code
      assert_queue_released
    end

    test "claim quarantines an expired authorization when the next window starts at the replay deadline" do
      @now += 3.hours
      lease_delivery
      expired_authorization(replay_deadline_at: Time.utc(2027, 3, 16, 9))
      assert_nil claim_leased_delivery
      assert_quarantined
      assert_equal "required_mail_uncertain", attention.reason_code
    end

    {
      disabled: -> { @setting.update!(features: {}) },
      archived: -> { @cohort.update!(status: "archived") },
      stale_activation: -> { @occurrence.update!(activation_version: @setting.cohort_email_activation_version + 1) },
      superseded_approval: -> {
        revision = CohortEmailScheduleRevision.create!(school: @school, cohort: @cohort, revision: 1,
          activation_version: @setting.cohort_email_activation_version, approved_at: @now - 1.day,
          approval_seq: 1, epoch_first_approval_seq: 1, draft_fingerprint: "stub", superseded_at: @now)
        @occurrence.update!(schedule_revision: revision)
      }
    }.each do |blocker, change|
      test "expired authorization settles uncertain after #{blocker}" do
        expired_authorization
        instance_exec(&change)
        assert_nil send_attempt
        assert_quarantined
        assert_equal "required_mail_uncertain", attention.reason_code
      end
    end

    %w[planned authorized].each do |state|
      test "deletion exclusion quietly settles #{state} and closes existing attention" do
        expired_authorization if state == "authorized"
        lease_delivery
        item = open_attention
        DataDeletionRequest.create!(user: @recipient, status: :pending)
        @delivery.update!(resolved_cutoff_at: @now)
        assert_nil claim_leased_delivery
        assert_equal(state == "authorized" ? "uncertain" : "skipped", @delivery.reload.state)
        assert_equal "not_eligible_for_email", @delivery.reason_code
        assert_nil @delivery.replay_body
        assert_queue_released
        assert_equal [ item.id ], CohortEmailAttentionItem.where(recipient_delivery: @delivery).ids
        assert_equal "no_longer_applicable", item.reload.resolution_code
        assert_equal @now, item.resolved_at
      end
    end

    test "deletion after a provably unstarted authorization skips the deferred delivery" do
      @transport.define_singleton_method(:post!) { |*, **| raise Transport::NotStarted }
      assert_nil send_attempt
      assert_equal "planned", @delivery.reload.state
      assert_equal "{}", @delivery.replay_body

      DataDeletionRequest.create!(user: @recipient, status: :pending)
      assert_nil send_attempt

      assert_equal [ "skipped", "not_eligible_for_email", nil, false ],
        @delivery.reload.values_at(:state, :reason_code, :replay_body, :ever_ambiguous)
      assert_empty CohortEmailAttentionItem.where(recipient_delivery: @delivery)
    end

    test "deletion during a second provably unstarted authorization still skips delivery" do
      @transport.define_singleton_method(:post!) { |*, **| raise Transport::NotStarted }
      assert_nil send_attempt
      @transport.stub(:post!, ->(attempt, quiet_window:) {
        DataDeletionRequest.create!(user_id: attempt.recipient_user_id, status: :pending)
        raise Transport::NotStarted
      }) { assert_nil send_attempt }

      assert_equal [ 2, "skipped", "not_eligible_for_email", nil, false ],
        @delivery.reload.values_at(:attempt_number, :state, :reason_code, :replay_body, :ever_ambiguous)
      assert_empty CohortEmailAttentionItem.where(recipient_delivery: @delivery)
    end

    test "a closed window expires a provably unstarted required delivery with no remaining tick" do
      @delivery.update!(resolved_cutoff_at: @now + 2.hours)
      @transport.define_singleton_method(:post!) { |*, **| raise Transport::NotStarted }
      assert_nil send_attempt
      assert_equal "planned", @delivery.reload.state
      @now += 1.hour
      @cohort.update!(settings: { "quiet_window" => { "days" => [ 1 ], "start_time" => "10:00",
        "end_time" => "11:00", "ends_next_day" => false } })

      assert_nil send_attempt

      assert_equal [ "expired", "no_eligible_tick", nil, false ],
        @delivery.reload.values_at(:state, :reason_code, :replay_body, :ever_ambiguous)
      assert_equal "required_mail_at_cutoff", attention.reason_code
    end

    test "a deletion exclusion leaves an unexpired authorization available to its in-flight worker" do
      expired_authorization
      @delivery.update!(attempt_lease_expires_at: @now + 1.minute)
      token = @delivery.attempt_token
      DataDeletionRequest.create!(user: @recipient, status: :pending)
      assert_nil send_attempt
      assert_equal "authorized", @delivery.reload.state
      assert_equal token, @delivery.attempt_token
    end

    test "an interrupted in-flight request checks deletion exclusion before retry or deadline attention" do
      item = open_attention
      @transport.define_singleton_method(:post!) do |attempt, quiet_window:|
        DataDeletionRequest.create!(user_id: attempt.recipient_user_id, status: :pending)
        raise Transport::DeadlineExceeded
      end
      assert_nil send_attempt
      assert_quarantined
      assert_equal "not_eligible_for_email", @delivery.reason_code
      assert_equal [ item.id ], CohortEmailAttentionItem.where(recipient_delivery: @delivery).ids
      assert_equal "no_longer_applicable", item.reload.resolution_code
    end

    test "a late timeout cannot settle a replacement worker's attempt" do
      transport = Object.new
      transport.define_singleton_method(:post!) { |*, **| :replacement_receipt }
      replacement_service = DeliveryAttempt.new(transport:, clock: -> { @now })
      replacement = nil
      @transport.define_singleton_method(:post!) { |*, **| flunk "unexpected unstubbed transport" }
      @transport.stub(:post!, ->(attempt, quiet_window:) {
        @now = attempt.attempt_lease_expires_at
        replacement = replacement_service.call(@delivery, body: "{}") { true }
        raise Transport::DeadlineExceeded
      }) { assert_nil send_attempt }
      assert_equal :replacement_receipt, replacement.response
      assert_equal "authorized", @delivery.reload.state
      assert_equal replacement.attempt.attempt_token, @delivery.attempt_token
      assert_equal 2, @delivery.attempt_number
      assert_equal "{}", @delivery.replay_body
      assert_empty CohortEmailAttentionItem.where(recipient_delivery: @delivery)
    end

    test "authorization refuses an outer transaction before acquiring any row locks" do
      statements = []
      capture = ->(*, payload) { statements << payload[:sql] if payload[:sql].include?("FOR SHARE") || payload[:sql].include?("FOR NO KEY UPDATE") }
      ActiveSupport::Notifications.subscribed(capture, "sql.active_record") do
        ApplicationRecord.transaction do
          assert_raises(TransactionOpenError) { send_attempt }
        end
      end
      assert_empty statements
      assert_equal "planned", @delivery.reload.state
    end

    test "the final authorization predicate receives fresh state after all fences lock in order" do
      @signer = User.create!(email: "attempt-signer@example.test", clerk_id: "attempt-signer")
      [ [ @signer, "instructor" ], [ @recipient, "student" ] ].each do |user, role|
        SchoolMembership.create!(school: @school, user:, role:, state: "active")
      end
      role = CohortEmailRoleAssignment.create!(school: @school, cohort: @cohort, role_key: "teacher", staff_user: @signer)
      stale = CohortEmailRecipientDelivery.find(@delivery.id)
      @delivery.update!(state: "held")
      statements = []
      capture = lambda do |*, payload|
        sql = payload[:sql]
        statements << sql if sql.include?("FOR SHARE") || sql.include?("FOR NO KEY UPDATE")
      end
      ActiveSupport::Notifications.subscribed(capture, "sql.active_record") do
        assert_nil @service.call(stale, body: "{}", signer_role_key: role.role_key, signer_user_id: @signer.id) { |delivery, locks|
          assert_equal "held", delivery.state
          assert_equal role, locks.role_assignment
          assert_equal [ @recipient.id, @signer.id ].sort, locks.users.map(&:id)
          assert_equal locks.memberships.map(&:id).sort, locks.memberships.map(&:id)
          assert_predicate ApplicationRecord.connection_pool.active_connection?, :transaction_open?
          false
        }
      end
      assert_equal %w[schools school_settings users school_memberships cohorts cohort_email_dispatch_controls
        cohort_email_configurations cohort_email_role_assignments cohort_email_schedule_revisions cohort_email_occurrences
        cohort_email_recipient_deliveries], statements.map { |sql| sql[/FROM "(\w+)"/, 1] }
      assert statements[0...-1].all? { |sql| sql.end_with?("FOR SHARE") }
      assert statements.last.end_with?("FOR NO KEY UPDATE")

      assert_nil @service.call(stale, body: "{}", signer_role_key: role.role_key, signer_user_id: @recipient.id) {
        flunk "the changed signer must be prefetched before a new transaction"
      }
      assert_nil @delivery.reload.attempt_token
    end

    test "concurrent claims commit one attempt and leave no transaction open at the provider" do
      request_queue = @requests
      @transport.define_singleton_method(:post!) do |attempt, quiet_window:|
        Transport.require_committed_transaction!
        request_queue << attempt.attempt_token
        :stub_receipt
      end
      contender = nil
      first = @service.call(@delivery, body: "{}") do
        contender = in_thread { send_attempt }
        wait_until_blocked_or_done(contender)
        assert contender.alive?, "second claim waits for the delivery row lock"
        true
      end
      assert_equal :stub_receipt, first.response
      assert_nil Timeout.timeout(30) { contender.value }
      assert_equal [ first.attempt.attempt_token ], [ @requests.pop(true) ]
      assert @requests.empty?
      assert_equal 1, @delivery.reload.attempt_number
    end

    private

    def lease_delivery
      @delivery.update!(queue_lease_token: SecureRandom.uuid, queue_lease_expires_at: @now + 1.day)
    end

    def claim_leased_delivery
      @service.call(@delivery, body: "{}", queue_token: @delivery.queue_lease_token) { true }
    end

    def expired_authorization(replay_deadline_at: @now + 22.hours)
      @delivery.update!(state: "authorized", replay_body: "{}", attempt_number: 1,
        attempt_token: SecureRandom.uuid, attempt_lease_expires_at: @now,
        first_attempted_at: @now - 2.minutes, replay_deadline_at:)
    end

    def assert_queue_released
      assert_nil @delivery.queue_lease_token
      assert_nil @delivery.queue_lease_expires_at
    end

    def assert_quarantined
      assert_equal "uncertain", @delivery.reload.state
      assert @delivery.ever_ambiguous?
      assert_nil @delivery.replay_body
      assert_nil @delivery.attempt_lease_expires_at
      assert_queue_released
    end

    def open_attention
      CohortEmailAttentionItem.create_or_find_open!(cohort: @cohort, dedupe_key: "prior-hold:#{@delivery.id}",
        reason_code: "required_mail_held", occurrence_id: @occurrence.id, recipient_delivery_id: @delivery.id)
    end

    def send_attempt(body = "{}")
      @service.call(@delivery, body:) { true }
    end

    def attention
      CohortEmailAttentionItem.open.where(recipient_delivery: @delivery).sole
    end
  end
end
