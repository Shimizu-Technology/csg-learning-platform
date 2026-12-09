require "test_helper"
require "minitest/mock"
require_relative "../support/query_counter"

class CohortEmailDeliveriesTest < ActionDispatch::IntegrationTest
  include QueryCounter

  setup do
    @old_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    CsgSchoolBootstrap.new(apply: true).run
    @school = School.create!(name: "North School", slug: "north-school", time_zone: "America/Chicago")
    @other = School.create!(name: "West School", slug: "west-school", time_zone: "America/Denver")
    ENV["ACTIVE_SCHOOL_SLUGS"] = [ @school.slug, @other.slug ].join(",")
    @setting = SchoolSetting.create!(school_id: @school.id, features: { "cohort_emails" => true })
    SchoolSetting.create!(school_id: @other.id, features: { "cohort_emails" => true })
    @cohort = cohort(@school)
    @outside = cohort(@other)
    @admin = person("Casey", :admin)
    @other_admin = person("Taylor", :admin, school: @other)
    @occurrence = occurrence(@cohort)
  end

  teardown { ENV["ACTIVE_SCHOOL_SLUGS"] = @old_slugs }

  test "returns the accepted receipt and frozen schedule without leaking storage fields" do
    recipient = person("Jordan", :student)
    delivery(recipient:, state: "accepted", variant_key: "welcome_back", first_attempted_at: planned_time + 1.minute,
      settled_at: planned_time + 2.minutes, replay_deadline_at: planned_time + 1.hour, provider_id: "internal-receipt")
    delivery(occ: occurrence(cohort(@school)), recipient: person("Same school other class", :student))
    delivery(occ: occurrence(@outside), recipient: person("Other school learner", :student, school: @other))

    page = read
    assert_response :ok
    assert_equal "private, no-store", response.headers["Cache-Control"]
    row = page.fetch("deliveries").sole
    assert_equal({ "name" => "Jordan", "email" => recipient.email }, row.fetch("recipient"))
    assert_equal "welcome_back", row.fetch("variant_key")
    assert_nil row.fetch("variant_label")
    assert_nil row.fetch("email_name")
    assert_equal "fixed_schedule", row.fetch("source_kind")
    assert_equal "welcome", row.fetch("template_key")
    assert_equal "schedule:welcome", row.fetch("occurrence_key")
    assert_equal "accepted", row.fetch("state")
    assert_equal "The email provider accepted the message for delivery.", row.fetch("reason_label")
    assert_equal planned_time, Time.iso8601(row.fetch("scheduled_at"))
    assert_equal planned_time + 1.minute, Time.iso8601(row.fetch("attempted_at"))
    assert_equal planned_time + 2.minutes, Time.iso8601(row.fetch("accepted_at"))
    assert_nil page["next_cursor"]
    refute_includes response.body, "internal-receipt"
    assert_nil row.fetch("provider_feedback")
  end

  test "requires a selected school admin, including for archived cohorts" do
    instructor = person("Morgan", :instructor)
    CohortInstructorAssignment.create!(cohort: @cohort, user: instructor)
    read(user: instructor)
    assert_response :forbidden
    instructor.update!(role: :admin)
    read(user: instructor)
    assert_response :forbidden
    read(user: @other_admin, school: @other)
    assert_response :not_found
    read(user: @other_admin)
    assert_response :forbidden
    read(cohort: @outside)
    assert_response :not_found

    @cohort.update!(status: :archived)
    assert_empty read.fetch("deliveries")
    assert_response :ok
  end

  test "requires authentication and reports throttling and unavailable history storage" do
    get "/api/v1/cohorts/#{@cohort.id}/email_deliveries", headers: { "X-School-Slug" => @school.slug }
    assert_response :unauthorized

    CohortEmailRecipientDelivery.stub(:table_exists?, false) do
      read
      assert_response :service_unavailable
    end

    policy = ApiRateLimits::AUTHENTICATED.fetch(:all)
    ApiRateLimits::STORE.write("rate-limit:authenticated-api:all:#{@admin.id}", policy.fetch(:to), expires_in: policy.fetch(:within))
    read
    assert_response :too_many_requests
    assert_equal policy.fetch(:within).to_i.to_s, response.headers["Retry-After"]
  end

  test "keeps read-only history after disable and hides default-off and legacy history" do
    delivery
    before = read
    @setting.update!(features: { "cohort_emails" => false })
    assert_equal 1, @setting.reload.cohort_email_activation_version
    assert_no_changes -> { CohortEmailRecipientDelivery.order(:id).pluck(:id, :state, :updated_at) } do
      assert_equal before, read
      assert_response :ok
    end

    @setting.update_columns(features: {}, cohort_email_activation_version: 0)
    read
    assert_response :forbidden
    @setting.update_columns(features: { "cohort_emails" => false })
    read
    assert_response :forbidden
    @setting.update_columns(features: { "cohort_emails" => true })
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    read(school: nil)
    assert_response :forbidden
  end

  test "explains school holds and attempts whose acceptance could not be confirmed" do
    holds = {
      "email_budget" => "The school reached its daily email limit.",
      "push_budget" => "The school reached its daily push notification limit.",
      "announcement_budget" => "The school reached its daily announcement limit.",
      "complaint_rate" => "Too many recipients marked the school's email as spam.",
      "bounce_rate" => "Too many of the school's emails bounced."
    }
    unconfirmed_attempts = {
      "replay_deadline_expired" => "The retry deadline passed.",
      "timeout_quarantined" => "Acceptance is unconfirmed and retries have stopped.",
      "reapproval_after_ambiguous_attempt" => "The schedule changed before acceptance could be confirmed. Retries have stopped."
    }
    holds.each_key { |code| delivery(state: "skipped", reason_code: code) }
    unconfirmed_attempts.each_key { |code| delivery(state: "uncertain", reason_code: code) }

    rows = read.fetch("deliveries")
    assert_response :ok
    assert_equal unconfirmed_attempts.values.reverse + holds.values.reverse, rows.pluck("reason_label")
    (holds.keys + unconfirmed_attempts.keys).each { |code| refute_includes response.body, code }
    refute_includes response.body, "reason_code"
  end

  test "uses neutral private reasons and the anonymous row allowlist" do
    delivery(state: "skipped", reason_code: "not_eligible_for_email")
    delivery(state: "uncertain", reason_code: "not_eligible_for_email")
    delivery(state: "accepted").update_columns(scrubbed: true, dispatch_timing: {}, created_at: nil, updated_at: nil)
    rows = read.fetch("deliveries")
    assert_response :ok
    anonymous, *private_rows = rows
    assert_equal({ "state" => "accepted", "scrubbed" => true }, anonymous)
    assert_equal [ "Not eligible for email" ], private_rows.pluck("reason_label").uniq
    refute_includes response.body, "not_eligible_for_email"
  end

  test "paginates tied timestamps without duplication or drift from newer inserts" do
    4.times { |index| delivery(recipient: person("Learner #{index}", :student)) }
    first = read(limit: 2)
    assert_equal [ "Learner 3", "Learner 2" ], first.fetch("deliveries").map { |row| row.dig("recipient", "name") }
    cursor = first.fetch("next_cursor")
    assert cursor.present?
    delivery(recipient: person("New arrival", :student))
    second = read(cursor:, limit: 2)
    assert_equal [ "Learner 1", "Learner 0" ], second.fetch("deliveries").map { |row| row.dig("recipient", "name") }
    assert_nil second["next_cursor"]

    read(cohort: cohort(@school), cursor:)
    assert_response :bad_request
    read(cursor: "invalid")
    assert_response :bad_request
    read(limit: 0)
    assert_response :bad_request
    50.times { delivery }
    bounded = read(limit: 999)
    assert_equal 50, bounded.fetch("deliveries").size
    assert bounded.fetch("next_cursor").present?
  end

  test "full request SQL count stays bounded from two to twenty-five rows" do
    2.times { |index| with_feedback(index) }
    read
    small = count_queries { read }
    (2...25).each { |index| with_feedback(index) }
    large = count_queries { read }
    assert_response :ok
    assert_equal 25, response.parsed_body.fetch("deliveries").size
    assert_equal small, large
    assert_operator large, :<=, 12
  end

  test "feedback is read only, requires an attributed address and school, and prefers complaint" do
    recipient = person("Fictional Learner", :student)
    delivery(recipient:, state: "accepted", provider_id: "test-feedback")
    PendingSchoolMailAcceptance.enqueue!(@other.id, recipient.email, "test-feedback")
    feedback_event("test-feedback", recipient.email, "email.bounced")
    feedback_event("test-feedback", "wrong-address@example.test", "email.complained")

    assert_nil read.fetch("deliveries").sole.fetch("provider_feedback")
    PendingSchoolMailAcceptance.where(provider_id: "test-feedback").delete_all
    PendingSchoolMailAcceptance.enqueue!(@school.id, recipient.email, "test-feedback")
    assert_equal "bounced", read.fetch("deliveries").sole.fetch("provider_feedback")

    feedback_event("test-feedback", recipient.email, "email.complained")
    assert_no_changes -> { ResendMailEvent.order(:id).pluck(:id, :created_at, :reputation_checked_at) } do
      assert_equal "complained", read.fetch("deliveries").sole.fetch("provider_feedback")
      assert_response :ok
    end
    refute_includes response.body, "test-feedback"
  end

  test "names each email from its approved copy and labels the variant by its progress condition" do
    manual = CohortEmailOccurrence.create!(school_id: @school.id, cohort: @cohort, template_key: SecureRandom.uuid,
      occurrence_key: "manual:#{SecureRandom.uuid}", source_key: "manual", source_kind: "manual", sequence_entry_key: "check-in",
      activation_version: 0, state: "active", message_snapshot: { "name" => "Progress check-in now", "rules" => { "variants" => [
        { "key" => "great_start", "progress_filter" => "started" }, { "key" => SecureRandom.uuid, "progress_filter" => "not_started" }
      ] } })
    not_started_key = manual.message_snapshot.dig("rules", "variants", 1, "key")
    delivery(occ: manual, recipient: person("Started", :student), variant_key: "great_start")
    delivery(occ: manual, recipient: person("Waiting", :student), variant_key: not_started_key, state: "skipped",
      reason_code: "not_eligible_for_email")
    delivery(occ: manual, recipient: person("Unknown variant", :student), variant_key: "retired")
    delivery(occ: manual)
    rows = read.fetch("deliveries")
    assert_response :ok
    # Newest first: no variant, a variant the copy no longer names, then the two named conditions.
    assert_equal [ [ nil, nil ], [ "retired", nil ], [ not_started_key, "Hasn’t started" ], [ "great_start", "Already started" ] ],
      rows.map { |row| row.values_at("variant_key", "variant_label") }
    assert_equal [ [ "Progress check-in now", "manual" ] ], rows.map { |row| row.values_at("email_name", "source_kind") }.uniq
  end

  private

  def with_feedback(index)
    recipient = person("Learner #{index}", :student)
    provider_id = "query-#{index}"
    delivery(recipient:, state: "accepted", provider_id:)
    SchoolMailDelivery.record_acceptance(@school.id, recipient.email, provider_id)
    feedback_event(provider_id, recipient.email, "email.bounced")
  end

  def feedback_event(provider_id, address, kind)
    ResendMailEvent.create!(webhook_id: SecureRandom.uuid, provider_id:, kind:,
      recipient_digest: SchoolMailDelivery.recipient_digest(address), suppress: true)
  end

  def cohort(school)
    curriculum = Curriculum.create!(school_id: school.id, name: "Synthetic curriculum")
    Cohort.create!(school_id: school.id, curriculum:, name: "Synthetic cohort", start_date: Date.new(2027, 3, 15), end_date: Date.new(2027, 3, 22), status: :active)
  end

  def occurrence(cohort)
    CohortEmailOccurrence.create!(school_id: cohort.school_id, cohort:, template_key: "welcome", occurrence_key: "schedule:welcome",
      source_key: "welcome", source_kind: "fixed_schedule", sequence_entry_key: "welcome", activation_version: 0, state: "planned")
  end

  def person(name, role, school: @school)
    identity = "#{name.parameterize}-history"
    User.create!(clerk_id: identity, email: "#{identity}@example.test", role:, first_name: name).tap do |user|
      school.school_memberships.create!(user:, role:, state: :active)
    end
  end

  def planned_time = Time.utc(2027, 3, 15, 14)

  def delivery(occ: @occurrence, recipient: nil, **attributes)
    CohortEmailRecipientDelivery.create!({ school_id: occ.school_id, occurrence: occ, recipient_user: recipient,
      recipient_key: SecureRandom.hex(16), dispatch_timing: { "first_eligible_utc_at" => planned_time.iso8601 },
      created_at: planned_time, updated_at: planned_time, state: "planned" }.merge(attributes))
  end

  def read(cohort: @cohort, user: @admin, school: @school, **params)
    headers = { "Authorization" => "Bearer test_token" }
    headers["X-School-Slug"] = school.slug if school
    ClerkAuth.stub(:verify, { "sub" => user.clerk_id, "email" => user.email }) do
      get "/api/v1/cohorts/#{cohort.id}/email_deliveries", headers:, params:
    end
    response.parsed_body
  end
end
