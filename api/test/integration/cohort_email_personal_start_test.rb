require "test_helper"
require "ostruct"
require "minitest/mock"
require_relative "../support/offering_price_test_support"
require_relative "../support/row_lock_race_helpers"

class CohortEmailPersonalStartTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup
  include OfferingPriceTestSupport
  include RowLockRaceHelpers

  KEY_ENV = CohortEmails::RecipientKey::ENV_NAME
  ENV_KEYS = [ "ACTIVE_SCHOOL_SLUGS", "PUBLIC_FRONTEND_URL", "RESEND_FROM_EMAIL", "SCHOOL_SEND_BUDGETS", KEY_ENV ].freeze
  WEEKDAY_NINE = { "weekdays" => %w[monday tuesday wednesday thursday friday], "start_minute" => 540, "end_minute" => 600 }.freeze
  DAILY_NINE = { "weekdays" => CohortEmails::TemplateRules::WEEKDAYS, "start_minute" => 540, "end_minute" => 600 }.freeze

  setup do
    @threads = []
    @users = []
    @sent_payloads = []
    @prefix = "personal-start-#{SecureRandom.hex(4)}"
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    @created_csg = School.create!(id: School::CSG_ID, name: School::CSG_NAME, slug: School::CSG_SLUG, time_zone: School::CSG_TIME_ZONE) unless School.csg
    @school = School.create!(name: "Self Paced School", slug: "#{@prefix}-school", time_zone: "America/Chicago")
    ENV["ACTIVE_SCHOOL_SLUGS"] = @school.slug
    ENV["PUBLIC_FRONTEND_URL"] = "https://learn.example.test"
    ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
    ENV[KEY_ENV] = { current: "k1", keys: { k1: "cd" * 32 } }.to_json
    ENV.delete("SCHOOL_SEND_BUDGETS")
    SchoolCommunityPolicy.create!(
      school: @school, version: "2026-12-04",
      privacy_url: "https://example.test/privacy",
      terms_url: "https://example.test/terms",
      deletion_url: "https://example.test/delete"
    )
    @setting = SchoolSetting.create!(
      school_id: @school.id,
      features: { "cohort_emails" => true },
      cohort_email_reply_to: "help@example.test"
    )
    @curriculum = Curriculum.create!(school_id: @school.id, name: "Self-paced Python", status: :active)
    @module = CurriculumModule.create!(curriculum: @curriculum, name: "Foundations", position: 0, day_offset: 0, schedule_days: "weekdays")
    @lesson = Lesson.create!(curriculum_module: @module, title: "Intro", position: 0, release_day: 0, published: true)
    @lesson.content_blocks.create!(block_type: :text, position: 0, body: "Welcome to Python")
    @admin = create_person("admin", role: :admin)
    @cohort = create_self_paced_cohort("Self-paced cohort")
    @config = CohortEmailConfiguration.create!(school: @school, cohort: @cohort, send_window_override: WEEKDAY_NINE)
  end

  teardown do
    finish_test_threads(@threads)
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] } if @original_env
    if @school
      [
        CohortEmailAttentionItem, CohortEmailRecipientDelivery, CohortEmailOccurrence, CohortEmailScheduleRevision,
        CohortEmailDispatchControl, CohortEmailConfiguration, CohortEmailRoleAssignment, CohortEmailTriggerEvent,
        CohortEmailTemplateVersion, PendingSchoolMailAcceptance, SchoolMailDelivery, CoursePaymentEvent, CoursePaymentAttempt, CoursePurchase,
        ModuleAssignment, LessonAssignment, Enrollment, SchoolMembership, SchoolAuditEvent,
        SchoolCommunityPolicy, SchoolSetting
      ].each do |model|
        model.where(school_id: @school.id).delete_all
      end
      DataDeletionRequest.where(user_id: @users.map(&:id)).delete_all
      delete_test_users(*@users)
      Cohort.where(school_id: @school.id).destroy_all
      Curriculum.where(school_id: @school.id).destroy_all
      @school.delete
    end
  ensure
    if @created_csg
      SchoolAuditEvent.where(school_id: @created_csg.id).delete_all
      @created_csg.delete
    end
  end

  test "LA purchase on Wednesday March 10 2027 with offset 3 rolls across DST to Monday March 15 09:00 PDT and dispatches" do
    template = create_template(
      "purchase-checkin",
      body: "Started on {start_date}",
      rules: {
        "trigger" => { "kind" => "personal_start", "event" => "purchase_fulfillment", "offset_days" => 3 },
        "recipient_local_send_window" => true
      }
    )
    pin_entries("checkin" => template)
    travel_to(Time.utc(2027, 3, 10, 12)) { approve_schedule }

    learner = create_person("la-buyer", role: :student, time_zone: "America/Los_Angeles")
    purchase_at = Time.utc(2027, 3, 11, 5) # Wednesday 2027-03-10 21:00 PST in America/Los_Angeles

    travel_to(purchase_at) do
      fulfill_purchase(learner, session_id: "cs_dst_1", intent_id: "pi_dst_1")
    end

    enrollment = Enrollment.find_by!(user: learner, cohort: @cohort)
    assert enrollment.active?
    assert_nil enrollment.first_opened_at
    assert_nil enrollment.support_expires_at
    assert_in_delta (purchase_at + 12.months).to_i, enrollment.access_expires_at.to_i, 5

    events = CohortEmailTriggerEvent.where(school_id: @school.id, cohort_id: @cohort.id, recipient_user_id: learner.id).index_by(&:kind)
    assert_equal %w[first_enrollment purchase_fulfilled], events.keys.sort
    assert_equal purchase_at, events.fetch("purchase_fulfilled").occurred_at
    assert_match(/\Ak1:[0-9a-f]{64}\z/, events.fetch("purchase_fulfilled").source_key)

    plan_at(Time.utc(2027, 3, 11, 5, 5))

    delivery = CohortEmailRecipientDelivery.where(school_id: @school.id, recipient_user_id: learner.id).sole
    assert_equal "planned", delivery.state
    assert_equal "America/Los_Angeles", delivery.dispatch_timing.fetch("send_zone")
    assert_equal "2027-03-13", delivery.dispatch_timing.fetch("local_target_date")
    assert_equal false, delivery.dispatch_timing.fetch("school_fallback")
    assert_equal Time.utc(2027, 3, 15, 16), delivery.next_eligible_at
    assert_equal Time.utc(2027, 3, 16, 7), delivery.resolved_cutoff_at
    assert_equal "event_trigger", delivery.occurrence.source_kind

    # Does not dispatch before Monday March 15 09:00 PDT
    dispatch_at(Time.utc(2027, 3, 15, 15, 59))
    assert_empty @sent_payloads
    assert_equal "planned", delivery.reload.state

    # Dispatches cleanly at Monday March 15 09:00 PDT (16:00 UTC) and renders event date in frozen send zone
    dispatch_at(Time.utc(2027, 3, 15, 16))
    assert_equal 1, @sent_payloads.size
    assert_equal "accepted", delivery.reload.state
    assert_includes @sent_payloads.sole.fetch("html"), "Started on March 10, 2027"
  end

  test "a progress follow-up renders the personal start from the current enrollment and its retry keeps that copy" do
    @cohort.update!(learner_pace_weeks: [ 8 ])
    @config.update!(send_window_override: WEEKDAY_NINE.merge("end_minute" => 720)) # room for a retry the same day
    template = create_template("paced-checkin", body: "Your start date is {start_date}.", rules: {
      "trigger" => { "kind" => "personal_start", "event" => "purchase_fulfillment", "offset_days" => 3 },
      "recipient_local_send_window" => false,
      "variants" => [ { "key" => "great_start", "progress_filter" => "started", "enabled" => true, "category" => "optional",
        "subject" => "Great start", "body" => "Keep going since {start_date}." } ]
    })
    pin_entries("checkin" => template)
    travel_to(Time.utc(2027, 3, 10, 12)) { approve_schedule }
    learner = create_person("paced", role: :student)
    travel_to(Time.utc(2027, 3, 10, 15)) { fulfill_purchase(learner, session_id: "cs_paced_1", intent_id: "pi_paced_1") }
    plan_at(Time.utc(2027, 3, 10, 15, 5))
    delivery = CohortEmailRecipientDelivery.where(school_id: @school.id, recipient_user_id: learner.id).sole
    enrollment = Enrollment.find_by!(user: learner, cohort: @cohort)
    assert_equal Date.new(2027, 3, 1), enrollment.personal_start_on(@cohort)

    # Staff set the learner's own start after the pass's batched read and before their authorization.
    original = CohortEmails::AudienceEvaluator::Prefetch.method(:new)
    restart = lambda do |*args, **options|
      original.call(*args, **options).tap do |prefetch|
        refute_nil prefetch.enrollment(enrollment.id), "The batched read loaded this enrollment"
        enrollment.update_columns(starts_on: Date.new(2027, 3, 12))
      end
    end
    CohortEmails::AudienceEvaluator::Prefetch.stub(:new, restart) { dispatch_at(delivery.next_eligible_at, status: 429) }
    first = delivery.reload.replay_body
    assert_equal [ "planned", nil ], delivery.values_at(:state, :reason_code)
    assert_includes JSON.parse(first).fetch("html"), "Your start date is March 12, 2027."

    enrollment.update_columns(starts_on: Date.new(2027, 3, 13))
    dispatch_at(delivery.next_eligible_at)
    assert_equal "accepted", delivery.reload.state
    assert_equal [ JSON.parse(first) ], @sent_payloads
  end

  test "midnight local purchase uses chosen send zone and falls back to school zone when learner zone is missing or invalid" do
    @config.update!(send_window_override: DAILY_NINE)
    local_tpl = create_template(
      "local-zero",
      body: "Local {start_date}",
      rules: {
        "trigger" => { "kind" => "personal_start", "event" => "purchase_fulfillment", "offset_days" => 0 },
        "recipient_local_send_window" => true
      }
    )
    school_tpl = create_template(
      "school-zero",
      body: "School {start_date}",
      rules: {
        "trigger" => { "kind" => "personal_start", "event" => "purchase_fulfillment", "offset_days" => 0 },
        "recipient_local_send_window" => false
      }
    )
    pin_entries("local" => local_tpl, "school" => school_tpl)
    travel_to(Time.utc(2027, 3, 10, 12)) { approve_schedule }

    la_learner = create_person("la-midnight", role: :student, time_zone: "America/Los_Angeles")
    blank_learner = create_person("no-zone", role: :student, time_zone: nil)
    bad_learner = create_person("bad-zone", role: :student, time_zone: nil)
    bad_learner.update_columns(time_zone: "Not/A_Zone")

    # 2027-03-10 23:30 PST (America/Los_Angeles) = 2027-03-11 07:30 UTC (next day in UTC and Chicago)
    la_purchase_at = Time.utc(2027, 3, 11, 7, 30)
    # 2027-03-10 22:30 CST (America/Chicago) = 2027-03-11 04:30 UTC (next day in UTC)
    chicago_purchase_at = Time.utc(2027, 3, 11, 4, 30)

    travel_to(la_purchase_at) { fulfill_purchase(la_learner, session_id: "cs_mid_la", intent_id: "pi_mid_la") }
    travel_to(chicago_purchase_at) do
      fulfill_purchase(blank_learner, session_id: "cs_mid_blank", intent_id: "pi_mid_blank")
      fulfill_purchase(bad_learner, session_id: "cs_mid_bad", intent_id: "pi_mid_bad")
    end

    plan_at(Time.utc(2027, 3, 11, 8))

    by_user_and_entry = CohortEmailRecipientDelivery.includes(:occurrence).where(school_id: @school.id)
      .index_by { |row| [ row.recipient_user_id, row.occurrence.sequence_entry_key ] }

    la_local = by_user_and_entry.fetch([ la_learner.id, "local" ])
    assert_equal "America/Los_Angeles", la_local.dispatch_timing.fetch("send_zone")
    assert_equal "2027-03-10", la_local.dispatch_timing.fetch("local_target_date")
    assert_equal false, la_local.dispatch_timing.fetch("school_fallback")
    assert_equal Time.utc(2027, 3, 11, 17), la_local.next_eligible_at # 2027-03-11 09:00 PST (next window after 23:30)

    la_school = by_user_and_entry.fetch([ la_learner.id, "school" ])
    assert_equal "America/Chicago", la_school.dispatch_timing.fetch("send_zone")
    assert_equal "2027-03-11", la_school.dispatch_timing.fetch("local_target_date")
    assert_equal false, la_school.dispatch_timing.fetch("school_fallback")

    [ blank_learner, bad_learner ].each do |fallback_user|
      delivery = by_user_and_entry.fetch([ fallback_user.id, "local" ])
      assert_equal "America/Chicago", delivery.dispatch_timing.fetch("send_zone")
      assert_equal "2027-03-10", delivery.dispatch_timing.fetch("local_target_date")
      assert_equal true, delivery.dispatch_timing.fetch("school_fallback")
      assert_equal Time.utc(2027, 3, 11, 15), delivery.next_eligible_at # 2027-03-11 09:00 CST
    end
  end

  test "repeated webhooks, refunds, and renewals never restart the purchase fulfillment sequence" do
    template = create_template(
      "purchase-once",
      body: "Welcome {first_name}",
      rules: { "trigger" => { "kind" => "personal_start", "event" => "purchase_fulfillment", "offset_days" => 3 } }
    )
    pin_entries("purchase" => template)
    travel_to(Time.utc(2027, 3, 10, 12)) { approve_schedule }

    learner = create_person("renewer", role: :student, time_zone: "America/Los_Angeles")
    refunded_early = create_person("refunded-early", role: :student, time_zone: "America/Los_Angeles")
    first_buy = Time.utc(2027, 3, 11, 5)

    travel_to(first_buy) do
      session = fulfill_purchase(learner, session_id: "cs_rep_1", intent_id: "pi_rep_1")
      # Replay identical paid webhook
      CoursePurchaseFulfillment.fulfill!(session, event: { livemode: false })
      fulfill_purchase(refunded_early, session_id: "cs_ref_early_1", intent_id: "pi_ref_early_1")
    end

    plan_at(Time.utc(2027, 3, 11, 5, 5))
    original_event = CohortEmailTriggerEvent.find_by!(school_id: @school.id, cohort_id: @cohort.id, recipient_user_id: learner.id, kind: "purchase_fulfilled")
    assert original_event.planned?

    # Refund refunded_early before scheduled send -> delivery skipped at dispatch time
    revoke_purchase(intent_id: "pi_ref_early_1", status: "refunded")
    dispatch_at(Time.utc(2027, 3, 15, 16))

    assert_equal "accepted", CohortEmailRecipientDelivery.find_by!(recipient_user_id: learner.id).state
    early_delivery = CohortEmailRecipientDelivery.find_by!(recipient_user_id: refunded_early.id)
    assert_equal "skipped", early_delivery.state
    assert_equal "not_eligible_for_email", early_delivery.reason_code

    # Refund learner after send, then renew both learners later -> neither restarts the sequence
    revoke_purchase(intent_id: "pi_rep_1", status: "refunded")
    renewal_at = Time.utc(2027, 4, 1, 16)
    travel_to(renewal_at) do
      fulfill_purchase(learner, session_id: "cs_rep_2", intent_id: "pi_rep_2")
      fulfill_purchase(refunded_early, session_id: "cs_ref_early_2", intent_id: "pi_ref_early_2")
    end

    assert_equal 1, CohortEmailTriggerEvent.where(school_id: @school.id, cohort_id: @cohort.id, recipient_user_id: learner.id, kind: "purchase_fulfilled").count
    assert_equal original_event.id, CohortEmailTriggerEvent.find_by!(school_id: @school.id, cohort_id: @cohort.id, recipient_user_id: learner.id, kind: "purchase_fulfilled").id
    assert_equal first_buy, original_event.reload.occurred_at
    assert original_event.planned?

    plan_at(Time.utc(2027, 4, 1, 16, 5))
    assert_equal 1, CohortEmailRecipientDelivery.where(school_id: @school.id, recipient_user_id: learner.id).count
    assert_equal 1, CohortEmailRecipientDelivery.where(school_id: @school.id, recipient_user_id: refunded_early.id).count
  end

  test "first course open waits for open, plans with offset, and reactivation clearing first_opened_at never restarts the sequence" do
    @config.update!(send_window_override: DAILY_NINE)
    open_tpl = create_template(
      "after-open",
      body: "Opened on {start_date}",
      rules: {
        "trigger" => { "kind" => "personal_start", "event" => "first_course_open", "offset_days" => 2 },
        "recipient_local_send_window" => true
      }
    )
    pin_entries("after_open" => open_tpl)
    travel_to(Time.utc(2027, 3, 10, 12)) { approve_schedule }

    learner = create_person("opener", role: :student, time_zone: "America/Los_Angeles")
    travel_to(Time.utc(2027, 3, 10, 18)) { fulfill_purchase(learner, session_id: "cs_open_1", intent_id: "pi_open_1") }

    # Mail waits for first course open; purchase alone does not schedule it
    plan_at(Time.utc(2027, 3, 10, 18, 5))
    assert_empty CohortEmailRecipientDelivery.where(school_id: @school.id, recipient_user_id: learner.id)
    refute CohortEmailTriggerEvent.exists?(school_id: @school.id, cohort_id: @cohort.id, recipient_user_id: learner.id, kind: "first_course_open")

    # Learner opens course via dashboard -> records first_course_open
    first_open_at = Time.utc(2027, 3, 12, 18) # Friday 2027-03-12 10:00 PST
    travel_to(first_open_at) do
      as_user(learner) { |headers| get "/api/v1/dashboard", params: { cohort_id: @cohort.id }, headers: }
      assert_response :ok
      # Repeated dashboard visit does not create a second trigger
      as_user(learner) { |headers| get "/api/v1/dashboard", params: { cohort_id: @cohort.id }, headers: }
      assert_response :ok
    end

    open_event = CohortEmailTriggerEvent.find_by!(school_id: @school.id, cohort_id: @cohort.id, recipient_user_id: learner.id, kind: "first_course_open")
    assert_in_delta first_open_at.to_i, open_event.occurred_at.to_i, 2

    plan_at(Time.utc(2027, 3, 12, 18, 5))
    delivery = CohortEmailRecipientDelivery.where(school_id: @school.id, recipient_user_id: learner.id).sole
    assert_equal "2027-03-14", delivery.dispatch_timing.fetch("local_target_date")
    assert_equal Time.utc(2027, 3, 14, 16), delivery.next_eligible_at # Sunday 2027-03-14 09:00 PDT (post spring-forward)

    dispatch_at(Time.utc(2027, 3, 14, 16))
    assert_equal "accepted", delivery.reload.state
    assert_includes @sent_payloads.sole.fetch("html"), "Opened on March 12, 2027"

    # Self-paced renewal clears enrollment.first_opened_at = nil, then learner opens a second time
    Enrollment.find_by!(user: learner, cohort: @cohort).update!(status: :dropped, access_expires_at: Time.utc(2027, 4, 1))
    travel_to(Time.utc(2027, 4, 5, 18)) { fulfill_purchase(learner, session_id: "cs_open_2", intent_id: "pi_open_2") }
    enrollment = Enrollment.find_by!(user: learner, cohort: @cohort)
    assert_nil enrollment.first_opened_at

    second_open_at = Time.utc(2027, 4, 6, 18)
    travel_to(second_open_at) do
      as_user(learner) { |headers| get "/api/v1/dashboard", params: { cohort_id: @cohort.id }, headers: }
      assert_response :ok
    end
    enrollment.reload
    assert_in_delta second_open_at.to_i, enrollment.first_opened_at.to_i, 2
    assert_in_delta (second_open_at + @cohort.self_paced_support_weeks.weeks).to_i, enrollment.support_expires_at.to_i, 5

    # Original first_course_open trigger event is untouched and sequence does not restart
    assert_equal 1, CohortEmailTriggerEvent.where(school_id: @school.id, cohort_id: @cohort.id, recipient_user_id: learner.id, kind: "first_course_open").count
    assert_equal open_event.id, CohortEmailTriggerEvent.find_by!(school_id: @school.id, cohort_id: @cohort.id, recipient_user_id: learner.id, kind: "first_course_open").id
    assert_in_delta first_open_at.to_i, open_event.reload.occurred_at.to_i, 2
    assert open_event.planned?

    plan_at(Time.utc(2027, 4, 6, 18, 5))
    assert_equal 1, CohortEmailRecipientDelivery.where(school_id: @school.id, recipient_user_id: learner.id).count
  end

  test "record_first_course_open! and record_personal_first_open! follow canonical L4 -> L6 -> L6b lock order and respect cohort approval fence" do
    learner = create_person("lock-sp", role: :student)
    enrollment = Enrollment.create!(user: learner, cohort: @cohort, status: :active, access_expires_at: 6.months.from_now)
    statements = capture_sql { enrollment.record_first_course_open! }
    assert_canonical_first_open_locks(statements)

    guided = Cohort.create!(
      school_id: @school.id, curriculum: @curriculum, name: "Guided pace",
      start_date: Date.new(2027, 3, 1), status: :active, course_delivery: "guided", learner_pace_weeks: [ 4 ]
    )
    guided_learner = create_person("lock-guided", role: :student)
    guided_enrollment = Enrollment.create!(user: guided_learner, cohort: guided, status: :active)
    guided_statements = capture_sql { guided_enrollment.record_first_course_open! }
    assert_canonical_first_open_locks(guided_statements)

    # Cohort approval fence: first_course_open waits for cohort FOR NO KEY UPDATE before sampling OrderSequence
    fenced_learner = create_person("fenced", role: :student)
    fenced_enrollment = Enrollment.create!(user: fenced_learner, cohort: @cohort, status: :active, access_expires_at: 6.months.from_now)
    template = create_template("fenced-open", body: "Hello", rules: {
      "trigger" => { "kind" => "personal_start", "event" => "first_course_open", "offset_days" => 0 }
    })
    pin_entries("fenced" => template)
    worker = nil
    revision = nil
    @cohort.with_lock("FOR NO KEY UPDATE") do
      worker = in_thread { Enrollment.find(fenced_enrollment.id).record_first_course_open! }
      wait_until_blocked_or_done(worker)
      assert worker.alive?
      revision = CohortEmailScheduleRevision.create!(
        school: @school, cohort: @cohort, revision: 1,
        activation_version: @setting.cohort_email_activation_version,
        approved_by: @admin, approved_at: Time.current, draft_fingerprint: "fence-test",
        approval_seq: CohortEmails::OrderSequence.next_value,
        epoch_first_approval_seq: 1,
        schedule_snapshot: { "entries" => [] }
      )
    end
    Timeout.timeout(20) { worker.value }
    trigger = CohortEmailTriggerEvent.find_by!(school_id: @school.id, cohort_id: @cohort.id, recipient_user_id: fenced_learner.id, kind: "first_course_open")
    assert_operator trigger.capture_seq, :>, revision.approval_seq
  end

  test "off-school fulfillment, renewal, and first open succeed with zero cohort_email_* SQL writes and without a key ring" do
    @setting.update!(features: { "cohort_emails" => false })
    ENV.delete(KEY_ENV)
    learner = create_person("off-school", role: :student)

    statements = capture_sql do
      fulfill_purchase(learner, session_id: "cs_off_1", intent_id: "pi_off_1")
      enrollment = Enrollment.find_by!(user: learner, cohort: @cohort)
      enrollment.record_first_course_open!
      # Renew/reactivate existing school-scoped enrollment while switch is off.
      enrollment.update!(status: :dropped, access_expires_at: 1.day.ago)
      fulfill_purchase(learner, session_id: "cs_off_2", intent_id: "pi_off_2")
      enrollment.reload.record_first_course_open!
    end

    enrollment = Enrollment.find_by!(user: learner, cohort: @cohort)
    assert enrollment.active?
    assert enrollment.first_opened_at.present?
    email_writes = statements.select { |sql| sql.match?(/\b(?:INSERT\s+INTO|UPDATE|DELETE\s+FROM)\s+"?cohort_email_/i) }
    assert_empty email_writes, "Expected zero SQL writes to cohort_email_* tables, got: #{email_writes.inspect}"
    assert_empty CohortEmailTriggerEvent.where(school_id: @school.id)
  end

  test "two concurrent first opens on the same cohort and user finish without deadlock and record a single first_opened_at" do
    [ false, true ].each do |emails_enabled|
      @setting.update!(features: { "cohort_emails" => emails_enabled })
      learner = create_person("race-open-#{emails_enabled}", role: :student)
      enrollment = Enrollment.create!(user: learner, cohort: @cohort, status: :active, access_expires_at: 6.months.from_now)

      ready = Queue.new
      start = Queue.new
      threads = 2.times.map do
        in_thread do
          ready << true
          start.pop
          Enrollment.find(enrollment.id).record_first_course_open!
          Enrollment.find(enrollment.id).first_opened_at
        end
      end

      2.times { ready.pop }
      2.times { start << true }
      timestamps = threads.map { |t| Timeout.timeout(20) { t.value } }

      persisted = enrollment.reload.first_opened_at
      assert persisted.present?
      assert_equal [ persisted, persisted ], timestamps
      expected_events = emails_enabled ? 1 : 0
      assert_equal expected_events, CohortEmailTriggerEvent.where(
        school_id: @school.id, cohort_id: @cohort.id, recipient_user_id: learner.id, kind: "first_course_open"
      ).count
    end
  end

  test "first_course_open does not re-trigger fixed-schedule dated catch-up emails" do
    @config.update!(send_window_override: DAILY_NINE)
    fixed_tpl = create_template(
      "dated-catchup",
      body: "Dated update",
      rules: {
        "trigger" => { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 0 },
        "late_joiner_policy" => "catch_up",
        "validity" => { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 10 }
      }
    )
    open_tpl = create_template(
      "after-open",
      body: "First open check-in",
      rules: { "trigger" => { "kind" => "personal_start", "event" => "first_course_open", "offset_days" => 0 } }
    )
    @cohort.update!(start_date: Date.new(2027, 3, 15))
    pin_entries("dated" => fixed_tpl, "after_open" => open_tpl)
    travel_to(Time.utc(2027, 3, 10, 12)) { approve_schedule }

    # Learner enrolled after dated send without a first_enrollment trigger, then opens course
    # while the dated occurrence is still in its catch-up validity window.
    learner = create_person("late-opener", role: :student, time_zone: "America/Chicago")
    enrollment = nil
    travel_to(Time.utc(2027, 3, 17, 15)) do
      enrollment = Enrollment.create!(user: learner, cohort: @cohort, status: :active, access_expires_at: 6.months.from_now)
      plan_at(Time.utc(2027, 3, 17, 15, 5))
      assert_empty CohortEmailRecipientDelivery.where(school_id: @school.id, recipient_user_id: learner.id)
    end
    travel_to(Time.utc(2027, 3, 17, 16)) do
      enrollment.record_first_course_open!
      plan_at(Time.utc(2027, 3, 17, 16, 5))
    end

    entries = CohortEmailRecipientDelivery.includes(:occurrence).where(school_id: @school.id, recipient_user_id: learner.id)
      .map { |row| row.occurrence.sequence_entry_key }
    assert_equal [ "after_open" ], entries
  end

  test "phase date edit holds unmaterialized personal_start entries and reapproval releases them" do
    @config.update!(
      send_window_override: DAILY_NINE,
      phase_bindings: {
        "live" => {
          "label" => "Live",
          "start_anchor" => { "kind" => "module_start", "module_id" => @module.id },
          "end_anchor" => { "kind" => "module_end", "module_id" => @module.id },
          "session_office_hour_id" => nil,
          "progress_module_ids" => [ @module.id ]
        }
      }
    )
    @cohort.update!(start_date: Date.new(2027, 3, 15))
    tpl = create_template(
      "phase-personal",
      body: "Live phase starts {phase.live.start_date}",
      rules: { "trigger" => { "kind" => "personal_start", "event" => "purchase_fulfillment", "offset_days" => 1 } }
    )
    pin_entries("phase_personal" => tpl)
    travel_to(Time.utc(2027, 3, 10, 12)) { approve_schedule }

    # Shift cohort start so module_start changes and EffectiveDateObserver holds the personal_start entry
    travel_to(Time.utc(2027, 3, 10, 13)) do
      @cohort.transaction do
        @cohort.lock!("FOR NO KEY UPDATE")
        @cohort.update!(start_date: Date.new(2027, 3, 22))
        CohortEmails::EffectiveDateObserver.call(
          cohort: @cohort,
          changed_module_boundaries: [ [ @module.id, "module_start" ] ],
          school: @school, setting: @setting, now: Time.current
        )
      end
    end

    revision = CohortEmailScheduleRevision.active.find_by!(cohort: @cohort)
    held_entry = revision.schedule_snapshot.fetch("entries").sole
    assert_equal true, held_entry["review_required"]

    learner = create_person("held-buyer", role: :student, time_zone: "America/Chicago")
    travel_to(Time.utc(2027, 3, 11, 16)) { fulfill_purchase(learner, session_id: "cs_held_1", intent_id: "pi_held_1") }
    plan_at(Time.utc(2027, 3, 11, 16, 5))

    delivery = CohortEmailRecipientDelivery.where(school_id: @school.id, recipient_user_id: learner.id).sole
    assert_equal "review_required", delivery.state
    assert_equal "reapproval_required", delivery.reason_code
    assert_equal "review_required", delivery.occurrence.state

    travel_to(Time.utc(2027, 3, 11, 17)) { approve_schedule }
    assert_equal "planned", delivery.reload.state
    assert_nil delivery.reason_code
    assert_equal Time.utc(2027, 3, 12, 15), delivery.next_eligible_at # 2027-03-12 09:00 CST
  end

  private

  def create_self_paced_cohort(name)
    cohort = Cohort.create!(
      school_id: @school.id, curriculum: @curriculum, name:, start_date: Date.new(2027, 3, 1),
      status: :active, cohort_type: :workshop, course_delivery: "self_paced",
      public_checkout_enabled: true, stripe_price_id: "price_test_#{SecureRandom.hex(4)}", public_price_cents: 14_900,
      content_defaults: { @module.id.to_s => { "assigned" => true, "unlocked" => true } }
    )
    stamp_verified_offering_price(cohort)
    cohort
  end

  def create_person(suffix, role:, time_zone: nil)
    identity = "#{@prefix}-#{suffix}"
    user = User.create!(
      clerk_id: identity, email: "#{identity}@example.test",
      role:, first_name: suffix.capitalize, time_zone:
    )
    @users << user
    @school.school_memberships.create!(user:, role:, state: :active)
    user
  end

  def create_template(key, body:, rules:)
    CohortEmailTemplateVersion.create!(
      school: @school, template_key: key, version: 1, name: key.humanize,
      subject: "Subject for #{key}", body:, rules:
    )
  end

  def pin_entries(map)
    entries = map.map do |entry_key, version|
      { "key" => entry_key, "template_key" => version.template_key, "template_version_id" => version.id, "variant_overrides" => {} }
    end
    @config.update!(sequence_overrides: { "mode" => "custom", "entries" => entries, "omitted_keys" => [] })
  end

  def approve_schedule
    as_user(@admin) { |headers| get "/api/v1/cohorts/#{@cohort.id}/email_timeline", headers: }
    assert_response :ok
    review = response.parsed_body
    assert_empty review.fetch("validation_errors"), review.inspect
    as_user(@admin) do |headers|
      post "/api/v1/cohorts/#{@cohort.id}/email_schedule/approve",
        params: review.slice("activation_version", "draft_fingerprint"), headers:, as: :json
    end
    assert_response :ok, response.body
  end

  def fulfill_purchase(user, session_id:, intent_id:)
    purchase = CoursePurchase.create!(
      school_id: @school.id, user:, cohort: @cohort,
      stripe_price_id: @cohort.stripe_price_id, price_cents: 14_900, stripe_session_id: session_id
    )
    session = OpenStruct.new(
      id: session_id, client_reference_id: purchase.id.to_s, payment_status: "paid",
      customer_details: OpenStruct.new(email: user.email), currency: "usd",
      amount_subtotal: 14_900, payment_intent: intent_id
    )
    CoursePurchaseFulfillment.fulfill!(session, event: { livemode: false })
    session
  end

  def revoke_purchase(intent_id:, status:)
    fake_intent = OpenStruct.new(id: intent_id, amount: 14_900, metadata: {})
    fake_intents = Object.new
    fake_intents.define_singleton_method(:retrieve) { |_id| fake_intent }
    fake_v1 = Object.new
    fake_v1.define_singleton_method(:payment_intents) { fake_intents }
    fake_client = Object.new
    fake_client.define_singleton_method(:v1) { fake_v1 }
    CourseCheckout.stub(:client, fake_client) do
      CoursePurchaseFulfillment.revoke!(payment_intent_id: intent_id, status:, event: { livemode: false })
    end
  end

  def plan_at(instant)
    CohortEmails::Planner.new(clock: -> { instant }).call(school_id: @school.id)
  end

  def dispatch_at(instant, status: 200)
    sent = @sent_payloads
    transport = Object.new
    transport.define_singleton_method(:post!) do |attempt, **|
      CohortEmails::Transport.require_committed_transaction!
      next CohortEmails::Transport::Response.new(status: 429, body: "", headers: "Retry-After: 3700\r\n") if status == 429

      sent << JSON.parse(attempt.replay_body)
      CohortEmails::Transport::Response.new(status: 200, body: JSON.generate(id: "ps-#{attempt.id}"), headers: "")
    end
    elapsed = 0
    CohortEmails::Dispatcher.new(
      transport:, clock: -> { instant }, live_clock: -> { instant },
      monotonic: -> { elapsed }, sleeper: ->(seconds) { elapsed += seconds }
    ).call(school_id: @school.id)
  end

  def capture_sql
    queries = []
    callback = lambda { |*, payload| queries << payload.fetch(:sql) }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
    queries
  end

  def assert_canonical_first_open_locks(statements)
    user_idx = statements.index { |sql| sql.match?(/FROM "users".*FOR SHARE/i) }
    cohort_idx = statements.index { |sql| sql.match?(/FROM "cohorts".*FOR SHARE/i) }
    enrollment_idx = statements.index { |sql| sql.match?(/FROM "enrollments".*FOR NO KEY UPDATE/i) }
    insert_idx = statements.index { |sql| sql.match?(/INSERT INTO "cohort_email_trigger_events"/i) }

    assert user_idx, "Expected User FOR SHARE lock in: #{statements.inspect}"
    assert cohort_idx, "Expected Cohort FOR SHARE lock in: #{statements.inspect}"
    assert enrollment_idx, "Expected Enrollment FOR NO KEY UPDATE lock in: #{statements.inspect}"
    assert insert_idx, "Expected trigger event INSERT in: #{statements.inspect}"
    assert_operator user_idx, :<, cohort_idx
    assert_operator cohort_idx, :<, enrollment_idx
    assert_operator enrollment_idx, :<, insert_idx
  end

  def as_user(user)
    ClerkAuth.stub(:verify, { "sub" => user.clerk_id, "email" => user.email }) do
      yield({ "Authorization" => "Bearer #{user.clerk_id}", "X-School-Slug" => @school.slug })
    end
  end
end
