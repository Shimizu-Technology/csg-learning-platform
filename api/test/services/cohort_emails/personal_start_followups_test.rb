require "test_helper"

class CohortEmails::PersonalStartFollowupsTest < ActiveSupport::TestCase
  KEY_ENV = CohortEmails::RecipientKey::ENV_NAME
  ENV_KEYS = [ "ACTIVE_SCHOOL_SLUGS", "PUBLIC_FRONTEND_URL", "RESEND_FROM_EMAIL", KEY_ENV ].freeze
  WEEKDAY_NINE = { "weekdays" => %w[monday tuesday wednesday thursday friday], "start_minute" => 540, "end_minute" => 600 }.freeze
  DAILY_NINE = { "weekdays" => CohortEmails::TemplateRules::WEEKDAYS, "start_minute" => 540, "end_minute" => 600 }.freeze

  setup do
    @prefix = "ps-followups-#{SecureRandom.hex(4)}"
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    @school = School.create!(name: "Active School", slug: "#{@prefix}-active", time_zone: "America/Chicago")
    @inactive_school = School.create!(name: "Inactive School", slug: "#{@prefix}-inactive", time_zone: "America/Chicago")
    ENV["ACTIVE_SCHOOL_SLUGS"] = @school.slug
    ENV["PUBLIC_FRONTEND_URL"] = "https://learn.example.test"
    ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
    ENV[KEY_ENV] = { current: "k1", keys: { k1: "cd" * 32 } }.to_json

    [ @school, @inactive_school ].each do |school|
      SchoolCommunityPolicy.create!(
        school:, version: "2026-12-04",
        privacy_url: "https://example.test/privacy",
        terms_url: "https://example.test/terms",
        deletion_url: "https://example.test/delete"
      )
    end
    @setting = SchoolSetting.create!(
      school_id: @school.id,
      features: { "cohort_emails" => true },
      cohort_email_reply_to: "help@example.test"
    )
    @inactive_setting = SchoolSetting.create!(
      school_id: @inactive_school.id,
      features: { "cohort_emails" => true },
      cohort_email_reply_to: "help@example.test"
    )
    @curriculum = Curriculum.create!(school_id: @school.id, name: "Self-paced Ruby", status: :active)
    @cohort = Cohort.create!(
      school_id: @school.id, curriculum: @curriculum, name: "Self-paced cohort",
      start_date: Date.new(2027, 3, 1), status: :active, cohort_type: :workshop,
      course_delivery: "self_paced"
    )
    @config = CohortEmailConfiguration.create!(school: @school, cohort: @cohort, send_window_override: WEEKDAY_NINE)
    @admin = create_person("admin", role: :admin)
    @learner = create_person("learner", role: :student, time_zone: "America/Los_Angeles")
    @enrollment = Enrollment.create!(user: @learner, cohort: @cohort, status: :active)
    @context = SchoolContext.for_school(@admin, @school.id)
  end

  teardown do
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] } if @original_env
  end

  test "TriggerRecorder.capture_enabled? requires the school's own slug in ACTIVE_SCHOOL_SLUGS" do
    assert CohortEmails::TriggerRecorder.capture_enabled?(@school.id)
    refute CohortEmails::TriggerRecorder.capture_enabled?(@inactive_school.id)
    refute CohortEmails::TriggerRecorder.capture_enabled?(nil)
    refute CohortEmails::TriggerRecorder.capture_enabled?(-1)

    ENV["ACTIVE_SCHOOL_SLUGS"] = [ @school.slug, @inactive_school.slug ].join(",")
    assert CohortEmails::TriggerRecorder.capture_enabled?(@inactive_school.id)

    @inactive_setting.update!(features: { "cohort_emails" => false })
    refute CohortEmails::TriggerRecorder.capture_enabled?(@inactive_school.id)

    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    refute CohortEmails::TriggerRecorder.capture_enabled?(@school.id)
  end

  test "PlanningEntries.trigger_event_kind maps all supported inputs and ScheduleReconciler reuses it" do
    cases = [
      [ { "kind" => "first_enrollment" }, "first_enrollment" ],
      [ { "kind" => "certificate_issued" }, "certificate_issued" ],
      [ { "kind" => "personal_start", "event" => "purchase_fulfillment", "offset_days" => 3 }, "purchase_fulfilled" ],
      [ { "kind" => "personal_start", "event" => "first_course_open", "offset_days" => 0 }, "first_course_open" ],
      [ { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 0 }, nil ],
      [ { "kind" => "manual" }, nil ],
      [ { "kind" => "personal_start", "event" => "first_enrollment", "offset_days" => 0 }, nil ],
      [ { "kind" => "purchase_fulfillment" }, nil ]
    ]

    cases.each do |trigger, expected|
      [ { "rules" => { "trigger" => trigger } }, { "trigger" => trigger }, trigger ].each do |input|
        if expected.nil?
          assert_nil CohortEmails::PlanningEntries.trigger_event_kind(input)
        else
          assert_equal expected, CohortEmails::PlanningEntries.trigger_event_kind(input)
        end
      end
    end
    assert_nil CohortEmails::PlanningEntries.trigger_event_kind(nil)
    assert_nil CohortEmails::PlanningEntries.trigger_event_kind({ "rules" => "invalid" })

    assert CohortEmails::PlanningEntries.event_trigger?({ "rules" => { "trigger" => { "kind" => "personal_start" } } })
    assert CohortEmails::PlanningEntries.event_trigger?({ "trigger" => { "kind" => "first_enrollment" } })
    assert CohortEmails::PlanningEntries.event_trigger?({ "kind" => "certificate_issued" })
    refute CohortEmails::PlanningEntries.event_trigger?({ "kind" => "manual" })
    refute CohortEmails::PlanningEntries.event_trigger?({ "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 0 })

    # Reconciler matches occurrences via the shared mapping and holds mismatched trigger switches.
    purchase_tpl = create_template("reconcile-checkin", version: 1, body: "Hi {first_name}", rules: {
      "trigger" => { "kind" => "personal_start", "event" => "purchase_fulfillment", "offset_days" => 3 }
    })
    open_tpl = create_template("reconcile-checkin", version: 2, body: "Hi {first_name}", rules: {
      "trigger" => { "kind" => "personal_start", "event" => "first_course_open", "offset_days" => 3 }
    })
    pin_entries("checkin" => purchase_tpl)
    travel_to(Time.utc(2027, 3, 10, 12)) { approve_schedule! }

    event = record_trigger_event(kind: "purchase_fulfilled", occurred_at: Time.utc(2027, 3, 11, 5))
    first_revision = CohortEmailScheduleRevision.active.find_by!(cohort: @cohort)
    occurrence = CohortEmailOccurrence.create!(
      school: @school, cohort: @cohort, schedule_revision: first_revision,
      template_key: purchase_tpl.template_key, template_version: purchase_tpl,
      sequence_entry_key: "checkin", source_kind: "event_trigger", source_key: event.source_key,
      occurrence_key: "entry:checkin:trigger:#{event.id}", activation_version: @setting.cohort_email_activation_version,
      scheduled_at: event.occurred_at, state: "active",
      message_snapshot: first_revision.schedule_snapshot.fetch("entries").sole
    )

    pin_entries("checkin" => open_tpl)
    travel_to(Time.utc(2027, 3, 11, 12)) { approve_schedule! }
    assert_equal "review_required", occurrence.reload.state
  end

  test "timeline rejects staff selection on event-trigger templates and EnrollmentPolicy#timing handles nil plan safely" do
    [
      { "kind" => "personal_start", "event" => "purchase_fulfillment", "offset_days" => 3 },
      { "kind" => "first_enrollment" },
      { "kind" => "certificate_issued" }
    ].each_with_index do |trigger, index|
      tpl = create_template("event-staff-#{index}", version: 1, body: "Hi", rules: {
        "trigger" => trigger,
        "audience" => { "students" => true, "staff" => true, "include_pending_students" => false }
      })
      pin_entries("entry" => tpl)

      timeline = CohortEmails::TimelineBuilder.new(@cohort, school: @school, setting: @setting, context: @context,
        admin: true, now: Time.utc(2027, 3, 10, 12)).call
      assert_equal [ "event_trigger_excludes_staff" ], timeline.fetch(:validation_errors).pluck(:code)
      refute timeline.fetch(:can_approve)
      assert_equal 0, timeline.fetch(:entries).sole.dig(:audience, :staff)

      error = assert_raises(CohortEmails::ScheduleApprover::Unavailable) do
        CohortEmails::ScheduleApprover.new(@cohort.id, actor: @admin, context: @context).approve!(
          fingerprint: timeline.fetch(:draft_fingerprint),
          activation_version: timeline.fetch(:activation_version),
          acknowledge: false
        )
      end
      assert_equal "schedule_invalid", error.code
    end

    # Defense-in-depth: EnrollmentPolicy#timing returns nil rather than raising if called without target or event_at.
    entry = {
      "school_time_zone" => @school.time_zone,
      "send_window" => WEEKDAY_NINE,
      "rules" => {
        "trigger" => { "kind" => "personal_start", "event" => "purchase_fulfillment", "offset_days" => 3 },
        "recipient_local_send_window" => false
      }
    }
    policy = CohortEmails::EnrollmentPolicy.new(entry, cohort: @cohort, now: Time.utc(2027, 3, 10, 12))
    assert_nil policy.timing(user: nil, learner: false, joined_at: nil, approved_at: Time.utc(2027, 3, 10, 12), catch_up: false)
  end

  test "switching an entry from purchase_fulfillment to first_course_open does not leak stale purchase dates into preview" do
    @config.update!(send_window_override: DAILY_NINE)
    purchase_tpl = create_template("personal-checkin", version: 1, body: "Start: {start_date}", rules: {
      "trigger" => { "kind" => "personal_start", "event" => "purchase_fulfillment", "offset_days" => 3 },
      "recipient_local_send_window" => true
    })
    open_tpl = create_template("personal-checkin", version: 2, body: "Start: {start_date}", rules: {
      "trigger" => { "kind" => "personal_start", "event" => "first_course_open", "offset_days" => 2 },
      "recipient_local_send_window" => true
    })
    pin_entries("checkin" => purchase_tpl)
    travel_to(Time.utc(2027, 3, 10, 12)) { approve_schedule! }

    # Learner purchases on Wednesday 2027-03-10 21:00 PST (2027-03-11 05:00 UTC) in America/Los_Angeles
    purchase_at = Time.utc(2027, 3, 11, 5)
    purchase_event = record_trigger_event(kind: "purchase_fulfilled", occurred_at: purchase_at)
    first_revision = CohortEmailScheduleRevision.active.find_by!(cohort: @cohort)
    key_ring = CohortEmails::RecipientKey.from_env
    purchase_occurrence = CohortEmailOccurrence.create!(
      school: @school, cohort: @cohort, schedule_revision: first_revision,
      template_key: purchase_tpl.template_key, template_version: purchase_tpl,
      sequence_entry_key: "checkin", source_kind: "event_trigger", source_key: purchase_event.source_key,
      occurrence_key: "entry:checkin:trigger:#{purchase_event.id}",
      activation_version: @setting.cohort_email_activation_version,
      scheduled_at: purchase_event.occurred_at, state: "active",
      message_snapshot: first_revision.schedule_snapshot.fetch("entries").sole
    )
    CohortEmailRecipientDelivery.plan_for_recipient!(
      occurrence: purchase_occurrence, recipient_user: @learner, learner: true, event: purchase_event, key_ring:
    )

    # Confirm purchase preview initially reflects the saved purchase send plan.
    before_switch = preview_entry("checkin", now: Time.utc(2027, 3, 11, 6))
    assert_equal "frozen", before_switch.dig(:timing, :status)
    assert_equal "purchase_fulfillment", before_switch.dig(:timing, :trigger_event)
    assert_equal "2027-03-10", before_switch.dig(:timing, :trigger_date)
    assert_equal "America/Los_Angeles", before_switch.dig(:timing, :trigger_zone)
    assert_equal "Start: March 10, 2027", before_switch.fetch(:body)

    # Switch entry to first_course_open and reapprove (old purchase occurrence moves to review_required, not cancelled).
    pin_entries("checkin" => open_tpl)
    travel_to(Time.utc(2027, 3, 11, 12)) { approve_schedule! }
    assert_equal "review_required", purchase_occurrence.reload.state

    # 1. Before the learner opens the course: preview must await first_course_open with no stale purchase date.
    awaiting = preview_entry("checkin", now: Time.utc(2027, 3, 11, 13))
    assert_equal "awaiting_event", awaiting.dig(:timing, :status)
    assert_equal "first_course_open", awaiting.dig(:timing, :trigger_event)
    assert_nil awaiting.dig(:timing, :trigger_date)
    assert_nil awaiting.dig(:timing, :send_at)
    assert_nil awaiting.dig(:timing, :target_date)
    assert_equal "Start: [start date pending]", awaiting.fetch(:body)

    # 2. Learner changes zone to America/New_York and records first_course_open on 2027-03-15 10:00 EDT (14:00 UTC).
    # Preview must project entirely from first_course_open in America/New_York (never mixing purchase zone/timing).
    @learner.update!(time_zone: "America/New_York")
    open_at = Time.utc(2027, 3, 15, 14)
    open_event = record_trigger_event(kind: "first_course_open", occurred_at: open_at)

    projected = preview_entry("checkin", now: Time.utc(2027, 3, 15, 14, 5))
    assert_equal "projected", projected.dig(:timing, :status)
    assert_equal "first_course_open", projected.dig(:timing, :trigger_event)
    assert_equal "2027-03-15", projected.dig(:timing, :trigger_date)
    assert_equal "America/New_York", projected.dig(:timing, :trigger_zone)
    assert_equal "America/New_York", projected.dig(:timing, :send_zone)
    assert_equal "2027-03-17", projected.dig(:timing, :target_date)
    assert_equal "2027-03-17T13:00:00Z", projected.dig(:timing, :send_at)
    assert_equal "Start: March 15, 2027", projected.fetch(:body)

    # 3. Once a first_course_open delivery is saved alongside the older purchase occurrence, preview freezes on first_course_open.
    second_revision = CohortEmailScheduleRevision.active.find_by!(cohort: @cohort)
    open_occurrence = CohortEmailOccurrence.create!(
      school: @school, cohort: @cohort, schedule_revision: second_revision,
      template_key: open_tpl.template_key, template_version: open_tpl,
      sequence_entry_key: "checkin", source_kind: "event_trigger", source_key: open_event.source_key,
      occurrence_key: "entry:checkin:trigger:#{open_event.id}",
      activation_version: @setting.cohort_email_activation_version,
      scheduled_at: open_event.occurred_at, state: "active",
      message_snapshot: second_revision.schedule_snapshot.fetch("entries").sole
    )
    CohortEmailRecipientDelivery.plan_for_recipient!(
      occurrence: open_occurrence, recipient_user: @learner, learner: true, event: open_event, key_ring:
    )
    @learner.update!(time_zone: "America/Chicago")

    frozen_open = preview_entry("checkin", now: Time.utc(2027, 3, 15, 15))
    assert_equal "frozen", frozen_open.dig(:timing, :status)
    assert_equal "first_course_open", frozen_open.dig(:timing, :trigger_event)
    assert_equal "2027-03-15", frozen_open.dig(:timing, :trigger_date)
    assert_equal "America/New_York", frozen_open.dig(:timing, :trigger_zone)
    assert_equal "America/New_York", frozen_open.dig(:timing, :send_zone)
    assert_equal "2027-03-17", frozen_open.dig(:timing, :target_date)
    assert_equal "2027-03-17T13:00:00Z", frozen_open.dig(:timing, :send_at)
    assert_equal "Start: March 15, 2027", frozen_open.fetch(:body)
  end

  private

  def create_person(suffix, role:, time_zone: nil)
    identity = "#{@prefix}-#{suffix}"
    user = User.create!(
      clerk_id: identity, email: "#{identity}@example.test",
      role:, first_name: suffix.capitalize, time_zone:
    )
    @school.school_memberships.create!(user:, role:, state: :active)
    user
  end

  def create_template(key, version:, body:, rules:)
    CohortEmailTemplateVersion.create!(
      school: @school, template_key: key, version:, name: key.humanize,
      subject: "Subject for #{key}", body:, rules:
    )
  end

  def pin_entries(map)
    entries = map.map do |entry_key, version|
      { "key" => entry_key, "template_key" => version.template_key, "template_version_id" => version.id, "variant_overrides" => {} }
    end
    @config.update!(sequence_overrides: { "mode" => "custom", "entries" => entries, "omitted_keys" => [] })
  end

  def approve_schedule!
    timeline = CohortEmails::TimelineBuilder.new(@cohort, school: @school, setting: @setting, context: @context, admin: true).call
    assert_empty timeline.fetch(:validation_errors), timeline.inspect
    CohortEmails::ScheduleApprover.new(@cohort.id, actor: @admin, context: @context).approve!(
      fingerprint: timeline.fetch(:draft_fingerprint),
      activation_version: timeline.fetch(:activation_version),
      acknowledge: false
    )
  end

  def record_trigger_event(kind:, occurred_at:)
    key_ring = CohortEmails::RecipientKey.from_env
    CohortEmailTriggerEvent.create!(
      school: @school, cohort: @cohort, kind:, recipient_user_id: @learner.id,
      recipient_key: key_ring.current_for(school_id: @school.id, user_id: @learner.id),
      source_key: key_ring.source_key_for(school_id: @school.id, kind:, raw_id: @enrollment.id),
      occurred_at:, capture_seq: CohortEmails::OrderSequence.next_value, created_at: occurred_at
    )
  end

  def preview_entry(entry_key, now:)
    renderer = CohortEmails::Preview.new(@cohort, school: @school, context: @context, setting: @setting,
      template_key: nil, entry_key:, now:)
    recipient = CohortEmails::PreviewRecipients.new(@cohort, context: @context, now:).find(@learner.id)
    renderer.call(recipient)
  end
end
