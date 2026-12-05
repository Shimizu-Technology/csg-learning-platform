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

  private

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
