require "test_helper"
require "minitest/mock"
require_relative "../support/row_lock_race_helpers"

class CohortEmailManualCertificateTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup
  include RowLockRaceHelpers

  KEY_ENV = CohortEmails::RecipientKey::ENV_NAME
  ENV_KEYS = [ "ACTIVE_SCHOOL_SLUGS", "PUBLIC_FRONTEND_URL", "RESEND_FROM_EMAIL", "SCHOOL_SEND_BUDGETS", KEY_ENV ].freeze
  DAILY_NINE = { "weekdays" => CohortEmails::TemplateRules::WEEKDAYS, "start_minute" => 540, "end_minute" => 600 }.freeze
  EMAIL_WRITE = /\b(?:INSERT\s+INTO|UPDATE|DELETE\s+FROM)\s+"?cohort_email_/i
  DELETION_SHAPED_TIMEOUT = "3s".freeze

  setup do
    @threads = []
    @users = []
    @sent_payloads = []
    @prefix = "manual-cert-#{SecureRandom.hex(4)}"
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    @created_csg = School.create!(id: School::CSG_ID, name: School::CSG_NAME, slug: School::CSG_SLUG, time_zone: School::CSG_TIME_ZONE) unless School.csg
    @school = School.create!(name: "Manual School", slug: "#{@prefix}-school", time_zone: "America/Chicago")
    @other = School.create!(name: "Other School", slug: "#{@prefix}-other", time_zone: "America/Chicago")
    ENV["ACTIVE_SCHOOL_SLUGS"] = [ @school.slug, @other.slug ].join(",")
    ENV["PUBLIC_FRONTEND_URL"] = "https://learn.example.test"
    ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
    ENV[KEY_ENV] = { current: "k1", keys: { k1: "ab" * 32 } }.to_json
    ENV.delete("SCHOOL_SEND_BUDGETS")
    [ @school, @other ].each do |school|
      SchoolCommunityPolicy.create!(school:, version: "2026-12-04", privacy_url: "https://example.test/privacy",
        terms_url: "https://example.test/terms", deletion_url: "https://example.test/delete")
    end
    @setting = SchoolSetting.create!(school_id: @school.id, features: { "cohort_emails" => true, "certificates" => true },
      cohort_email_reply_to: "help@example.test")
    @other_setting = SchoolSetting.create!(school_id: @other.id, features: { "cohort_emails" => true },
      cohort_email_reply_to: "help@example.test")
    @curriculum = Curriculum.create!(school_id: @school.id, name: "Synthetic course", status: :active)
    @module = CurriculumModule.create!(curriculum: @curriculum, name: "Projects", position: 0, day_offset: 0, schedule_days: "weekdays")
    @lesson = Lesson.create!(curriculum_module: @module, title: "Final project", position: 0, release_day: 0, published: true,
      required: true, lesson_type: :project)
    @project = @lesson.content_blocks.create!(title: "Build a tool", block_type: :exercise, position: 0,
      submission_type: :text_submission, metadata: { final_project: true })
    @admin = person("admin", :admin)
    @instructor = person("instructor", :instructor)
    @cohort = Cohort.create!(school_id: @school.id, curriculum: @curriculum, name: "Synthetic cohort", start_date: Date.new(2027, 3, 1),
      end_date: Date.new(2027, 6, 1), status: :active, settings: { features: { certificates: true } })
    CohortInstructorAssignment.create!(cohort: @cohort, user: @instructor)
    @config = CohortEmailConfiguration.create!(school: @school, cohort: @cohort, send_window_override: DAILY_NINE)
  end

  teardown do
    finish_test_threads(@threads)
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] } if @original_env
    [ @school, @other ].compact.each do |school|
      enrollment_ids = Enrollment.where(school_id: school.id).ids
      cohort_ids = Cohort.where(school_id: school.id).ids
      Certificate.where(enrollment_id: enrollment_ids).delete_all
      ActivityEvent.where(cohort_id: cohort_ids).delete_all
      [
        CohortEmailAttentionItem, CohortEmailRecipientDelivery, CohortEmailOccurrence, CohortEmailScheduleRevision,
        CohortEmailDispatchControl, CohortEmailConfiguration, CohortEmailRoleAssignment, CohortEmailTriggerEvent,
        CohortEmailTemplateVersion, PendingSchoolMailAcceptance, SchoolMailDelivery, Notification,
        SubmissionGradeNotificationIntent, Progress, Submission, ModuleAssignment, LessonAssignment,
        CohortInstructorAssignment, Enrollment, SchoolMembership, SchoolAuditEvent, SchoolCommunityPolicy, SchoolSetting
      ].each { |model| model.where(school_id: school.id).delete_all }
      Cohort.where(school_id: school.id).destroy_all
      Curriculum.where(school_id: school.id).destroy_all
    end
    DataDeletionRequest.where(user_id: @users.map(&:id)).delete_all
    delete_test_users(*@users)
    [ @school, @other ].compact.each(&:delete)
  ensure
    if @created_csg
      SchoolAuditEvent.where(school_id: @created_csg.id).delete_all
      @created_csg.delete
    end
  end

  test "a confirmed manual send queues one occasion, replays the same request and reaches learners already enrolled" do
    learners = [ person("first", :student), person("second", :student) ].each { |learner| enroll(learner) }
    manual = template("blockers", rules: { "trigger" => { "kind" => "manual" } })
    pin_entries("welcome" => dated_template, "blockers" => manual)
    travel_to(Time.utc(2027, 3, 1, 12)) { approve_schedule }

    request_id = SecureRandom.uuid
    travel_to(Time.utc(2027, 3, 16, 13, 30)) do # 08:30 CDT, before the 09:00 window
      confirm("blockers", request_id)
      assert_response :created
      OpenapiContract.validate_request!(request)
      assert_equal false, payload.fetch("replayed")
      confirm("blockers", request_id)
      assert_response :ok
      assert_equal true, payload.fetch("replayed")
    end

    occurrence = CohortEmailOccurrence.where(school_id: @school.id, source_kind: "manual").sole
    assert_equal "manual:#{request_id}", occurrence.occurrence_key
    assert_equal "blockers", occurrence.sequence_entry_key
    assert_equal @admin.id, occurrence.created_by_id
    assert_equal "active", occurrence.state
    assert_equal Time.utc(2027, 3, 16, 13, 30), occurrence.scheduled_at
    assert_equal 1, SchoolAuditEvent.where(school_id: @school.id, action: "cohort_email.manual_send_confirmed").count

    travel_to(Time.utc(2027, 3, 16, 13, 35)) { read_timeline }
    assert_equal [ [ occurrence.id, "blockers", "active", 0 ] ],
      payload.fetch("manual_sends").map { |send| send.values_at("id", "entry_key", "state", "recipients") }
    blockers = payload.fetch("entries").find { |entry| entry.fetch("key") == "blockers" }
    assert_equal({ "role_key" => "school", "label" => "School", "name" => "Manual School", "title" => nil }, blockers.fetch("signer"))

    plan_at(Time.utc(2027, 3, 16, 13, 40))
    deliveries = CohortEmailRecipientDelivery.where(school_id: @school.id, occurrence_id: occurrence.id).order(:recipient_user_id)
    assert_equal learners.map(&:id).sort, deliveries.map(&:recipient_user_id)
    assert_equal [ [ "planned", Time.utc(2027, 3, 16, 14) ] ], deliveries.map { |delivery| [ delivery.state, delivery.next_eligible_at ] }.uniq
    assert occurrence.reload.initial_fanout_completed_at

    dispatch_at(Time.utc(2027, 3, 16, 14))
    assert_equal learners.map(&:email).sort, @sent_payloads.map { |sent| sent.fetch("to") }.sort
    assert_equal [ "Blockers subject" ], @sent_payloads.map { |sent| sent.fetch("subject") }.uniq
    assert deliveries.reload.all? { |delivery| delivery.state == "accepted" }

    # A skipped recipient is counted as skipped, as the email history shows it.
    deliveries.first.update_columns(state: "skipped", reason_code: "not_eligible_for_email", provider_id: nil)
    travel_to(Time.utc(2027, 3, 16, 14, 5)) { read_timeline }
    assert_equal [ [ 2, 1 ] ], payload.fetch("manual_sends").map { |send| send.values_at("recipients", "skipped_recipients") }
    travel_to(Time.utc(2027, 3, 16, 14, 5)) { confirm("blockers", request_id) }
    assert_equal true, payload.fetch("replayed")
    assert_equal [ 2, 1 ], payload.fetch("manual_send").values_at("recipients", "skipped_recipients")

    # A new confirmation is a new, intentional occasion.
    travel_to(Time.utc(2027, 3, 17, 14)) { confirm("blockers", SecureRandom.uuid) }
    assert_response :created
    assert_equal 2, CohortEmailOccurrence.where(school_id: @school.id, source_kind: "manual").count
  end

  test "manual confirmation refuses non-admins, other schools, stale reviews, reused ids and an unavailable signer" do
    enroll(person("learner", :student))
    CohortEmailRoleAssignment.create!(school: @school, cohort: @cohort, role_key: "lead_instructor", staff_user_id: @instructor.id)
    pin_entries("welcome" => dated_template, "blockers" => template("blockers", rules: { "trigger" => { "kind" => "manual" },
      "signer_role_key" => "lead_instructor" }), "other-manual" => template("other-manual", rules: { "trigger" => { "kind" => "manual" } }))
    travel_to(Time.utc(2027, 3, 1, 12)) { approve_schedule }

    travel_to(Time.utc(2027, 3, 16, 14)) do
      confirm("blockers", SecureRandom.uuid, user: @instructor)
      assert_response :forbidden
      other_admin = person("other-admin", :admin, school: @other)
      confirm("blockers", SecureRandom.uuid, user: other_admin, school: @other)
      assert_response :not_found
      confirm("blockers", SecureRandom.uuid, revision: 2)
      assert_response :conflict
      assert_equal "draft_changed", payload.fetch("code")
      confirm("welcome", SecureRandom.uuid)
      assert_response :unprocessable_entity
      assert_equal "manual_entry_unavailable", payload.fetch("code")
      confirm("blockers", "short")
      assert_response :unprocessable_entity
      assert_equal "invalid_request", payload.fetch("code")
      assert_equal 0, CohortEmailOccurrence.where(school_id: @school.id).count

      reused = SecureRandom.uuid
      confirm("blockers", reused)
      assert_response :created
      assert_equal "Instructor Synthetic", read_timeline.fetch("entries").find { |entry| entry["key"] == "blockers" }.dig("signer", "name")
      confirm("other-manual", reused)
      assert_response :conflict
      assert_equal "request_reused", payload.fetch("code")

      SchoolMembership.find_by!(school: @school, user: @instructor).update!(state: :revoked)
      confirm("blockers", SecureRandom.uuid)
      assert_response :unprocessable_entity
      assert_equal "unavailable_signer", payload.fetch("code")
      # The already queued confirmation still replays.
      confirm("blockers", reused)
      assert_response :ok
    end
    assert_equal 1, CohortEmailOccurrence.where(school_id: @school.id, source_kind: "manual").count
  end

  test "reapproval carries an unchanged manual send forward and stops unsent mail when its copy changed" do
    learner = person("learner", :student)
    enroll(learner)
    manual = template("blockers", rules: { "trigger" => { "kind" => "manual" } })
    pin_entries("welcome" => dated_template, "blockers" => manual)
    travel_to(Time.utc(2027, 3, 1, 12)) { approve_schedule }
    travel_to(Time.utc(2027, 3, 16, 16, 30)) { confirm("blockers", SecureRandom.uuid) }
    plan_at(Time.utc(2027, 3, 16, 16, 35))
    occurrence = CohortEmailOccurrence.where(school_id: @school.id, source_kind: "manual").sole
    delivery = CohortEmailRecipientDelivery.where(occurrence_id: occurrence.id).sole
    assert_equal Time.utc(2027, 3, 17, 14), delivery.next_eligible_at

    pin_entries("welcome" => dated_template(key: "welcome", number: 2), "blockers" => manual)
    travel_to(Time.utc(2027, 3, 16, 17)) { approve_schedule }
    assert_equal CohortEmailScheduleRevision.active.find_by!(cohort: @cohort).id, occurrence.reload.schedule_revision_id
    assert_equal [ "active", "planned" ], [ occurrence.state, delivery.reload.state ]

    changed = template("blockers", number: 2, rules: { "trigger" => { "kind" => "manual" } })
    pin_entries("welcome" => dated_template(key: "welcome", number: 2), "blockers" => changed)
    travel_to(Time.utc(2027, 3, 16, 18)) { approve_schedule }
    assert_equal [ "cancelled", "cancelled", "schedule_entry_removed" ], [ occurrence.reload.state, delivery.reload.state, delivery.reason_code ]
    dispatch_at(Time.utc(2027, 3, 17, 14))
    assert_empty @sent_payloads
  end

  test "certificate issue and explicit reissue have distinct opaque identities and revoked certificates fail eligibility" do
    learner = person("graduate", :student)
    enrollment = enroll(learner)
    passing_submission(enrollment)

    statements = capture_sql { in_school(@instructor) { CourseCompletion.evaluate!(Enrollment.find(enrollment.id), actor: @instructor) } }
    assert_completion_locks(statements, trigger: true)
    first = enrollment.certificates.sole
    original = trigger_for(first)
    assert_match(/\Ak1:[0-9a-f]{64}\z/, original.source_key)
    assert_equal first.issued_at, original.occurred_at
    assert_equal false, original.planned

    # Recording the same certificate again keeps one fact.
    Enrollment.transaction do
      CohortEmails::TriggerRecorder.record_certificate_issued!(certificate: first, enrollment:, cohort: @cohort, user: learner)
    end
    assert_equal 1, CohortEmailTriggerEvent.where(school_id: @school.id, kind: "certificate_issued").count

    statements = capture_sql do
      as_user(@instructor) do |headers|
        post "/api/v1/enrollments/#{enrollment.id}/certificate/reissue", params: { reason: "Corrected the course title" }, headers:, as: :json
      end
    end
    assert_response :success
    assert_completion_locks(statements, trigger: true)
    second = enrollment.certificates.active.sole
    reissued = trigger_for(second)
    refute_equal original.source_key, reissued.source_key
    assert_equal 2, CohortEmailTriggerEvent.where(school_id: @school.id, kind: "certificate_issued").count
    refute CohortEmails::CertificateOccasion.new(original).eligible?, "The replaced certificate no longer qualifies"
    assert CohortEmails::CertificateOccasion.new(reissued).eligible?
    assert_equal second, CohortEmails::CertificateOccasion.new(reissued).certificate

    statements = capture_sql do
      as_user(@instructor) do |headers|
        post "/api/v1/enrollments/#{enrollment.id}/certificate/revoke", params: { reason: "Issued in error" }, headers:, as: :json
      end
    end
    assert_response :success
    assert_completion_locks(statements, trigger: false)
    assert_empty statements.grep(EMAIL_WRITE)
    refute CohortEmails::CertificateOccasion.new(reissued.reload).eligible?
    assert_equal 2, CohortEmailTriggerEvent.where(school_id: @school.id, kind: "certificate_issued").count

    # Live certificate email stays off: planning leaves certificate facts unplanned.
    certificate_email = template("certificate", rules: { "trigger" => { "kind" => "certificate_issued" } })
    pin_entries("welcome" => dated_template, "certificate" => certificate_email)
    approve_schedule
    plan_at(Time.current + 5.minutes)
    assert_equal 0, CohortEmailOccurrence.where(school_id: @school.id, source_kind: "event_trigger").count
    assert CohortEmailTriggerEvent.where(school_id: @school.id, kind: "certificate_issued").all? { |event| !event.planned }
  end

  test "batch grading issues the certificate fact under user and cohort prelocks taken before enrollments" do
    learner = person("batch-learner", :student)
    enrollment = enroll(learner)
    submission = Submission.create!(user: learner, enrollment:, content_block: @project, submission_type: :text_submission, text: "Synthetic")
    statements = capture_sql { batch_grade(submission) }
    assert_response :success, response.body
    users = statements.index { |sql| sql.match?(/FROM "users".*IN \(\?, \?\).*FOR SHARE/m) }
    cohorts = statements.index { |sql| sql.match?(/FROM "cohorts".*FOR SHARE/m) }
    enrollments = statements.index { |sql| sql.match?(/FROM "enrollments".*FOR NO KEY UPDATE/m) }
    insert = statements.index { |sql| sql.match?(/INSERT INTO "cohort_email_trigger_events"/) }
    assert users && cohorts && enrollments && insert, statements.grep(/FOR |cohort_email_trigger/).inspect
    assert_operator statements.index { |sql| sql.match?(/FROM "curricula".*FOR SHARE/m) }, :<, users
    assert_operator users, :<, cohorts
    assert_operator cohorts, :<, enrollments
    assert_operator enrollments, :<, insert
    assert_equal enrollment.certificates.sole.issued_by, @instructor
    assert_equal 1, CohortEmailTriggerEvent.where(school_id: @school.id, kind: "certificate_issued", recipient_user_id: learner.id).count
  end

  test "a progress hold from a removed module clears after rebinding and reapproval, then sends" do
    second = CurriculumModule.create!(curriculum: @curriculum, name: "Second", position: 1, day_offset: 0, schedule_days: "weekdays")
    Lesson.create!(curriculum_module: second, title: "Second lesson", position: 0, release_day: 0, published: true, required: true)
      .content_blocks.create!(block_type: :text, position: 0, body: "Read the notes.")
    assigned = { "assigned" => true, "unlocked" => true }
    @cohort.update!(content_defaults: { @module.id.to_s => assigned, second.id.to_s => assigned })
    bind = ->(module_id) do
      @config.update!(phase_bindings: { "live" => { "label" => "Live class", "start_anchor" => { "kind" => "cohort_start" },
        "end_anchor" => { "kind" => "cohort_end" }, "progress_module_ids" => [ module_id ] } })
    end
    bind.call(@module.id)
    follow_up = template("follow-up", rules: {
      "trigger" => { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 3 },
      "progress_scope" => { "kind" => "phase", "phase_key" => "live" },
      "variants" => [ { "key" => "great_start", "progress_filter" => "started", "enabled" => true, "category" => "optional",
        "subject" => "Great start", "body" => "Keep going." } ]
    })
    pin_entries("follow-up" => follow_up)
    learner = person("waiting", :student)
    travel_to(Time.utc(2027, 2, 20, 12)) do
      enrollment = enroll(learner)
      ModuleAssignment.create!(enrollment:, curriculum_module: second, unlocked: true, **enrollment.teaching_assignment_keys)
      approve_schedule
    end
    plan_at(Time.utc(2027, 3, 4, 13)) # three days after start; 09:00 CST is 15:00 UTC
    delivery = CohortEmailRecipientDelivery.find_by!(school_id: @school.id, recipient_user_id: learner.id)

    # The bound module stops being assigned to the cohort after approval.
    @cohort.update!(content_defaults: { @module.id.to_s => assigned.merge("assigned" => false), second.id.to_s => assigned })
    dispatch_at(Time.utc(2027, 3, 4, 15))
    assert_empty @sent_payloads
    assert_equal [ "review_required", "progress_unavailable" ], delivery.reload.values_at(:state, :reason_code)
    item = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: delivery.id)
    assert_equal "reapproval_required", item.reason_code

    bind.call(second.id)
    travel_to(Time.utc(2027, 3, 4, 15, 10)) { approve_schedule }
    assert_equal [ "planned", nil ], delivery.reload.values_at(:state, :reason_code)
    assert_equal "reapproved", item.reload.resolution_code
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: delivery.id)

    dispatch_at(Time.utc(2027, 3, 4, 15, 20))
    assert_equal [ "accepted", nil ], delivery.reload.values_at(:state, :variant_key)
    assert_equal [ [ learner.email, "Follow-up subject" ] ], @sent_payloads.map { |sent| sent.values_at("to", "subject") }
  end

  test "a progress hold on an unchanged entry is tried again at the next reapproval without touching other deliveries" do
    @cohort.update!(content_defaults: { @module.id.to_s => { "assigned" => true, "unlocked" => true } })
    follow_up = template("follow-up", rules: {
      "trigger" => { "kind" => "date_offset", "anchor" => "cohort_start", "offset_days" => 3 },
      "variants" => [ { "key" => "great_start", "progress_filter" => "started", "enabled" => true, "category" => "optional",
        "subject" => "Great start", "body" => "Keep going." } ]
    })
    pin_entries("follow-up" => follow_up)
    held_learner = person("held", :student)
    sent_learner = person("sent", :student)
    held_enrollment = nil
    travel_to(Time.utc(2027, 2, 20, 12)) do
      held_enrollment = enroll(held_learner)
      enroll(sent_learner)
      approve_schedule
    end
    plan_at(Time.utc(2027, 3, 4, 13))
    held, sent = [ held_learner, sent_learner ].map do |learner|
      CohortEmailRecipientDelivery.find_by!(school_id: @school.id, recipient_user_id: learner.id)
    end

    # One learner's progress cannot be read at dispatch. Nothing about the entry changes.
    original = LearnerProgress.method(:new)
    failing = lambda do |enrollment, **options|
      raise ArgumentError, "unreadable synthetic progress" if enrollment.id == held_enrollment.id

      original.call(enrollment, **options)
    end
    LearnerProgress.stub(:new, failing) { dispatch_at(Time.utc(2027, 3, 4, 15)) }
    assert_equal [ "review_required", "progress_unavailable" ], held.reload.values_at(:state, :reason_code)
    assert_equal "accepted", sent.reload.state
    item = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: held.id)
    occurrence = held.occurrence
    unchanged = -> { [ occurrence.reload.attributes.slice(*%w[state initial_fanout_last_enrollment_id initial_fanout_completed_at
      scheduled_at expires_at]), sent.reload.attributes.except("updated_at") ] }
    before = unchanged.call

    # An unrelated edit gives the admin a schedule to reapprove; the follow-up entry's digest is the same.
    pin_entries("follow-up" => follow_up, "welcome" => dated_template)
    travel_to(Time.utc(2027, 3, 4, 15, 10)) { approve_schedule }
    assert_equal [ "planned", nil ], held.reload.values_at(:state, :reason_code)
    assert_equal "reapproved", item.reload.resolution_code
    after = unchanged.call
    assert_equal before.first, after.first
    assert_equal before.last.except("schedule_revision_id"), after.last.except("schedule_revision_id")

    dispatch_at(Time.utc(2027, 3, 4, 15, 20))
    assert_equal "accepted", held.reload.state
    assert_equal [ sent_learner.email, held_learner.email ], @sent_payloads.map { |payload| payload.fetch("to") }
  end

  test "an unchanged manual occasion retries an unattempted progress hold on reapproval without fresh fanout" do
    @cohort.update!(content_defaults: { @module.id.to_s => { "assigned" => true, "unlocked" => true } })
    manual = template("blockers", rules: {
      "trigger" => { "kind" => "manual" },
      "variants" => [ { "key" => "great_start", "progress_filter" => "started", "enabled" => true, "category" => "optional",
        "subject" => "Great start", "body" => "Keep going." } ]
    })
    pin_entries("welcome" => dated_template, "blockers" => manual)
    held_learner = person("manual-held", :student)
    sent_learner = person("manual-sent", :student)
    held_enrollment = nil
    travel_to(Time.utc(2027, 3, 1, 12)) do
      held_enrollment = enroll(held_learner)
      enroll(sent_learner)
      approve_schedule
    end
    travel_to(Time.utc(2027, 3, 16, 13, 30)) { confirm("blockers", SecureRandom.uuid) }
    assert_response :created
    plan_at(Time.utc(2027, 3, 16, 13, 40))

    occurrence = CohortEmailOccurrence.where(school_id: @school.id, source_kind: "manual").sole
    held, sent = [ held_learner, sent_learner ].map do |learner|
      CohortEmailRecipientDelivery.find_by!(school_id: @school.id, occurrence_id: occurrence.id, recipient_user_id: learner.id)
    end

    original = LearnerProgress.method(:new)
    failing = lambda do |enrollment, **options|
      raise ArgumentError, "unreadable synthetic progress" if enrollment.id == held_enrollment.id

      original.call(enrollment, **options)
    end
    LearnerProgress.stub(:new, failing) { dispatch_at(Time.utc(2027, 3, 16, 14)) }
    assert_equal [ "review_required", "progress_unavailable" ], held.reload.values_at(:state, :reason_code)
    assert_equal "accepted", sent.reload.state
    item = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: held.id)

    late_learner = person("manual-late", :student)
    travel_to(Time.utc(2027, 3, 16, 14, 5)) { enroll(late_learner) }
    unchanged = -> { [ occurrence.reload.attributes.slice(*%w[state initial_fanout_last_enrollment_id initial_fanout_completed_at
      staff_fanout_completed_at scheduled_at expires_at]), sent.reload.attributes.except("updated_at") ] }
    before = unchanged.call

    pin_entries("welcome" => dated_template(number: 2), "blockers" => manual)
    travel_to(Time.utc(2027, 3, 16, 14, 10)) { approve_schedule }
    assert_equal CohortEmailScheduleRevision.active.find_by!(cohort: @cohort).id, occurrence.reload.schedule_revision_id
    assert_equal [ "planned", nil ], held.reload.values_at(:state, :reason_code)
    assert_equal "reapproved", item.reload.resolution_code
    assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: held.id)
    after = unchanged.call
    assert_equal before.first, after.first
    assert_equal before.last.except("schedule_revision_id"), after.last.except("schedule_revision_id")

    plan_at(Time.utc(2027, 3, 16, 14, 15))
    assert_nil CohortEmailRecipientDelivery.find_by(school_id: @school.id, occurrence_id: occurrence.id, recipient_user_id: late_learner.id)

    dispatch_at(Time.utc(2027, 3, 16, 14, 20))
    assert_equal "accepted", held.reload.state
    assert_equal [ sent_learner.email, held_learner.email ], @sent_payloads.map { |sent_mail| sent_mail.fetch("to") }
  end

  test "unchanged manual progress retry preserves hold, cutoff, attempt, resolved, ad-hoc and changed-copy controls" do
    @cohort.update!(content_defaults: { @module.id.to_s => { "assigned" => true, "unlocked" => true } })
    manual = template("blockers", rules: {
      "trigger" => { "kind" => "manual" },
      "variants" => [ { "key" => "great_start", "progress_filter" => "started", "enabled" => true, "category" => "optional",
        "subject" => "Great start", "body" => "Keep going." } ]
    })
    pin_entries("welcome" => dated_template, "blockers" => manual)
    learners = %w[retry unrelated cutoff attempted ambiguous uncertain].index_with { |name| person("ctrl-#{name}", :student) }
    travel_to(Time.utc(2027, 3, 1, 12)) do
      learners.each_value { |learner| enroll(learner) }
      approve_schedule
    end

    travel_to(Time.utc(2027, 3, 16, 13, 30)) do
      confirm("blockers", SecureRandom.uuid)
      assert_response :created
    end
    active_occurrence = CohortEmailOccurrence.where(school_id: @school.id, source_kind: "manual").sole

    travel_to(Time.utc(2027, 3, 16, 13, 31)) do
      confirm("blockers", SecureRandom.uuid)
      assert_response :created
    end
    resolved_occurrence = CohortEmailOccurrence.where(school_id: @school.id, source_kind: "manual").where.not(id: active_occurrence.id).sole

    travel_to(Time.utc(2027, 3, 16, 13, 32)) do
      confirm("blockers", SecureRandom.uuid)
      assert_response :created
    end
    completed_occurrence = CohortEmailOccurrence.where(school_id: @school.id, source_kind: "manual")
      .where.not(id: [ active_occurrence.id, resolved_occurrence.id ]).sole

    plan_at(Time.utc(2027, 3, 16, 13, 40))

    reapprove_at = Time.utc(2027, 3, 16, 14, 10)
    deliveries = learners.transform_values do |learner|
      CohortEmailRecipientDelivery.find_by!(school_id: @school.id, occurrence_id: active_occurrence.id, recipient_user_id: learner.id)
    end
    deliveries.fetch("retry").update!(state: "review_required", reason_code: "progress_unavailable")
    deliveries.fetch("unrelated").update!(state: "review_required", reason_code: "missing_required_field")
    deliveries.fetch("cutoff").update!(state: "review_required", reason_code: "progress_unavailable", resolved_cutoff_at: reapprove_at)
    deliveries.fetch("attempted").update!(state: "review_required", reason_code: "progress_unavailable",
      first_attempted_at: Time.utc(2027, 3, 16, 14), replay_deadline_at: Time.utc(2027, 3, 17, 14), attempt_number: 1)
    deliveries.fetch("ambiguous").update!(state: "review_required", reason_code: "progress_unavailable", ever_ambiguous: true)
    deliveries.fetch("uncertain").update!(state: "retryable_uncertain", reason_code: "provider_timeout",
      first_attempted_at: Time.utc(2027, 3, 16, 14), replay_deadline_at: Time.utc(2027, 3, 17, 14), attempt_number: 1, ever_ambiguous: true)

    open_items = %w[retry unrelated cutoff attempted ambiguous].index_with do |key|
      delivery = deliveries.fetch(key)
      CohortEmailAttentionItem.create_or_find_open!(cohort: @cohort, dedupe_key: "reapproval_required:delivery:#{delivery.id}",
        reason_code: "reapproval_required", schedule_revision_id: active_occurrence.schedule_revision_id,
        occurrence_id: active_occurrence.id, recipient_delivery_id: delivery.id)
    end

    resolved_delivery = CohortEmailRecipientDelivery.find_by!(school_id: @school.id, occurrence_id: resolved_occurrence.id,
      recipient_user_id: learners.fetch("retry").id)
    resolved_delivery.update!(state: "review_required", reason_code: "progress_unavailable")
    resolved_occurrence.update!(message_snapshot: resolved_occurrence.message_snapshot.merge("resolved_separately" => true))

    completed_delivery = CohortEmailRecipientDelivery.find_by!(school_id: @school.id, occurrence_id: completed_occurrence.id,
      recipient_user_id: learners.fetch("retry").id)
    completed_delivery.update!(state: "review_required", reason_code: "progress_unavailable")
    completed_occurrence.update!(state: "completed")

    ad_hoc_occurrence = CohortEmailOccurrence.create!(school: @school, cohort: @cohort,
      template_key: CohortEmails::AdHocIntent::TEMPLATE_KEY, occurrence_key: "manual:ad-hoc-progress",
      source_kind: "manual", source_key: "ad-hoc-progress", activation_version: @setting.reload.cohort_email_activation_version,
      state: "active", message_snapshot: { "name" => "One-off" })
    ad_hoc_delivery = CohortEmailRecipientDelivery.create!(school: @school, occurrence: ad_hoc_occurrence,
      recipient_user: learners.fetch("retry"), recipient_key: "k1:#{"12" * 32}",
      state: "review_required", reason_code: "progress_unavailable", next_eligible_at: Time.utc(2027, 3, 16, 14),
      resolved_cutoff_at: Time.utc(2027, 3, 17, 14))

    prior_revision_id = active_occurrence.schedule_revision_id
    pin_entries("welcome" => dated_template(number: 2), "blockers" => manual)
    travel_to(reapprove_at) { approve_schedule }

    assert_equal [ "planned", nil ], deliveries.fetch("retry").reload.values_at(:state, :reason_code)
    assert_equal "reapproved", open_items.fetch("retry").reload.resolution_code

    assert_equal [ "review_required", "missing_required_field" ], deliveries.fetch("unrelated").reload.values_at(:state, :reason_code)
    assert_equal [ "review_required", "progress_unavailable" ], deliveries.fetch("cutoff").reload.values_at(:state, :reason_code)
    assert_equal [ "review_required", "progress_unavailable" ], deliveries.fetch("attempted").reload.values_at(:state, :reason_code)
    assert_equal [ "review_required", "progress_unavailable" ], deliveries.fetch("ambiguous").reload.values_at(:state, :reason_code)
    assert_equal [ "retryable_uncertain", "provider_timeout" ], deliveries.fetch("uncertain").reload.values_at(:state, :reason_code)
    %w[unrelated cutoff attempted ambiguous].each do |key|
      assert_nil open_items.fetch(key).reload.resolved_at, "Expected #{key} attention item to remain open"
    end

    assert_equal prior_revision_id, resolved_occurrence.reload.schedule_revision_id
    assert_equal [ "review_required", "progress_unavailable" ], resolved_delivery.reload.values_at(:state, :reason_code)
    assert_equal "completed", completed_occurrence.reload.state
    assert_equal [ "review_required", "progress_unavailable" ], completed_delivery.reload.values_at(:state, :reason_code)
    assert_nil ad_hoc_occurrence.reload.schedule_revision_id
    assert_equal [ "review_required", "progress_unavailable" ], ad_hoc_delivery.reload.values_at(:state, :reason_code)

    # A changed copy still cancels unsent deliveries instead of retrying a progress hold.
    deliveries.fetch("retry").update!(state: "review_required", reason_code: "progress_unavailable")
    changed = template("blockers", number: 2, rules: {
      "trigger" => { "kind" => "manual" },
      "variants" => [ { "key" => "great_start", "progress_filter" => "started", "enabled" => true, "category" => "optional",
        "subject" => "Great start", "body" => "Keep going." } ]
    })
    pin_entries("welcome" => dated_template(number: 2), "blockers" => changed)
    travel_to(Time.utc(2027, 3, 16, 14, 20)) { approve_schedule }
    assert_equal "cancelled", active_occurrence.reload.state
    assert_equal [ "cancelled", "schedule_entry_removed" ], deliveries.fetch("retry").reload.values_at(:state, :reason_code)
  end

  test "approval and adoption keep recent manual sends and one-off occasions without an entry stay unlisted" do
    manual = template("blockers", rules: { "trigger" => { "kind" => "manual" } })
    pin_entries("welcome" => dated_template, "blockers" => manual)
    travel_to(Time.utc(2027, 3, 1, 12)) { approve_schedule }
    travel_to(Time.utc(2027, 3, 16, 13, 30)) { confirm("blockers", SecureRandom.uuid) }
    assert_response :created
    queued = payload.dig("manual_send", "id")
    CohortEmailOccurrence.create!(school: @school, cohort: @cohort, template_key: "one-off", occurrence_key: "manual:one-off",
      source_kind: "manual", source_key: "one-off", activation_version: @setting.reload.cohort_email_activation_version,
      state: "active", message_snapshot: { "name" => "One-off" })

    travel_to(Time.utc(2027, 3, 16, 13, 35)) do
      assert_equal [ [ queued, "blockers" ] ], read_timeline.fetch("manual_sends").map { |send| send.values_at("id", "entry_key") }
      adopt = template("welcome", number: 2, rules: { "trigger" => { "kind" => "date_offset", "anchor" => "cohort_end", "offset_days" => 0 } })
      review = read_timeline
      as_user(@admin) do |headers|
        patch "/api/v1/cohorts/#{@cohort.id}/email_schedule/template", headers:, as: :json,
          params: review.slice("activation_version", "draft_fingerprint").merge(entry_key: "welcome", template_version_id: adopt.id)
      end
      assert_response :ok, response.body
      OpenapiContract.validate_request!(request)
      assert_equal [ queued ], payload.fetch("manual_sends").pluck("id")

      approve_schedule
      OpenapiContract.validate_request!(request)
      assert_equal [ [ queued, "blockers" ] ], payload.fetch("manual_sends").map { |send| send.values_at("id", "entry_key") }
    end
  end

  test "off-school certificate, batch grading and manual paths write no cohort email rows and call no provider" do
    @setting.update!(features: { "cohort_emails" => false, "certificates" => true })
    ENV.delete(KEY_ENV)
    batch_learner = person("off-batch", :student)
    batch_enrollment = enroll(batch_learner)
    submission = Submission.create!(user: batch_learner, enrollment: batch_enrollment, content_block: @project,
      submission_type: :text_submission, text: "Synthetic")
    learner = person("off-graduate", :student)
    enrollment = enroll(learner)
    passing_submission(enrollment)

    statements = capture_sql do
      batch_grade(submission)
      assert_response :success, response.body
      in_school(@instructor) { CourseCompletion.evaluate!(Enrollment.find(enrollment.id), actor: @instructor) }
      as_user(@instructor) do |headers|
        post "/api/v1/enrollments/#{enrollment.id}/certificate/reissue", params: { reason: "Synthetic reissue" }, headers:, as: :json
        assert_response :success
        post "/api/v1/enrollments/#{enrollment.id}/certificate/revoke", params: { reason: "Synthetic revoke" }, headers:, as: :json
        assert_response :success
      end
      confirm("blockers", SecureRandom.uuid)
      assert_response :unprocessable_entity
      assert_equal "cohort_email_unavailable", payload.fetch("code")
      dispatch_at(Time.current, transport: refusing_transport)
    end

    assert_equal 1, batch_enrollment.certificates.count
    assert_equal 2, enrollment.certificates.count
    assert_empty statements.grep(EMAIL_WRITE), "Expected zero SQL writes to cohort_email_* tables"
    assert_empty CohortEmailTriggerEvent.where(school_id: @school.id)
    assert_empty @sent_payloads
  end

  # With prepared statements off (the transaction-pooler CI mode), binds arrive as literals.
  # Both forms compare equal once every bind or integer literal reads "?".
  def self.binds(sql) = sql.gsub(/\$\d+|(?<=[=(,\s])\d+(?=[),\s]|\z)/, "?")

  # Measured on main (3b3e1e6a) with the same fixture, warm-up and capture (non-schema, non-cached statements).
  MAIN_HEARTBEAT = 38
  MAIN_HEARTBEAT_WITHOUT_CERTIFICATES = 26
  MAIN_COMPLETION = 65
  AUTH_USER_LOCK = binds('SELECT "users".* FROM "users" WHERE "users"."id" = $1 LIMIT $2 FOR UPDATE').freeze
  GUARD_LOCK = binds('SELECT "enrollments".* FROM "enrollments" WHERE "enrollments"."id" = $1 LIMIT $2 FOR UPDATE').freeze
  BLOCK_LOCKS = [
    'SELECT "content_blocks".* FROM "content_blocks" WHERE "content_blocks"."id" = $1 LIMIT $2 FOR KEY SHARE',
    'SELECT "content_blocks"."id" FROM "content_blocks" WHERE "content_blocks"."id" = $1 LIMIT $2 FOR KEY SHARE'
  ].map { |sql| binds(sql) }.freeze
  # Progress rechecks the block by id twice.
  COMPLETION_BLOCK_LOCKS = [ BLOCK_LOCKS.last, BLOCK_LOCKS.last ].freeze
  SETTINGS_READ = binds('SELECT "school_settings".* FROM "school_settings" WHERE "school_settings"."school_id" = $1 LIMIT $2').freeze
  ENROLLMENT_REREAD = binds('SELECT "enrollments".* FROM "enrollments" WHERE "enrollments"."id" = $1 LIMIT $2').freeze
  COHORT_REREAD = binds('SELECT "cohorts".* FROM "cohorts" WHERE "cohorts"."id" = $1 LIMIT $2').freeze
  USER_PRELOCK = binds('SELECT "users".* FROM "users" WHERE "users"."id" = $1 ORDER BY "users"."id" ASC FOR SHARE').freeze
  COHORT_PRELOCK = binds('SELECT "cohorts".* FROM "cohorts" WHERE "cohorts"."id" = $1 FOR SHARE').freeze

  def test_r1_switch_off_learner_writes_add_no_locks_and_match_main_query_counts
    @setting.update!(features: { "cohort_emails" => false, "certificates" => true })
    manual, video = learner_blocks
    warm, learner = learner_with_passing_project("warm"), learner_with_passing_project("measured")
    heartbeat, completion, uncertified = travel_to(Time.utc(2027, 3, 16, 14)) do
      heartbeat(warm, video, 10)
      measured_heartbeat = capture_counted { heartbeat(learner, video, 20) }
      complete(warm, manual)
      measured_completion = capture_counted { complete(learner, manual) }
      @cohort.update!(settings: {})
      heartbeat(warm, video, 30)
      [ measured_heartbeat, measured_completion, capture_counted { heartbeat(learner, video, 40) } ]
    end

    assert_equal 1, Certificate.where(enrollment_id: Enrollment.where(user: learner).select(:id)).count
    assert_empty CohortEmailTriggerEvent.where(school_id: @school.id)
    [ heartbeat, completion, uncertified ].each do |statements|
      assert_empty statements.grep(/FROM "(users|cohorts)".*FOR (SHARE|KEY SHARE|NO KEY UPDATE)|advisory/i)
      assert_empty statements.grep(EMAIL_WRITE)
    end
    assert_equal [ AUTH_USER_LOCK, GUARD_LOCK, *BLOCK_LOCKS ], locks(heartbeat), "Same locks as main"
    assert_equal MAIN_HEARTBEAT_WITHOUT_CERTIFICATES, uncertified.size, "A cohort without certificates runs exactly main's statements"
    # Accepted exception: in a certificate cohort, one request-cached school_settings read, before the
    # guard's transaction and with no lock, decides whether this write could record a trigger.
    assert_equal MAIN_HEARTBEAT + 1, heartbeat.size
    extra = heartbeat.grep(/FROM "school_settings"/)
    assert_equal [ SETTINGS_READ ], extra
    assert_operator heartbeat.index(SETTINGS_READ), :<, heartbeat.index(GUARD_LOCK)

    # Completion runs main's statements: the guard's lock, then (where main re-locked the row FOR UPDATE)
    # a plain re-read of the locked enrollment, then fresh reads of its cohort and submission windows.
    assert_equal MAIN_COMPLETION, completion.size
    assert_equal [ GUARD_LOCK, *COMPLETION_BLOCK_LOCKS ], locks(completion)
    reread = completion.index(ENROLLMENT_REREAD)
    assert reread, completion.inspect
    assert_operator completion.index(GUARD_LOCK), :<, reread, "The enrollment is held FOR UPDATE before evaluate! re-reads it and runs its checks"
    after = completion.drop(reread + 1)
    assert after.include?(COHORT_REREAD), "The certificate opt-in is read fresh after the re-read"
    assert after.any? { |sql| sql.start_with?('SELECT "cohort_module_submission_windows".*') }, "Submission windows are read fresh"
  end

  def test_r1_switch_on_learner_prelock_locks_one_user_and_one_cohort_before_the_enrollment
    manual, video = learner_blocks
    warm, learner = learner_with_passing_project("warm"), learner_with_passing_project("measured")
    heartbeat, completion = travel_to(Time.utc(2027, 3, 16, 14)) do
      heartbeat(warm, video, 10)
      measured_heartbeat = capture_counted { heartbeat(learner, video, 20) }
      complete(warm, manual)
      [ measured_heartbeat, capture_counted { complete(learner, manual) } ]
    end

    # L4 the learner's own users row, L6 that enrollment's cohort row, then L6b the enrollment.
    assert_equal [ AUTH_USER_LOCK, USER_PRELOCK, COHORT_PRELOCK, GUARD_LOCK, *BLOCK_LOCKS ], locks(heartbeat)
    assert_equal [ USER_PRELOCK, COHORT_PRELOCK, GUARD_LOCK, *COMPLETION_BLOCK_LOCKS ], locks(completion)
    # Switch on: the heartbeat adds the settings read and the two prelocks; completion also re-reads
    # the locked enrollment, its cohort and windows as main does, then records the trigger.
    assert_equal [ MAIN_HEARTBEAT + 3, MAIN_COMPLETION + 8 ], [ heartbeat.size, completion.size ]
    assert_equal 1, CohortEmailTriggerEvent.where(school_id: @school.id, recipient_user_id: learner.id, kind: "certificate_issued").count
    assert_operator completion.index(USER_PRELOCK), :<, completion.index { |sql| sql.start_with?('INSERT INTO "certificates"') }
  end

  def test_r1_nested_rollback_in_learning_write_guard_rolls_back_the_whole_write
    learner = person("rollback", :student)
    enrollment = enroll(learner)
    [ nil, [], [ @instructor.id ] ].each do |actors|
      Enrollment.find(enrollment.id).with_learning_write_guard(request_started_at: 1.minute.ago, prelock_completion_actors: actors) do
        Enrollment.where(id: enrollment.id).update_all(completed_at: Time.current)
        raise ActiveRecord::Rollback
      end
      assert_nil enrollment.reload.completed_at, "prelock_completion_actors: #{actors.inspect}"
    end

    # Completion re-reads the locked row, but never by discarding unsaved edits.
    guarded = Enrollment.find(enrollment.id)
    error = assert_raises(ActiveRecord::ActiveRecordError) do
      in_school(learner) do
        guarded.with_learning_write_guard(request_started_at: 1.minute.ago, prelock_completion_actors: []) do |prelocked|
          guarded.completed_at = Time.current
          CourseCompletion.evaluate!(guarded, locked: true, prelocked:)
        end
      end
    end
    assert_match(/Save the enrollment/, error.message)
  end

  def test_r1_retry_after_reapproval_replays_instead_of_double_send
    enroll(person("learner", :student))
    pin_entries("welcome" => dated_template, "blockers" => template("blockers", rules: { "trigger" => { "kind" => "manual" } }))
    travel_to(Time.utc(2027, 3, 1, 12)) { approve_schedule }
    lost = SecureRandom.uuid
    travel_to(Time.utc(2027, 3, 16, 13, 30)) { confirm("blockers", lost) } # The response is lost.
    assert_response :created

    pin_entries("welcome" => dated_template(number: 2), "blockers" => CohortEmailTemplateVersion.find_by!(school: @school, template_key: "blockers"))
    travel_to(Time.utc(2027, 3, 16, 13, 40)) do
      approve_schedule
      confirm("blockers", lost, revision: 1)
      assert_response :ok
      assert_equal true, payload.fetch("replayed")
      assert_equal "active", payload.dig("manual_send", "state")
      confirm("blockers", SecureRandom.uuid, revision: 1)
      assert_response :conflict
      assert_equal "draft_changed", payload.fetch("code")
    end
    assert_equal 1, CohortEmailOccurrence.where(school_id: @school.id, source_kind: "manual").count
  end

  def test_r1_concurrent_confirmations_reusing_one_request_id_make_one_occasion
    enroll(person("learner", :student))
    pin_entries("welcome" => dated_template, "blockers" => template("blockers", rules: { "trigger" => { "kind" => "manual" } }),
      "other-manual" => template("other-manual", rules: { "trigger" => { "kind" => "manual" } }))
    travel_to(Time.utc(2027, 3, 1, 12)) { approve_schedule }

    shared = SecureRandom.uuid
    statuses = travel_to(Time.utc(2027, 3, 16, 13, 45)) do
      as_user(@admin) do |headers|
        workers = []
        Cohort.transaction do
          Cohort.lock("FOR NO KEY UPDATE").find(@cohort.id)
          %w[blockers other-manual].each do |entry_key|
            workers << in_thread { confirm_in_session(entry_key, shared, headers) }
            wait_until_blocked_or_done(workers.last)
          end
          assert workers.all?(&:alive?), "Both confirmations wait: one on the cohort, one on the request id"
        end
        workers.map { |worker| Timeout.timeout(20) { worker.value } }
      end
    end
    assert_equal [ 201, 409 ], statuses.map(&:first).sort
    assert_equal "request_reused", statuses.find { |status, _| status == 409 }.last.fetch("code")
    assert_equal 1, CohortEmailOccurrence.where(school_id: @school.id, occurrence_key: "manual:#{shared}").count
  end

  def test_r1_learner_certificate_completion_races_a_deletion_request_in_both_orders
    %i[completion_first deletion_first].each do |order|
      [ :request, :complete ].each do |transition|
        learner = person("delete-#{order}-#{transition}", :student)
        enrollment = enroll(learner)
        passing_submission(enrollment)
        if transition == :complete
          request = DataDeletionRequest.create!(user: learner)
          request.update!(status: :processing)
        end
        deletion = lambda do
          if transition == :request
            DataDeletionRequest.create!(user: learner)
          else
            DataDeletionRequest.find(request.id).update!(status: :completed, resolved_by: @admin, resolved_at: Time.current,
              retention_note: "Synthetic deletion completed")
          end
        end
        completion = lambda do
          in_school(learner) do
            Enrollment.find(enrollment.id).with_learning_write_guard(request_started_at: 1.minute.ago, prelock_completion_actors: []) do |prelocked|
              assert prelocked
              CourseCompletion.evaluate!(Enrollment.find(enrollment.id), locked: true, prelocked:)
            end
          end
        end

        worker = nil
        first, second = order == :completion_first ? [ completion, deletion ] : [ deletion, completion ]
        ApplicationRecord.transaction do
          ApplicationRecord.connection.execute("SET LOCAL lock_timeout = '#{DELETION_SHAPED_TIMEOUT}'")
          first.call
          worker = in_thread { ApplicationRecord.transaction { second.call } }
          wait_until_blocked_or_done(worker)
          assert worker.alive?, "#{order}/#{transition}: the second writer waits on the learner's users row"
        end
        Timeout.timeout(20) { worker.value }

        assert_equal 1, enrollment.certificates.count, "#{order}/#{transition}"
        triggers = CohortEmailTriggerEvent.where(school_id: @school.id, recipient_user_id: learner.id)
        # A completion committed before the learner asked to be deleted keeps its fact, which no longer
        # qualifies. Once a deletion request exists (or completes), no fact is recorded.
        expected = order == :completion_first && transition == :request ? 1 : 0
        assert_equal expected, triggers.count, "#{order}/#{transition}"
        triggers.each { |trigger| refute CohortEmails::CertificateOccasion.new(trigger).eligible? }
      end
    end
  end

  # Completion now also scrubs the learner's existing cohort email facts and locks their cohort.
  def test_a2_11_certificate_completion_races_deletion_completion_with_history_in_both_orders
    %i[completion_first deletion_first].each do |order|
      learner = person("scrub-#{order}", :student)
      enrollment = enroll(learner)
      passing_submission(enrollment)
      enrolled = CohortEmailTriggerEvent.create!(school: @school, cohort: @cohort, recipient_user: learner, kind: "first_enrollment",
        recipient_key: CohortEmails::RecipientKey.from_env.current_for(school_id: @school.id, user_id: learner.id),
        source_key: "k1:#{SecureRandom.hex(32)}", occurred_at: Time.current, capture_seq: 1)
      request = DataDeletionRequest.create!(user: learner)
      request.update!(status: :processing)
      deletion = lambda do
        DataDeletionRequest.find(request.id).update!(status: :completed, resolved_by: @admin, resolved_at: Time.current,
          retention_note: "Synthetic deletion completed")
      end
      completion = lambda do
        in_school(learner) do
          Enrollment.find(enrollment.id).with_learning_write_guard(request_started_at: 1.minute.ago, prelock_completion_actors: []) do |prelocked|
            CourseCompletion.evaluate!(Enrollment.find(enrollment.id), locked: true, prelocked:)
          end
        end
      end

      worker = nil
      first, second = order == :completion_first ? [ completion, deletion ] : [ deletion, completion ]
      ApplicationRecord.transaction do
        ApplicationRecord.connection.execute("SET LOCAL lock_timeout = '#{DELETION_SHAPED_TIMEOUT}'")
        first.call
        worker = in_thread { ApplicationRecord.transaction { second.call } }
        wait_until_blocked_or_done(worker)
        assert worker.alive?, "#{order}: the second writer waits on the learner's users row"
      end
      Timeout.timeout(20) { worker.value }

      assert_equal 1, enrollment.certificates.count, order
      assert_equal [ true, nil ], enrolled.reload.values_at(:scrubbed, :recipient_user_id), order
      assert_empty CohortEmailTriggerEvent.where(school_id: @school.id, recipient_user_id: learner.id), order
      assert_empty CohortEmailTriggerEvent.where(school_id: @school.id, kind: "certificate_issued",
        recipient_key: CohortEmails::RecipientKey.from_env.all_for(school_id: @school.id, user_id: learner.id)), order
    end
  end

  def test_r1_switch_off_concurrent_completions_issue_one_certificate
    @setting.update!(features: { "cohort_emails" => false, "certificates" => true })
    learner = person("double-complete", :student)
    enrollment = enroll(learner)
    passing_submission(enrollment)
    completion = lambda do
      in_school(learner) do
        Enrollment.find(enrollment.id).with_learning_write_guard(request_started_at: 1.minute.ago, prelock_completion_actors: []) do |prelocked|
          refute prelocked, "A switch-off school takes no prelock"
          CourseCompletion.evaluate!(Enrollment.find(enrollment.id), locked: true, prelocked:)
        end
      end
    end

    worker = nil
    first_completed_at = nil
    ApplicationRecord.transaction do
      completion.call
      first_completed_at = Enrollment.find(enrollment.id).completed_at
      worker = in_thread { completion.call }
      wait_until_blocked_or_done(worker)
      assert worker.alive?, "The second completion waits on the enrollment row the first holds FOR UPDATE"
    end
    Timeout.timeout(20) { worker.value }

    assert first_completed_at
    assert_equal 1, enrollment.certificates.count, "Exactly one certificate"
    assert_equal first_completed_at.to_i, enrollment.reload.completed_at.to_i, "Exactly one completion transition"
    assert_empty CohortEmailTriggerEvent.where(school_id: @school.id, recipient_user_id: learner.id)
  end

  def test_r1_window_only_reapproval_rebinds_without_stranding_deliveries
    learner = person("learner", :student)
    enroll(learner)
    pin_entries("welcome" => dated_template, "blockers" => template("blockers", rules: { "trigger" => { "kind" => "manual" } }))
    travel_to(Time.utc(2027, 3, 1, 12)) { approve_schedule }
    travel_to(Time.utc(2027, 3, 16, 13, 30)) { confirm("blockers", SecureRandom.uuid) }
    plan_at(Time.utc(2027, 3, 16, 13, 35))
    occurrence = CohortEmailOccurrence.where(school_id: @school.id, source_kind: "manual").sole
    delivery = CohortEmailRecipientDelivery.where(occurrence_id: occurrence.id).sole
    assert_equal Time.utc(2027, 3, 16, 14), delivery.next_eligible_at

    @config.update!(send_window_override: DAILY_NINE.merge("start_minute" => 660, "end_minute" => 720))
    travel_to(Time.utc(2027, 3, 16, 13, 45)) { approve_schedule }
    entry = CohortEmailScheduleRevision.active.find_by!(cohort: @cohort).schedule_snapshot.fetch("entries").find { |item| item["sequence_entry_key"] == "blockers" }
    assert_equal entry.fetch("material_digest"), occurrence.reload.message_snapshot.fetch("material_digest")
    assert_equal [ "active", "planned", Time.utc(2027, 3, 16, 16) ], [ occurrence.state, delivery.reload.state, delivery.next_eligible_at ]

    dispatch_at(Time.utc(2027, 3, 16, 16))
    assert_equal [ learner.email ], @sent_payloads.map { |sent| sent.fetch("to") }
    assert_equal "accepted", delivery.reload.state
  end

  test "a confirmed send held for review reopens on a reapproval that matches it and closes its attention items" do
    enroll(person("learner", :student))
    pin_entries("welcome" => dated_template, "blockers" => template("blockers", rules: { "trigger" => { "kind" => "manual" } }))
    travel_to(Time.utc(2027, 3, 1, 12)) { approve_schedule }
    travel_to(Time.utc(2027, 3, 16, 13, 30)) { confirm("blockers", SecureRandom.uuid) }
    plan_at(Time.utc(2027, 3, 16, 13, 35))
    occurrence = CohortEmailOccurrence.where(school_id: @school.id, source_kind: "manual").sole
    delivery = CohortEmailRecipientDelivery.where(occurrence_id: occurrence.id).sole

    travel_to(Time.utc(2027, 3, 16, 13, 40)) do
      Cohort.transaction do
        CohortEmails::CohortLifecycleHandler.new([ Cohort.lock("FOR NO KEY UPDATE").find(@cohort.id) ]).review_schedule!
      end
    end
    assert_equal [ "review_required", "review_required" ], [ occurrence.reload.state, delivery.reload.state ]
    items = CohortEmailAttentionItem.open.where(school_id: @school.id, cohort_id: @cohort.id)
    assert items.where(occurrence_id: occurrence.id).exists?

    travel_to(Time.utc(2027, 3, 16, 13, 45)) { approve_schedule }
    assert_equal [ "active", "planned", Time.utc(2027, 3, 16, 14) ], [ occurrence.reload.state, delivery.reload.state, delivery.next_eligible_at ]
    assert_empty items.reload, items.pluck(:reason_code, :dedupe_key).inspect
  end

  test "the dry-run plan count includes confirmed manual work and writes nothing" do
    enroll(person("learner", :student))
    pin_entries("welcome" => dated_template, "blockers" => template("blockers", rules: { "trigger" => { "kind" => "manual" } }))
    travel_to(Time.utc(2027, 3, 1, 12)) { approve_schedule }
    travel_to(Time.utc(2027, 3, 16, 13, 30)) { confirm("blockers", SecureRandom.uuid) }
    planner = CohortEmails::Planner.new(clock: -> { Time.utc(2027, 3, 16, 13, 35) })
    count = nil
    statements = capture_sql { count = planner.preview_count(school_id: @school.id) }
    assert_equal 1, count
    assert_empty statements.grep(/\A\s*(INSERT|UPDATE|DELETE)\b/i)
    assert_equal 0, CohortEmailRecipientDelivery.where(school_id: @school.id).count
  end

  test "certificate eligibility reads revocation afresh on the same occasion" do
    learner = person("same-instance", :student)
    enrollment = enroll(learner)
    passing_submission(enrollment)
    in_school(@instructor) { CourseCompletion.evaluate!(Enrollment.find(enrollment.id), actor: @instructor) }
    occasion = CohortEmails::CertificateOccasion.new(trigger_for(enrollment.certificates.sole))
    assert occasion.eligible?
    in_school(@instructor) { CourseCompletion.revoke!(Enrollment.find(enrollment.id), actor: User.find(@instructor.id), reason: "Synthetic") }
    refute occasion.eligible?
  end

  def test_r3_h1_legacy_batch_grade_reissue_guarded_completion_bulk_enroll_and_cohort_delete_locks
    # (a) Batch grading and reissue by a staff actor whose account deletion is completing. A deletion
    # locks the actor's User FOR UPDATE and then each affected Cohort. The certificate writers wait
    # at the User level, before any Cohort lock, so the deletion finishes and they proceed.
    batch_learner = person("race-batch", :student)
    batch_enrollment = enroll(batch_learner)
    submission = Submission.create!(user: batch_learner, enrollment: batch_enrollment, content_block: @project,
      submission_type: :text_submission, text: "Synthetic")
    items = [ SubmissionBatchGrade::Item.new(submission_id: submission.id, base_updated_at: submission.reload.updated_at,
      content_block_id: @project.id, content_block_updated_at: @project.reload.updated_at) ]
    context = SchoolContext.from_membership(SchoolMembership.find_by!(school: @school, user: @instructor))
    result = race_against_deletion(@instructor) do
      SubmissionBatchGrade.new(viewer: User.find(@instructor.id), grade: "B", feedback: nil, items:,
        request_started_at: 1.minute.ago, context:).call
    end
    assert_equal [ submission.id ], result.fetch(:graded).pluck(:submission_id), result.inspect
    assert_equal 1, batch_enrollment.certificates.count
    assert_equal 1, CohortEmailTriggerEvent.where(school_id: @school.id, recipient_user_id: batch_learner.id).count

    reissue_learner = person("race-reissue", :student)
    reissue_enrollment = enroll(reissue_learner)
    passing_submission(reissue_enrollment)
    in_school(@instructor) { CourseCompletion.evaluate!(Enrollment.find(reissue_enrollment.id), actor: @instructor) }
    race_against_deletion(@instructor) do
      CourseCompletion.reissue!(Enrollment.find(reissue_enrollment.id), actor: User.find(@instructor.id), reason: "Synthetic")
    end
    race_against_deletion(@instructor) do
      CourseCompletion.revoke!(Enrollment.find(reissue_enrollment.id), actor: User.find(@instructor.id), reason: "Synthetic")
    end
    assert_equal 2, CohortEmailTriggerEvent.where(school_id: @school.id, recipient_user_id: reissue_learner.id).count

    # (b) Guarded completion: the grade action (grader prelocked) and the learner's own work racing a
    # deletion and a schedule approval fence. The module access path keeps its own order: with no
    # completion prelock the guard takes no User lock after the Cohort.
    graded_learner = person("race-grade", :student)
    graded_enrollment = enroll(graded_learner)
    passing_submission(graded_enrollment)
    race_against_deletion(@instructor) do
      Enrollment.find(graded_enrollment.id).with_learning_write_guard(request_started_at: 1.minute.ago,
        prelock_completion_actors: [ @instructor.id ]) do |prelocked|
        CourseCompletion.evaluate!(Enrollment.find(graded_enrollment.id), actor: User.find(@instructor.id), locked: true, prelocked:)
      end
    end
    own_learner = person("race-own", :student)
    own_enrollment = enroll(own_learner)
    passing_submission(own_enrollment)
    race_against_deletion(own_learner) do
      Enrollment.find(own_enrollment.id).with_learning_write_guard(request_started_at: 1.minute.ago, prelock_completion_actors: []) do |prelocked|
        CourseCompletion.evaluate!(Enrollment.find(own_enrollment.id), locked: true, prelocked:)
      end
    end
    assert_equal 1, graded_enrollment.certificates.count
    assert_equal 1, own_enrollment.certificates.count
    assert_equal 1, CohortEmailTriggerEvent.where(school_id: @school.id, recipient_user_id: [ graded_learner.id, own_learner.id ]).group(:recipient_user_id).count.values.uniq.sole

    approver_learner = person("race-approver", :student)
    approver_enrollment = enroll(approver_learner)
    passing_submission(approver_enrollment)
    worker = nil
    Cohort.transaction do
      Cohort.lock("FOR NO KEY UPDATE").find(@cohort.id) # A schedule approval or module access fence
      worker = in_thread do
        in_school(approver_learner) do
          Enrollment.find(approver_enrollment.id).with_learning_write_guard(request_started_at: 1.minute.ago, prelock_completion_actors: []) do |prelocked|
            CourseCompletion.evaluate!(Enrollment.find(approver_enrollment.id), locked: true, prelocked:)
          end
        end
      end
      wait_until_blocked_or_done(worker)
      assert worker.alive?, "Completion waits for the cohort fence"
      # The fence then reads signers and locks the roster as an approval or module access would.
      User.where(id: [ approver_learner.id, @admin.id ]).order(:id).lock("FOR SHARE").load
      Enrollment.where(id: approver_enrollment.id).lock.load
    end
    Timeout.timeout(20) { worker.value }
    assert_equal 1, approver_enrollment.certificates.count

    unguarded = capture_sql { Enrollment.find(own_enrollment.id).with_learning_write_guard(request_started_at: 1.minute.ago) { } }
    assert_empty unguarded.grep(/FROM "(users|cohorts)".*FOR /m), "The module access guard path takes no new User or Cohort lock"

    # (c) Two bulk enrollments with reversed existing and new emails, racing each other and a deletion
    # of one existing learner, finish without a deadlock and keep one User per email.
    existing = [ person("bulk-a", :student), person("bulk-b", :student) ]
    emails = existing.map(&:email) + [ "#{@prefix}-new-c@example.test", "#{@prefix}-new-d@example.test" ]
    statuses = as_user(@admin) do |headers|
      sessions = [ emails, emails.reverse ].map { |order| in_thread { bulk_enroll(order, headers) } }
      deletion = in_thread do
        User.transaction do
          User.lock("FOR UPDATE").find(existing.first.id)
          Cohort.lock("FOR NO KEY UPDATE").find(@cohort.id)
        end
      end
      Timeout.timeout(30) { deletion.value }
      sessions.map { |thread| Timeout.timeout(30) { thread.value } }
    end
    assert statuses.all? { |status| status == 200 }, statuses.inspect
    created = User.where(email: emails.last(2)).to_a
    @users.concat(created)
    assert_equal 2, created.size
    assert_equal emails.sort, User.where(id: Enrollment.where(cohort: @cohort).select(:user_id), email: emails).pluck(:email).sort

    # (d) An empty draft cohort deletes after waiting for a planner's cohort lock. A cohort with
    # cohort email history refuses with 409 before any DELETE.
    draft = Cohort.create!(school_id: @school.id, curriculum: @curriculum, name: "Empty draft", start_date: Date.new(2027, 9, 1), status: :upcoming)
    waited, status = as_user(@admin) do |headers|
      deleting = nil
      blocked = Cohort.transaction do
        Cohort.lock("FOR SHARE").find(draft.id)
        deleting = in_thread { delete_cohort(draft, headers) }
        wait_until_blocked_or_done(deleting)
        deleting.alive?
      end
      [ blocked, Timeout.timeout(20) { deleting.value } ]
    end
    assert waited, "The cohort delete waits for the planner's lock"
    assert_includes [ 200, 204 ], status
    refute Cohort.exists?(draft.id)
    assert CohortEmailTriggerEvent.exists?(school_id: @school.id, cohort_id: @cohort.id)
    assert_equal 409, as_user(@admin) { |headers| delete_cohort(@cohort, headers) }
    assert Cohort.exists?(@cohort.id)
  end

  private

  # Runs work while a deletion-shaped transaction holds the actor's User FOR UPDATE, then takes the
  # cohort as a completed deletion does. Any lock-order inversion surfaces as a deadlock or timeout.
  def race_against_deletion(actor, &work)
    worker = nil
    User.transaction do
      User.connection.execute("SET LOCAL lock_timeout = '#{DELETION_SHAPED_TIMEOUT}'")
      User.lock("FOR UPDATE").find(actor.id)
      worker = in_thread { in_school(actor) { work.call } }
      wait_until_blocked_or_done(worker)
      assert worker.alive?, "The certificate writer waits for the actor's User lock"
      # A writer that took the Cohort before the User would make this time out (or deadlock).
      Cohort.lock("FOR NO KEY UPDATE").find(@cohort.id)
    end
    Timeout.timeout(20) { worker.value }
  end

  # Requests resolve the school before completion reads its switches. Direct calls do the same.
  def in_school(user, &)
    SchoolContext::Request.set(context: SchoolContext.from_membership(SchoolMembership.find_by!(school: @school, user:)), &)
  end

  def person(suffix, role, school: @school)
    identity = "#{@prefix}-#{suffix}"
    user = User.create!(clerk_id: identity, email: "#{identity}@example.test", role:, first_name: suffix.split("-").first.capitalize,
      last_name: "Synthetic")
    @users << user
    school.school_memberships.create!(user:, role:, state: :active)
    user
  end

  def enroll(learner)
    enrollment = Enrollment.create!(user: learner, cohort: @cohort, status: :active)
    ModuleAssignment.create!(enrollment:, curriculum_module: @module, unlocked: true, **enrollment.teaching_assignment_keys)
    enrollment
  end

  def passing_submission(enrollment)
    Submission.create!(user: enrollment.user, enrollment:, content_block: @project, submission_type: :text_submission,
      text: "Synthetic", grade: "A", graded_by_id: @instructor.id, graded_at: Time.current)
  end

  def trigger_for(certificate)
    keys = CohortEmails::RecipientKey.source_key_all_for(school_id: @school.id, kind: "certificate_issued", raw_id: certificate.id)
    CohortEmailTriggerEvent.where(school_id: @school.id, kind: "certificate_issued", source_key: keys).sole
  end

  def template(key, number: 1, rules: {})
    CohortEmailTemplateVersion.create!(school: @school, template_key: key, version: number, name: key.humanize,
      subject: "#{key.humanize} subject", body: "Hello {first_name}, version #{number}", rules:)
  end

  def dated_template(key: "welcome", number: 1)
    CohortEmailTemplateVersion.find_by(school: @school, template_key: key, version: number) ||
      template(key, number:, rules: { "trigger" => { "kind" => "date_offset", "anchor" => "cohort_end", "offset_days" => 0 } })
  end

  def pin_entries(map)
    entries = map.map do |entry_key, version|
      { "key" => entry_key, "template_key" => version.template_key, "template_version_id" => version.id, "variant_overrides" => {} }
    end
    @config.update!(sequence_overrides: { "mode" => "custom", "entries" => entries, "omitted_keys" => [] })
  end

  def read_timeline
    as_user(@admin) { |headers| get "/api/v1/cohorts/#{@cohort.id}/email_timeline", headers: }
    assert_response :ok
    payload
  end

  def approve_schedule
    review = read_timeline
    assert_empty review.fetch("validation_errors"), review.inspect
    as_user(@admin) do |headers|
      post "/api/v1/cohorts/#{@cohort.id}/email_schedule/approve", params: review.slice("activation_version", "draft_fingerprint"), headers:, as: :json
    end
    assert_response :ok, response.body
  end

  def confirm(entry_key, request_id, user: @admin, school: @school, revision: nil)
    revision ||= CohortEmailScheduleRevision.active.find_by(cohort: @cohort)&.revision || 1
    as_user(user, school:) do |headers|
      post "/api/v1/cohorts/#{@cohort.id}/email_schedule/manual_sends", headers:, as: :json, params: {
        entry_key:, client_request_id: request_id, revision:,
        activation_version: SchoolSetting.find_by!(school_id: school.id).cohort_email_activation_version
      }
    end
  end

  def learner_blocks
    manual = @lesson.content_blocks.create!(title: "Confirm", block_type: :exercise, position: 1, submission_type: :manual_complete)
    video = @lesson.content_blocks.create!(block_type: :video, position: 2, title: "Intro", video_url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
    [ manual, video ]
  end

  def learner_with_passing_project(suffix)
    person(suffix, :student).tap { |learner| passing_submission(enroll(learner)) }
  end

  def heartbeat(user, video, seconds)
    as_user(user) do |headers|
      patch "/api/v1/content_blocks/#{video.id}/video_progress", headers:, as: :json,
        params: { cohort_id: @cohort.id, last_position_seconds: seconds, total_watched_seconds: seconds, duration_seconds: 600 }
    end
    assert_response :success
  end

  def complete(user, manual)
    as_user(user) do |headers|
      patch "/api/v1/progress", params: { content_block_id: manual.id, cohort_id: @cohort.id, status: "completed" }, headers:, as: :json
    end
    assert_response :success
  end

  # What runs against the database: schema loads and query-cache hits are left out.
  def capture_counted
    statements = []
    callback = lambda do |*, event|
      statements << self.class.binds(event.fetch(:sql).gsub(/\s+/, " ").strip) unless event[:name] == "SCHEMA" || event[:cached]
    end
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
    statements
  end

  def locks(statements) = statements.grep(/ FOR (UPDATE|NO KEY UPDATE|SHARE|KEY SHARE)\z|advisory/i)

  def confirm_in_session(entry_key, request_id, headers)
    session = open_session
    revision = CohortEmailScheduleRevision.active.find_by(cohort: @cohort).revision
    session.post "/api/v1/cohorts/#{@cohort.id}/email_schedule/manual_sends", headers:, as: :json, params: {
      entry_key:, client_request_id: request_id, revision:, activation_version: @setting.reload.cohort_email_activation_version
    }
    [ session.response.status, session.response.parsed_body ]
  end

  def batch_grade(submission)
    submission.reload
    as_user(@instructor) do |headers|
      post "/api/v1/submissions/batch_grade", headers:, as: :json, params: { grade: "B", items: [ {
        submission_id: submission.id, base_submission_updated_at: submission.updated_at.iso8601(6),
        expected_content_block_id: @project.id, expected_content_block_updated_at: @project.reload.updated_at.iso8601(6)
      } ] }
    end
  end

  def bulk_enroll(emails, headers)
    session = open_session
    session.post "/api/v1/cohorts/#{@cohort.id}/enrollments/bulk", headers:, as: :json,
      params: { rows: emails.map { |email| { email: } } }
    session.response.status
  end

  def delete_cohort(cohort, headers)
    session = open_session
    session.delete "/api/v1/cohorts/#{cohort.id}", headers: headers
    session.response.status
  end

  def plan_at(instant)
    CohortEmails::Planner.new(clock: -> { instant }).call(school_id: @school.id)
  end

  def refusing_transport
    transport = Object.new
    transport.define_singleton_method(:post!) { |*| raise "No provider call is expected" }
    transport
  end

  def dispatch_at(instant, transport: nil)
    sent = @sent_payloads
    transport ||= Object.new.tap do |stub|
      stub.define_singleton_method(:post!) do |attempt, **|
        CohortEmails::Transport.require_committed_transaction!
        sent << JSON.parse(attempt.replay_body)
        CohortEmails::Transport::Response.new(status: 200, body: JSON.generate(id: "mc-#{attempt.id}"), headers: "")
      end
    end
    elapsed = 0
    CohortEmails::Dispatcher.new(transport:, clock: -> { instant }, live_clock: -> { instant },
      monotonic: -> { elapsed }, sleeper: ->(seconds) { elapsed += seconds }).call(school_id: @school.id)
  end

  def capture_sql
    queries = []
    callback = lambda { |*, event| queries << self.class.binds(event.fetch(:sql)) }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
    queries
  end

  # The learner and the actor are locked together, before the cohort and the enrollment.
  def assert_completion_locks(statements, trigger:)
    users = statements.index { |sql| sql.match?(/FROM "users".*IN \(\?, \?\).*FOR SHARE/m) }
    cohorts = statements.index { |sql| sql.match?(/FROM "cohorts".*FOR SHARE/m) }
    enrollments = statements.index { |sql| sql.match?(/FROM "enrollments".*FOR NO KEY UPDATE/m) }
    certificate = statements.index { |sql| sql.match?(/(INSERT INTO|UPDATE) "certificates"/) }
    assert users && enrollments && certificate, statements.grep(/FOR |certificates/).inspect
    assert_operator users, :<, enrollments
    assert_operator enrollments, :<, certificate
    if trigger
      insert = statements.index { |sql| sql.match?(/INSERT INTO "cohort_email_trigger_events"/) }
      assert cohorts && insert, statements.grep(/FOR |cohort_email_trigger/).inspect
      assert_operator users, :<, cohorts
      assert_operator cohorts, :<, enrollments
      assert_operator certificate, :<, insert
    end
  end

  def as_user(user, school: @school)
    ClerkAuth.stub(:verify, { "sub" => user.clerk_id, "email" => user.email }) do
      yield({ "Authorization" => "Bearer #{user.clerk_id}", "X-School-Slug" => school.slug })
    end
  end

  def payload = response.parsed_body
end
