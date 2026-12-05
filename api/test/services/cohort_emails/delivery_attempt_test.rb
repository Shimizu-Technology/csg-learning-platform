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
        [ CohortEmailAttentionItem, CohortEmailRecipientDelivery, CohortEmailOccurrence, SchoolAuditEvent, SchoolSetting ].each do |model|
          model.where(school_id: @school.id).delete_all
        end
      end
      delete_test_users(@recipient) if @recipient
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
        "variants" => [ { "key" => "optional", "category" => "optional_engagement" } ] } })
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

    def send_attempt(body = "{}")
      @service.call(@delivery, body:) { true }
    end

    def attention
      CohortEmailAttentionItem.open.where(recipient_delivery: @delivery).sole
    end
  end
end
