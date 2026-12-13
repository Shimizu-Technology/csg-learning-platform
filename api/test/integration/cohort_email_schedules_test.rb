require "test_helper"
require "minitest/mock"
require_relative "../support/query_counter"

class CohortEmailSchedulesTest < ActionDispatch::IntegrationTest
  include QueryCounter

  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS RESEND_FROM_EMAIL PLATFORM_OWNER_USER_ID].freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run
    @school = School.create!(name: "North School", slug: "north-school", time_zone: "America/Chicago")
    @other = School.create!(name: "West School", slug: "west-school", time_zone: "Pacific/Guam")
    ENV["ACTIVE_SCHOOL_SLUGS"] = [ @school.slug, @other.slug ].join(",")
    ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
    @setting = SchoolSetting.create!(school_id: @school.id, features: { "cohort_emails" => true },
      cohort_email_reply_to: "help@example.test")
    @cohort = cohort(@school)
    @admin = person("Casey", :admin)
    @instructor = person("Morgan", :instructor)
    @unassigned = person("Taylor", :instructor)
    @learner = person("Jordan", :student)
    Enrollment.create!(cohort: @cohort, user: @learner, status: :active)
    CohortInstructorAssignment.create!(cohort: @cohort, user: @instructor)
    @template = version
    @configuration = CohortEmailConfiguration.create!(school: @school, cohort: @cohort, phase_bindings: {
      "live" => { "label" => "Live class", "start_anchor" => { "kind" => "cohort_start" },
        "end_anchor" => { "kind" => "cohort_end" } }
    }, send_window_override: { "weekdays" => %w[monday tuesday wednesday thursday friday], "start_minute" => 540, "end_minute" => 600 },
      sequence_overrides: { "mode" => "custom", "omitted_keys" => [], "entries" => [
        { "key" => "welcome", "template_key" => @template.template_key, "template_version_id" => @template.id, "variant_overrides" => {} }
      ] })
  end

  teardown do
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "shows dates, rules and aggregate estimates without learner identities" do
    review = read
    assert_response :ok
    assert_equal "private, no-store", response.headers["Cache-Control"]
    assert_equal "America/Chicago", review["school_time_zone"]
    assert_equal "2027-03-15", review.dig("phases", 0, "start_date")
    assert_equal "2027-03-15", review.dig("entries", 0, "date")
    assert_equal "2027-03-22", review.dig("entries", 0, "cutoff")
    assert_equal "skip", review.dig("entries", 0, "late_joiner_policy")
    assert_equal 1, review.dig("entries", 0, "audience", "students")
    assert_equal 1, review.dig("entries", 0, "template", "version")
    refute_includes response.body, @learner.email
    assert_match(/\A[a-f0-9]{64}\z/, review.fetch("draft_fingerprint"))
  end

  test "timeline SQL is bounded and does not grow with roster size" do
    Enrollment.create!(cohort: @cohort, user: person("Extra learner", :student), status: :active)
    read
    two = count_queries { read }
    18.times { |index| Enrollment.create!(cohort: @cohort, user: person("Learner #{index}", :student), status: :active) }
    twenty = count_queries { read }
    assert_equal two, twenty
    assert_operator twenty, :<=, 18
    assert_equal 20, payload.dig("entries", 0, "audience", "students")
  end

  test "pending student opt-in needs required dated work before the cohort starts" do
    audience = { "students" => true, "staff" => false, "include_pending_students" => true }
    add_entry("on-start", version(key: "on-start", rules: { "audience" => audience }))
    add_entry("before-start", version(key: "before-start", rules: { "audience" => audience,
      "trigger" => { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => -1 } }))
    review = read
    errors = review.fetch("validation_errors").select { |error| error.fetch("code") == "pending_students_pre_start" }
    assert_equal [ "sequence_overrides.on-start" ], errors.pluck("path")
    refute review.fetch("can_approve")
  end

  test "pending learners are projected only when the first tick is before cohort start" do
    travel_to Time.utc(2027, 3, 10, 12) do
      pending = person("Pending learner", :student)
      member = SchoolMembership.find_by!(school: @school, user: pending)
      member.update!(state: :pending)
      member.update_columns(invitation_sent_at: Time.current)
      Enrollment.create!(cohort: @cohort, user: pending, status: :active)
      audience = { "students" => true, "staff" => false, "include_pending_students" => true }
      add_entry("prework", version(key: "prework", rules: { "audience" => audience,
        "trigger" => { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => -3 } }))

      { "monday" => 0, "friday" => 1 }.each do |weekday, pending_count|
        @configuration.update!(send_window_override: { "weekdays" => [ weekday ], "start_minute" => 540, "end_minute" => 600 })
        prework = read.fetch("entries").find { |entry| entry.fetch("key") == "prework" }
        assert_equal "2027-03-12", prework.fetch("date")
        assert_equal pending_count, prework.dig("audience", "pending_students")
        assert_equal 1 + pending_count, prework.fetch("send_projections").sole.fetch("count")
      end
    end
  end

  test "pending learners need a remaining window before cohort start" do
    travel_to Time.utc(2027, 3, 12, 15, 30) do
      pending = person("Pending learner", :student)
      member = SchoolMembership.find_by!(school: @school, user: pending)
      member.update!(state: :pending)
      member.update_columns(invitation_sent_at: Time.current)
      Enrollment.create!(cohort: @cohort, user: pending, status: :active)
      audience = { "students" => true, "staff" => false, "include_pending_students" => true }
      add_entry("prework", version(key: "prework", rules: { "audience" => audience,
        "trigger" => { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => -3 } }))
      @configuration.update!(send_window_override: { "weekdays" => [ "friday" ], "start_minute" => 540, "end_minute" => 600 })

      assert_equal 1, read.fetch("entries").find { |entry| entry.fetch("key") == "prework" }.dig("audience", "pending_students")
    end

    travel_to Time.utc(2027, 3, 14, 12) do
      assert_equal 0, read.fetch("entries").find { |entry| entry.fetch("key") == "prework" }.dig("audience", "pending_students")
    end
  end

  test "rereview batches saved timing across entries and roster size" do
    travel_to Time.utc(2027, 3, 10, 12) do
      add_entry("reminder", version(key: "reminder"))
      approve(read)
      assert_response :ok
      occurrences = [ fixed_occurrence, fixed_occurrence("reminder") ]
      occurrences.each { |occurrence| delivery(occurrence, recipient: @learner) }
      read
      small = capture_queries { read }
      18.times do |index|
        learner = person("Planned learner #{index}", :student)
        Enrollment.create!(cohort: @cohort, user: learner, status: :active)
        occurrences.each { |occurrence| delivery(occurrence, recipient: learner) }
      end
      large = capture_queries { read }
      assert_equal small.size, large.size
      assert_equal 1, large.count { |sql| sql.include?('FROM "cohort_email_recipient_deliveries"') }
      assert_equal [ 19, 19 ], payload.fetch("entries").map { |entry| entry.fetch("send_projections").sole.fetch("count") }
    end
  end

  test "h3 reapproval fingerprint conflict preserves history and creates no occurrences" do
    reviewed = read
    @cohort.update!(start_date: @cohort.start_date + 1)
    assert_no_difference [ "CohortEmailScheduleRevision.count", "CohortEmailOccurrence.count",
      "SchoolAuditEvent.where(action: 'cohort_email.schedule_approved').count" ] do
      approve(reviewed)
    end
    assert_response :conflict
    assert_equal "draft_changed", payload["code"]

    travel_to Time.utc(2027, 3, 11, 12) do
      fresh = read
      assert_no_difference [ "CohortEmailOccurrence.count", "CohortEmailTriggerEvent.count", "SchoolMailDelivery.count" ] do
        approve(fresh)
      end
      assert_response :ok
      OpenapiContract.validate_request!(request)
      revision = CohortEmailScheduleRevision.active.sole
      assert_equal fresh["draft_fingerprint"], revision.draft_fingerprint
      assert_equal @admin.id, revision.approved_by_id
      assert_equal Time.current, revision.approved_at
      assert_equal revision.approval_seq, revision.epoch_first_approval_seq
      assert_equal revision.approval_seq, revision.schedule_snapshot.dig("entries", 0, "first_approved_seq")
      assert SchoolAuditEvent.exists?(action: "cohort_email.schedule_approved", actor_id: @admin.id, subject_id: revision.id)
      assert payload.dig("last_approval", "active")
    end
  end

  test "explicit adoption changes only the draft until approval" do
    approve(read)
    first = CohortEmailScheduleRevision.active.sole
    version(number: 2, body: "Updated copy")
    version(key: "unrelated", number: 1)
    review = read
    assert_equal 1, review.dig("entries", 0, "template", "version")
    assert_equal "Updated copy", review.dig("entries", 0, "newer_template", "body")
    assert_equal({ "key" => "school", "label" => "School" }, review.dig("entries", 0, "newer_template", "signer_role"))
    assert_equal({ "key" => "school", "label" => "School" }, review.dig("entries", 0, "template", "signer_role"))
    assert review.dig("last_approval", "active")
    assert_empty review["changes"]

    adopt(review, id: review.dig("entries", 0, "newer_template", "id"))
    assert_response :ok
    OpenapiContract.validate_request!(request)
    assert_equal 2, payload.dig("entries", 0, "template", "version")
    assert_equal 1, payload.dig("changes", 0, "previous_version")
    assert payload["needs_reapproval"]
    refute payload.dig("last_approval", "active")
    assert_nil first.reload.superseded_at

    draft = payload
    boundary = Cohort.transaction do
      @cohort.lock!("FOR SHARE")
      CohortEmails::OrderSequence.next_value
    end
    approve(draft)
    assert_response :ok
    second = CohortEmailScheduleRevision.active.sole
    assert_equal 2, second.revision
    assert_operator second.approval_seq, :>, boundary
    assert_equal first.approval_seq, second.epoch_first_approval_seq
    assert_equal first.approval_seq, second.schedule_snapshot.dig("entries", 0, "first_approved_seq")
    assert first.reload.superseded_at
  end

  test "rereview acknowledges the phase crossing in the saved zone and uses live zones for new plans" do
    travel_to Time.utc(2027, 3, 10, 12) do
      @learner.update!(time_zone: @other.time_zone)
      approve(read, acknowledge_date_shift_warnings: true)
      assert_response :ok
      occurrence = fixed_occurrence
      occurrence.update!(message_snapshot: occurrence.schedule_revision.schedule_snapshot.fetch("entries").sole)
      key_ring = CohortEmails::RecipientKey.new({ current: "v1", keys: { v1: "ab" * 32 } }.to_json)
      saved = CohortEmailRecipientDelivery.plan_for_recipient!(occurrence:, recipient_user: @learner, learner: true, key_ring:)

      @learner.update!(time_zone: @school.time_zone)
      newcomer = person("New learner", :student)
      Enrollment.create!(cohort: @cohort, user: newcomer, status: :active)
      newcomer.update!(time_zone: @school.time_zone)

      historical = person("Attempted learner", :student)
      Enrollment.create!(cohort: @cohort, user: historical, status: :active)
      historical.update!(time_zone: "America/New_York")
      attempted = delivery(occurrence, recipient: historical, state: "accepted", first_attempted_at: Time.current,
        replay_deadline_at: 23.hours.from_now, provider_id: "accepted-timing", settled_at: Time.current)
      original_attempt = attempted.attributes

      returning = person("Returning learner", :student)
      Enrollment.create!(cohort: @cohort, user: returning, status: :active)
      returning.update!(time_zone: @other.time_zone)
      cancelled = delivery(occurrence, recipient: returning, state: "cancelled", reason_code: "school_disabled", next_eligible_at: nil)
      returning.update!(time_zone: @school.time_zone)

      @configuration.update!(send_window_override: @configuration.send_window_override.merge("start_minute" => 600, "end_minute" => 660))

      review = read
      entry = review.fetch("entries").sole
      assert_equal [ [ @school.time_zone, 1 ], [ @other.time_zone, 2 ] ],
        entry.fetch("send_projections").map { |row| row.values_at("zone", "count") }
      frozen_projection = entry.fetch("send_projections").last
      warning = entry.fetch("warnings").find { |row| row["code"] == "recipient_before_phase" }
      assert_equal [ @other.time_zone, 2, frozen_projection.fetch("send_at") ], warning&.values_at("zone", "count", "recipient_send_at")

      approve(review)
      assert_response :unprocessable_entity
      assert_equal "date_shift_acknowledgment_required", payload["code"]
      approve(review, acknowledge_date_shift_warnings: true)
      assert_response :ok

      assert_equal @other.time_zone, saved.reload.dispatch_timing.fetch("send_zone")
      assert_equal Time.utc(2027, 3, 15), saved.next_eligible_at
      assert_equal Time.iso8601(frozen_projection.fetch("send_at")), saved.next_eligible_at
      assert_equal Time.iso8601(frozen_projection.fetch("cutoff_at")), saved.resolved_cutoff_at
      assert_equal original_attempt, attempted.reload.attributes
      assert_equal [ "planned", saved.next_eligible_at ], cancelled.reload.values_at(:state, :next_eligible_at)
      assert_equal @other.time_zone, cancelled.dispatch_timing.fetch("send_zone")
      assert CohortEmailScheduleRevision.active.sole.schedule_snapshot.fetch("date_shift_warnings_acknowledged")
    end
  end

  test "rereview does not project an expired occurrence for a late enrollee" do
    travel_to Time.utc(2027, 3, 10, 12) do
      approve(read)
      assert_response :ok
    end

    travel_to Time.utc(2027, 3, 24, 12) do
      occurrence = fixed_occurrence
      occurrence.update!(state: "expired")
      newcomer = person("Late learner", :student)
      newcomer.update!(time_zone: @other.time_zone)
      Enrollment.create!(cohort: @cohort, user: newcomer, status: :active)
      @configuration.update!(send_window_override: @configuration.send_window_override.merge("start_minute" => 600, "end_minute" => 660))

      review = read
      entry = review.fetch("entries").sole
      assert_empty entry.fetch("send_projections")
      assert_empty entry.fetch("warnings")
      assert_no_difference "CohortEmailRecipientDelivery.count" do
        approve(review)
      end
      assert_response :ok
      assert_equal "expired", occurrence.reload.state
    end
  end

  test "reapproval moves unsent timing in place and preserves accepted and in-flight delivery rows" do
    travel_to Time.utc(2027, 3, 10, 12) do
      recipient_zone = @other.time_zone
      @learner.update!(time_zone: recipient_zone)
      approve(read, acknowledge_date_shift_warnings: true)
      assert_response :ok
      occurrence = fixed_occurrence
      occurrence.update!(state: "completed")
      pending = delivery(occurrence, recipient: @learner, queue_lease_token: SecureRandom.uuid, queue_lease_expires_at: 90.seconds.from_now)
      accepted = attempted_delivery(occurrence, "accepted", provider_id: "accepted-example", settled_at: Time.current)
      authorized = attempted_delivery(occurrence, "authorized", replay_body: '{"example":"pending receipt"}')
      retryable = attempted_delivery(occurrence, "retryable_uncertain", replay_body: '{"example":"retry"}')
      attempted_attributes = [ accepted, authorized, retryable ].map(&:attributes)
      obsolete_review = CohortEmailAttentionItem.create_or_find_open!(cohort: @cohort, dedupe_key: "timeline-review",
        reason_code: "reapproval_required", occurrence_id: occurrence.id, recipient_delivery_id: pending.id)
      pending_identity = pending.attributes.slice("id", "recipient_key", "occurrence_id")
      occurrence_identity = occurrence.attributes.slice("id", "template_key", "sequence_entry_key", "occurrence_key")

      stale = read
      @learner.update!(time_zone: "America/New_York")
      @cohort.update!(start_date: Date.new(2027, 3, 16), end_date: Date.new(2027, 3, 23))
      approve(stale, acknowledge_date_shift_warnings: true)
      assert_response :conflict
      assert_equal "draft_changed", payload["code"]
      assert_equal "completed", occurrence.reload.state

      assert_no_difference [ "CohortEmailRecipientDelivery.count", "CohortEmailOccurrence.count", "SchoolMailDelivery.count" ] do
        approve(read, acknowledge_date_shift_warnings: true)
      end

      assert_response :ok
      assert_equal occurrence_identity, occurrence.reload.attributes.slice(*occurrence_identity.keys)
      assert_equal pending_identity, pending.reload.attributes.slice(*pending_identity.keys)
      assert_equal CohortEmailScheduleRevision.active.sole.id, occurrence.schedule_revision_id
      assert_equal "planned", occurrence.state
      assert_equal Date.new(2027, 3, 16), occurrence.anchor_date
      assert_equal Time.utc(2027, 3, 15, 10), occurrence.scheduled_at
      assert_equal 0, occurrence.initial_fanout_last_enrollment_id
      assert_nil occurrence.initial_fanout_completed_at
      assert_nil occurrence.staff_fanout_completed_at
      assert_equal Time.utc(2027, 3, 15, 23), pending.next_eligible_at
      assert_equal Time.utc(2027, 3, 24, 5), pending.resolved_cutoff_at
      assert_equal recipient_zone, pending.dispatch_timing["send_zone"]
      assert_equal "2027-03-16", pending.dispatch_timing["local_target_date"]
      assert_equal pending.next_eligible_at.iso8601, pending.dispatch_timing["first_eligible_utc_at"]
      assert_equal @school.time_zone, pending.dispatch_timing["school_zone"]
      assert_equal false, pending.dispatch_timing["school_fallback"]
      assert_nil pending.queue_lease_token
      assert_equal "reapproved", obsolete_review.reload.resolution_code
      assert_equal @admin.id, obsolete_review.resolved_by_id
      assert_equal attempted_attributes, [ accepted, authorized, retryable ].map { |row| row.reload.attributes }
    end
  end

  test "removed entries stop unstarted and ambiguous work while unchanged entries retain timing and fan-out" do
    travel_to Time.utc(2027, 3, 10, 12) do
      add_entry("reminder", version(key: "reminder"))
      approve(read)
      assert_response :ok
      removed = fixed_occurrence
      remaining = fixed_occurrence("reminder")
      queued = delivery(removed, recipient: @learner)
      attempted = attempted_delivery(removed, "held", replay_body: '{"example":"retry"}')
      ambiguous = attempted_delivery(removed, "retryable_uncertain", replay_body: '{"example":"retry"}')
      saved_timing = delivery(remaining, recipient: @learner).attributes
      @configuration.reload.update!(sequence_overrides: @configuration.sequence_overrides.merge("entries" =>
        @configuration.sequence_overrides.fetch("entries").reject { |entry| entry["key"] == "welcome" }))
      approve(read)

      assert_response :ok
      assert_equal "cancelled", removed.reload.state
      assert_equal "cancelled", queued.reload.state
      assert_equal "schedule_entry_removed", queued.reason_code
      assert_nil queued.next_eligible_at
      assert_equal "uncertain", ambiguous.reload.state
      assert_nil ambiguous.replay_body
      assert_equal "review_required", attempted.reload.state
      assert_nil attempted.replay_body
      assert_equal saved_timing, CohortEmailRecipientDelivery.find(saved_timing.fetch("id")).attributes
      assert_equal CohortEmailScheduleRevision.active.sole.id, remaining.reload.schedule_revision_id
      assert_equal 12, remaining.initial_fanout_last_enrollment_id
      assert remaining.staff_fanout_completed_at
    end
  end

  test "preview projects a re-added draft and ignores cancelled delivery and occurrence history" do
    travel_to Time.utc(2027, 3, 14, 12) do
      add_entry("reminder", version(key: "reminder"))
      approve(read)
      assert_response :ok
      occurrence = fixed_occurrence
      queued = delivery(occurrence, recipient: @learner)
      other_learner = person("Formerly held", :student)
      Enrollment.create!(cohort: @cohort, user: other_learner, status: :active)
      held = delivery(occurrence, recipient: other_learner, state: "held", first_attempted_at: Time.current,
        replay_deadline_at: 23.hours.from_now, variant_key: "default")

      @configuration.reload.update!(sequence_overrides: @configuration.sequence_overrides.merge("entries" =>
        @configuration.sequence_overrides.fetch("entries").reject { |entry| entry["key"] == "welcome" }))
      approve(read)
      assert_response :ok
      assert_equal "cancelled", occurrence.reload.state
      assert_equal "cancelled", queued.reload.state
      assert_equal "review_required", held.reload.state

      add_entry("welcome", @template)
      @configuration.update!(send_window_override: { "weekdays" => %w[monday], "start_minute" => 600, "end_minute" => 660 })
      preview_timing(other_learner)
      assert_equal "projected", payload.dig("timing", "status")
      assert_equal "2027-03-15T15:00:00Z", payload.dig("timing", "send_at")

      approve(read)
      assert_response :ok
      assert_equal "planned", occurrence.reload.state
      assert_equal "cancelled", queued.reload.state
      preview_timing(@learner)
      assert_equal "projected", payload.dig("timing", "status")
      assert_equal "2027-03-15T15:00:00Z", payload.dig("timing", "send_at")
    end
  end

  test "switching to recipient-local only marks school fallback for learners without a zone" do
    travel_to Time.utc(2027, 3, 10, 12) do
      audience = CohortEmails::TemplateRules::DEFAULTS.fetch("audience").merge("staff" => true)
      school_only = version(number: 2, rules: { "audience" => audience, "recipient_local_send_window" => false })
      adopt(read, id: school_only.id)
      assert_response :ok
      approve(read)
      assert_response :ok
      occurrence = fixed_occurrence
      @instructor.update!(time_zone: @other.time_zone)
      staff = delivery(occurrence, recipient: @instructor)
      learner = delivery(occurrence, recipient: @learner)
      moving = person("Learner with a saved zone", :student)
      Enrollment.create!(cohort: @cohort, user: moving, status: :active)
      moving_delivery = delivery(occurrence, recipient: moving)
      moving.update!(time_zone: @other.time_zone)

      recipient_local = version(number: 3, rules: { "audience" => audience })
      adopt(read, id: recipient_local.id)
      assert_response :ok
      review = read
      projections = review.dig("entries", 0, "send_projections")
      assert_equal [ @other.time_zone, 1 ], projections.last.values_at("zone", "count")
      approve(review, acknowledge_date_shift_warnings: true)
      assert_response :ok

      assert_equal @school.time_zone, staff.reload.dispatch_timing.fetch("send_zone")
      assert_equal false, staff.dispatch_timing.fetch("school_fallback")
      assert_equal @school.time_zone, learner.reload.dispatch_timing.fetch("send_zone")
      assert_equal true, learner.dispatch_timing.fetch("school_fallback")
      assert_equal Time.iso8601(projections.last.fetch("send_at")), moving_delivery.reload.next_eligible_at

      @learner.update!(time_zone: "America/New_York")
      @configuration.update!(send_window_override: @configuration.send_window_override.merge("start_minute" => 600, "end_minute" => 660))
      rereview = read
      school_projection = rereview.dig("entries", 0, "send_projections").first
      assert_equal @school.time_zone, school_projection.fetch("zone")
      refute_includes rereview.dig("entries", 0, "send_projections").pluck("zone"), @learner.time_zone
      approve(rereview, acknowledge_date_shift_warnings: true)
      assert_response :ok
      assert_equal true, learner.reload.dispatch_timing.fetch("school_fallback")
      assert_equal Time.iso8601(school_projection.fetch("send_at")), learner.next_eligible_at
    end
  end

  test "copy changes quarantine ambiguous attempts while keeping their permanent identity and evidence" do
    travel_to Time.utc(2027, 3, 10, 12) do
      approve(read)
      occurrence = fixed_occurrence
      attempted = attempted_delivery(occurrence, "retryable_uncertain", replay_body: '{"example":"old copy"}')
      optional = attempted_delivery(occurrence, "retryable_uncertain", replay_body: '{"example":"old optional copy"}',
        attempt_required_logistics: false)
      evidence = attempted.attributes.slice("id", "recipient_key", "occurrence_id", "variant_key", "dispatch_timing",
        "resolved_cutoff_at", "first_attempted_at", "replay_deadline_at", "attempt_number", "ever_ambiguous")
      updated = version(number: 2, body: "New copy")
      adopt(read, id: updated.id)
      assert_response :ok
      approve(payload)

      assert_response :ok
      assert_equal "uncertain", attempted.reload.state
      assert_equal "reapproval_after_ambiguous_attempt", attempted.reason_code
      assert_nil attempted.replay_body
      assert_equal [ nil, nil, nil ], attempted.values_at(:next_eligible_at, :attempt_token, :attempt_lease_expires_at)
      assert_equal evidence, attempted.attributes.slice(*evidence.keys)
      assert_equal updated.id, occurrence.reload.template_version_id
      assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: attempted.id, reason_code: "required_mail_uncertain")
      assert_equal "uncertain", optional.reload.state
      refute CohortEmailAttentionItem.exists?(recipient_delivery_id: optional.id)
    end
  end

  test "attempted rows on completed occurrences keep unchanged requests and clear changed requests" do
    travel_to Time.utc(2027, 3, 10, 12) do
      CohortEmails::TimelineBuilder.stub(:progress_message_digest, ->(base_digest, *) { base_digest }) { approve(read) }
      assert_response :ok
      occurrence = fixed_occurrence
      occurrence.update!(state: "completed")
      attempts = %w[planned held review_required retryable_uncertain].to_h do |state|
        attributes = { replay_body: '{"example":"old copy"}', queue_lease_token: SecureRandom.uuid, queue_lease_expires_at: 90.seconds.from_now }
        attributes[:ever_ambiguous] = true if state == "held"
        [ state, attempted_delivery(occurrence, state, **attributes) ]
      end
      original = attempts.values.map(&:attributes)

      @cohort.update!(end_date: Date.new(2027, 3, 23))
      approve(read)
      assert_response :ok
      assert_equal CohortEmailScheduleRevision.active.sole.id, occurrence.reload.schedule_revision_id
      assert_equal original, attempts.values.map { |row| row.reload.attributes }
      occurrence.update!(state: "completed")

      updated = version(number: 2, body: "Revised greeting")
      adopt(read, id: updated.id)
      approve(payload)
      assert_response :ok
      assert_equal updated.id, occurrence.reload.template_version_id
      attempts.each do |state, row|
        row.reload
        ambiguous = state.in?(%w[held retryable_uncertain])
        assert_equal ambiguous ? "uncertain" : "review_required", row.state, state
        assert_nil row.replay_body, state
        assert_nil row.queue_lease_token, state
        assert_equal Time.current, row.first_attempted_at, state
        reason = ambiguous ? "required_mail_uncertain" : "reapproval_required"
        assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: row.id, reason_code: reason), state
      end
    end
  end

  test "an invalidated occurrence fences both definite and ambiguous attempts" do
    travel_to Time.utc(2027, 3, 10, 12) do
      approve(read)
      assert_response :ok
      occurrence = fixed_occurrence
      definite = attempted_delivery(occurrence, "planned", replay_body: '{"example":"definite"}')
      ambiguous = attempted_delivery(occurrence, "review_required", ever_ambiguous: true, replay_body: '{"example":"ambiguous"}')
      DataDeletionRequest.create!(user: ambiguous.recipient_user)
      event_template = version(number: 2, rules: {
        "trigger" => { "kind" => "personal_start", "event" => "first_course_open", "offset_days" => 1 },
        "validity" => { "kind" => "first_eligible_day" }
      })
      adopt(read, id: event_template.id)
      approve(payload)

      assert_response :ok
      assert_equal "review_required", occurrence.reload.state
      assert_equal "review_required", definite.reload.state
      assert_nil definite.replay_body
      assert_equal "uncertain", ambiguous.reload.state
      assert_nil ambiguous.replay_body
      refute CohortEmailAttentionItem.open.exists?(recipient_delivery_id: ambiguous.id)
    end
  end

  test "expiry and deletion exclusion close review items even without new attention" do
    travel_to Time.utc(2027, 3, 28, 12) do
      add_entry("optional", version(key: "optional", rules: { "category" => "optional" }))
      approve(read)
      assert_response :ok
      required = fixed_occurrence
      optional = fixed_occurrence("optional")
      excluded = delivery(required, recipient: @learner, state: "review_required", reason_code: "reapproval_required")
      expired = delivery(optional, recipient: @learner, state: "review_required", reason_code: "reapproval_required")
      reviews = [ excluded, expired ].map do |row|
        CohortEmailAttentionItem.create_or_find_open!(cohort: @cohort, dedupe_key: "review:#{row.id}",
          reason_code: "reapproval_required", occurrence_id: row.occurrence_id, recipient_delivery_id: row.id)
      end
      DataDeletionRequest.create!(user: @learner)
      attempted = attempted_delivery(optional, "retryable_uncertain", replay_body: '{"example":"expired copy"}')
      changed = version(key: "optional", number: 2, rules: { "category" => "optional" })
      configuration = @configuration.reload.sequence_overrides.deep_dup
      configuration.fetch("entries").find { |entry| entry["key"] == "optional" }["template_version_id"] = changed.id
      @configuration.update!(sequence_overrides: configuration)
      approve(read)

      assert_response :ok
      assert_equal "review_required", excluded.reload.state
      assert_equal "expired", expired.reload.state
      assert_equal "uncertain", attempted.reload.state
      assert_nil attempted.replay_body
      assert_equal %w[no_longer_applicable no_longer_applicable], reviews.map { |item| item.reload.resolution_code }
      refute CohortEmailAttentionItem.open.exists?(recipient_delivery_id: [ excluded.id, expired.id ])
    end
  end

  test "a fixing reapproval returns an unstarted missing field delivery to planned" do
    travel_to Time.utc(2027, 3, 10, 12) do
      approve(read)
      assert_response :ok
      occurrence = fixed_occurrence
      queued = delivery(occurrence, recipient: @learner, state: "review_required", reason_code: "missing_required_field")
      item = CohortEmailAttentionItem.create_or_find_open!(cohort: @cohort, dedupe_key: "missing-field",
        reason_code: "reapproval_required", occurrence_id: occurrence.id, recipient_delivery_id: queued.id)
      fixed = version(number: 2, body: "Welcome to the cohort")
      adopt(read, id: fixed.id)
      approve(payload)

      assert_response :ok
      assert_equal "planned", queued.reload.state
      assert_nil queued.reason_code
      assert_equal "reapproved", item.reload.resolution_code
    end
  end

  test "progress scope and bound modules each change the replay copy" do
    travel_to Time.utc(2027, 3, 10, 12) do
      modules = %w[Foundations Practice].map.with_index do |name, index|
        @cohort.curriculum.modules.create!(name:, position: index, day_offset: 0, schedule_days: "daily")
      end
      @cohort.update!(content_defaults: modules.to_h { |mod| [ mod.id.to_s, { "assigned" => true, "unlocked" => true } ] })
      bindings = @configuration.phase_bindings.deep_dup
      bindings.fetch("live")["progress_module_ids"] = [ modules.first.id ]
      @configuration.update!(phase_bindings: bindings)
      body = "{completed_lessons_count} of {released_lessons_count}"
      whole_cohort = version(number: 2, body:)
      adopt(read, id: whole_cohort.id)
      approve(payload)
      assert_response :ok
      occurrence = fixed_occurrence
      scope_attempt = attempted_delivery(occurrence, "planned", replay_body: '{"example":"cohort progress"}')
      phase = version(number: 3, body:, rules: { "progress_scope" => { "kind" => "phase", "phase_key" => "live" } })
      adopt(read, id: phase.id)
      approve(payload)
      assert_response :ok
      assert_equal "review_required", scope_attempt.reload.state
      assert_nil scope_attempt.replay_body

      module_attempt = attempted_delivery(occurrence, "held", replay_body: '{"example":"phase progress"}')
      bindings.fetch("live")["progress_module_ids"] = [ modules.last.id ]
      @configuration.reload.update!(phase_bindings: bindings)
      approve(read)
      assert_response :ok
      assert_equal "review_required", module_attempt.reload.state
      assert_nil module_attempt.replay_body
    end
  end

  test "reapproved timing without an eligible tick leaves required mail in review" do
    travel_to Time.utc(2027, 3, 10, 12) do
      approve(read)
      occurrence = fixed_occurrence
      queued = delivery(occurrence, recipient: @learner)
      @configuration.update!(send_window_override: { "weekdays" => %w[monday], "start_minute" => 541, "end_minute" => 550 })
      review = read
      assert_equal "no_eligible_tick", review.dig("entries", 0, "warnings", 0, "code")
      approve(review)

      assert_response :ok
      assert_equal "review_required", queued.reload.state
      assert_equal "no_eligible_tick", queued.reason_code
      assert_nil queued.next_eligible_at
      review_item = CohortEmailAttentionItem.open.where(recipient_delivery_id: queued.id, reason_code: "reapproval_required").sole
      cohort_review = CohortEmailAttentionItem.create_or_find_open!(cohort: @cohort, dedupe_key: "reapproval_required:cohort:#{@cohort.id}",
        reason_code: "reapproval_required")

      @configuration.update!(send_window_override: { "weekdays" => %w[monday], "start_minute" => 540, "end_minute" => 600 })
      approve(read)
      assert_response :ok
      assert_equal "planned", queued.reload.state
      assert_equal "reapproved", review_item.reload.resolution_code
      assert_equal "reapproved", cohort_review.reload.resolution_code
    end
  end

  test "reapproval uses the first valid spring gap tick unless it is quiet" do
    travel_to Time.utc(2027, 3, 10, 12) do
      approve(read)
      occurrence = fixed_occurrence
      queued = delivery(occurrence, recipient: @learner)
      @cohort.update!(start_date: Date.new(2027, 3, 14))
      @configuration.update!(send_window_override: { "weekdays" => %w[sunday monday], "start_minute" => 120, "end_minute" => 180 })
      approve(read)
      assert_response :ok
      assert_equal Time.utc(2027, 3, 14, 8), queued.reload.next_eligible_at

      @cohort.update!(settings: @cohort.settings.merge("quiet_window" => {
        "days" => [ 0 ], "start_time" => "03:00", "end_time" => "03:59", "ends_next_day" => false
      }))
      approve(read)
      assert_response :ok
      assert_equal Time.utc(2027, 3, 15, 7), queued.reload.next_eligible_at
    end
  end

  test "event offsets revise delivery timing from the original event" do
    travel_to Time.utc(2027, 3, 10, 12) do
      trigger = { "kind" => "personal_start", "event" => "first_course_open", "offset_days" => 1 }
      first = version(number: 2, rules: { "trigger" => trigger, "validity" => { "kind" => "first_eligible_day" } })
      adopt(read, id: first.id)
      approve(payload)
      assert_response :ok
      revision = CohortEmailScheduleRevision.active.sole
      event = CohortEmailTriggerEvent.create!(school: @school, cohort: @cohort, recipient_user: @learner,
        recipient_key: "v1:#{"a" * 64}", source_key: "v1:#{"b" * 64}", kind: "first_course_open",
        occurred_at: Time.utc(2027, 3, 15, 17), capture_seq: revision.approval_seq + 1)
      occurrence = CohortEmailOccurrence.create!(school: @school, cohort: @cohort, template_version: first,
        schedule_revision: revision, template_key: "welcome", sequence_entry_key: "welcome", occurrence_key: "entry:welcome:trigger:#{event.id}",
        source_kind: "event_trigger", source_key: event.id.to_s, activation_version: revision.activation_version,
        state: "active", scheduled_at: event.occurred_at)
      queued = delivery(occurrence, recipient: @learner)
      second = version(number: 3, rules: { "trigger" => trigger.merge("offset_days" => 2), "validity" => { "kind" => "first_eligible_day" } })
      adopt(read, id: second.id)
      approve(payload)
      assert_response :ok
      assert_equal event.occurred_at, occurrence.reload.scheduled_at
      assert_equal Time.utc(2027, 3, 17, 14), queued.reload.next_eligible_at
      assert_equal Time.utc(2027, 3, 18, 5), queued.resolved_cutoff_at
      assert_equal "2027-03-17", queued.dispatch_timing["local_target_date"]
    end
  end

  test "reapproval leaves unchanged events alone and stops scrubbed events without review" do
    travel_to Time.utc(2027, 3, 10, 12) do
      trigger = { "kind" => "personal_start", "event" => "first_course_open", "offset_days" => 1 }
      version = version(number: 2, rules: { "trigger" => trigger, "validity" => { "kind" => "first_eligible_day" } })
      adopt(read, id: version.id)
      approve(payload)
      assert_response :ok
      revision = CohortEmailScheduleRevision.active.sole
      occurrences = [ @learner, person("Another learner", :student) ].map do |recipient|
        event = CohortEmailTriggerEvent.create!(school: @school, cohort: @cohort, recipient_user: recipient,
          recipient_key: SecureRandom.hex(32), source_key: SecureRandom.hex(32), kind: "first_course_open",
          occurred_at: Time.current, capture_seq: revision.approval_seq + 1)
        occurrence = CohortEmailOccurrence.create!(school: @school, cohort: @cohort, template_version: version,
          schedule_revision: revision, template_key: "welcome", sequence_entry_key: "welcome", occurrence_key: "entry:welcome:trigger:#{event.id}",
          source_kind: "event_trigger", source_key: event.id.to_s, activation_version: revision.activation_version,
          state: "active", scheduled_at: event.occurred_at)
        [ occurrence, event ]
      end
      scrubbed, event = occurrences.first
      unchanged, = occurrences.last
      event.update_columns(scrubbed: true, planned: true, recipient_user_id: nil, occurred_at: nil, capture_seq: nil, created_at: nil)
      add_entry("reminder", version(key: "reminder"))

      review = read
      queries = capture_queries { approve(review) }
      assert_response :ok
      assert_equal 1, queries.count { |sql| sql.include?('FROM "cohort_email_trigger_events"') }
      assert_equal "cancelled", scrubbed.reload.state
      assert_equal "active", unchanged.reload.state
      assert_equal CohortEmailScheduleRevision.active.sole.id, unchanged.schedule_revision_id
      refute CohortEmailAttentionItem.exists?(occurrence_id: [ scrubbed.id, unchanged.id ])

      changed = version(number: 3, body: "New event copy", rules: { "trigger" => trigger, "validity" => { "kind" => "first_eligible_day" } })
      adopt(read, id: changed.id)
      approve(payload)
      assert_response :ok
      assert_equal "cancelled", scrubbed.reload.state
      refute CohortEmailAttentionItem.exists?(occurrence_id: scrubbed.id)
    end
  end

  test "direct template adoption records the actor and unresolved additions appear in the draft diff" do
    approve(read)
    current = read
    newer = version(number: 2)
    context = SchoolContext.for_school(@admin, @school.id)
    CohortEmails::ScheduleApprover.new(@cohort.id, actor: @admin, context:).adopt_template!(
      fingerprint: current["draft_fingerprint"], activation_version: current["activation_version"], entry_key: "welcome", version_id: newer.id
    )
    audit = SchoolAuditEvent.where(action: "cohort_email.config_updated", subject_id: @configuration.id).sole
    assert_equal @admin.id, audit.actor_id
    assert_equal "user", audit.actor_kind

    add_entry("missing", version(key: "other"))
    draft = read
    assert_includes draft.fetch("changes").map { |change| change.values_at("key", "kind") }, [ "missing", "added" ]
    assert_includes draft.fetch("validation_errors").pluck("code"), "unresolved_template"
    assert_no_difference "CohortEmailScheduleRevision.count" do
      approve(draft)
    end
    assert_response :unprocessable_entity
    assert_equal "schedule_invalid", payload["code"]
  end

  test "assigned instructor can read estimates but cannot approve or adopt" do
    admin_review = read
    review = read(user: @instructor)
    assert_response :ok
    assert_equal 1, review.dig("entries", 0, "audience", "students")
    assert_nil review["draft_fingerprint"]
    refute review["can_approve"]
    refute review.dig("entries", 0, "template").key?("body")
    assert_no_difference "CohortEmailScheduleRevision.count" do
      approve(admin_review, user: @instructor)
      assert_response :forbidden
      adopt(admin_review, id: @template.id, user: @instructor)
      assert_response :forbidden
    end
    read(user: @unassigned)
    assert_response :not_found
  end

  test "other school cannot read or write the cohort and another version cannot be adopted" do
    @other.school_memberships.create!(user: @admin, role: :admin, state: :active)
    foreign = cohort(@other)
    read(cohort: foreign)
    assert_response :not_found
    review = read
    approve(review, cohort: foreign)
    assert_response :not_found
    adopt(review, id: @template.id, cohort: foreign)
    assert_response :not_found
    adopt(review, id: @template.id)
    assert_response :conflict
    assert_equal "template_changed", payload["code"]
  end

  test "activation change and disabling refuse old approval even for a platform owner" do
    ENV["PLATFORM_OWNER_USER_ID"] = @admin.id.to_s
    review = read
    approve(review)
    first = CohortEmailScheduleRevision.active.sole
    old_activation = payload
    request_as(@admin) { |headers| patch "/api/v1/feature_settings", params: { features: { cohort_emails: false } }, headers: headers, as: :json }
    assert_response :ok
    assert_equal 1, @setting.reload.cohort_email_activation_version
    assert_no_difference "CohortEmailScheduleRevision.count" do
      read
      assert_response :forbidden
      approve(old_activation)
      assert_response :unprocessable_entity
      assert_equal "cohort_email_unavailable", payload["code"]
      adopt(old_activation, id: @template.id)
      assert_response :unprocessable_entity
    end
    @setting.update!(features: { "cohort_emails" => true })
    assert_no_difference "CohortEmailScheduleRevision.count" do
      approve(old_activation)
      assert_response :conflict
      assert_equal "activation_changed", payload["code"]
    end
    review = read
    refute review.dig("last_approval", "active")
    approve(review)
    assert_response :ok
    current = CohortEmailScheduleRevision.active.sole
    assert_operator current.approval_seq, :>, first.approval_seq
    assert_equal current.approval_seq, current.epoch_first_approval_seq
  end

  test "approval and adoption wait for send history storage before the approver runs" do
    review = read
    newer = version(number: 2)
    [ CohortEmailOccurrence, CohortEmailRecipientDelivery ].each do |model|
      model.stub(:table_exists?, false) do
        CohortEmails::ScheduleApprover.stub(:new, ->(*) { flunk "The approver must not run without #{model.table_name}" }) do
          assert_no_difference [ "CohortEmailScheduleRevision.count", "CohortEmailOccurrence.count" ] do
            approve(review)
            assert_response :service_unavailable
            assert_equal "school_settings_unavailable", payload.fetch("code")
            adopt(review, id: newer.id)
            assert_response :service_unavailable
          end
        end
      end
    end
    assert_equal @template.id, @configuration.reload.sequence_overrides.fetch("entries").sole.fetch("template_version_id")

    approve(read)
    assert_response :ok
  end

  test "phase labels and unrelated library changes retain approval while material edits need review" do
    approve(read)
    assert_response :ok
    bindings = @configuration.phase_bindings.deep_dup
    bindings["live"]["label"] = "Live class renamed"
    @configuration.update!(phase_bindings: bindings)
    version(key: "something-else")
    assert read.dig("last_approval", "active")
    @cohort.update!(start_date: @cohort.start_date + 1)
    review = read
    assert review["needs_reapproval"]
    assert_equal "2027-03-15", review.dig("changes", 0, "previous_date")
    assert_equal "2027-03-16", review.dig("changes", 0, "date")
    assert_equal 1, CohortEmailScheduleRevision.count
  end

  test "Guam date shift against the Chicago school calendar must be acknowledged" do
    @learner.update!(time_zone: "Pacific/Guam")
    review = read
    assert_equal "date_shift", review.dig("entries", 0, "warnings", 0, "code")
    assert_equal 1, review.dig("entries", 0, "warnings", 0, "count")
    assert_equal "2027-03-15", review.dig("entries", 0, "warnings", 0, "recipient_date")
    assert_equal "2027-03-14", review.dig("entries", 0, "warnings", 0, "school_date")
    assert_no_difference "CohortEmailScheduleRevision.count" do
      approve(review)
      assert_response :unprocessable_entity
      assert_equal "date_shift_acknowledgment_required", payload["code"]
    end
    projections = review.dig("entries", 0, "send_projections")
    assert_equal Time.utc(2027, 3, 14, 23), Time.iso8601(projections.sole.fetch("send_at"))
    approve(review, acknowledge_date_shift_warnings: true)
    assert_response :ok
    assert CohortEmailScheduleRevision.active.sole.schedule_snapshot.fetch("date_shift_warnings_acknowledged")
  end

  test "an unreachable fractional send window warns at approval" do
    @learner.update!(time_zone: "Asia/Kolkata")
    @configuration.update!(send_window_override: { "weekdays" => %w[monday], "start_minute" => 540, "end_minute" => 555 })
    review = read
    assert_equal({ "code" => "no_eligible_tick", "zone" => "Asia/Kolkata", "count" => 1 },
      review.dig("entries", 0, "warnings").sole)
    assert_nil review.dig("entries", 0, "send_projections", 0, "send_at")
    approve(review)
    assert_response :ok
    assert_equal "no_eligible_tick", payload.dig("entries", 0, "warnings", 0, "code")
    refute CohortEmailScheduleRevision.active.sole.schedule_snapshot.fetch("date_shift_warnings_acknowledged")
  end

  test "same-date recipient timing before a session can be approved without acknowledgment" do
    @learner.update!(time_zone: "America/New_York")
    bind_session(starts_at: Time.utc(2027, 3, 15, 16))

    review = read
    assert_empty review.dig("entries", 0, "warnings")
    approve(review)
    assert_response :ok
    refute CohortEmailScheduleRevision.active.sole.schedule_snapshot.fetch("date_shift_warnings_acknowledged")
  end

  test "same-date recipient timing across the session start requires acknowledgment" do
    @learner.update!(time_zone: "America/New_York")
    bind_session(starts_at: Time.utc(2027, 3, 15, 14))

    review = read
    warning = review.dig("entries", 0, "warnings").sole
    assert_equal "recipient_before_session", warning.fetch("code")
    assert_equal "America/New_York", warning.fetch("zone")
    assert_equal 1, warning.fetch("count")
    assert_equal Time.utc(2027, 3, 15, 14), Time.iso8601(warning.fetch("session_at"))
    assert_equal Time.utc(2027, 3, 15, 14), Time.iso8601(warning.fetch("school_send_at"))
    assert_equal Time.utc(2027, 3, 15, 13), Time.iso8601(warning.fetch("recipient_send_at"))
    refute warning.key?("school_date")
    refute warning.key?("recipient_date")
    assert_no_difference "CohortEmailScheduleRevision.count" do
      approve(review)
      assert_response :unprocessable_entity
      assert_equal "date_shift_acknowledgment_required", payload["code"]
    end
    approve(review, acknowledge_date_shift_warnings: true)
    assert_response :ok
    assert CohortEmailScheduleRevision.active.sole.schedule_snapshot.fetch("date_shift_warnings_acknowledged")
  end

  test "recipient timing at the session start warns when school timing is earlier" do
    @learner.update!(time_zone: "America/Los_Angeles")
    bind_session(starts_at: Time.utc(2027, 3, 15, 16))

    warning = read.dig("entries", 0, "warnings").sole
    assert_equal "recipient_at_or_after_session", warning.fetch("code")
    assert_equal Time.iso8601(warning.fetch("session_at")), Time.iso8601(warning.fetch("recipient_send_at"))
    assert_operator Time.iso8601(warning.fetch("school_send_at")), :<, Time.iso8601(warning.fetch("session_at"))
  end

  [
    [ "recipient_before_phase", 0, Time.utc(2027, 3, 15, 5), Time.utc(2027, 3, 14, 8) ],
    [ "recipient_at_or_after_phase", 1320, Time.utc(2027, 3, 15, 3), Time.utc(2027, 3, 15, 5) ]
  ].each do |code, start_minute, school_send, recipient_send|
    test "#{code} reports the phase boundary and requires acknowledgment of the current review" do
      @learner.update!(time_zone: "America/Los_Angeles")
      # Sunday quiet hours defer the school midnight slot to the phase start.
      @cohort.update!(settings: @cohort.settings.merge("quiet_window" => {
        "days" => [ 0 ], "start_time" => "00:00", "end_time" => "01:00", "ends_next_day" => false
      }))
      @configuration.update!(send_window_override: {
        "weekdays" => %w[sunday monday], "start_minute" => start_minute, "end_minute" => start_minute + 60
      })
      updated = version(number: 2, rules: { "trigger" => @template.rules.fetch("trigger").merge("offset_days" => -1) })
      adopt(read, id: updated.id)
      assert_response :ok

      review = read
      assert_response :ok
      warnings = review.dig("entries", 0, "warnings")
      expected_codes = code == "recipient_before_phase" ? [ code ] : [ "date_shift", code ]
      assert_equal expected_codes, warnings.pluck("code")
      warning = warnings.last
      assert_equal [ @learner.time_zone, 1 ], warning.values_at("zone", "count")
      assert_equal [ Time.utc(2027, 3, 15, 5), school_send, recipient_send ],
        warning.values_at("phase_at", "school_send_at", "recipient_send_at").map { |value| Time.iso8601(value) }
      refute warning.key?("session_at")

      assert_no_difference "CohortEmailScheduleRevision.count" do
        approve(review)
        assert_response :unprocessable_entity
        assert_equal "date_shift_acknowledgment_required", payload["code"]
        approve(review.merge("draft_fingerprint" => "f" * 64), acknowledge_date_shift_warnings: true)
        assert_response :conflict
        assert_equal "draft_changed", payload["code"]
      end
      approve(review, acknowledge_date_shift_warnings: true)
      assert_response :ok
      assert CohortEmailScheduleRevision.active.sole.schedule_snapshot.fetch("date_shift_warnings_acknowledged")
    end
  end

  test "check-in overlap follows the school and cohort reminder settings without blocking approval" do
    @setting.update!(features: @setting.features.merge("learner_nudges" => true))
    @cohort.update!(settings: { "features" => { "learner_nudges" => true } })
    refute read.fetch("inactivity_reminder_overlap")

    check_in = version(number: 2, rules: { "audience" => check_in_audience })
    adopt(read, id: check_in.id)
    assert_response :ok
    assert payload.fetch("inactivity_reminder_overlap")
    assert read(user: @instructor).fetch("inactivity_reminder_overlap")

    @cohort.update!(settings: {})
    refute read.fetch("inactivity_reminder_overlap")
    @cohort.update!(settings: { "features" => { "learner_nudges" => true } })
    @setting.update!(features: @setting.features.merge("learner_nudges" => false))
    refute read.fetch("inactivity_reminder_overlap")
    @setting.update!(features: @setting.features.merge("learner_nudges" => true))

    approve(read)
    assert_response :ok
    assert payload.fetch("inactivity_reminder_overlap")
  end

  test "a turned-off Great start stays in the approved rules and drops its group from the estimate" do
    @setting.update!(features: @setting.features.merge("learner_nudges" => true))
    @cohort.update!(settings: { "features" => { "learner_nudges" => true } })
    mod = @cohort.curriculum.modules.create!(name: "Foundations", position: 0, day_offset: 0, schedule_days: "daily")
    @cohort.update!(content_defaults: { mod.id.to_s => { "assigned" => true, "unlocked" => true } })
    lesson = mod.all_lessons.create!(title: "Open", release_day: 0, position: 1, published: true, required: false)
    block = lesson.content_blocks.create!(block_type: :text, body: "Read the notes.")
    started = person("Riley", :student)
    [ @learner, started ].each do |learner|
      Enrollment.find_or_create_by!(cohort: @cohort, user: learner) { |enrollment| enrollment.status = :active }
        .module_assignments.find_or_create_by!(curriculum_module: mod) { |record| record.unlocked = true }
    end
    Progress.create!(user: started, enrollment: Enrollment.find_by!(user: started), content_block: block, status: :in_progress)

    great_start = { "key" => "great_start", "progress_filter" => "started", "enabled" => true, "category" => "optional",
      "subject" => "Great start", "body" => "Keep going." }
    with_staff = version(number: 2, body: "Need help getting started?", rules: {
      "audience" => CohortEmails::TemplateRules::DEFAULTS.fetch("audience").merge("staff" => true), "variants" => [ great_start ]
    })
    adopt(read, id: with_staff.id)
    assert_response :ok
    assert_equal [ "progress_excludes_staff" ], payload.fetch("validation_errors").pluck("code")
    refute payload.fetch("can_approve")
    assert_equal 0, payload.fetch("entries").sole.dig("audience", "staff")

    follow_up = version(number: 3, body: "Need help getting started?", rules: { "variants" => [ great_start ] })
    adopt(read, id: follow_up.id)
    assert_response :ok
    entry = payload.fetch("entries").sole
    assert payload.fetch("inactivity_reminder_overlap"), "Access help for learners without work overlaps the reminders"
    assert_equal({ "students" => 2, "pending_students" => 0, "staff" => 0 }, entry.fetch("audience"))
    assert_equal [ "great_start" ], entry.fetch("variants")

    sequence = @configuration.reload.sequence_overrides.deep_dup
    sequence.fetch("entries").sole["variant_overrides"] = { "great_start" => false }
    @configuration.update!(sequence_overrides: sequence)
    review = read
    entry = review.fetch("entries").sole
    assert review.fetch("inactivity_reminder_overlap")
    assert_equal({ "students" => 1, "pending_students" => 0, "staff" => 0 }, entry.fetch("audience"))
    assert_empty entry.fetch("variants")

    approve(review)
    assert_response :ok
    rules = CohortEmailScheduleRevision.active.sole.schedule_snapshot.fetch("entries").sole.fetch("rules")
    assert_equal [ [ "great_start", false ] ], rules.fetch("variants").map { |variant| variant.values_at("key", "enabled") }
  end

  test "the estimate and preview judge released lessons on the send date, as dispatch will" do
    travel_to Time.utc(2027, 3, 10, 12) do
      mod = @cohort.curriculum.modules.create!(name: "Foundations", position: 0, day_offset: 0, schedule_days: "daily")
      @cohort.update!(content_defaults: { mod.id.to_s => { "assigned" => true, "unlocked" => true } })
      lesson = mod.all_lessons.create!(title: "Later", release_day: 5, position: 1, published: true, required: false)
      block = lesson.content_blocks.create!(block_type: :text, body: "Read the notes.")
      started = person("Riley", :student)
      [ @learner, started ].each do |learner|
        Enrollment.find_or_create_by!(cohort: @cohort, user: learner) { |enrollment| enrollment.status = :active }
          .module_assignments.find_or_create_by!(curriculum_module: mod) { |record| record.unlocked = true }
      end
      Progress.create!(user: started, enrollment: Enrollment.find_by!(user: started), content_block: block, status: :in_progress)
      great_start = { "key" => "great_start", "progress_filter" => "started", "enabled" => true, "category" => "optional",
        "subject" => "Great start", "body" => "Keep going." }
      follow_up = lambda do |number, offset|
        version(number:, body: "Need help getting started?", rules: { "variants" => [ great_start ],
          "trigger" => { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => offset } })
      end

      # Three days after the start, before the first lesson opens: only the learner with work gets mail.
      adopt(read, id: follow_up.call(2, 3).id)
      assert_response :ok
      entry = payload.fetch("entries").sole
      assert_equal "2027-03-18", entry.fetch("date")
      assert_equal({ "students" => 1, "pending_students" => 0, "staff" => 0 }, entry.fetch("audience"))
      assert payload.fetch("validation_errors").empty?, payload.fetch("validation_errors").inspect
      assert_equal [ started.id ], preview_recipients.pluck("user_id")
      preview_for(@learner)
      assert_response :not_found
      assert_equal "not_eligible_for_email", payload.fetch("code")
      preview_for(started)
      assert_response :ok
      assert_equal "Great start", payload.fetch("subject")

      # Five days after the start the lesson is open, so the learner without work gets access help.
      adopt(read, id: follow_up.call(3, 5).id)
      assert_response :ok
      assert_equal({ "students" => 2, "pending_students" => 0, "staff" => 0 }, payload.fetch("entries").sole.fetch("audience"))
      assert_equal [ @learner.id, started.id ].sort, preview_recipients.pluck("user_id").sort
      preview_for(@learner)
      assert_response :ok
      assert_equal "Welcome", payload.fetch("subject")
    end
  end

  test "an approved entry that loses its progress preview remains a changed entry" do
    approve(read)
    assert_response :ok
    invalid = version(number: 2, rules: {
      "audience" => check_in_audience,
      "progress_scope" => { "kind" => "phase", "phase_key" => "live" }
    })
    adopt(read, id: invalid.id)
    assert_response :ok
    assert_nil payload.dig("entries", 0, "audience")
    assert_equal "changed", payload.dig("changes", 0, "kind")
    assert_equal 2, payload.dig("changes", 0, "version")
    refute payload["can_approve"]

    @configuration.reload.update!(sequence_overrides: @configuration.sequence_overrides.merge("entries" => []))
    assert_equal "removed", read.dig("changes", 0, "kind")
  end

  test "changing a signer after review refuses approval and changing an unused role leaves approval valid" do
    next_version = version(number: 2, rules: { "signer_role_key" => "lead_instructor" })
    signer = CohortEmailRoleAssignment.create!(school: @school, cohort: @cohort, role_key: "lead_instructor",
      staff_user: @instructor, title_override: "Coach")
    adopt(read, id: next_version.id)
    assert_response :ok
    review = payload
    signer.update!(title_override: "Lead coach")
    assert_no_difference "CohortEmailScheduleRevision.count" do
      approve(review)
    end
    assert_response :conflict
    assert_equal "draft_changed", payload["code"]

    approve(read)
    assert_response :ok
    CohortEmailRoleAssignment.create!(school: @school, cohort: @cohort, role_key: "program_lead", staff_user: @instructor)
    assert read.dig("last_approval", "active")

    occurrence = fixed_occurrence
    attempt = attempted_delivery(occurrence, "held", replay_body: '{"example":"old signer"}')
    signer.update!(title_override: "Senior coach")
    approve(read)
    assert_response :ok
    assert_equal "review_required", attempt.reload.state
    assert_nil attempt.replay_body
  end

  test "an explicit field fallback permits an unmapped role when the email has a different authorized signer" do
    next_version = version(number: 2, body: "Welcome from {lead_instructor_name}",
      rules: { "fields" => { "lead_instructor_name" => "the teaching team" } })
    adopt(read, id: next_version.id)
    assert_response :ok
    assert_empty payload["validation_errors"]
    approve(payload)
    assert_response :ok
  end

  test "missing signers and field values block approval" do
    missing = version(number: 2, rules: { "signer_role_key" => "lead_instructor" }, body: "{resource.guide.link}")
    adopt(read, id: missing.id)
    assert_response :ok
    assert_includes payload.fetch("validation_errors").pluck("code"), "unmapped_signer"
    assert_includes payload.fetch("validation_errors").pluck("code"), "unresolved_field"
    assert_no_difference "CohortEmailScheduleRevision.count" do
      approve(payload)
    end
    assert_response :unprocessable_entity
    assert_equal "schedule_invalid", payload["code"]
  end

  test "outside resolution survives fresh approval and prevents fan-out for exactly that occurrence" do
    travel_to Time.utc(2027, 3, 10, 12) do
      add_entry("reminder", version(key: "reminder"))
      approve(read)
      assert_response :ok
      occurrence = fixed_occurrence
      unrelated = fixed_occurrence("reminder")
      stale_occurrence = CohortEmailOccurrence.find(occurrence.id)
      occurrence.update!(message_snapshot: occurrence.schedule_revision.schedule_snapshot.fetch("entries").find { |entry| entry["sequence_entry_key"] == "welcome" })
      queued = delivery(occurrence, recipient: @learner)
      authorized = attempted_delivery(occurrence, "authorized", replay_body: '{"to":"synthetic@example.test"}')
      accepted = attempted_delivery(occurrence, "accepted")
      private_skip = delivery(occurrence, recipient: person("Private", :student), state: "skipped", reason_code: "not_eligible_for_email")
      other = delivery(unrelated, recipient: @learner)

      request_as(@admin) do |headers|
        patch "/api/v1/cohorts/#{@cohort.id}", headers:, params: { course_delivery: "guided" }, as: :json
      end
      assert_response :ok
      issue = CohortEmailAttentionItem.open.where(occurrence_id: occurrence.id, recipient_delivery_id: nil).sole
      request_as(@admin) do |headers|
        post "/api/v1/cohorts/#{@cohort.id}/email_attention_items/#{issue.id}/resolve",
          headers:, params: { resolution_code: "resolved_separately" }, as: :json
      end
      assert_response :ok
      OpenapiContract.validate_request!(request)
      approve(read)
      assert_response :ok
      assert_equal "cancelled", occurrence.reload.state
      assert_equal [ "authorized", "resolved_separately", 1 ], authorized.reload.values_at(:state, :reason_code, :attempt_number)
      assert_equal "accepted", accepted.reload.state
      assert_equal [ "skipped", "not_eligible_for_email" ], private_skip.reload.values_at(:state, :reason_code)
      assert_equal [ "cancelled", "resolved_separately" ], queued.reload.values_at(:state, :reason_code)
      assert_equal "planned", other.reload.state
      assert_equal "planned", unrelated.reload.state
      key_ring = CohortEmails::RecipientKey.new({ current: "v1", keys: { v1: "ab" * 32 } }.to_json)
      newcomer = person("New learner", :student)
      assert_no_difference "CohortEmailRecipientDelivery.count" do
        assert_nil CohortEmailRecipientDelivery.create_or_find_planned!(occurrence: stale_occurrence, recipient_user: newcomer, key_ring:)
      end
      assert_equal "planned", CohortEmailRecipientDelivery.create_or_find_planned!(
        occurrence: unrelated, recipient_user: newcomer, key_ring:).state
      request_as(@admin) { |headers| get "/api/v1/cohorts/#{@cohort.id}/email_deliveries", headers: }
      assert_response :ok
      assert_includes payload.fetch("deliveries").pluck("reason_label"), "An admin handled this email separately."
    end
  end

  test "fresh approval leaves a retired definite lifecycle retry actionable for replacement" do
    travel_to Time.utc(2027, 3, 10, 12) do
      approve(read)
      assert_response :ok
      occurrence = fixed_occurrence
      queued = delivery(occurrence, recipient: @learner)
      retired = attempted_delivery(occurrence, "held", replay_body: "{}", attempt_required_logistics: true)

      request_as(@admin) do |headers|
        patch "/api/v1/cohorts/#{@cohort.id}", headers:, params: { course_delivery: "guided" }, as: :json
      end
      assert_response :ok
      approve(read)
      assert_response :ok
      assert_equal "planned", queued.reload.state
      assert_equal [ "failed", "reapproval_required", nil ], retired.reload.values_at(:state, :reason_code, :replay_body)
      assert_empty CohortEmailAttentionItem.open.where(cohort: @cohort, reason_code: "reapproval_required")
      issue = CohortEmailAttentionItem.open.where(recipient_delivery_id: retired.id).sole
      request_as(@admin) { |headers| get "/api/v1/cohorts/#{@cohort.id}/email_attention_items", headers: }
      assert_response :ok
      action = payload.fetch("items").find { |item| item["id"] == issue.id }
      assert_equal [ "required_mail_failed", false, true, true ], action.values_at(
        "reason_code", "can_reapprove", "can_resolve_separately", "can_record_replacement")
      request_as(@admin) do |headers|
        post "/api/v1/cohorts/#{@cohort.id}/email_attention_items/#{issue.id}/resolve",
          headers:, params: { resolution_code: "replaced_with_one_off", outcome_version: action.fetch("outcome_version") }, as: :json
      end
      assert_response :ok
      assert_equal "replaced_with_one_off", issue.reload.resolution_code
      assert_equal 1, retired.reload.attempt_number
    end
  end

  test "fresh approval after unarchive reopens only future never-attempted archive cancellations" do
    travel_to Time.utc(2027, 3, 10, 12) do
      approve(read)
      assert_response :ok
      occurrence = fixed_occurrence
      queued = delivery(occurrence, recipient: @learner)
      attempted = attempted_delivery(occurrence, "planned")
      outside = delivery(occurrence, recipient: person("Outside", :student), state: "cancelled", reason_code: "resolved_separately")
      %w[archived active].each do |status|
        request_as(@admin) { |headers| patch "/api/v1/cohorts/#{@cohort.id}", headers:, params: { status: }, as: :json }
        assert_response :ok
        assert_equal [ "cancelled", "cohort_archived" ], queued.reload.values_at(:state, :reason_code)
      end
      approve(read)
      assert_response :ok
      assert_equal [ "planned", nil, nil ], queued.reload.values_at(:state, :reason_code, :settled_at)
      assert_equal [ "cancelled", "cohort_archived" ], attempted.reload.values_at(:state, :reason_code)
      assert_equal [ "cancelled", "resolved_separately" ], outside.reload.values_at(:state, :reason_code)
    end
  end

  test "first-open access help warnings appear on the timeline without blocking approval" do
    @cohort.update!(course_delivery: :self_paced)
    help_template = version(
      key: "first-open-help",
      number: 1,
      body: "Sign in here: {sign_in_link}",
      rules: {
        "trigger" => { "kind" => "personal_start", "event" => "first_course_open", "offset_days" => 2 },
        "validity" => { "kind" => "first_eligible_day" },
        "audience" => { "students" => true, "staff" => false, "include_pending_students" => false }
      }
    )
    @configuration.update!(sequence_overrides: {
      "mode" => "custom",
      "entries" => [ { "key" => "help", "template_key" => help_template.template_key, "template_version_id" => help_template.id, "variant_overrides" => {} } ],
      "omitted_keys" => []
    })

    review = read
    assert_response :ok
    assert_empty review.fetch("validation_errors")
    assert_equal true, review.fetch("can_approve")
    warning = review.fetch("entries").sole.fetch("warnings").sole
    assert_equal "first_open_access_help", warning.fetch("code")
    assert_includes warning.fetch("message"), "Learners who never open the course"

    approve(review)
    assert_response :ok
    OpenapiContract.validate_request!(request)
    assert_equal true, payload.dig("last_approval", "active")
  end

  private

  def add_entry(key, template)
    configuration = @configuration.reload.sequence_overrides.deep_dup
    configuration.fetch("entries") << { "key" => key, "template_key" => key, "template_version_id" => template.id, "variant_overrides" => {} }
    @configuration.update!(sequence_overrides: configuration)
  end

  def fixed_occurrence(key = "welcome")
    revision = CohortEmailScheduleRevision.active.sole
    entry = revision.schedule_snapshot.fetch("entries").find { |candidate| candidate["sequence_entry_key"] == key }
    CohortEmailOccurrence.create!(school: @school, cohort: @cohort, schedule_revision: revision,
      template_version_id: entry.fetch("template_version_id"), template_key: key, sequence_entry_key: key,
      occurrence_key: "entry:#{key}", source_kind: "fixed_schedule", source_key: key,
      activation_version: revision.activation_version, state: "active", anchor_date: entry.fetch("target_date"),
      scheduled_at: Time.utc(2027, 3, 14, 10), expires_at: Time.utc(2027, 3, 23, 5),
      initial_fanout_last_enrollment_id: 12, initial_fanout_completed_at: Time.current, staff_fanout_completed_at: Time.current)
  end

  def delivery(occurrence, recipient:, **attributes)
    tick = Time.utc(2027, 3, 15, 14)
    CohortEmailRecipientDelivery.create!(school: @school, occurrence:, recipient_user: recipient,
      recipient_key: "v1:#{SecureRandom.hex(32)}", state: "planned", next_eligible_at: tick,
      resolved_cutoff_at: occurrence.expires_at, dispatch_timing: { "send_zone" => recipient.time_zone || @school.time_zone,
        "local_target_date" => "2027-03-15", "first_eligible_utc_at" => tick }, **attributes)
  end

  def attempted_delivery(occurrence, state, **attributes)
    delivery(occurrence, recipient: person("#{state}-#{SecureRandom.hex(4)}", :student), state:, attempt_token: SecureRandom.uuid, attempt_number: 1,
      first_attempted_at: Time.current, replay_deadline_at: 23.hours.from_now, variant_key: "default",
      ever_ambiguous: state == "retryable_uncertain", **attributes)
  end

  def check_in_audience
    CohortEmails::TemplateRules::DEFAULTS.fetch("audience").merge("progress_filter" => "not_started")
  end

  def bind_session(starts_at:)
    session = @cohort.office_hours.create!(school_id: @school.id, title: "Class session", starts_at:,
      ends_at: starts_at + 1.hour, event_kind: :live_class, timezone: @school.time_zone, meeting_url: "https://example.test/join")
    bindings = @configuration.phase_bindings.deep_dup
    bindings.fetch("live")["session_office_hour_id"] = session.id
    @configuration.update!(phase_bindings: bindings)
  end

  def cohort(school)
    curriculum = Curriculum.create!(school_id: school.id, name: "Evening curriculum")
    Cohort.create!(school_id: school.id, curriculum: curriculum, name: "Evening cohort",
      start_date: Date.new(2027, 3, 15), end_date: Date.new(2027, 3, 22), status: :active)
  end

  def person(name, role)
    identity = "#{name.parameterize}-timeline"
    User.create!(clerk_id: identity, email: "#{identity}@example.test", role: role, first_name: name).tap do |user|
      @school.school_memberships.create!(user: user, role: role, state: :active)
    end
  end

  def version(key: "welcome", number: 1, body: "Welcome {first_name}", rules: {})
    CohortEmailTemplateVersion.create!(school: @school, template_key: key, version: number, name: key.humanize, subject: "Welcome", body: body,
      rules: { "trigger" => { "kind" => "date_offset", "anchor" => "phase_start", "phase_key" => "live", "offset_days" => 0 },
        "validity" => { "kind" => "date_offset", "anchor" => "phase_end", "phase_key" => "live", "offset_days" => 0 } }.merge(rules))
  end

  def request_as(user)
    ClerkAuth.stub(:verify, { "sub" => user.clerk_id, "email" => user.email }) do
      yield({ "Authorization" => "Bearer test_token", "X-School-Slug" => @school.slug })
    end
  end

  def read(user: @admin, cohort: @cohort)
    request_as(user) { |headers| get "/api/v1/cohorts/#{cohort.id}/email_timeline", headers: headers }
    payload
  end

  def preview_timing(recipient)
    request_as(@admin) do |headers|
      post "/api/v1/cohorts/#{@cohort.id}/email_preview", headers: headers,
        params: { entry_key: "welcome", recipient_user_id: recipient.id }, as: :json
    end
    assert_response :ok
  end

  def preview_recipients
    request_as(@admin) { |headers| get "/api/v1/cohorts/#{@cohort.id}/email_preview", headers: headers, params: { entry_key: "welcome" } }
    assert_response :ok
    payload.fetch("recipients")
  end

  def preview_for(recipient)
    request_as(@admin) do |headers|
      post "/api/v1/cohorts/#{@cohort.id}/email_preview", headers: headers,
        params: { entry_key: "welcome", recipient_user_id: recipient.id }, as: :json
    end
  end

  def approve(review, user: @admin, cohort: @cohort, **additional)
    request_as(user) do |headers|
      post "/api/v1/cohorts/#{cohort.id}/email_schedule/approve", headers: headers,
        params: review.slice("activation_version", "draft_fingerprint").merge(additional), as: :json
    end
  end

  def adopt(review, id:, user: @admin, cohort: @cohort)
    request_as(user) do |headers|
      patch "/api/v1/cohorts/#{cohort.id}/email_schedule/template", headers: headers,
        params: review.slice("activation_version", "draft_fingerprint").merge(entry_key: "welcome", template_version_id: id), as: :json
    end
  end

  def payload = response.parsed_body
end
