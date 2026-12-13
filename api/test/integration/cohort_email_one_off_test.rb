require "test_helper"
require "minitest/mock"
require_relative "../support/row_lock_race_helpers"

# A school admin previews and confirms a one-off email to a cohort outside the
# approved schedule. Each person in the audience gets their own copy at the
# next eligible hourly tick, and authority is rechecked before every send.
class CohortEmailOneOffTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup
  include RowLockRaceHelpers

  KEY_ENV = CohortEmails::RecipientKey::ENV_NAME
  ENV_KEYS = [ "ACTIVE_SCHOOL_SLUGS", "PUBLIC_FRONTEND_URL", "RESEND_FROM_EMAIL", "SCHOOL_SEND_BUDGETS", KEY_ENV ].freeze
  NOW = Time.utc(2027, 3, 15, 8, 30) # a Monday, before the 09:00-12:00 UTC window
  TICK = Time.utc(2027, 3, 15, 9)
  START = Date.new(2027, 3, 15)
  WINDOW = { "weekdays" => CohortEmails::TemplateRules::WEEKDAYS, "start_minute" => 540, "end_minute" => 720 }.freeze
  EMAIL_WRITE = /\b(?:INSERT\s+INTO|UPDATE|DELETE\s+FROM)\s+"?cohort_email_/i
  RACE_LOCK_TIMEOUT = "5s".freeze

  # With prepared statements off (the transaction-pooler CI mode), binds arrive as literals.
  # Both forms compare equal once every bind or integer literal reads "?".
  def self.binds(sql) = sql.gsub(/\$\d+|(?<=[=(,\s])\d+(?=[),\s]|\z)/, "?")

  setup do
    @threads, @users, @schools = [], [], []
    @elapsed = 0
    @prefix = "one-off-#{SecureRandom.hex(4)}"
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    ENV["PUBLIC_FRONTEND_URL"] = "https://learn.example.test"
    ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
    ENV[KEY_ENV] = { current: "k1", keys: { k1: "cd" * 32 } }.to_json
    ENV.delete("SCHOOL_SEND_BUDGETS")
    @created_csg = School.create!(id: School::CSG_ID, name: School::CSG_NAME, slug: School::CSG_SLUG, time_zone: "UTC") unless School.csg
    @school = school("North")
    @other = school("West")
    @setting = SchoolSetting.find_by!(school_id: @school.id)
    @curriculum = Curriculum.create!(school_id: @school.id, name: "Synthetic course")
    @cohort = Cohort.create!(school_id: @school.id, curriculum: @curriculum, name: "Synthetic cohort", start_date: START,
      end_date: START + 30, status: :active)
    @admin = person("Avery-Admin", @school, :admin)
    @backup = person("Blake-Backup", @school, :admin)
    @instructor = person("Indy-Instructor", @school, :instructor)
    CohortInstructorAssignment.create!(cohort: @cohort, user: @instructor)
    CohortEmailConfiguration.create!(school: @school, cohort: @cohort, send_window_override: WINDOW)
    @mapping = CohortEmailRoleAssignment.create!(school: @school, cohort: @cohort, role_key: "program_lead", staff_user: @admin)
    CohortEmailRoleAssignment.create!(school: @school, cohort: @cohort, role_key: "lead_instructor", staff_user: @instructor)
  end

  teardown do
    finish_test_threads(@threads)
    ResendMailEvent.where(provider_id: "earlier-#{@prefix}").delete_all
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] } if @original_env
    @schools.each do |school|
      cohort_ids = Cohort.where(school_id: school.id).ids
      Notification.where(school_id: school.id).delete_all
      [
        CohortEmailAttentionItem, CohortEmailRecipientDelivery, CohortEmailOccurrence, CohortEmailScheduleRevision,
        CohortEmailDispatchControl, CohortEmailRoleAssignment, CohortEmailConfiguration, CohortEmailTriggerEvent,
        CohortEmailTemplateVersion, PendingSchoolMailAcceptance, SchoolMailDelivery, SchoolSendHold, CohortInstructorAssignment,
        Enrollment, CalendarSubscription, SchoolAuditEvent, SchoolSetting
      ].each { |model| model.where(school_id: school.id).delete_all }
      ActivityEvent.where(cohort_id: cohort_ids).delete_all
      SchoolMembership.where(school_id: school.id).delete_all
      Cohort.where(id: cohort_ids).delete_all
      Curriculum.where(school_id: school.id).delete_all
    end
    DataDeletionRequest.where(user_id: @users.map(&:id)).delete_all
    DataDeletionRequest.where(resolved_by_id: @users.map(&:id)).delete_all
    delete_test_users(*@users)
    @schools.each(&:delete)
    if @created_csg
      SchoolAuditEvent.where(school_id: @created_csg.id).delete_all
      @created_csg.delete
    end
    NonTransactionalTestCleanup.clean_delivery_signals!
  end

  test "an admin previews and confirms once, a repeat reuses the occasion, and each person gets one copy at the next tick" do
    learners = %w[Ada Grace].map { |name| learner(name) }
    request_id = SecureRandom.uuid
    travel_to(NOW) do
      options = index(@admin)
      assert_response :ok
      assert_equal [ [ "school", "School", "North School" ], [ "program_lead", "Program lead", @admin.full_name ] ],
        options.fetch("signers").map { |signer| signer.values_at("role_key", "label", "name") }
      assert_equal({ "students" => 2, "staff" => 3 }, options.fetch("audience"))
      assert_empty options.fetch("one_offs")

      preview = preview(@admin, draft)
      assert_response :ok
      OpenapiContract.validate_request!(request)
      assert_equal "Room change for Synthetic cohort", preview.dig("preview", "subject")
      assert_includes preview.dig("preview", "body"), "Hello Sample Learner"
      assert_equal [ @admin.full_name, "program_lead" ], [ preview.dig("preview", "signature", "name"), preview.dig("preview", "signer", "role_key") ]
      assert_equal({ "students" => 2, "staff" => 0 }, preview.fetch("audience"))

      confirm(@admin, draft, request_id, preview.fetch("preview_digest"))
      assert_response :created
      OpenapiContract.validate_request!(request)
      assert_equal false, payload.fetch("replayed")
      first = payload.fetch("one_off")
      assert_equal({ "queued" => 2, "sent" => 0, "needs_review" => 0, "not_sent" => 0 }, first.fetch("counts"))

      confirm(@admin, draft, request_id, preview.fetch("preview_digest"))
      assert_response :ok
      assert_equal [ true, first.fetch("id") ], [ payload.fetch("replayed"), payload.dig("one_off", "id") ]

      # The same request id with another signer is another email, not a retry.
      confirm(@admin, draft(signer_role_key: "school"), request_id, preview.fetch("preview_digest"))
      assert_equal [ 409, "request_reused" ], [ response.status, payload.fetch("code") ]
    end

    occurrence = one_off
    assert_equal [ "manual", "_ad_hoc", "one_off:#{request_id}", nil, nil, nil, @admin.id, "active" ],
      occurrence.values_at(:source_kind, :template_key, :occurrence_key, :schedule_revision_id, :template_version_id,
        :sequence_entry_key, :created_by_id, :state)
    rows = deliveries(occurrence)
    assert_equal learners.map(&:id).sort, rows.map(&:recipient_user_id)
    assert_equal [ [ "planned", TICK ] ], rows.map { |row| [ row.state, row.next_eligible_at ] }.uniq
    assert_equal 1, SchoolAuditEvent.where(school_id: @school.id, action: "cohort_email.one_off_confirmed").count

    sent = []
    dispatch(NOW + 20.minutes, sent, transport: refusing_transport)
    dispatch(TICK, sent)
    dispatch(TICK + 5.minutes, sent, transport: refusing_transport)
    assert_equal learners.map(&:email).sort, sent.pluck("to").sort
    assert_equal [ "Room change for Synthetic cohort" ], sent.pluck("subject").uniq
    assert sent.all? { |mail| mail.fetch("html").include?(@admin.full_name) }
    assert_includes sent.find { |mail| mail["to"] == learners.first.email }.fetch("html"), "Hello Ada"
    assert_equal %w[accepted], rows.map { |row| row.reload.state }.uniq

    travel_to(TICK + 10.minutes) { index(@admin) }
    assert_equal({ "queued" => 0, "sent" => 2, "needs_review" => 0, "not_sent" => 0 }, payload.fetch("one_offs").sole.fetch("counts"))

    # A new confirmation is a new, intentional occasion.
    travel_to(TICK + 15.minutes) do
      digest = preview(@admin, draft(signer_role_key: "school")).fetch("preview_digest")
      confirm(@admin, draft(signer_role_key: "school"), SecureRandom.uuid, digest)
    end
    assert_response :created
    assert_equal 2, CohortEmails::AdHocIntent.occurrences(CohortEmailOccurrence.where(school: @school)).count
  end

  test "instructors keep posting but cannot send, and only the school or the admin's own role can sign" do
    learner("Ada")
    travel_to(NOW) do
      index(@instructor)
      assert_response :forbidden
      preview(@instructor, draft(signer_role_key: "lead_instructor"))
      assert_response :forbidden
      confirm(@instructor, draft(signer_role_key: "lead_instructor"), SecureRandom.uuid, "x")
      assert_response :forbidden
      reconfirm(@instructor, 1, "lead_instructor")
      assert_response :forbidden

      other_admin = person("Olive-Other", @other, :admin)
      index(other_admin, school: @other)
      assert_response :not_found
      preview(other_admin, draft(signer_role_key: "school"), school: @other)
      assert_response :not_found
      confirm(other_admin, draft(signer_role_key: "school"), SecureRandom.uuid, "digest", school: @other)
      assert_response :not_found

      # Another person's role, an unmapped role and a malformed draft.
      preview(@admin, draft(signer_role_key: "lead_instructor"))
      assert_equal [ 422, "signer_unavailable" ], [ response.status, payload.fetch("code") ]
      preview(@backup, draft)
      assert_equal [ 422, "signer_unavailable" ], [ response.status, payload.fetch("code") ]
      preview(@admin, draft(subject: " "))
      assert_equal [ 422, "invalid_draft" ], [ response.status, payload.fetch("code") ]
      preview(@admin, draft(body: "Hello {last_name}"))
      assert_equal [ 422, "invalid_draft" ], [ response.status, payload.fetch("code") ]
      preview(@admin, draft(audience: { students: false, staff: false }))
      assert_equal [ 422, "invalid_draft" ], [ response.status, payload.fetch("code") ]
      preview(@admin, draft(body: "Join at https://meet.example.test/room today."))
      assert_equal [ 422, "unsafe_preview_link" ], [ response.status, payload.fetch("code") ]

      digest = preview(@admin, draft).fetch("preview_digest")
      confirm(@admin, draft(body: "Edited after the preview."), SecureRandom.uuid, digest)
      assert_equal [ 409, "preview_changed" ], [ response.status, payload.fetch("code") ]
      confirm(@admin, draft, SecureRandom.uuid, digest, activation_version: @setting.cohort_email_activation_version + 1)
      assert_equal [ 409, "activation_changed" ], [ response.status, payload.fetch("code") ]
      confirm(@admin, draft, "short", digest)
      assert_equal [ 422, "invalid_request" ], [ response.status, payload.fetch("code") ]
      staff_only = draft(audience: { students: false, staff: true })
      Enrollment.where(cohort: @cohort).delete_all
      confirm(@admin, draft, SecureRandom.uuid, digest)
      assert_equal [ 422, "no_recipients" ], [ response.status, payload.fetch("code") ]
      assert_equal 0, CohortEmailOccurrence.where(school: @school).count, "A refused confirmation leaves nothing behind"

      reused = SecureRandom.uuid
      staff_digest = preview(@admin, staff_only).fetch("preview_digest")
      confirm(@admin, staff_only, reused, staff_digest)
      assert_response :created
      confirm(@admin, draft(subject: "Something else", audience: { students: false, staff: true }), reused, staff_digest)
      assert_equal [ 409, "request_reused" ], [ response.status, payload.fetch("code") ]
      reconfirm(@admin, 0, "school")
      assert_response :not_found
    end
    assert_equal [ @admin.id, @backup.id, @instructor.id ].sort, deliveries(one_off).map(&:recipient_user_id)
  end

  test "sends wait for the quiet window and a pause, honor opt-out and suppression, and hold required mail" do
    learners = %w[Ada Grace Hedy Ida].map { |name| learner(name) }
    SchoolMembership.find_by!(school: @school, user: learners.first).update!(optional_cohort_email_enabled: false)
    suppressed = learners.second
    provider_id = "earlier-#{@prefix}"
    digest = SchoolMailDelivery.recipient_digest(suppressed.email)
    SchoolMailDelivery.create!(school: @school, provider_id:, recipient_digest: digest)
    ResendMailEvent.create!(webhook_id: SecureRandom.uuid, provider_id:, kind: "email.bounced", recipient_digest: digest, suppress: true)
    # Quiet from 09:00 to 09:30 on Mondays in the school's zone.
    @cohort.update!(settings: { "quiet_window" => { "days" => [ 1 ], "start_time" => "09:00", "end_time" => "09:30", "ends_next_day" => false } })
    travel_to(NOW) do
      queue(draft(category: "optional"))
      queue(draft(subject: "Required notice"))
    end
    optional, required = CohortEmails::AdHocIntent.occurrences(CohortEmailOccurrence.where(school: @school)).order(:id).to_a
    assert_equal [ Time.utc(2027, 3, 15, 10) ], deliveries(optional).map(&:next_eligible_at).uniq, "The quiet hour is skipped"

    pause(true)
    sent = []
    dispatch(Time.utc(2027, 3, 15, 10), sent, transport: refusing_transport)
    pause(false)
    SchoolSendHold.trip!(@school.id, "email_budget")
    dispatch(Time.utc(2027, 3, 15, 10, 5), sent, transport: refusing_transport)
    outcomes = ->(occurrence) { deliveries(occurrence).to_h { |row| [ row.recipient_user_id, row.values_at(:state, :reason_code) ] } }
    held = deliveries(required).reject { |row| row.recipient_user_id == suppressed.id }
    assert_equal [ [ "held", "email_budget" ] ], held.map { |row| row.values_at(:state, :reason_code) }.uniq
    assert_equal [ "failed", "suppressed" ], outcomes.call(required).fetch(suppressed.id), "A suppressed address fails before admission"
    suppressed_row = deliveries(required).find { |row| row.recipient_user_id == suppressed.id }
    assert_equal (held.map { |row| "required_mail_held:delivery:#{row.id}" } + [ "required_mail_suppressed:delivery:#{suppressed_row.id}" ]).sort,
      CohortEmailAttentionItem.open.where(cohort: @cohort).pluck(:dedupe_key).sort
    assert_equal [ "skipped" ], deliveries(optional).map(&:state).uniq, "Optional mail is not held for a later tick"

    SchoolSendHold.active.where(school_id: @school.id).update_all(released_at: Time.current)
    dispatch(Time.utc(2027, 3, 15, 11), sent)
    assert_equal (learners - [ suppressed ]).map(&:email).sort, sent.pluck("to").sort
    assert_equal [ "Required notice" ], sent.pluck("subject").uniq
    assert_equal %w[accepted], outcomes.call(required).except(suppressed.id).values.map(&:first).uniq
  end

  test "preview and queue exclude invalid addresses and existing optional opt-outs, and dispatch rechecks later opt-outs" do
    opted_out, late_opt_out, reader, invalid = %w[Ada Grace Lee Robin].map { |name| learner(name) }
    members = @school.school_memberships
    members.find_by!(user: opted_out).update!(optional_cohort_email_enabled: false)
    invalid.update_columns(email: "invalid-address")
    optional = draft(category: "optional")
    travel_to(NOW) do
      assert_equal({ "students" => 3, "staff" => 0 }, preview(@admin, draft).fetch("audience"))
      estimate = preview(@admin, optional)
      assert_equal({ "students" => 2, "staff" => 0 }, estimate.fetch("audience"))
      confirm(@admin, optional, SecureRandom.uuid, estimate.fetch("preview_digest"))
      assert_response :created
      assert_equal 2, payload.dig("one_off", "counts", "queued")
    end
    assert_equal [ late_opt_out.id, reader.id ].sort, deliveries(one_off).map(&:recipient_user_id)
    members.find_by!(user: late_opt_out).update!(optional_cohort_email_enabled: false)
    sent = []
    dispatch(TICK, sent)
    assert_equal [ reader.email ], sent.pluck("to")
    assert_includes sent.sole.fetch("html"), "Manage school email preferences"
    assert_equal [ "skipped", "optional_opt_out" ], deliveries(one_off).find { |row| row.recipient_user_id == late_opt_out.id }
      .values_at(:state, :reason_code)
  end

  test "a send window entirely covered by quiet hours is refused in both preview and confirmation" do
    learner("Ada")
    configuration = CohortEmailConfiguration.find_by!(cohort: @cohort)
    configuration.update!(send_window_override: { "weekdays" => [ "monday" ], "start_minute" => 540, "end_minute" => 600 })
    travel_to(NOW) do
      digest = preview(@admin, draft).fetch("preview_digest")
      @cohort.update!(settings: { "quiet_window" => { "days" => [ 1 ], "start_time" => "09:00", "end_time" => "10:00", "ends_next_day" => false } })
      preview(@admin, draft)
      assert_equal [ 422, "send_window_unavailable" ], [ response.status, payload.fetch("code") ]
      confirm(@admin, draft, SecureRandom.uuid, digest)
      assert_equal [ 422, "send_window_unavailable" ], [ response.status, payload.fetch("code") ]
    end
    assert_empty CohortEmailOccurrence.where(school: @school, cohort: @cohort)
  end

  test "reconfirmation does not record success after the only waiting delivery is cancelled" do
    learner("Ada")
    travel_to(NOW) { queue(draft) }
    occurrence = one_off
    @mapping.update!(title_override: "Dean")
    dispatch(TICK, [], transport: refusing_transport)
    row = deliveries(occurrence).sole
    assert_equal "review_required", row.state
    occurrence.update!(state: "review_required")
    alert = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: row.id)
    travel_to(TICK + 1.minute) do
      as(@backup) do |headers|
        post "/api/v1/cohorts/#{@cohort.id}/email_attention_items/#{alert.id}/resolve", headers:, as: :json,
          params: { resolution_code: "resolved_separately" }
      end
      assert_response :ok
      assert_equal "cancelled", row.reload.state
      assert_equal false, index(@backup).fetch("one_offs").sole.fetch("needs_confirmation")
      snapshot = occurrence.reload.message_snapshot
      reconfirm(@backup, occurrence.id, "school")
      assert_equal [ 422, "one_off_closed" ], [ response.status, payload.fetch("code") ]
      assert_equal snapshot, occurrence.reload.message_snapshot
      assert_empty SchoolAuditEvent.where(school_id: @school.id, action: "cohort_email.one_off_reconfirmed")
    end
  end

  test "original confirmation still replays after the signer changes, and an old retry settles without sending" do
    learner("Ada")
    learner("Grace")
    request_id = SecureRandom.uuid
    digest = travel_to(NOW) do
      preview(@admin, draft).fetch("preview_digest").tap do |value|
        confirm(@admin, draft, request_id, value)
        assert_response :created
      end
    end
    occurrence = one_off
    attempted, waiting = deliveries(occurrence)
    failing_transport = Object.new.tap do |stub|
      stub.define_singleton_method(:post!) { |*, **| raise CohortEmails::Transport::DefinitelyUnsent, "synthetic reset" }
    end
    CohortEmails::DeliveryAttempt.new(transport: failing_transport, clock: -> { TICK }).call(attempted) { "{}" }
    assert_equal "planned", attempted.reload.state
    assert_not_nil attempted.first_attempted_at
    waiting.update!(state: "review_required")

    travel_to(TICK + 5.minutes) do
      reconfirm(@backup, occurrence.id, "school")
      assert_response :ok
      assert_equal "school", payload.dig("one_off", "signer", "role_key")
      confirm(@admin, draft, request_id, digest)
      assert_response :ok
      assert_equal [ true, occurrence.id ], [ payload.fetch("replayed"), payload.dig("one_off", "id") ]
      confirm(@admin, draft(signer_role_key: "school"), request_id, digest)
      assert_equal [ 409, "request_reused" ], [ response.status, payload.fetch("code") ]
    end
    assert_equal "planned", waiting.reload.state
    retry_at = TICK + 1.hour
    CohortEmails::DeliveryAttempt.new(transport: refusing_transport, clock: -> { retry_at }).call(attempted) do
      flunk "Old approval must not authorize an attempt"
    end
    assert_equal [ "failed", "reapproval_required", nil ], attempted.reload.values_at(:state, :reason_code, :replay_body)
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: attempted.id, reason_code: "required_mail_failed")
  end

  test "pending and processing deletion keep the signer, and lost authority holds mail until a current admin confirms again" do
    learners = %w[Ada Grace].map { |name| learner(name) }
    deletion = DataDeletionRequest.create!(user: @admin)
    travel_to(NOW) { queue(draft) }
    sent = []
    deletion.update!(status: :processing)
    dispatch(TICK, sent)
    assert_equal 2, sent.size, "A pending or processing request keeps the confirming admin's authority"
    assert sent.all? { |mail| mail.fetch("html").include?(@admin.full_name) }
    deletion.update!(status: :declined, resolved_by: @backup, resolved_at: Time.current, retention_note: "Synthetic")

    # Revocation: the confirming admin who signed in their own role.
    travel_to(NOW + 1.day) { queue(draft(subject: "Second notice")) }
    second = one_off(subject: "Second notice")
    SchoolDirectory.new(admin_context(@backup)).revoke(@admin.id)
    assert_equal "review_required", second.reload.state
    assert_equal [ [ "review_required", "signer_needs_reassignment" ] ], deliveries(second).map { |row| row.values_at(:state, :reason_code) }.uniq
    assert_equal deliveries(second).map { |row| "signer_needs_reassignment:delivery:#{row.id}" }.sort,
      CohortEmailAttentionItem.open.where(cohort: @cohort).pluck(:dedupe_key).sort
    refute_includes second.message_snapshot.to_json, @admin.full_name
    assert_empty CohortEmailRoleAssignment.where(cohort: @cohort, staff_user: @admin)
    dispatch(TICK + 1.day, sent, transport: refusing_transport)

    travel_to(TICK + 1.day + 10.minutes) do
      listed = index(@backup).fetch("one_offs").find { |item| item["id"] == second.id }
      assert listed.fetch("needs_confirmation")
      reconfirm(@backup, second.id, "program_lead")
      assert_equal [ 422, "signer_unavailable" ], [ response.status, payload.fetch("code") ], "Another admin's former role is not theirs"
      reconfirm(@backup, second.id, "school", activation_version: 99)
      assert_equal [ 409, "activation_changed" ], [ response.status, payload.fetch("code") ]
      reconfirm(@backup, second.id, "school")
      assert_response :ok
      OpenapiContract.validate_request!(request)
      assert_equal [ false, false ], [ payload.fetch("replayed"), payload.dig("one_off", "needs_confirmation") ]
      reconfirm(@backup, second.id, "school")
      assert_equal true, payload.fetch("replayed")
    end
    assert_equal [ "active", @backup.id ], second.reload.values_at(:state, :created_by_id)
    assert_equal [ [ "planned", Time.utc(2027, 3, 16, 10) ] ], deliveries(second).map { |row| [ row.state, row.next_eligible_at ] }.uniq
    assert_empty CohortEmailAttentionItem.open.where(cohort: @cohort)
    dispatch(Time.utc(2027, 3, 16, 10), sent)
    dispatch(Time.utc(2027, 3, 16, 10, 5), sent, transport: refusing_transport)
    assert_equal learners.map(&:email).sort, sent.last(2).pluck("to").sort
    assert sent.last(2).all? { |mail| mail.fetch("html").include?("North School") && !mail.fetch("html").include?(@admin.full_name) }

    # Completion of the reconfirming admin's deletion clears them and holds what is still unsent.
    travel_to(Time.utc(2027, 3, 17, 8)) { queue(draft(signer_role_key: "school", subject: "Third notice"), as: @backup) }
    third = one_off(subject: "Third notice")
    completion = DataDeletionRequest.create!(user: @backup).tap { |row| row.update!(status: :processing) }
    completion.update!(status: :completed, resolved_by: @instructor, resolved_at: Time.current, retention_note: "Synthetic deletion")
    assert_equal [ "review_required", nil ], third.reload.values_at(:state, :created_by_id)
    assert_equal %w[review_required], deliveries(third).map(&:state).uniq
    dispatch(Time.utc(2027, 3, 17, 9), sent, transport: refusing_transport)
  end

  test "staff with a pending or processing deletion request are left out of the estimates and the send alike" do
    learners = %w[Ada Grace].map { |name| learner(name) }
    leaving = learner("Lee")
    DataDeletionRequest.create!(user: leaving)
    DataDeletionRequest.create!(user: @backup)
    DataDeletionRequest.create!(user: @instructor).update!(status: :processing)
    both = draft(signer_role_key: "school", audience: { students: true, staff: true })
    staff_only = draft(signer_role_key: "school", audience: { students: false, staff: true })
    travel_to(NOW) do
      assert_equal({ "students" => 2, "staff" => 1 }, index(@admin).fetch("audience"))
      assert_equal({ "students" => 0, "staff" => 1 }, preview(@admin, staff_only).fetch("audience"))
      estimate = preview(@admin, both)
      assert_equal({ "students" => 2, "staff" => 1 }, estimate.fetch("audience"))
      confirm(@admin, both, SecureRandom.uuid, estimate.fetch("preview_digest"))
      assert_response :created
      assert_equal 3, payload.dig("one_off", "counts", "queued")
    end
    assert_equal [ *learners.map(&:id), @admin.id ].sort, deliveries(one_off).map(&:recipient_user_id)
  end

  test "confirming held mail again is refused when no waiting copy can go out before it expires" do
    learner("Ada")
    former = person("Fern-Former", @school, :admin)
    travel_to(NOW) { queue(draft(signer_role_key: "school"), as: former) }
    held = one_off
    SchoolDirectory.new(admin_context(@backup)).revoke(former.id)
    assert_equal "review_required", held.reload.state
    snapshot = held.message_snapshot

    build = CohortEmails::EnrollmentPolicy.method(:new)
    untimed = lambda do |*args, **kwargs|
      build.call(*args, **kwargs).tap { |policy| policy.define_singleton_method(:timing) { |**| nil } }
    end
    travel_to(NOW + 10.minutes) do
      CohortEmails::EnrollmentPolicy.stub(:new, untimed) { reconfirm(@backup, held.id, "school") }
      assert_equal [ 422, "one_off_closed" ], [ response.status, payload.fetch("code") ]
    end
    assert_equal [ "review_required", former.id, snapshot ], held.reload.values_at(:state, :created_by_id, :message_snapshot)
    assert_equal [ [ "review_required", "signer_needs_reassignment" ] ], deliveries(held).map { |row| row.values_at(:state, :reason_code) }
    assert CohortEmailAttentionItem.open.exists?(occurrence_id: held.id, reason_code: "signer_needs_reassignment")
    assert_empty SchoolAuditEvent.where(school_id: @school.id, action: "cohort_email.one_off_reconfirmed")

    travel_to(NOW + 15.minutes) { reconfirm(@backup, held.id, "school") }
    assert_response :ok
    assert_equal [ "active", @backup.id ], held.reload.values_at(:state, :created_by_id)
    assert_equal %w[planned], deliveries(held).map(&:state).uniq
  end

  test "dispatch rechecks the confirming admin and the signer before every send" do
    learner("Ada")
    completed = person("Cass-Completed", @school, :admin)
    travel_to(NOW) do
      queue(draft)
      queue(draft(subject: "School signed", signer_role_key: "school"), as: @backup)
      queue(draft(subject: "Completed confirmer", signer_role_key: "school"), as: completed)
      queue(draft(subject: "Edited copy", signer_role_key: "school"))
    end
    own_role, school_signed, after_completion, edited =
      CohortEmails::AdHocIntent.occurrences(CohortEmailOccurrence.where(school: @school)).order(:id).to_a
    sent = []
    # School-signed email locks and rechecks its confirming admin, who is not a signer.
    dispatch(TICK, sent)
    assert_equal [ "Completed confirmer", "Edited copy", "Room change for Synthetic cohort", "School signed" ], sent.pluck("subject").sort
    assert sent.find { |mail| mail["subject"] == "School signed" }.fetch("html").include?("North School")
    CohortEmailRecipientDelivery.where(occurrence_id: [ own_role, school_signed, after_completion, edited ].map(&:id))
      .update_all(state: "planned", reason_code: nil, settled_at: nil, first_attempted_at: nil, attempt_number: 0, replay_body: nil,
        replay_deadline_at: nil, attempt_token: nil, attempt_approval_digest: nil, attempt_required_logistics: nil, provider_id: nil)

    # The role moves to someone else, the backup admin becomes an instructor,
    # a completed deletion is recorded and the stored copy is edited, without
    # any cleanup touching these rows.
    @mapping.update_columns(staff_user_id: @instructor.id)
    SchoolMembership.find_by!(school: @school, user: @backup).update_columns(role: SchoolMembership.roles.fetch("instructor"))
    DataDeletionRequest.create!(user: completed).update_columns(status: DataDeletionRequest.statuses.fetch("completed"))
    edited.update_columns(message_snapshot: edited.message_snapshot.merge("body" => "Changed after confirmation."))
    dispatch(TICK + 1.hour, sent, transport: refusing_transport)
    [ own_role, school_signed, after_completion ].each do |occurrence|
      assert_equal [ [ "review_required", "signer_needs_reassignment" ] ], deliveries(occurrence).map { |row| row.values_at(:state, :reason_code) }
      assert CohortEmailAttentionItem.open.exists?(occurrence:, reason_code: "signer_needs_reassignment")
    end
    assert_equal [ [ "review_required", "reapproval_required" ] ], deliveries(edited).map { |row| row.values_at(:state, :reason_code) }
  end

  test "an admin whose deletion completed cannot confirm or reconfirm while their membership stays active" do
    learner("Ada")
    # A one-off held for a current admin: its confirming admin was revoked.
    former = person("Fern-Former", @school, :admin)
    travel_to(NOW) { queue(draft(signer_role_key: "school", subject: "Held notice"), as: former) }
    held = one_off(subject: "Held notice")
    SchoolDirectory.new(admin_context(@backup)).revoke(former.id)
    assert_equal "review_required", held.reload.state
    fresh = draft(signer_role_key: "school", subject: "After completion")
    digest = travel_to(NOW) { preview(@admin, fresh).fetch("preview_digest") }

    complete_deletion(@admin)
    assert SchoolMembership.find_by!(school: @school, user: @admin).active?
    travel_to(NOW + 5.minutes) do
      confirm(@admin, fresh, SecureRandom.uuid, digest)
      assert_equal [ 403, "forbidden" ], [ response.status, payload["code"] ], "A new one-off is refused"
      reconfirm(@admin, held.id, "school")
      assert_equal [ 403, "forbidden" ], [ response.status, payload["code"] ], "Confirming held mail again is refused"
    end
    assert_equal [ held.id ], CohortEmails::AdHocIntent.occurrences(CohortEmailOccurrence.where(school: @school)).ids
    assert_equal [ "review_required", former.id ], held.reload.values_at(:state, :created_by_id)
    assert_equal %w[review_required], deliveries(held).map(&:state).uniq
    assert CohortEmailAttentionItem.open.exists?(occurrence_id: held.id, reason_code: "signer_needs_reassignment")
    assert_empty attributed_to(@admin)
    dispatch(TICK, [], transport: refusing_transport)

    # A current admin still confirms the held mail.
    travel_to(NOW + 10.minutes) { reconfirm(@backup, held.id, "school") }
    assert_response :ok
    assert_equal [ "active", @backup.id ], held.reload.values_at(:state, :created_by_id)
  end

  test "with cohort email off everywhere the composer is refused and nothing is written or sent" do
    learner("Ada")
    travel_to(NOW) { queue(draft) }
    SchoolSetting.where(school_id: @schools.map(&:id)).update_all(features: { "cohort_emails" => false })
    occurrence = one_off

    statements = capture_sql do
      travel_to(NOW + 5.minutes) do
        index(@admin)
        assert_equal [ 403, "cohort_email_unavailable" ], [ response.status, payload.fetch("code") ]
        preview(@admin, draft)
        assert_equal [ 403, "cohort_email_unavailable" ], [ response.status, payload.fetch("code") ]
        confirm(@admin, draft, SecureRandom.uuid, "digest")
        assert_equal [ 403, "cohort_email_unavailable" ], [ response.status, payload.fetch("code") ]
        reconfirm(@admin, occurrence.id, "school")
        assert_equal [ 403, "cohort_email_unavailable" ], [ response.status, payload.fetch("code") ]
      end
      CohortEmails::TickRunner.new(clock: -> { TICK }, live_clock: -> { TICK }, transport: refusing_transport).call
    end
    assert_empty statements.grep(EMAIL_WRITE)
    assert_equal 1, CohortEmailOccurrence.where(school: @school).count
    assert_equal %w[planned], deliveries(occurrence).map(&:state).uniq
  end

  test "confirmation takes the school, setting, people and then cohort email locks in canonical order" do
    learner("Ada")
    statements = travel_to(NOW) do
      digest = preview(@admin, draft).fetch("preview_digest")
      capture_sql { confirm(@admin, draft, SecureRandom.uuid, digest) }
    end
    assert_response :created

    order = [
      /\ASELECT pg_advisory_xact_lock\(-?[?\d]+\)\z/,
      /\ASELECT "schools"\.\* FROM "schools" WHERE "schools"\."id" = \? LIMIT \? FOR SHARE\z/,
      /\ASELECT "school_settings"\.\* FROM "school_settings" WHERE "school_settings"\."id" = \? LIMIT \? FOR SHARE\z/,
      /\ASELECT "users"\.\* FROM "users" WHERE "users"\."id" IN \(\?, \?\) ORDER BY "users"\."id" ASC FOR SHARE\z/,
      /\ASELECT "school_memberships"\.\* FROM "school_memberships" .*ORDER BY "school_memberships"\."id" ASC FOR SHARE\z/,
      /\ASELECT "cohorts"\.\* FROM "cohorts" WHERE "cohorts"\."id" = \? LIMIT \? FOR SHARE\z/,
      /FROM "cohort_email_dispatch_controls" .*FOR SHARE\z/,
      /FROM "cohort_email_configurations" .*FOR SHARE\z/,
      /FROM "cohort_email_role_assignments" .*ORDER BY "cohort_email_role_assignments"\."id" ASC FOR SHARE\z/,
      /\AINSERT INTO "cohort_email_occurrences"/,
      /\AINSERT INTO "cohort_email_recipient_deliveries"/,
      /\AINSERT INTO "school_audit_events"/
    ].map { |pattern| statements.index { |sql| sql.match?(pattern) } }
    assert order.all?, statements.grep(/FOR |advisory|INSERT/).inspect
    assert_equal order.sort, order
  end

  def test_duplicate_confirmations_with_one_request_id_queue_one_occasion
    learner("Ada")
    request_id = SecureRandom.uuid
    statuses = travel_to(NOW) do
      digest = preview(@admin, draft).fetch("preview_digest")
      as(@admin) do |headers|
        workers = []
        race_transaction do
          Cohort.lock("FOR NO KEY UPDATE").find(@cohort.id)
          2.times do
            workers << in_thread { confirm_in_session(draft, request_id, digest, headers) }
            wait_until_blocked_or_done(workers.last)
          end
          assert workers.all?(&:alive?), "Both confirmations wait: one on the cohort, one on the request id"
        end
        workers.map { |worker| Timeout.timeout(20) { worker.value } }
      end
    end
    assert_equal [ 200, 201 ], statuses.map(&:first).sort
    assert_equal 1, CohortEmailOccurrence.where(school: @school, occurrence_key: "one_off:#{request_id}").count
    assert_equal statuses.map { |_, body| body.dig("one_off", "id") }.uniq.size, 1
  end

  # Each change runs in both start orders against a confirmation, with the
  # test holding a lock as the barrier. No deadlock or lock timeout.
  def test_confirmation_races_revocation_deletion_pause_and_disable
    changes = {
      revocation: ->(fixture) { SchoolDirectory.new(admin_context(@backup)).revoke(fixture.fetch(:confirmer).id) },
      deletion: ->(fixture) {
        DataDeletionRequest.find(fixture.fetch(:request).id).update!(status: :completed, resolved_by: @instructor,
          resolved_at: Time.current, retention_note: "Synthetic deletion")
      },
      pause: ->(_) { CohortEmails::DispatchControl.new(Cohort.find(@cohort.id), actor: @backup, school: @school).change!(pause: true, setting: @setting) },
      disable: ->(_) {
        School.lock("FOR NO KEY UPDATE").find(@school.id)
        setting = SchoolSetting.lock("FOR NO KEY UPDATE").find_by!(school_id: @school.id)
        setting.update!(features: { "cohort_emails" => false })
        CohortEmails::SchoolDisableHandler.after_settings_write!(setting, actor: @backup)
      }
    }
    learner("Ada")
    changes.each do |name, change|
      %i[change_first confirmation_first].each do |order|
        label = "#{name} #{order}"
        reset_race_fixture
        confirmer = person("Cory-#{name}-#{order}", @school, :admin)
        fixture = { confirmer:, request: (DataDeletionRequest.create!(user: confirmer).tap { |row| row.update!(status: :processing) } if name == :deletion) }
        request_id = SecureRandom.uuid
        digest = travel_to(NOW) { preview(confirmer, draft(signer_role_key: "school")).fetch("preview_digest") }
        result = as(confirmer) do |headers|
          confirming = -> { travel_to(NOW) { confirm_in_session(draft(signer_role_key: "school"), request_id, digest, headers) } }
          if order == :change_first
            worker = nil
            race_transaction do
              change.call(fixture)
              worker = in_thread { confirming.call }
              wait_until_blocked_or_done(worker)
              assert worker.alive?, "#{label}: the confirmation waits for the change"
            end
            Timeout.timeout(20) { worker.value }
          else
            confirmed = writer = nil
            race_transaction do
              # The barrier: confirmation holds L1-L6 and waits at the configuration.
              CohortEmailConfiguration.lock("FOR UPDATE").find_by!(cohort: @cohort)
              confirmed = in_thread { confirming.call }
              wait_until_blocked_or_done(confirmed)
              writer = in_thread { race_transaction { change.call(fixture) } }
              wait_until_blocked_or_done(writer)
              assert writer.alive?, "#{label}: the change waits for the confirmation"
            end
            Timeout.timeout(20) { writer.value }
            Timeout.timeout(20) { confirmed.value }
          end
        end
        status, body = result
        occurrence = CohortEmails::AdHocIntent.occurrences(CohortEmailOccurrence.where(school: @school)).find_by(occurrence_key: "one_off:#{request_id}")
        case [ name, order ]
        when [ :revocation, :change_first ], [ :deletion, :change_first ]
          assert_equal [ 403, nil ], [ status, occurrence ], label
        when [ :disable, :change_first ]
          assert_equal [ 403, "cohort_email_unavailable", nil ], [ status, body["code"], occurrence ], label
        when [ :revocation, :confirmation_first ], [ :deletion, :confirmation_first ]
          assert_equal 201, status, label
          assert_equal "review_required", occurrence.state, label
          assert_equal [ [ "review_required", "signer_needs_reassignment" ] ], deliveries(occurrence).map { |row| row.values_at(:state, :reason_code) }.uniq, label
          assert_empty attributed_to(confirmer), "#{label}: completion cleared the confirming admin" if name == :deletion
        when [ :pause, :change_first ], [ :pause, :confirmation_first ]
          assert_equal 201, status, label
          assert CohortEmailDispatchControl.find_by!(cohort: @cohort).paused_at, label
        when [ :disable, :confirmation_first ]
          assert_equal 201, status, label
          assert_equal %w[cancelled], deliveries(occurrence).map(&:state).uniq, label
        end
        sent = []
        dispatch(TICK, sent, transport: refusing_transport)
        if name == :pause
          CohortEmails::DispatchControl.new(Cohort.find(@cohort.id), actor: @backup, school: @school).change!(pause: false, setting: @setting)
          dispatch(TICK + 1.minute, sent)
          dispatch(TICK + 2.minutes, sent, transport: refusing_transport)
          assert_equal 1, sent.size, "#{label}: sends once after resuming"
        end
      end
    end
  end

  # A held one-off confirmed again by an admin whose deletion completes at the
  # same moment, in both orders, with the test holding the configuration as
  # the barrier. The admin's id is never left on a cohort email row, and no
  # deadlock or lock timeout occurs.
  def test_deleted_admin_reconfirmation_races_completion_in_both_orders
    learner("Ada")
    %i[completion_first reconfirmation_first].each do |order|
      reset_race_fixture
      former = person("Fern-#{order}", @school, :admin)
      travel_to(NOW) { queue(draft(signer_role_key: "school", subject: "Held #{order}"), as: former) }
      held = one_off(subject: "Held #{order}")
      SchoolDirectory.new(admin_context(@backup)).revoke(former.id)
      assert_equal "review_required", held.reload.state, order
      confirmer = person("Cory-#{order}", @school, :admin)
      request = DataDeletionRequest.create!(user: confirmer).tap { |row| row.update!(status: :processing) }
      completing = -> { complete_deletion(confirmer, request:) }

      status, = as(confirmer) do |headers|
        reconfirming = -> { travel_to(NOW + 5.minutes) { reconfirm_in_session(held.id, "school", headers) } }
        if order == :completion_first
          worker = nil
          race_transaction do
            completing.call
            worker = in_thread { reconfirming.call }
            wait_until_blocked_or_done(worker)
            assert worker.alive?, "#{order}: the reconfirmation waits for completion"
          end
          Timeout.timeout(20) { worker.value }
        else
          reconfirmed = writer = nil
          race_transaction do
            # The barrier: the reconfirmation holds L1-L7, the admin's users row
            # among them, and waits at the configuration.
            CohortEmailConfiguration.lock("FOR UPDATE").find_by!(cohort: @cohort)
            reconfirmed = in_thread { reconfirming.call }
            wait_until_blocked_or_done(reconfirmed)
            writer = in_thread { race_transaction { completing.call } }
            wait_until_blocked_or_done(writer)
            assert writer.alive?, "#{order}: completion waits for the reconfirmation"
          end
          Timeout.timeout(20) { writer.value }
          Timeout.timeout(20) { reconfirmed.value }
        end
      end

      assert DataDeletionRequest.find(request.id).status_completed?, order
      if order == :completion_first
        assert_equal 403, status, "#{order}: refused under the users row lock"
        assert_equal [ "review_required", former.id ], held.reload.values_at(:state, :created_by_id), order
      else
        assert_equal 200, status, order
        assert_equal [ "review_required", nil ], held.reload.values_at(:state, :created_by_id), "#{order}: completion withdrew it"
      end
      assert_equal [ [ "review_required", "signer_needs_reassignment" ] ], deliveries(held).map { |row| row.values_at(:state, :reason_code) }.uniq, order
      assert CohortEmailAttentionItem.open.exists?(occurrence_id: held.id, reason_code: "signer_needs_reassignment"), order
      assert_empty attributed_to(confirmer), "#{order}: no cohort email row names the deleted admin"
      dispatch(TICK, [], transport: refusing_transport)
    end
  end

  # Tx Auth for one delivery against the confirming admin's revocation, in both orders.
  def test_authorization_races_the_confirming_admins_revocation
    %i[revocation_first authorization_first].each do |order|
      reset_race_fixture
      confirmer = person("Rae-#{order}", @school, :admin)
      ada = learner("Ada-#{order}")
      travel_to(NOW) { queue(draft(signer_role_key: "school"), as: confirmer) }
      row = deliveries(one_off).find { |delivery| delivery.recipient_user_id == ada.id }
      revoke = -> { SchoolDirectory.new(admin_context(@backup)).revoke(confirmer.id) }
      sent = Queue.new

      if order == :revocation_first
        worker = nil
        race_transaction do
          revoke.call
          worker = in_thread { dispatch(TICK, [], transport: accepting_transport(sent)) }
          wait_until_blocked_or_done(worker)
        end
        Timeout.timeout(20) { worker.value }
        assert_equal 0, sent.size, "#{order}: nothing crosses into HTTP once the revocation commits"
        assert_equal [ "review_required", "signer_needs_reassignment" ], row.reload.values_at(:state, :reason_code), order
      else
        locked, release = Queue.new, Queue.new
        worker = in_thread do
          attempt(row, transport: accepting_transport(sent), confirmer:) do
            locked << true
            release.pop
            JSON.generate(to: ada.email, subject: "Synthetic")
          end
        end
        Timeout.timeout(20) { locked.pop }
        writer = in_thread { race_transaction { revoke.call } }
        wait_until_blocked_or_done(writer)
        assert writer.alive?, "#{order}: the revocation waits for authorization"
        release << true
        result = Timeout.timeout(20) { worker.value }
        Timeout.timeout(20) { writer.value }
        assert_equal "authorized", row.reload.state, "#{order}: the committed call is left to settle"
        CohortEmails::Settlement.new(clock: -> { TICK }).call(result.attempt, result.response)
        assert_equal [ 1, "accepted" ], [ sent.size, row.reload.state ], order
      end
      dispatch(TICK + 1.minute, [], transport: refusing_transport)
    end
  end

  test "connection failure followed by signer title change settles as failed instead of stuck review" do
    learner("Ada")
    travel_to(NOW) { queue(draft) }
    occurrence = one_off
    row = deliveries(occurrence).sole

    failing_transport = Object.new.tap do |stub|
      stub.define_singleton_method(:post!) { |*, **| raise CohortEmails::Transport::DefinitelyUnsent, "synthetic reset" }
    end
    dispatch(TICK, [], transport: failing_transport)
    row.reload
    assert_equal "planned", row.state
    assert_not_nil row.first_attempted_at
    assert_equal 1, row.attempt_number
    assert_equal false, row.ever_ambiguous

    CohortEmailRoleAssignment.find_by!(cohort: @cohort, role_key: "program_lead").update!(title_override: "Dean")
    dispatch(TICK + 1.hour, [], transport: refusing_transport)
    row.reload
    assert_equal [ "failed", "signer_needs_reassignment" ], [ row.state, row.reason_code ]
    assert_nil row.replay_body
    assert_not_nil row.settled_at
    alert = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: row.id)
    assert_equal "required_mail_failed", alert.reason_code
    listed = travel_to(TICK + 1.hour) { index(@admin).fetch("one_offs").find { |item| item["id"] == occurrence.id } }
    assert_equal false, listed.fetch("needs_confirmation")
  end

  test "one-off reassignment attention routes to one-off review, exposes stored copy, and stays reachable past ten newer sends" do
    learner("Ada")
    travel_to(NOW) { queue(draft(subject: "Oldest held one-off", body: "Hello {first_name}, bring your laptop.")) }
    oldest = one_off(subject: "Oldest held one-off")

    CohortEmailRoleAssignment.find_by!(cohort: @cohort, role_key: "program_lead").update!(title_override: "Dean")
    dispatch(TICK, [], transport: refusing_transport)

    travel_to(TICK + 5.minutes) do
      10.times { |i| queue(draft(subject: "Newer one-off #{i + 1}", signer_role_key: "school")) }
    end

    travel_to(TICK + 10.minutes) do
      as(@admin) { |headers| get "/api/v1/cohorts/#{@cohort.id}/email_attention_items", headers: }
      assert_response :ok
      alert = payload.fetch("items").find { |item| item["reason_code"] == "signer_needs_reassignment" }
      assert_equal false, alert.fetch("can_reapprove")
      assert_equal true, alert.fetch("can_reconfirm_one_off")

      listed = index(@admin).fetch("one_offs")
      assert_equal 11, listed.size
      held = listed.find { |item| item["id"] == oldest.id }
      assert_not_nil held
      assert_equal true, held.fetch("needs_confirmation")
      assert_equal "Hello {first_name}, bring your laptop.", held.fetch("body")
      assert_equal oldest.message_snapshot.fetch("message_digest"), held.fetch("message_digest")

      as(@admin) do |headers|
        post path("/#{oldest.id}/confirm"), headers:, as: :json,
          params: { signer_role_key: "school", activation_version: @setting.reload.cohort_email_activation_version }
      end
      assert_response :unprocessable_entity
      assert_equal "invalid_request", payload.fetch("code")
      assert index(@admin).fetch("one_offs").find { |item| item["id"] == oldest.id }.fetch("needs_confirmation")

      as(@admin) do |headers|
        post path("/#{oldest.id}/confirm"), headers:, as: :json,
          params: { signer_role_key: "school", activation_version: @setting.reload.cohort_email_activation_version, message_digest: "stale-digest" }
      end
      assert_response :conflict
      assert_equal "preview_changed", payload.fetch("code")

      as(@admin) do |headers|
        post path("/#{oldest.id}/confirm"), headers:, as: :json,
          params: { signer_role_key: "school", activation_version: @setting.reload.cohort_email_activation_version, message_digest: held.fetch("message_digest") }
      end
      assert_response :ok
      assert_equal false, payload.fetch("one_off").fetch("needs_confirmation")
    end
  end

  private

  def school(name)
    school = School.create!(name: "#{name} School", slug: "#{@prefix}-#{@schools.size}", time_zone: "UTC")
    @schools << school
    ENV["ACTIVE_SCHOOL_SLUGS"] = @schools.map(&:slug).join(",")
    SchoolSetting.create!(school_id: school.id, features: { "cohort_emails" => true }, cohort_email_reply_to: "help@example.test")
    school
  end

  def person(name, school, role)
    identity = "#{@prefix}-#{name.parameterize}"
    first, last = name.split("-", 2)
    user = User.create!(clerk_id: identity, email: "#{identity}@example.test", role: :student, first_name: first, last_name: last || "Synthetic")
    @users << user
    school.school_memberships.create!(user:, role:, state: :active) if school
    user
  end

  def learner(name)
    person("#{name}-Learner", @school, :student).tap do |user|
      Enrollment.create!(school_id: @school.id, cohort: @cohort, user:, status: :active)
    end
  end

  def draft(subject: "Room change for {cohort_name}", body: "Hello {first_name}, tonight's class meets in room 4.",
    category: "required_logistics", signer_role_key: "program_lead", audience: { students: true, staff: false })
    { subject:, body:, category:, signer_role_key:, audience: }
  end

  def admin_context(user)
    SchoolContext.from_membership(SchoolMembership.find_by!(school: @school, user:))
  end

  def as(user, school: @school)
    ClerkAuth.stub(:verify, { "sub" => user.clerk_id, "email" => user.email }) do
      yield({ "Authorization" => "Bearer test_token", "X-School-Slug" => school.slug })
    end
  end

  def path(suffix = nil) = "/api/v1/cohorts/#{@cohort.id}/email_one_offs#{suffix}"

  def index(user, school: @school)
    as(user, school:) { |headers| get path, headers: }
    payload
  end

  def preview(user, body, school: @school)
    as(user, school:) { |headers| post path("/preview"), headers:, params: body, as: :json }
    payload
  end

  def confirm(user, body, request_id, digest, activation_version: @setting.reload.cohort_email_activation_version, school: @school)
    as(user, school:) do |headers|
      post path, headers:, as: :json,
        params: body.merge(client_request_id: request_id, activation_version:, preview_digest: digest)
    end
    payload
  end

  def reconfirm(user, id, signer_role_key, activation_version: @setting.reload.cohort_email_activation_version)
    as(user) { |headers| post path("/#{id}/confirm"), headers:, as: :json, params: { signer_role_key:, activation_version:, message_digest: reconfirm_digest(id) } }
    payload
  end

  def queue(body, as: @admin)
    digest = preview(as, body).fetch("preview_digest")
    confirm(as, body, SecureRandom.uuid, digest)
    assert_response :created, response.body
  end

  def confirm_in_session(body, request_id, digest, headers)
    session = open_session
    session.post path, headers:, as: :json, params: body.merge(client_request_id: request_id,
      activation_version: SchoolSetting.find_by!(school_id: @school.id).cohort_email_activation_version, preview_digest: digest)
    [ session.response.status, session.response.parsed_body ]
  end

  def reconfirm_in_session(id, signer_role_key, headers)
    session = open_session
    session.post path("/#{id}/confirm"), headers:, as: :json, params: { signer_role_key:,
      activation_version: SchoolSetting.find_by!(school_id: @school.id).cohort_email_activation_version, message_digest: reconfirm_digest(id) }
    [ session.response.status, session.response.parsed_body ]
  end

  def reconfirm_digest(id)
    CohortEmailOccurrence.find_by(id:)&.message_snapshot&.[]("message_digest") || "unavailable"
  end

  def complete_deletion(user, request: nil)
    request ||= DataDeletionRequest.create!(user:).tap { |row| row.update!(status: :processing) }
    DataDeletionRequest.find(request.id).update!(status: :completed, resolved_by: @instructor, resolved_at: Time.current,
      retention_note: "Synthetic deletion")
  end

  # Cohort email rows that still name the person as an actor or signer.
  def attributed_to(user)
    {
      confirmed: CohortEmailOccurrence.where(created_by_id: user.id).ids,
      signed: CohortEmailOccurrence.where("message_snapshot -> 'signer_inputs' @> CAST(? AS jsonb)", [ { staff_user_id: user.id } ].to_json).ids,
      resolved: CohortEmailAttentionItem.where(resolved_by_id: user.id).ids,
      paused: CohortEmailDispatchControl.where(paused_by_id: user.id).ids
    }.reject { |_, ids| ids.empty? }
  end

  def one_off(subject: nil)
    scope = CohortEmails::AdHocIntent.occurrences(CohortEmailOccurrence.where(school: @school))
    subject ? scope.where("message_snapshot ->> 'subject' = ?", subject).sole : scope.sole
  end

  def deliveries(occurrence)
    CohortEmailRecipientDelivery.where(occurrence_id: occurrence.id).order(:recipient_user_id).to_a
  end

  def pause(paused)
    CohortEmails::DispatchControl.new(Cohort.find(@cohort.id), actor: @admin, school: @school).change!(pause: paused, setting: @setting)
  end

  # Each race starts from an enabled school with no one-off mail and no pause.
  def reset_race_fixture
    [ CohortEmailAttentionItem, CohortEmailRecipientDelivery, CohortEmailOccurrence, CohortEmailDispatchControl ]
      .each { |model| model.where(school_id: @school.id).delete_all }
    @setting.reload.update!(features: { "cohort_emails" => true })
  end

  def dispatch(instant, sent, transport: accepting_transport(sent))
    CohortEmails::Dispatcher.new(transport:, clock: -> { instant }, live_clock: -> { instant }, monotonic: -> { @elapsed },
      sleeper: ->(seconds) { @elapsed += seconds }).call(school_id: @school.id)
  end

  # Tx Auth for one delivery with the dispatcher's prefetched ids, so a test can
  # hold the authorization open.
  def attempt(row, transport:, confirmer:, &authorize)
    candidate = CohortEmailRecipientDelivery.includes(:occurrence).find(row.id)
    CohortEmails::DeliveryAttempt.new(transport:, clock: -> { TICK })
      .call(candidate, signer_ids: {}, approved_signer_ids: [ confirmer.id ], &authorize)
  end

  def accepting_transport(sent)
    Object.new.tap do |stub|
      stub.define_singleton_method(:post!) do |attempt, **|
        CohortEmails::Transport.require_committed_transaction!
        sent << JSON.parse(attempt.replay_body)
        CohortEmails::Transport::Response.new(status: 200, body: JSON.generate(id: "one-off-#{attempt.id}-#{attempt.attempt_number}"), headers: "")
      end
    end
  end

  def refusing_transport
    Object.new.tap { |stub| stub.define_singleton_method(:post!) { |*, **| raise "No provider call is expected" } }
  end

  def race_transaction(&)
    ApplicationRecord.transaction do
      ApplicationRecord.connection.execute("SET LOCAL lock_timeout = '#{RACE_LOCK_TIMEOUT}'")
      yield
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

  def payload = response.parsed_body
end
