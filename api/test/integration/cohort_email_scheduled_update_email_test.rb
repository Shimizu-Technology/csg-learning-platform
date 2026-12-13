require "test_helper"
require "minitest/mock"
require_relative "../support/row_lock_race_helpers"

# "Also email" on a scheduled cohort Update. A school admin confirms the email
# when scheduling; the hourly tick that posts the Update queues it once, in
# the same transaction. The email follows the confirmation alone, the in-app
# post follows the scheduler, and lost authority holds the email for a
# current admin to confirm again.
class CohortEmailScheduledUpdateEmailTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup
  include RowLockRaceHelpers

  KEY_ENV = CohortEmails::RecipientKey::ENV_NAME
  ENV_KEYS = [ "ACTIVE_SCHOOL_SLUGS", "PUBLIC_FRONTEND_URL", "RESEND_FROM_EMAIL", "SCHOOL_SEND_BUDGETS", KEY_ENV ].freeze
  NOW = Time.utc(2027, 3, 15, 8, 30) # a Monday, before the 09:00-12:00 UTC window
  AT = Time.utc(2027, 3, 15, 10) # the scheduled time, inside the school's window
  START = Date.new(2027, 3, 15)
  WINDOW = { "weekdays" => CohortEmails::TemplateRules::WEEKDAYS, "start_minute" => 540, "end_minute" => 720 }.freeze
  EMAIL_WRITE = /\b(?:INSERT\s+INTO|UPDATE|DELETE\s+FROM)\s+"?cohort_email_/i
  OPTIONS_WRITE = /\AUPDATE "announcements" SET .*"cohort_email_options"/i
  RACE_LOCK_TIMEOUT = "5s".freeze
  TITLE = "Room change tonight".freeze
  BODY = "Class meets in room 4 tonight. Bring your laptop.".freeze

  # With prepared statements off (the transaction-pooler CI mode), binds arrive as literals.
  # Both forms compare equal once every bind or integer literal reads "?".
  def self.binds(sql) = sql.gsub(/\$\d+|(?<=[=(,\s])\d+(?=[),\s]|\z)/, "?")

  setup do
    @threads, @users, @schools, @task_names = [], [], [], []
    @elapsed = 0
    @prefix = "scheduled-email-#{SecureRandom.hex(4)}"
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    ENV["PUBLIC_FRONTEND_URL"] = "https://learn.example.test"
    ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
    ENV[KEY_ENV] = { current: "k1", keys: { k1: "cd" * 32 } }.to_json
    ENV.delete("SCHOOL_SEND_BUDGETS")
    @created_csg = School.create!(id: School::CSG_ID, name: School::CSG_NAME, slug: School::CSG_SLUG, time_zone: "UTC") unless School.csg
    @school = school("North")
    @setting = SchoolSetting.find_by!(school_id: @school.id)
    @curriculum = Curriculum.create!(school_id: @school.id, name: "Synthetic course")
    @cohort = Cohort.create!(school_id: @school.id, curriculum: @curriculum, name: "Synthetic cohort", start_date: START,
      end_date: START + 30, status: :active)
    @admin = person("Avery-Admin", @school, :admin)
    @backup = person("Blake-Backup", @school, :admin)
    @instructor = person("Indy-Instructor", @school, :instructor)
    CohortInstructorAssignment.create!(cohort: @cohort, user: @instructor)
    CohortEmailConfiguration.create!(school: @school, cohort: @cohort, send_window_override: WINDOW)
    CohortEmailRoleAssignment.create!(school: @school, cohort: @cohort, role_key: "program_lead", staff_user: @admin)
    CohortEmailRoleAssignment.create!(school: @school, cohort: @cohort, role_key: "lead_instructor", staff_user: @instructor)
  end

  teardown do
    finish_test_threads(@threads)
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] } if @original_env
    ScheduledTaskRun.where(name: @task_names).delete_all if @task_names&.any?
    @schools.each do |school|
      cohort_ids = Cohort.where(school_id: school.id).ids
      Notification.where(school_id: school.id).delete_all
      Announcement.where(school_id: school.id).delete_all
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

  test "a confirmed scheduled Update queues its email once when the tick posts it, in each learner's own time zone" do
    ada = learner("Ada", time_zone: "Asia/Tokyo")
    grace = learner("Grace")
    created = travel_to(NOW) do
      preview = email_preview(@admin, send_time: "learner_local")
      assert_equal "learner_local", preview.fetch("send_time")
      schedule_update(@admin, cohort_email: confirmation(preview))
    end
    assert_response :created
    OpenapiContract.validate_request!(request)
    assert_equal [ "confirmed", true, "learner_local" ], created.dig("announcement", "cohort_email").values_at("state", "consent", "send_time")
    update = Announcement.find(created.dig("announcement", "id"))
    assert_equal [ true, @admin.id, "learner_local" ], update.cohort_email_options.values_at("consent", "actor_id", "send_time")
    assert_nil update_occurrence(update), "Nothing is queued before the tick posts it"

    assert_equal 0, tick(AT - 1.minute).fetch(:sent), "Not due yet"
    assert_equal 1, tick(AT).fetch(:sent)
    assert_equal "published", update.reload.status
    occurrence = update_occurrence(update)
    assert_equal [ "announcement", "active", @admin.id ], occurrence.values_at(:source_kind, :state, :created_by_id)
    assert_equal true, occurrence.message_snapshot.dig("rules", "recipient_local_send_window")
    assert_equal occurrence.id, update.cohort_email_options.fetch("occurrence_id")
    rows = deliveries(occurrence).index_by(&:recipient_user_id)
    assert_equal Time.utc(2027, 3, 16, 0), rows.fetch(ada.id).next_eligible_at, "09:00 the next weekday in Tokyo"
    assert_equal [ "Asia/Tokyo", false ], rows.fetch(ada.id).dispatch_timing.values_at("send_zone", "school_fallback")
    grace_at = rows.fetch(grace.id).next_eligible_at
    assert_includes AT..Time.utc(2027, 3, 15, 11), grace_at, "No profile zone: the school's window"
    assert_equal true, rows.fetch(grace.id).dispatch_timing["school_fallback"]
    assert_equal [ ada.id, grace.id ].sort, Notification.where(notifiable: update).pluck(:user_id) & [ ada.id, grace.id ],
      "The Update appears in the app as usual"

    # A second tick, a rerun of the same hour and an edit after posting add nothing.
    assert_equal 0, tick(AT).fetch(:sent)
    assert_equal 0, tick(AT + 1.hour).fetch(:sent)
    travel_to(AT + 5.minutes) { patch_update(@admin, update.id, pinned: true) }
    assert_response :ok
    assert_equal 1, CohortEmailOccurrence.where(school: @school).count
    assert_equal 1, SchoolAuditEvent.where(school_id: @school.id, action: "cohort_email.update_email_queued").count

    sent = []
    dispatch(grace_at, sent)
    assert_equal [ grace.email ], sent.pluck("to")
    dispatch(grace_at + 5.minutes, sent, transport: refusing_transport)
    dispatch(Time.utc(2027, 3, 16, 0), sent)
    assert_equal [ grace.email, ada.email ], sent.pluck("to")
    dispatch(Time.utc(2027, 3, 16, 1), sent, transport: refusing_transport)
    assert sent.all? { |mail| mail.fetch("subject") == TITLE && mail.fetch("html").include?("room 4") }
  end

  test "a scheduled template can use the school send window, and the send time is part of the confirmation" do
    ada = learner("Ada", time_zone: "Asia/Tokyo")
    travel_to(NOW) do
      local = confirmation(email_preview(@admin, send_time: "learner_local"))
      schedule_update(@admin, cohort_email: local.merge(send_time: "school"))
      assert_equal [ 409, "preview_changed" ], [ response.status, payload.fetch("code") ]
      schedule_update(@admin, cohort_email: local.merge(send_time: "tomorrow"))
      assert_equal [ 422, "invalid_request" ], [ response.status, payload.fetch("code") ]
      email_preview(@admin, send_time: "later")
      assert_equal [ 422, "invalid_send_time" ], [ response.status, payload.fetch("code") ]

      @update_id = schedule_update(@admin, cohort_email: confirmation(email_preview(@admin, send_time: "school")))
        .dig("announcement", "id")
      assert_response :created
    end
    tick(AT)
    occurrence = update_occurrence(Announcement.find(@update_id))
    assert_equal false, occurrence.message_snapshot.dig("rules", "recipient_local_send_window")
    row = deliveries(occurrence).sole
    assert_equal ada.id, row.recipient_user_id
    assert_includes AT..Time.utc(2027, 3, 15, 11), row.next_eligible_at, "The school's window, whatever the learner's zone"
  end

  test "provider calls run after the posting transaction commits and outside the tick's lock" do
    learner("Ada")
    travel_to(NOW) { schedule_update(@admin, cohort_email: confirmation(email_preview(@admin))) }
    observed = []
    transport = Object.new.tap do |stub|
      stub.define_singleton_method(:post!) do |attempt, **|
        CohortEmails::Transport.require_committed_transaction!
        free = Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do |connection|
            connection.transaction { connection.select_value("SELECT pg_try_advisory_xact_lock(#{ScheduledTick::LOCK_KEY})") }
          end
        end.value
        observed << free
        CohortEmails::Transport::Response.new(status: 200, body: JSON.generate(id: "scheduled-#{attempt.id}"), headers: "")
      end
    end
    publish = tick_task("scheduled_updates") { |now, metrics| ScheduledAnnouncementPublisher.new(logger: Logger.new(nil)).call(now:, metrics:) }
    email = tick_task("cohort_emails", hold_lock: false) do |now, metrics|
      CohortEmails::TickRunner.new(clock: -> { now }, live_clock: -> { now }, transport:).call(metrics:)
    end
    [ AT, AT + 1.hour ].each { |now| travel_to(now) { assert ScheduledTick.new(now:, tasks: [ publish, email ], dry_run: false).call } }
    assert_equal [ true ], observed, "One send, with no transaction open and the tick's lock free"
  end

  test "material edits, instructor scheduling or posting, and a new activation post in app only" do
    ada = learner("Ada")
    confirmed = lambda do |title, user: @admin, at: AT|
      travel_to(NOW) do
        schedule_update(user, title:, at:, cohort_email: confirmation(email_preview(user, title:, signer_role_key: "school", scheduled_for: at), user:))
          .dig("announcement", "id").then { |id| Announcement.find(id) }
      end
    end
    # An admin confirms the email on an instructor's own scheduled Update.
    instructors = lambda do |title|
      travel_to(NOW) do
        id = schedule_update(@instructor, title:).dig("announcement", "id")
        patch_update(@admin, id, cohort_email: confirmation(email_preview(@admin, title:, signer_role_key: "school")))
        assert_equal "confirmed", payload.dig("announcement", "cohort_email", "state"), title
        Announcement.find(id)
      end
    end
    edited = instructors.call("Edited")
    rescheduled = instructors.call("Rescheduled")
    posted_now = instructors.call("Posted now")
    admin_moved = confirmed.call("Moved by an admin")
    stale = confirmed.call("Stale activation")
    # Edited while the school's switch was off, when saves leave the options alone.
    off_edit = confirmed.call("Edited while off")
    @setting.reload.update!(features: { "cohort_emails" => false })
    travel_to(NOW + 5.minutes) { patch_update(@admin, off_edit.id, body: "#{BODY} Edited while off.") }
    assert_equal true, off_edit.reload.cohort_email_options["consent"]
    @setting.reload.update!(features: { "cohort_emails" => true })

    travel_to(NOW + 10.minutes) do
      patch_update(@instructor, edited.id, body: "#{BODY} Edited.")
      patch_update(@instructor, rescheduled.id, scheduled_for: (AT + 1.hour).iso8601)
      patch_update(@instructor, posted_now.id, status: "published")
      patch_update(@backup, admin_moved.id, scheduled_for: (AT + 1.hour).iso8601)
    end
    assert_equal "material_edit", edited.reload.cohort_email_options["cleared_reason"]
    assert_equal "instructor_schedule", rescheduled.reload.cohort_email_options["cleared_reason"]
    assert_equal [ "published", "instructor_post" ], [ posted_now.reload.status, posted_now.cohort_email_options["cleared_reason"] ]
    assert_equal [ false, nil, "schedule_changed" ], admin_moved.reload.cohort_email_options.values_at("consent", "actor_id", "cleared_reason"),
      "Moving the scheduled time clears the prior confirmation"
    @setting.reload.update_columns(cohort_email_activation_version: @setting.cohort_email_activation_version + 1)

    tick(AT)
    tick(AT + 1.hour)
    assert_equal [ false, "material_edit" ], off_edit.reload.cohort_email_options.values_at("consent", "cleared_reason")
    assert_nil update_occurrence(off_edit), "Words nobody confirmed are never emailed"
    [ edited, rescheduled, posted_now, admin_moved, stale, off_edit ].each { |update| assert_equal "published", update.reload.status, update.title }
    [ edited, rescheduled, posted_now, stale ].each do |update|
      assert_nil update_occurrence(update), "#{update.title}: in app only"
      assert Notification.exists?(notifiable: update, user_id: ada.id), "#{update.title}: posted in app"
    end
    assert_equal [ false, "activation_changed" ], stale.cohort_email_options.values_at("consent", "cleared_reason")
    assert_nil update_occurrence(admin_moved), "Confirmed under the old activation too"
    assert_equal 0, CohortEmailOccurrence.where(school: @school).count
  end

  test "a cohort with nobody to email posts the scheduled Update in app and clears the confirmation" do
    update = travel_to(NOW) do
      learner("Ada")
      id = schedule_update(@admin, cohort_email: confirmation(email_preview(@admin, signer_role_key: "school"))).dig("announcement", "id")
      Enrollment.where(cohort: @cohort).update_all(status: Enrollment.statuses.fetch("dropped"))
      Announcement.find(id)
    end
    assert_equal 1, tick(AT).fetch(:sent)
    assert_equal "published", update.reload.status
    assert_nil update_occurrence(update)
    assert_equal [ false, "no_recipients" ], update.cohort_email_options.values_at("consent", "cleared_reason")
  end

  test "revocation and completion before the tick hold the email for a current admin to confirm again" do
    learners = %w[Ada Grace].map { |name| learner(name) }
    signer = person("Sam-Signer", @school, :admin)
    CohortEmailRoleAssignment.where(cohort: @cohort, role_key: "program_lead").update_all(staff_user_id: signer.id)
    removed = person("Rory-Removed", @school, :admin)
    school_signed, role_signed, own = travel_to(NOW) do
      # Confirmed by an admin on an instructor's schedule, signed as the school.
      school_signed = schedule_update(@instructor, title: "School signed")
      patch_update(@admin, school_signed.dig("announcement", "id"),
        cohort_email: confirmation(email_preview(@admin, title: "School signed", signer_role_key: "school")))
      # Signed with the confirming admin's own role.
      role_signed = schedule_update(@instructor, title: "Role signed")
      patch_update(signer, role_signed.dig("announcement", "id"),
        cohort_email: confirmation(email_preview(signer, title: "Role signed"), user: signer))
      own = schedule_update(removed, title: "Own schedule",
        cohort_email: confirmation(email_preview(removed, title: "Own schedule", signer_role_key: "school"), user: removed))
      [ school_signed, role_signed, own ].map { |created| Announcement.find(created.dig("announcement", "id")) }
    end

    # Revocation and completion before the tick withdraw the confirmations.
    SchoolDirectory.new(admin_context(@backup)).revoke(@admin.id)
    SchoolDirectory.new(admin_context(@backup)).revoke(removed.id)
    completion = DataDeletionRequest.create!(user: signer).tap { |row| row.update!(status: :processing) }
    completion.update!(status: :completed, resolved_by: @backup, resolved_at: NOW, retention_note: "Synthetic deletion")
    [ school_signed, role_signed, own ].each do |update|
      assert_equal [ false, nil, nil, "authority_lost" ],
        update.reload.cohort_email_options.values_at("consent", "actor_id", "signer_user_id", "cleared_reason"), update.title
    end
    assert_equal "needs_confirmation", get_update(@backup, school_signed.id).dig("announcement", "cohort_email", "state")

    tick(AT)
    assert_equal "draft", own.reload.status, "Its scheduler can no longer post: back to drafts, as before"
    assert_nil update_occurrence(own)
    [ school_signed, role_signed ].each do |update|
      assert_equal "published", update.reload.status, "#{update.title}: posted in app by its scheduler's permission"
      occurrence = update_occurrence(update)
      assert_equal [ "review_required", nil ], occurrence.values_at(:state, :created_by_id), update.title
      rows = deliveries(occurrence)
      assert_equal learners.map(&:id).sort, rows.map(&:recipient_user_id)
      assert_equal [ [ "review_required", "signer_needs_reassignment" ] ], rows.map { |row| row.values_at(:state, :reason_code) }.uniq
      assert_equal rows.map { |row| "signer_needs_reassignment:delivery:#{row.id}" }.sort,
        CohortEmailAttentionItem.open.where(occurrence_id: occurrence.id).pluck(:dedupe_key).sort
      [ @admin, signer ].each { |person| refute_includes occurrence.message_snapshot.to_json, person.full_name }
    end
    assert_equal({ "role_key" => "program_lead", "staff_user_id" => nil, "title_override" => nil, "signature" => nil },
      update_occurrence(role_signed).message_snapshot.fetch("signer_inputs").sole)
    assert_equal "needs_confirmation", get_update(@backup, school_signed.id).dig("announcement", "cohort_email", "state")
    sent = []
    dispatch(AT + 1.hour, sent, transport: refusing_transport)

    # The ordinary alert says the Update's email is confirmed again from the Update.
    as(@backup) { |headers| get "/api/v1/cohorts/#{@cohort.id}/email_attention_items", headers: }
    assert_response :ok
    items = payload.fetch("items").select { |item| item["update_email"] }
    assert_equal [ true, false ], [ school_signed, role_signed ].map { |update|
      items.find { |item| item.dig("update_email", "update_id") == update.id }.dig("update_email", "school_signed")
    }
    assert items.all? { |item|
      item["reason_code"] == "signer_needs_reassignment" && item["can_reconfirm_update"] && !item["can_reapprove"] &&
        item["announcement_id"] == item.dig("update_email", "update_id")
    }

    # A current admin confirms the held email again from the posted Update.
    travel_to(AT + 1.hour + 5.minutes) do
      request = confirmation(email_preview(@backup, title: "School signed", signer_role_key: "school", scheduled_for: nil), user: @backup)
      patch_update(@backup, school_signed.id, cohort_email: request)
      assert_response :ok
      assert_equal "queued", payload.dig("announcement", "cohort_email", "state")
    end
    occurrence = update_occurrence(school_signed)
    assert_equal [ "active", @backup.id ], occurrence.values_at(:state, :created_by_id)
    assert_empty CohortEmailAttentionItem.open.where(occurrence_id: occurrence.id)
    dispatch(Time.utc(2027, 3, 16, 9), sent)
    assert_equal learners.map(&:email).sort, sent.pluck("to").sort
    assert_equal 1, CohortEmailOccurrence.where(school: @school, occurrence_key: "announcement:#{school_signed.id}").count
  end

  test "turning email off, archiving, instructor or admin posting, edits and a stale tick all clear a held confirmation" do
    ada = learner("Ada")
    titles = [ "Turned off", "Archived", "Instructor moved", "Instructor posted", "Admin posted", "Admin edited", "Stale activation" ]
    updates = travel_to(NOW) do
      titles.to_h do |title|
        # The stale one posts last, after the activation changes.
        at = title == "Stale activation" ? AT + 2.hours : AT
        id = schedule_update(@instructor, title:, at:).dig("announcement", "id")
        patch_update(@admin, id, cohort_email: confirmation(email_preview(@admin, title:, signer_role_key: "school", scheduled_for: at)))
        assert_equal "confirmed", payload.dig("announcement", "cohort_email", "state"), title
        [ title, Announcement.find(id) ]
      end
    end
    # Revoking the confirming admin leaves every one held for a current admin.
    SchoolDirectory.new(admin_context(@backup)).revoke(@admin.id)
    updates.each_value do |update|
      assert_equal [ false, nil, "authority_lost" ], update.reload.cohort_email_options.values_at("consent", "actor_id", "cleared_reason"), update.title
    end

    travel_to(NOW + 5.minutes) do
      patch_update(@backup, updates["Turned off"].id, cohort_email: { enabled: false })
      assert_response :ok
      assert_equal "off", payload.dig("announcement", "cohort_email", "state")
      patch_update(@backup, updates["Archived"].id, status: "archived")
      assert_response :ok
      patch_update(@instructor, updates["Instructor moved"].id, scheduled_for: (AT + 1.hour).iso8601)
      assert_response :ok
      patch_update(@instructor, updates["Instructor posted"].id, status: "published")
      assert_response :ok
      patch_update(@backup, updates["Admin posted"].id, status: "published")
      assert_response :ok
      assert_equal "off", payload.dig("announcement", "cohort_email", "state"), "Posted without email: nothing to confirm"
      patch_update(@backup, updates["Admin edited"].id, body: "#{BODY} Edited.")
      assert_response :ok
    end
    expected = { "Turned off" => "turned_off", "Archived" => "archived", "Instructor moved" => "instructor_schedule",
      "Instructor posted" => "instructor_post", "Admin posted" => "authority_lost", "Admin edited" => "material_edit",
      "Stale activation" => "authority_lost" }
    expected.each do |title, reason|
      assert_equal [ false, nil, nil, reason ],
        updates[title].reload.cohort_email_options.values_at("consent", "actor_id", "signer_user_id", "cleared_reason"), title
    end

    tick(AT)
    tick(AT + 1.hour)
    assert_equal 0, CohortEmailOccurrence.where(school: @school).count, "The tick queues nothing for a cleared one, held or otherwise"
    assert_empty CohortEmailAttentionItem.where(school_id: @school.id)
    @setting.reload.update_columns(cohort_email_activation_version: @setting.cohort_email_activation_version + 1)
    tick(AT + 2.hours)
    assert_equal [ false, "activation_changed" ], updates["Stale activation"].reload.cohort_email_options.values_at("consent", "cleared_reason"),
      "A tick that can't hold it clears it"
    assert_nil update_occurrence(updates["Stale activation"])
    updates.except("Archived").each_value do |update|
      assert_equal "published", update.reload.status, update.title
      assert Notification.exists?(notifiable: update, user_id: ada.id), "#{update.title}: posted in app"
      assert_equal "off", get_update(@backup, update.id).dig("announcement", "cohort_email", "state"), update.title
    end
  end

  test "a posted Update without an occasion reports its email off whatever its options say" do
    learner("Ada")
    update = travel_to(NOW) do
      id = schedule_update(@instructor).dig("announcement", "id")
      patch_update(@admin, id, cohort_email: confirmation(email_preview(@admin, signer_role_key: "school")))
      Announcement.find(id)
    end
    held = update.cohort_email_options.merge("consent" => false, "actor_id" => nil, "signer_user_id" => nil, "cleared_reason" => "authority_lost")
    update.update_columns(cohort_email_options: held)
    assert_equal "needs_confirmation", get_update(@backup, update.id).dig("announcement", "cohort_email", "state"), "A held draft asks for a confirmation"
    [ held, held.merge("consent" => true, "actor_id" => @admin.id, "cleared_reason" => nil) ].each do |options|
      update.update_columns(status: Announcement.statuses.fetch("published"), published_at: NOW, scheduled_for: nil, cohort_email_options: options)
      status = get_update(@backup, update.id).dig("announcement", "cohort_email")
      assert_equal "off", status.fetch("state"), options.to_s
    end
    travel_to(NOW + 5.minutes) do
      patch_update(@backup, update.id, cohort_email: confirmation(email_preview(@backup, signer_role_key: "school", scheduled_for: nil), user: @backup))
      assert_equal [ 422, "already_posted" ], [ response.status, payload["code"] ], "Posted without email: it can't be confirmed"
    end
  end

  test "pending and processing deletion keep a scheduled confirmation, and dispatch rechecks authority and recipients" do
    ada = learner("Ada")
    grace = learner("Grace")
    deletion = DataDeletionRequest.create!(user: @admin)
    first, backup = travel_to(NOW) do
      first = schedule_update(@admin, title: "First", cohort_email: confirmation(email_preview(@admin, title: "First")))
      deletion.update!(status: :processing)
      backup = schedule_update(@backup, title: "Backup",
        cohort_email: confirmation(email_preview(@backup, title: "Backup", signer_role_key: "school"), user: @backup))
      [ first, backup ].map { |created| Announcement.find(created.dig("announcement", "id")) }
    end
    assert_equal true, first.reload.cohort_email_options["consent"], "A pending, then processing, request keeps consent"
    tick(AT)
    assert_equal [ "active", @admin.id ], update_occurrence(first).values_at(:state, :created_by_id),
      "Processing keeps the confirming admin's authority at the tick"
    assert_equal [ "active", @backup.id ], update_occurrence(backup).values_at(:state, :created_by_id)

    # After posting, a learner leaves and the other admin loses the role without the directory's hook.
    Enrollment.where(cohort: @cohort, user: grace).update_all(status: Enrollment.statuses.fetch("dropped"))
    SchoolMembership.where(school: @school, user: @backup).update_all(role: SchoolMembership.roles.fetch("instructor"))
    sent = []
    dispatch(deliveries(update_occurrence(first)).map(&:next_eligible_at).max, sent)
    assert_equal [ ada.email ], sent.pluck("to"), "Recipients and authority are rechecked at dispatch"
    assert_includes sent.sole.fetch("html"), @admin.full_name
    held = deliveries(update_occurrence(backup)).find { |row| row.recipient_user_id == ada.id }
    assert_equal [ "review_required", "signer_needs_reassignment" ], held.values_at(:state, :reason_code)
    refute_equal "accepted", deliveries(update_occurrence(first)).find { |row| row.recipient_user_id == grace.id }.state
  end

  test "authority lost at the tick without the directory's hook holds the email for a current admin" do
    learner("Ada")
    update = travel_to(NOW) do
      # Signed as the school, so only the confirming admin's own authority is in question.
      Announcement.find(schedule_update(@instructor).dig("announcement", "id")).tap do |draft|
        patch_update(@admin, draft.id, cohort_email: confirmation(email_preview(@admin, signer_role_key: "school")))
      end
    end
    SchoolMembership.where(school: @school, user: @admin).update_all(role: SchoolMembership.roles.fetch("instructor"))
    tick(AT)
    occurrence = update_occurrence(update)
    assert_equal "published", update.reload.status
    assert_equal [ "review_required", nil ], occurrence.values_at(:state, :created_by_id)
    assert_equal [ false, nil, nil, "authority_lost" ],
      update.cohort_email_options.values_at("consent", "actor_id", "signer_user_id", "cleared_reason")
    refute_includes occurrence.message_snapshot.to_json, @admin.full_name
    dispatch(AT + 1.hour, [], transport: refusing_transport)
  end

  test "an admin whose deletion completed cannot confirm a scheduled Update's email while their membership stays active" do
    learner("Ada")
    scheduled_id = travel_to(NOW) { schedule_update(@instructor, title: "Instructor schedule").dig("announcement", "id") }
    own, for_scheduled = travel_to(NOW) do
      [ confirmation(email_preview(@admin, title: "Own schedule", signer_role_key: "school")),
        confirmation(email_preview(@admin, title: "Instructor schedule", signer_role_key: "school")) ]
    end

    complete_deletion(@admin)
    assert SchoolMembership.find_by!(school: @school, user: @admin).active?
    travel_to(NOW + 5.minutes) do
      schedule_update(@admin, title: "Own schedule", cohort_email: own)
      assert_equal [ 403, "forbidden" ], [ response.status, payload["code"] ], "Scheduling with email is refused"
      patch_update(@admin, scheduled_id, cohort_email: for_scheduled)
      assert_equal [ 403, "forbidden" ], [ response.status, payload["code"] ], "Confirming a scheduled Update's email is refused"
    end
    refute Announcement.exists?(school_id: @school.id, title: "Own schedule")
    assert_equal({}, Announcement.find(scheduled_id).cohort_email_options)
    assert_empty attributed_to(@admin)

    tick(AT)
    scheduled = Announcement.find(scheduled_id)
    assert_equal [ "published", nil ], [ scheduled.status, update_occurrence(scheduled) ], "Posted in app only"
    assert_empty attributed_to(@admin)
  end

  test "an admin whose deletion completed rescheduling another admin's confirmed Update leaves no email under their name" do
    learner("Ada")
    id = travel_to(NOW) do
      schedule_update(@backup, title: "Backup schedule",
        cohort_email: confirmation(email_preview(@backup, title: "Backup schedule", signer_role_key: "school"), user: @backup)).dig("announcement", "id")
    end
    complete_deletion(@admin)
    assert SchoolMembership.find_by!(school: @school, user: @admin).active?
    travel_to(NOW + 5.minutes) do
      patch_update(@admin, id, scheduled_for: (AT + 1.hour).iso8601)
      assert_response :ok
    end
    update = Announcement.find(id)
    assert_equal [ false, nil, nil, "authority_lost" ],
      update.cohort_email_options.values_at("consent", "actor_id", "signer_user_id", "cleared_reason")

    # The tick holds the email for a current admin; nothing sends on the deleted admin's schedule.
    tick(AT + 1.hour)
    occurrence = update_occurrence(update.reload)
    assert_equal "published", update.status
    assert_equal [ "review_required", nil ], occurrence.values_at(:state, :created_by_id)
    assert_equal [ [ "review_required", "signer_needs_reassignment" ] ], deliveries(occurrence).map { |row| row.values_at(:state, :reason_code) }.uniq
    assert_empty attributed_to(@admin)
    assert_empty SchoolAuditEvent.where(school_id: @school.id, actor_id: @admin.id).where("action LIKE 'cohort_email.%'")
    dispatch(AT + 2.hours, [], transport: refusing_transport)
  end

  test "archiving a scheduled or tick-posted Update with a PATCH stops its email" do
    learner("Ada")
    scheduled_id, posted_id = travel_to(NOW) do
      %w[Archived\ before Archived\ after].map do |title|
        schedule_update(@admin, title:, cohort_email: confirmation(email_preview(@admin, title:))).dig("announcement", "id")
      end
    end
    travel_to(NOW + 5.minutes) do
      patch_update(@admin, scheduled_id, status: "archived")
      assert_response :ok
    end
    assert_equal [ false, "archived" ], Announcement.find(scheduled_id).cohort_email_options.values_at("consent", "cleared_reason")
    tick(AT)
    assert_nil update_occurrence(Announcement.find(scheduled_id)), "The archived Update never queues email"
    occurrence = update_occurrence(Announcement.find(posted_id))
    assert_equal "active", occurrence.state

    travel_to(AT + 5.minutes) do
      patch_update(@backup, posted_id, status: "archived")
      assert_response :ok
    end
    assert_equal [ "cancelled", [ [ "cancelled", "update_archived" ] ] ],
      [ occurrence.reload.state, deliveries(occurrence).map { |row| row.values_at(:state, :reason_code) }.uniq ]
    dispatch(AT + 1.hour, [], transport: refusing_transport)
  end

  test "a scheduled confirmation whose admin's deletion completed without the hook is held at the tick" do
    learner("Ada")
    update = travel_to(NOW) do
      Announcement.find(schedule_update(@instructor).dig("announcement", "id")).tap do |draft|
        patch_update(@admin, draft.id, cohort_email: confirmation(email_preview(@admin, signer_role_key: "school")))
      end
    end
    # Recorded without DeletionHandler, so the stored confirmation still names the admin at the tick.
    DataDeletionRequest.create!(user: @admin).update_columns(status: DataDeletionRequest.statuses.fetch("completed"))
    assert_equal [ true, @admin.id ], update.reload.cohort_email_options.values_at("consent", "actor_id")

    tick(AT)
    occurrence = update_occurrence(update)
    assert_equal "published", update.reload.status
    assert_equal [ "review_required", nil ], occurrence.values_at(:state, :created_by_id)
    assert_equal [ [ "review_required", "signer_needs_reassignment" ] ], deliveries(occurrence).map { |row| row.values_at(:state, :reason_code) }.uniq
    assert_equal [ false, nil, nil, "authority_lost" ],
      update.cohort_email_options.values_at("consent", "actor_id", "signer_user_id", "cleared_reason")
    assert_empty attributed_to(@admin)
    dispatch(AT + 1.hour, [], transport: refusing_transport)
  end

  test "with cohort email off everywhere scheduled Updates post exactly as before and nothing is written" do
    ada = learner("Ada")
    plain = travel_to(NOW) { schedule_update(@admin, title: "Plain").dig("announcement", "id") }
    confirmed = travel_to(NOW) { schedule_update(@admin, at: AT + 1.hour, cohort_email: confirmation(email_preview(@admin, scheduled_for: AT + 1.hour))).dig("announcement", "id") }
    SchoolSetting.where(school_id: @schools.map(&:id)).update_all(features: { "cohort_emails" => false })
    options = Announcement.find(confirmed).cohort_email_options

    plain_sql = capture_sql { assert_equal 1, tick(AT).fetch(:sent) }
    statements = capture_sql { assert_equal 1, tick(AT + 1.hour).fetch(:sent) }
    assert_empty (plain_sql + statements).grep(EMAIL_WRITE)
    assert_empty (plain_sql + statements).grep(OPTIONS_WRITE)
    assert_empty plain_sql.grep(/FROM "cohort_email_|cohort_email_options|FOR SHARE|"school_settings"/), "An Update without email reads nothing new"
    assert_empty statements.grep(/FROM "cohort_email_|FOR SHARE/), "No email locks or email reads while the switch is off"
    assert_equal options, Announcement.find(confirmed).cohort_email_options, "The stored confirmation is untouched"
    assert_equal 0, CohortEmailOccurrence.where(school: @school).count
    [ plain, confirmed ].each do |id|
      assert_equal "published", Announcement.find(id).status
      assert Notification.exists?(notifiable_type: "Announcement", notifiable_id: id, user_id: ada.id)
    end
  end

  test "a switch turned off after the unlocked check posts in app under the locks and writes no email" do
    ada = learner("Ada")
    id = travel_to(NOW) { schedule_update(@admin, cohort_email: confirmation(email_preview(@admin))).dig("announcement", "id") }
    options = Announcement.find(id).cohort_email_options
    @setting.reload.update!(features: { "cohort_emails" => false })
    # The unlocked read still saw the switch on.
    statements = capture_sql { CohortEmails::UpdateEmail.stub(:enabled_for?, true) { assert_equal 1, tick(AT).fetch(:sent) } }
    assert statements.grep(/\ASELECT "school_settings"\.\* .*FOR SHARE\z/).any?, "The switch was read again under the lock"
    assert_empty statements.grep(EMAIL_WRITE)
    assert_empty statements.grep(OPTIONS_WRITE)
    assert_equal [ "published", options ], Announcement.find(id).values_at(:status, :cohort_email_options)
    assert Notification.exists?(notifiable_type: "Announcement", notifiable_id: id, user_id: ada.id)
  end

  test "posting a confirmed scheduled Update takes the email locks in canonical order before the Update" do
    learner("Ada")
    travel_to(NOW) { schedule_update(@admin, cohort_email: confirmation(email_preview(@admin))) }
    statements = capture_sql { tick(AT) }

    order = [
      /\ASELECT "schools"\.\* FROM "schools" WHERE "schools"\."id" = \? LIMIT \? FOR SHARE\z/,
      /\ASELECT "school_settings"\.\* FROM "school_settings" WHERE "school_settings"\."id" = \? LIMIT \? FOR SHARE\z/,
      /\ASELECT "users"\.\* FROM "users" WHERE "users"\."id" IN \(\?, \?\) ORDER BY "users"\."id" ASC FOR SHARE\z/,
      /\ASELECT "school_memberships"\.\* FROM "school_memberships" .*ORDER BY "school_memberships"\."id" ASC FOR SHARE\z/,
      /\ASELECT "cohorts"\.\* FROM "cohorts" WHERE .*ORDER BY "cohorts"\."id" ASC FOR SHARE\z/,
      /\ASELECT "announcements"\.\* FROM "announcements" WHERE .*"announcements"\."id" = \? LIMIT \? FOR UPDATE\z/,
      /FROM "cohort_email_dispatch_controls" .*FOR SHARE\z/,
      /FROM "cohort_email_configurations" .*FOR SHARE\z/,
      /FROM "cohort_email_role_assignments" .*ORDER BY "cohort_email_role_assignments"\."id" ASC FOR SHARE\z/,
      /\AUPDATE "announcements" SET .*"status" = /,
      /\AINSERT INTO "cohort_email_occurrences"/,
      /\AINSERT INTO "cohort_email_recipient_deliveries"/,
      /\AUPDATE "announcements" SET "cohort_email_options" = /,
      /\AINSERT INTO "school_audit_events"/
    ].map { |pattern| statements.rindex { |sql| sql.match?(pattern) } }
    assert order.all?, statements.grep(/FOR |INSERT|UPDATE/).inspect
    assert_equal order.sort, order
    # The first pass found the confirmation under the plain row lock and wrote nothing before retrying with the email locks.
    first_lock = statements.index { |sql| sql.match?(/\ASELECT "announcements"\.\* .*FOR UPDATE\z/) }
    assert_operator first_lock, :<, statements.index { |sql| sql.match?(/\ASELECT "schools"\.\* .*FOR SHARE\z/) }
    assert_empty statements[0...order.first].grep(/\A(?:INSERT|UPDATE|DELETE)/)
    assert_equal 1, statements.grep(/\AINSERT INTO "cohort_email_occurrences"/).size
  end

  test "a confirmation that changes hands between the email locks and the Update's row lock is locked again" do
    learner("Ada")
    id = travel_to(NOW) do
      id = schedule_update(@instructor).dig("announcement", "id")
      patch_update(@admin, id, cohort_email: confirmation(email_preview(@admin, signer_role_key: "school")))
      id
    end
    ticker = publisher
    original = ticker.method(:email_locks!)
    calls = 0
    test = self
    ticker.define_singleton_method(:email_locks!) do |*args|
      original.call(*args).tap do
        calls += 1
        next unless calls == 1

        # Another admin's confirmation lands after the people were locked: the same digest, a new confirming admin.
        test.send(:on_second_connection) do
          options = Announcement.find(id).cohort_email_options.merge("actor_id" => test.instance_variable_get(:@backup).id)
          Announcement.where(id:).update_all(cohort_email_options: options)
        end
      end
    end
    travel_to(AT) { assert_equal 1, ticker.call(now: AT).fetch(:sent) }
    assert_equal 2, calls, "The tick took the email locks again for the new confirming admin"
    assert_equal [ "active", @backup.id ], update_occurrence(Announcement.find(id)).values_at(:state, :created_by_id)
  end

  test "publication locks a learner whose enrollment becomes active after the first candidate read" do
    student = learner("Restarted")
    enrollment = Enrollment.find_by!(cohort: @cohort, user: student)
    enrollment.update!(status: :dropped)
    learner("Already active")
    id = travel_to(NOW) do
      schedule_update(@admin, cohort_email: confirmation(email_preview(@admin))).dig("announcement", "id")
    end

    ticker = publisher
    original = ticker.method(:email_locks!)
    calls = 0
    test = self
    ticker.define_singleton_method(:email_locks!) do |*args|
      original.call(*args).tap do
        calls += 1
        next unless calls == 1

        test.send(:on_second_connection) do
          student.lock!
          enrollment.lock!
          enrollment.update!(status: :active, enrolled_at: Time.current)
        end
      end
    end

    travel_to(AT) { assert_equal 1, ticker.call(now: AT).fetch(:sent) }
    assert_equal 2, calls
    occurrence = update_occurrence(Announcement.find(id))
    deliveries = CohortEmailRecipientDelivery.where(occurrence:)
    assert_equal 2, deliveries.count
    assert deliveries.exists?(recipient_user_id: student.id)
  end

  # Two ticks posting the same Update at once: one post, one occasion, one copy.
  def test_two_ticks_queue_one_occasion
    learner("Ada")
    id = travel_to(NOW) { schedule_update(@admin, cohort_email: confirmation(email_preview(@admin))).dig("announcement", "id") }
    sent = travel_to(AT) do
      workers = []
      race_transaction do
        Announcement.lock("FOR UPDATE").find(id)
        2.times do
          workers << in_thread { publisher.call(now: AT) }
          wait_until_blocked_or_done(workers.last)
        end
        assert workers.all?(&:alive?), "Both ticks wait on the Update"
      end
      workers.map { |worker| Timeout.timeout(20) { worker.value }.fetch(:sent) }
    end
    assert_equal [ 0, 1 ], sent.sort
    assert_equal 1, CohortEmailOccurrence.where(school: @school, occurrence_key: "announcement:#{id}").count
    assert_equal 1, CohortEmailRecipientDelivery.where(school_id: @school.id).count
    assert_equal 1, Notification.where(notifiable_type: "Announcement", notifiable_id: id).where.not(user_id: @admin.id).count
  end

  # An instructor's edit of the words against the tick, in both orders.
  def test_tick_races_edit
    %i[edit_first tick_first].each do |order|
      reset_race_fixture
      learner("Ada-#{order}")
      id = travel_to(NOW) do
        id = schedule_update(@instructor, title: "Race #{order}").dig("announcement", "id")
        patch_update(@admin, id, cohort_email: confirmation(email_preview(@admin, title: "Race #{order}")))
        id
      end
      editing = ->(headers) { patch_in_session(id, { title: "Race #{order}", body: "Class meets in room 5 tonight." }, headers) }
      ticking = -> { publisher.call(now: AT) }
      travel_to(AT) { as(@instructor) do |headers|
        first = second = nil
        race_transaction do
          # The barrier: the first holds L1-L6a and waits at the configuration.
          CohortEmailConfiguration.lock("FOR UPDATE").find_by!(cohort: @cohort)
          first = in_thread { order == :edit_first ? editing.call(headers) : ticking.call }
          wait_until_blocked_or_done(first)
          second = in_thread { order == :edit_first ? ticking.call : editing.call(headers) }
          wait_until_blocked_or_done(second)
          assert second.alive?, "#{order}: the second waits for the first"
        end
        edit = order == :edit_first ? first : second
        Timeout.timeout(20) { [ first, second ].each(&:join) }
        assert_equal 200, edit.value.first, "#{order}: the edit saves"
      end }
      update = Announcement.find(id)
      assert_equal "published", update.status, order
      occurrence = update_occurrence(update)
      if order == :edit_first
        assert_nil occurrence, "#{order}: the new words were never confirmed, so the post is in app only"
        assert_equal "material_edit", update.cohort_email_options["cleared_reason"]
      else
        assert_equal [ [ "review_required", "reapproval_required" ] ], deliveries(occurrence).map { |row| row.values_at(:state, :reason_code) }.uniq,
          "#{order}: new words after posting hold the unsent copy"
      end
      dispatch(AT + 1.hour, [], transport: refusing_transport)
      assert_operator CohortEmailOccurrence.where(school: @school, occurrence_key: "announcement:#{id}").count, :<=, 1
    end
  end

  # An admin whose deletion completes at the same moment confirms the email
  # of an instructor's scheduled Update, in both orders, with the test holding
  # the configuration as the barrier; then the tick posts it. Either the
  # confirmation is refused or completion withdraws it, the tick holds or
  # skips the email, and nothing names the admin. No deadlock or lock timeout.
  def test_deleted_admin_confirming_a_scheduled_update_races_completion_in_both_orders
    learner("Ada")
    %i[completion_first confirmation_first].each do |order|
      reset_race_fixture
      confirmer = person("Cory-#{order}", @school, :admin)
      request = DataDeletionRequest.create!(user: confirmer).tap { |row| row.update!(status: :processing) }
      id, email = travel_to(NOW) do
        [ schedule_update(@instructor, title: "Scheduled #{order}").dig("announcement", "id"),
          confirmation(email_preview(confirmer, title: "Scheduled #{order}", signer_role_key: "school"), user: confirmer) ]
      end
      completing = -> { complete_deletion(confirmer, request:) }

      status, = as(confirmer) do |headers|
        confirming = -> { travel_to(NOW) { patch_in_session(id, { cohort_email: email }, headers) } }
        if order == :completion_first
          worker = nil
          race_transaction do
            completing.call
            worker = in_thread { confirming.call }
            wait_until_blocked_or_done(worker)
            assert worker.alive?, "#{order}: the confirmation waits for completion"
          end
          Timeout.timeout(20) { worker.value }
        else
          confirmed = writer = nil
          race_transaction do
            # The barrier: the save holds L1-L7, the admin's users row among
            # them, and waits at the configuration.
            CohortEmailConfiguration.lock("FOR UPDATE").find_by!(cohort: @cohort)
            confirmed = in_thread { confirming.call }
            wait_until_blocked_or_done(confirmed)
            writer = in_thread { race_transaction { completing.call } }
            wait_until_blocked_or_done(writer)
            assert writer.alive?, "#{order}: completion waits for the confirmation"
          end
          Timeout.timeout(20) { writer.value }
          Timeout.timeout(20) { confirmed.value }
        end
      end

      update = Announcement.find(id)
      assert DataDeletionRequest.find(request.id).status_completed?, order
      if order == :completion_first
        assert_equal [ 403, {} ], [ status, update.cohort_email_options ], "#{order}: refused under the users row lock"
      else
        assert_equal 200, status, order
        assert_equal [ false, nil, "authority_lost" ], update.cohort_email_options.values_at("consent", "actor_id", "cleared_reason"),
          "#{order}: completion withdrew it"
      end
      assert_empty attributed_to(confirmer), "#{order}: nothing names the deleted admin before the tick"

      tick(AT)
      occurrence = update_occurrence(update)
      assert_equal "published", update.reload.status, order
      if order == :completion_first
        assert_nil occurrence, "#{order}: posted in app only"
      else
        assert_equal [ "review_required", nil ], occurrence.values_at(:state, :created_by_id), "#{order}: held for a current admin"
        assert_equal [ [ "review_required", "signer_needs_reassignment" ] ], deliveries(occurrence).map { |row| row.values_at(:state, :reason_code) }.uniq, order
      end
      assert_empty attributed_to(confirmer), "#{order}: nothing names the deleted admin after the tick"
      dispatch(AT + 1.hour, [], transport: refusing_transport)
    end
  end

  # The confirming admin's revocation or deletion completion against the tick,
  # in both orders. No deadlock or lock timeout.
  def test_tick_races_revocation_and_deletion
    changes = {
      revocation: ->(fixture) { SchoolDirectory.new(admin_context(@backup)).revoke(fixture.fetch(:confirmer).id) },
      deletion: ->(fixture) {
        DataDeletionRequest.find(fixture.fetch(:request).id).update!(status: :completed, resolved_by: @backup,
          resolved_at: Time.current, retention_note: "Synthetic deletion")
      }
    }
    learner("Ada")
    changes.each do |name, change|
      %i[change_first tick_first].each do |order|
        label = "#{name} #{order}"
        reset_race_fixture
        confirmer = person("Cory-#{name}-#{order}", @school, :admin)
        fixture = { confirmer:, request: (DataDeletionRequest.create!(user: confirmer).tap { |row| row.update!(status: :processing) } if name == :deletion) }
        id = travel_to(NOW) do
          id = schedule_update(@instructor, title: label).dig("announcement", "id")
          patch_update(confirmer, id, cohort_email: confirmation(email_preview(confirmer, title: label, signer_role_key: "school"), user: confirmer))
          id
        end
        ticking = -> { publisher.call(now: AT) }
        travel_to(AT) do
        if order == :change_first
          worker = nil
          race_transaction do
            change.call(fixture)
            worker = in_thread { ticking.call }
            wait_until_blocked_or_done(worker)
            assert worker.alive?, "#{label}: the tick waits for the change"
          end
          Timeout.timeout(20) { worker.value }
        else
          ticker = writer = nil
          race_transaction do
            CohortEmailConfiguration.lock("FOR UPDATE").find_by!(cohort: @cohort)
            ticker = in_thread { ticking.call }
            wait_until_blocked_or_done(ticker)
            writer = in_thread { race_transaction { change.call(fixture) } }
            wait_until_blocked_or_done(writer)
            assert writer.alive?, "#{label}: the change waits for the tick"
          end
          Timeout.timeout(20) { writer.value }
          Timeout.timeout(20) { ticker.value }
        end
        end
        update = Announcement.find(id)
        occurrence = update_occurrence(update)
        assert_equal "published", update.status, label
        assert_equal "review_required", occurrence.state, label
        assert_equal [ [ "review_required", "signer_needs_reassignment" ] ], deliveries(occurrence).map { |row| row.values_at(:state, :reason_code) }.uniq, label
        assert_equal [ false, nil ], update.cohort_email_options.values_at("consent", "actor_id"), label
        assert_nil occurrence.created_by_id, label if order == :change_first || name == :deletion
        assert_empty attributed_to(confirmer), "#{label}: nothing names the deleted admin" if name == :deletion
        dispatch(AT + 1.hour, [], transport: refusing_transport)
      end
    end
  end

  test "an instructor saving the same scheduled_for clears a confirmed Update email" do
    id = travel_to(NOW) do
      created = schedule_update(@instructor, at: AT)
      assert_response :created
      id = created.dig("announcement", "id")

      preview = email_preview(@admin, send_time: "learner_local")
      patch_update(@admin, id, { cohort_email: confirmation(preview) })
      assert_response :ok
      assert_equal "confirmed", payload.dig("announcement", "cohort_email", "state")

      patch_update(@instructor, id, { scheduled_for: AT.iso8601 })
      assert_response :ok
      admin_view = get_update(@admin, id)
      assert_equal "off", admin_view.dig("announcement", "cohort_email", "state")
      assert_equal "instructor_schedule", admin_view.dig("announcement", "cohort_email", "cleared_reason")
      id
    end

    tick(AT)
    assert Announcement.find(id).published?
    assert_nil update_occurrence(Announcement.find(id))
  end

  test "posting a learner-local scheduled draft immediately requires a fresh school-window confirmation" do
    travel_to(NOW) do
      preview = email_preview(@admin, send_time: "learner_local")
      created = schedule_update(@admin, at: AT, cohort_email: confirmation(preview))
      assert_response :created
      id = created.dig("announcement", "id")

      patch_update(@admin, id, { status: "published" })
      assert_response :conflict
      assert_equal "update_email_reconfirm", payload["code"]
      assert Announcement.find(id).draft?
      assert_nil update_occurrence(Announcement.find(id))
    end
  end

  test "reconfirming a learner-local Update keeps blocked required copies recoverable in review until cutoff" do
    utc_learner = learner("Utc", time_zone: "UTC")
    kathmandu = learner("Kathmandu", time_zone: "Asia/Kathmandu")
    id = travel_to(NOW) do
      preview = email_preview(@admin, send_time: "learner_local")
      created = schedule_update(@admin, at: AT, cohort_email: confirmation(preview))
      assert_response :created
      created.dig("announcement", "id")
    end

    tick(AT)
    update = Announcement.find(id)
    occurrence = update_occurrence(update)
    assert_not_nil occurrence
    km_delivery = CohortEmailRecipientDelivery.find_by!(occurrence_id: occurrence.id, recipient_user_id: kathmandu.id)
    assert_equal "planned", km_delivery.state

    # Narrow the send window to 09:00-09:30: UTC's 09:00 hourly tick fits,
    # while Asia/Kathmandu (+05:45) ticks at :45 so no hourly tick falls in 09:00-09:30.
    CohortEmailConfiguration.find_by!(cohort: @cohort).update!(send_window_override: WINDOW.merge("start_minute" => 540, "end_minute" => 570))
    travel_to(AT + 5.minutes) do
      edited_body = "Class meets in room 8."
      repreview = email_preview(@admin, body: edited_body, send_time: "learner_local", scheduled_for: nil)
      patch_update(@admin, id, { body: edited_body, cohort_email: confirmation(repreview) })
      assert_response :ok
    end

    km_delivery.reload
    assert_equal [ "review_required", "no_eligible_tick", nil, nil ],
      [ km_delivery.state, km_delivery.reason_code, km_delivery.next_eligible_at, km_delivery.settled_at ]
    assert CohortEmailAttentionItem.exists?(occurrence_id: occurrence.id, recipient_delivery_id: km_delivery.id,
      reason_code: "reapproval_required", resolved_at: nil)
    refute CohortEmailAttentionItem.exists?(occurrence_id: occurrence.id, recipient_delivery_id: km_delivery.id,
      reason_code: "required_mail_at_cutoff", resolved_at: nil)
    utc_delivery = CohortEmailRecipientDelivery.find_by!(occurrence_id: occurrence.id, recipient_user_id: utc_learner.id)
    assert_equal "planned", utc_delivery.state
  end

  test "an unavailable recipient key ring at the tick abandons the email without blocking the in-app post" do
    id = travel_to(NOW) do
      preview = email_preview(@admin, send_time: "learner_local")
      created = schedule_update(@admin, at: AT, cohort_email: confirmation(preview))
      assert_response :created
      created.dig("announcement", "id")
    end

    original = ENV["COHORT_EMAIL_RECIPIENT_KEY_RING"]
    ENV["COHORT_EMAIL_RECIPIENT_KEY_RING"] = ""
    begin
      metrics = tick(AT)
    ensure
      ENV["COHORT_EMAIL_RECIPIENT_KEY_RING"] = original
    end

    assert_equal 1, metrics[:sent]
    assert_equal 0, metrics[:failed]
    update = Announcement.find(id)
    assert update.published?
    assert_nil update_occurrence(update)
    assert_equal "recipient_key_unavailable", update.cohort_email_options["cleared_reason"]
    assert_equal false, update.cohort_email_options["consent"]
  end

  test "omitted send_time defaults to learner_local when scheduled, school when immediate, and honors explicit scheduled school override" do
    brisbane = learner("Brisbane", time_zone: "Australia/Brisbane")
    id = travel_to(NOW) do
      # Scheduled preview without send_time defaults to learner_local.
      preview = email_preview(@admin, send_time: nil, scheduled_for: AT)
      assert_response :ok
      assert_equal "learner_local", preview["send_time"]
      # Save also omits send_time and resolves to learner_local.
      request = confirmation(preview).except(:send_time)
      created = schedule_update(@admin, at: AT, cohort_email: request)
      assert_response :created
      assert_equal "learner_local", created.dig("announcement", "cohort_email", "send_time")
      created.dig("announcement", "id")
    end

    tick(AT)
    occurrence = update_occurrence(Announcement.find(id))
    assert_equal true, occurrence.message_snapshot.dig("rules", "recipient_local_send_window")
    delivery = CohortEmailRecipientDelivery.find_by!(occurrence_id: occurrence.id, recipient_user_id: brisbane.id)
    assert_equal "Australia/Brisbane", delivery.dispatch_timing.fetch("send_zone")

    # Explicit scheduled school override uses school zone.
    school_id = travel_to(NOW) do
      preview = email_preview(@admin, title: "School override", send_time: "school", scheduled_for: AT)
      assert_response :ok
      assert_equal "school", preview["send_time"]
      created = schedule_update(@admin, title: "School override", at: AT, cohort_email: confirmation(preview))
      assert_response :created
      assert_equal "school", created.dig("announcement", "cohort_email", "send_time")
      created.dig("announcement", "id")
    end
    tick(AT)
    school_occurrence = update_occurrence(Announcement.find(school_id))
    assert_equal false, school_occurrence.message_snapshot.dig("rules", "recipient_local_send_window")
    school_delivery = CohortEmailRecipientDelivery.find_by!(occurrence_id: school_occurrence.id, recipient_user_id: brisbane.id)
    assert_equal "UTC", school_delivery.dispatch_timing.fetch("send_zone")

    # Immediate preview/post without scheduled_for and without send_time defaults to school (#781 contract).
    travel_to(NOW) do
      preview = email_preview(@admin, title: "Immediate default", send_time: nil, scheduled_for: nil)
      assert_response :ok
      assert_equal "school", preview["send_time"]
      as(@admin) do |headers|
        post "/api/v1/announcements", headers:, as: :json, params: {
          title: "Immediate default", body: BODY, audience: "cohort", cohort_id: @cohort.id, status: "published",
          send_push: false, cohort_email: confirmation(preview).except(:send_time)
        }
      end
      assert_response :created
      assert_equal "school", payload.dig("announcement", "cohort_email", "send_time")
    end
  end

  test "scheduled email consent binds to the exact scheduled instant across reschedule, immediate school pivot, wrong-time digest, and equivalent offsets" do
    learner("Ada")
    # Wrong-time digest is rejected.
    travel_to(NOW) do
      preview = email_preview(@admin, scheduled_for: AT)
      schedule_update(@admin, at: AT + 1.hour, cohort_email: confirmation(preview))
      assert_response :conflict
      assert_equal "preview_changed", payload["code"]
    end

    # Equivalent timestamp offset (+10:00 vs Z) produces the exact same digest and preserves consent on PATCH.
    equiv_id = travel_to(NOW) do
      brisbane_iso = AT.in_time_zone("Australia/Brisbane").iso8601
      preview = email_preview(@admin, title: "Equivalent instant", scheduled_for: brisbane_iso)
      assert_response :ok
      created = schedule_update(@admin, title: "Equivalent instant", at: AT, cohort_email: confirmation(preview))
      assert_response :created
      id = created.dig("announcement", "id")

      # Re-saving with the same instant in +10:00 without cohort_email preserves consent.
      patch_update(@admin, id, { scheduled_for: brisbane_iso })
      assert_response :ok
      assert_equal "confirmed", payload.dig("announcement", "cohort_email", "state")
      assert_equal true, Announcement.find(id).cohort_email_options["consent"]

      # Exact-time replay with the same confirmation succeeds.
      patch_update(@admin, id, { scheduled_for: AT.iso8601, cohort_email: confirmation(preview) })
      assert_response :ok
      assert_equal "confirmed", payload.dig("announcement", "cohort_email", "state")
      id
    end
    tick(AT)
    assert_not_nil update_occurrence(Announcement.find(equiv_id))

    # Ordinary reschedule by a current admin clears confirmation; tick posts in-app only.
    rescheduled_id = travel_to(NOW) do
      preview = email_preview(@admin, title: "Rescheduled", scheduled_for: AT)
      id = schedule_update(@admin, title: "Rescheduled", at: AT, cohort_email: confirmation(preview)).dig("announcement", "id")
      patch_update(@admin, id, { scheduled_for: (AT + 1.hour).iso8601 })
      assert_response :ok
      assert_equal [ false, "schedule_changed" ], Announcement.find(id).cohort_email_options.values_at("consent", "cleared_reason")
      assert_equal "off", payload.dig("announcement", "cohort_email", "state")
      id
    end
    tick(AT + 1.hour)
    assert Announcement.find(rescheduled_id).published?
    assert_nil update_occurrence(Announcement.find(rescheduled_id))

    # Removing schedule (saving as unscheduled draft) clears confirmation.
    unscheduled_id = travel_to(NOW) do
      preview = email_preview(@admin, title: "Unscheduled", scheduled_for: AT)
      id = schedule_update(@admin, title: "Unscheduled", at: AT, cohort_email: confirmation(preview)).dig("announcement", "id")
      patch_update(@admin, id, { scheduled_for: nil })
      assert_response :ok
      assert_equal [ false, "schedule_changed" ], Announcement.find(id).cohort_email_options.values_at("consent", "cleared_reason")
      id
    end
    assert Announcement.find(unscheduled_id).draft?

    # Immediate pivot from confirmed scheduled school-time draft requires fresh confirmation.
    travel_to(NOW) do
      preview = email_preview(@admin, title: "School pivot", send_time: "school", scheduled_for: AT)
      id = schedule_update(@admin, title: "School pivot", at: AT, cohort_email: confirmation(preview)).dig("announcement", "id")
      patch_update(@admin, id, { status: "published" })
      assert_response :conflict
      assert_equal "update_email_reconfirm", payload["code"]
      assert Announcement.find(id).draft?
      assert_nil update_occurrence(Announcement.find(id))
    end
  end

  test "initial mixed and all-untimeable learner-local required mail remain recoverable in review until actual cutoff" do
    # 09:00-09:30 allows UTC (:00) but never Asia/Kathmandu (+05:45 ticks at :45).
    CohortEmailConfiguration.find_by!(cohort: @cohort).update!(send_window_override: WINDOW.merge("start_minute" => 540, "end_minute" => 570))
    utc_learner = learner("Utc", time_zone: "UTC")
    kathmandu = learner("Kathmandu", time_zone: "Asia/Kathmandu")

    # 1. Mixed required: preview counts both, UTC is planned, Kathmandu is review_required/no_eligible_tick with reapproval_required.
    mixed_id = travel_to(NOW) do
      preview = email_preview(@admin, title: "Mixed untimeable", scheduled_for: AT)
      assert_equal 2, preview.dig("audience", "students")
      schedule_update(@admin, title: "Mixed untimeable", at: AT, cohort_email: confirmation(preview)).dig("announcement", "id")
    end
    tick(AT)
    mixed_occ = update_occurrence(Announcement.find(mixed_id))
    assert_equal "active", mixed_occ.state
    utc_delivery = CohortEmailRecipientDelivery.find_by!(occurrence_id: mixed_occ.id, recipient_user_id: utc_learner.id)
    km_delivery = CohortEmailRecipientDelivery.find_by!(occurrence_id: mixed_occ.id, recipient_user_id: kathmandu.id)
    assert_equal "planned", utc_delivery.state
    assert_equal [ "review_required", "no_eligible_tick", nil, nil ],
      [ km_delivery.state, km_delivery.reason_code, km_delivery.next_eligible_at, km_delivery.settled_at ]
    assert_not_nil km_delivery.resolved_cutoff_at
    counts = CohortEmails::AdHocIntent.counts([ mixed_occ.id ], school_id: @school.id).fetch(mixed_occ.id)
    assert_equal({ "queued" => 1, "sent" => 0, "needs_review" => 1, "not_sent" => 0 }, counts)
    km_alert = CohortEmailAttentionItem.open.where(occurrence_id: mixed_occ.id, recipient_delivery_id: km_delivery.id, reason_code: "reapproval_required").sole
    travel_to(AT + 1.minute) do
      alert_payload = CohortEmails::AttentionResolution.payload(km_alert, actionable: true)
      assert_equal [ true, mixed_id, true, false, "review_required" ],
        [ alert_payload[:can_reconfirm_update], alert_payload[:announcement_id], alert_payload[:can_resolve_separately],
          alert_payload[:can_record_replacement], alert_payload[:prior_state] ]
    end
    # Initial reapproval attention notifies admins immediately.
    assert_equal 1, CohortEmails::AttentionManager.new(@school, clock: -> { AT + 1.minute }).call
    assert_not_nil km_alert.reload.initial_notified_at
    # Partial reconfirm while Kathmandu is still blocked replans UTC and keeps Kathmandu recoverable (no premature expiry).
    travel_to(AT + 2.minutes) do
      repreview = email_preview(@admin, title: "Mixed untimeable", send_time: "learner_local", scheduled_for: nil)
      patch_update(@admin, mixed_id, cohort_email: confirmation(repreview))
      assert_response :ok
    end
    assert_equal "planned", utc_delivery.reload.state
    assert_equal [ "review_required", "no_eligible_tick", nil, nil ],
      [ km_delivery.reload.state, km_delivery.reason_code, km_delivery.next_eligible_at, km_delivery.settled_at ]
    assert_equal 1, CohortEmailAttentionItem.open.where(occurrence_id: mixed_occ.id, recipient_delivery_id: km_delivery.id,
      reason_code: "reapproval_required").count
    assert_empty CohortEmailAttentionItem.open.where(occurrence_id: mixed_occ.id, recipient_delivery_id: km_delivery.id,
      reason_code: "required_mail_at_cutoff")
    # Repeat tick produces no duplicate alerts or audit events.
    tick(AT + 5.minutes)
    assert_equal 1, CohortEmailAttentionItem.where(occurrence_id: mixed_occ.id, recipient_delivery_id: km_delivery.id).count
    assert_equal 1, SchoolAuditEvent.where(school_id: @school.id, action: "cohort_email.update_email_queued", subject_id: mixed_occ.id).count
    # Dispatch sends only UTC, never Kathmandu.
    sent = []
    dispatch(Time.utc(2027, 3, 16, 9), sent)
    assert_equal [ utc_learner.email ], sent.pluck("to")
    # After UTC is sent, reconfirming while Kathmandu is still blocked fails and keeps Kathmandu recoverable.
    travel_to(Time.utc(2027, 3, 16, 9, 5)) do
      repreview = email_preview(@admin, title: "Mixed untimeable", send_time: "learner_local", scheduled_for: nil)
      patch_update(@admin, mixed_id, cohort_email: confirmation(repreview))
      assert_response :unprocessable_entity
      assert_equal "update_email_closed", payload["code"]
    end
    assert_equal "review_required", km_delivery.reload.state
    # Widening the window before cutoff lets a current admin replan the SAME Kathmandu delivery.
    CohortEmailConfiguration.find_by!(cohort: @cohort).update!(send_window_override: WINDOW)
    travel_to(Time.utc(2027, 3, 16, 9, 10)) do
      repreview = email_preview(@admin, title: "Mixed untimeable", send_time: "learner_local", scheduled_for: nil)
      patch_update(@admin, mixed_id, cohort_email: confirmation(repreview))
      assert_response :ok
    end
    assert_equal "planned", km_delivery.reload.state
    assert_not_nil km_delivery.next_eligible_at
    assert_equal "reapproved", km_alert.reload.resolution_code

    # 2. All-untimeable required vs optional (narrow window again; remove UTC learner so only Kathmandu remains).
    CohortEmailConfiguration.find_by!(cohort: @cohort).update!(send_window_override: WINDOW.merge("start_minute" => 540, "end_minute" => 570))
    Enrollment.where(cohort: @cohort, user: utc_learner).delete_all
    only_km_id, opt_km_id = travel_to(NOW) do
      req_conf = confirmation(email_preview(@admin, title: "Only Kathmandu required", category: "required_logistics", scheduled_for: AT))
      opt_conf = confirmation(email_preview(@admin, title: "Only Kathmandu optional", category: "optional", scheduled_for: AT))
      [
        schedule_update(@admin, title: "Only Kathmandu required", at: AT, cohort_email: req_conf).dig("announcement", "id"),
        schedule_update(@admin, title: "Only Kathmandu optional", at: AT, cohort_email: opt_conf).dig("announcement", "id")
      ]
    end
    tick(AT)
    only_occ = update_occurrence(Announcement.find(only_km_id))
    assert_not_nil only_occ
    assert_equal "review_required", only_occ.state
    only_delivery = CohortEmailRecipientDelivery.find_by!(occurrence_id: only_occ.id, recipient_user_id: kathmandu.id)
    assert_equal [ "review_required", "no_eligible_tick", nil, nil ],
      [ only_delivery.state, only_delivery.reason_code, only_delivery.next_eligible_at, only_delivery.settled_at ]
    assert_equal({ "queued" => 0, "sent" => 0, "needs_review" => 1, "not_sent" => 0 },
      CohortEmails::AdHocIntent.counts([ only_occ.id ], school_id: @school.id).fetch(only_occ.id))
    only_reapproval = CohortEmailAttentionItem.open.where(occurrence_id: only_occ.id, recipient_delivery_id: only_delivery.id,
      reason_code: "reapproval_required").sole
    # Once actual cutoff is reached, maintenance expires the delivery, closes stale reapproval, and opens required_mail_at_cutoff.
    at_cutoff = only_delivery.resolved_cutoff_at + 1.minute
    assert_equal 1, CohortEmails::MaintenancePass.new(clock: -> { at_cutoff }).call(school_id: @school.id).fetch(:expired)
    assert_equal [ "expired", "cutoff_expired" ], [ only_delivery.reload.state, only_delivery.reason_code ]
    assert_equal "no_longer_applicable", only_reapproval.reload.resolution_code
    assert_not_nil only_reapproval.resolved_at
    cutoff_alert = CohortEmailAttentionItem.open.where(occurrence_id: only_occ.id, recipient_delivery_id: only_delivery.id,
      reason_code: "required_mail_at_cutoff").sole
    assert_equal 1, CohortEmails::AttentionManager.new(@school, clock: -> { at_cutoff }).call
    assert_not_nil cutoff_alert.reload.at_cutoff_notified_at
    # Optional all-untimeable keeps existing abandonment behavior.
    assert_nil update_occurrence(Announcement.find(opt_km_id))
    assert_equal "no_recipients", Announcement.find(opt_km_id).cohort_email_options["cleared_reason"]
  end

  test "required mail blocked by Monday quiet window stays recoverable until quiet clears and sends once in window" do
    # Repro: UTC learner & school, Monday 08:00 scheduled publication, window Mondays 09:00-09:30,
    # cohort quiet every Monday 09:00-10:00, validity through next Monday.
    monday_07 = Time.utc(2027, 3, 15, 7, 0)
    monday_08 = Time.utc(2027, 3, 15, 8, 0)
    CohortEmailConfiguration.find_by!(cohort: @cohort).update!(
      send_window_override: { "weekdays" => [ "monday" ], "start_minute" => 540, "end_minute" => 570 }
    )
    @cohort.update!(settings: @cohort.settings.merge(
      "quiet_window" => { "days" => [ 1 ], "start_time" => "09:00", "end_time" => "10:00", "ends_next_day" => false }
    ))
    utc_learner = learner("MondayUtc", time_zone: "UTC")

    update_id, school_update_id = travel_to(monday_07) do
      local_conf = confirmation(email_preview(@admin, title: "Monday quiet blocked", scheduled_for: monday_08))
      school_conf = confirmation(email_preview(@admin, title: "Monday quiet school", send_time: "school", scheduled_for: monday_08))
      [
        schedule_update(@admin, title: "Monday quiet blocked", at: monday_08, cohort_email: local_conf).dig("announcement", "id"),
        schedule_update(@admin, title: "Monday quiet school", at: monday_08, cohort_email: school_conf).dig("announcement", "id")
      ]
    end

    # At 08:00 (outside quiet): in-app post succeeds, required mail stays recoverable in review_required.
    tick(monday_08)
    update = Announcement.find(update_id)
    assert_equal "published", update.status
    occ = update_occurrence(update)
    assert_not_nil occ
    assert_equal "review_required", occ.state
    delivery = CohortEmailRecipientDelivery.find_by!(occurrence_id: occ.id, recipient_user_id: utc_learner.id)
    assert_equal [ "review_required", "no_eligible_tick", nil, nil ],
      [ delivery.state, delivery.reason_code, delivery.next_eligible_at, delivery.settled_at ]
    assert_equal({ "queued" => 0, "sent" => 0, "needs_review" => 1, "not_sent" => 0 },
      CohortEmails::AdHocIntent.counts([ occ.id ], school_id: @school.id).fetch(occ.id))
    alert = CohortEmailAttentionItem.open.where(occurrence_id: occ.id, recipient_delivery_id: delivery.id,
      reason_code: "reapproval_required").sole
    assert_empty CohortEmailAttentionItem.open.where(occurrence_id: occ.id, reason_code: "signer_needs_reassignment")
    travel_to(monday_08 + 5.minutes) do
      status = CohortEmails::UpdateEmail.statuses([ update ], context: admin_context(@admin)).fetch(update.id)
      assert_equal "needs_confirmation", status[:state]
      alert_payload = CohortEmails::AttentionResolution.payload(alert, actionable: true)
      assert_equal [ true, update_id, true ],
        [ alert_payload[:can_reconfirm_update], alert_payload[:announcement_id], alert_payload.dig(:update_email, :no_eligible_tick) ]
    end
    # Scheduled school-time required mail blocked by quiet is also recoverable.
    school_occ = update_occurrence(Announcement.find(school_update_id))
    assert_equal "review_required", school_occ.state
    school_delivery = CohortEmailRecipientDelivery.find_by!(occurrence_id: school_occ.id, recipient_user_id: utc_learner.id)
    assert_equal [ "review_required", "no_eligible_tick" ], [ school_delivery.state, school_delivery.reason_code ]

    # No dispatch happens while blocked (at 08:00 or 09:00 while quiet is still active).
    dispatch(monday_08, [], transport: refusing_transport)
    dispatch(Time.utc(2027, 3, 15, 9, 0), [], transport: refusing_transport)

    # Reconfirm while quiet is still active refuses and preserves recoverability.
    travel_to(monday_08 + 5.minutes) do
      repreview = email_preview(@admin, title: "Monday quiet blocked", send_time: "learner_local", scheduled_for: nil)
      patch_update(@admin, update_id, cohort_email: confirmation(repreview))
      assert_response :unprocessable_entity
      assert_equal "update_email_closed", payload["code"]
    end
    assert_equal [ "review_required", "no_eligible_tick" ], [ delivery.reload.state, delivery.reason_code ]
    assert_nil alert.reload.resolved_at

    # Clearing quiet at 08:15 opens 09:00 while current; current admin replans the SAME delivery/occurrence.
    @cohort.update!(settings: @cohort.settings.except("quiet_window"))
    travel_to(Time.utc(2027, 3, 15, 8, 15)) do
      repreview = email_preview(@admin, title: "Monday quiet blocked", send_time: "learner_local", scheduled_for: nil)
      patch_update(@admin, update_id, cohort_email: confirmation(repreview))
      assert_response :ok
    end
    assert_equal occ.id, update_occurrence(update.reload).id
    assert_equal "active", occ.reload.state
    assert_equal [ "planned", nil, Time.utc(2027, 3, 15, 9, 0) ],
      [ delivery.reload.state, delivery.reason_code, delivery.next_eligible_at ]
    assert_equal "reapproved", alert.reload.resolution_code

    # Does not send outside window (08:30); sends once at 09:00 with no duplicate.
    sent = []
    dispatch(Time.utc(2027, 3, 15, 8, 30), sent)
    assert_empty sent
    dispatch(Time.utc(2027, 3, 15, 9, 0), sent)
    assert_equal [ utc_learner.email ], sent.pluck("to")
    dispatch(Time.utc(2027, 3, 15, 9, 0), sent)
    assert_equal 1, sent.size
  end

  test "held-for-reassignment occurrence preserves untimeable required recipients and reconfirm handles narrow vs widened windows" do
    CohortEmailConfiguration.find_by!(cohort: @cohort).update!(send_window_override: WINDOW.merge("start_minute" => 540, "end_minute" => 570))
    kathmandu = learner("Kathmandu", time_zone: "Asia/Kathmandu")

    # All-untimeable held occurrence (confirmer revoked before tick).
    held_id = travel_to(NOW) do
      draft = schedule_update(@instructor, title: "Held untimeable", at: AT)
      id = draft.dig("announcement", "id")
      patch_update(@admin, id, cohort_email: confirmation(email_preview(@admin, title: "Held untimeable", signer_role_key: "school", scheduled_for: AT)))
      id
    end
    SchoolDirectory.new(admin_context(@backup)).revoke(@admin.id)

    tick(AT)
    occ = update_occurrence(Announcement.find(held_id))
    assert_not_nil occ
    assert_equal "review_required", occ.state
    km_delivery = CohortEmailRecipientDelivery.find_by!(occurrence_id: occ.id, recipient_user_id: kathmandu.id)
    assert_equal [ "review_required", "signer_needs_reassignment", nil ], [ km_delivery.state, km_delivery.reason_code, km_delivery.next_eligible_at ]
    assert_equal({ "queued" => 0, "sent" => 0, "needs_review" => 1, "not_sent" => 0 },
      CohortEmails::AdHocIntent.counts([ occ.id ], school_id: @school.id).fetch(occ.id))
    assert_equal 1, CohortEmailAttentionItem.open.where(occurrence_id: occ.id, recipient_delivery_id: km_delivery.id,
      reason_code: "signer_needs_reassignment").count
    held_alert = CohortEmailAttentionItem.open.find_by!(occurrence_id: occ.id, recipient_delivery_id: km_delivery.id,
      reason_code: "signer_needs_reassignment")
    assert_equal false, CohortEmails::AttentionResolution.payload(held_alert, actionable: true).dig(:update_email, :no_eligible_tick)
    dispatch(Time.utc(2027, 3, 16, 9), [], transport: refusing_transport)

    # Reconfirm while window is still narrow refuses and preserves the hold.
    travel_to(AT + 5.minutes) do
      repreview = email_preview(@backup, title: "Held untimeable", signer_role_key: "school", send_time: "learner_local", scheduled_for: nil)
      patch_update(@backup, held_id, cohort_email: confirmation(repreview, user: @backup))
      assert_response :unprocessable_entity
      assert_equal "update_email_closed", payload["code"]
    end
    assert_equal "review_required", km_delivery.reload.state

    # Widening the window lets the current admin reconfirm and schedule Kathmandu cleanly.
    CohortEmailConfiguration.find_by!(cohort: @cohort).update!(send_window_override: WINDOW)
    travel_to(AT + 10.minutes) do
      repreview = email_preview(@backup, title: "Held untimeable", signer_role_key: "school", send_time: "learner_local", scheduled_for: nil)
      patch_update(@backup, held_id, cohort_email: confirmation(repreview, user: @backup))
      assert_response :ok
    end
    assert_equal "planned", km_delivery.reload.state
    assert_not_nil km_delivery.next_eligible_at
    assert_empty CohortEmailAttentionItem.open.where(occurrence_id: occ.id)
  end

  test "dropped learner in unattempted no_eligible_tick review closes at cutoff without missed-required alert while eligible control still alerts" do
    CohortEmailConfiguration.find_by!(cohort: @cohort).update!(send_window_override: WINDOW.merge("start_minute" => 540, "end_minute" => 570))
    dropped_learner = learner("DroppedKathmandu", time_zone: "Asia/Kathmandu")
    eligible_learner = learner("EligibleKathmandu", time_zone: "Asia/Kathmandu")

    update_id = travel_to(NOW) do
      conf = confirmation(email_preview(@admin, title: "Cutoff eligibility check", category: "required_logistics", scheduled_for: AT))
      schedule_update(@admin, title: "Cutoff eligibility check", at: AT, cohort_email: conf).dig("announcement", "id")
    end

    tick(AT)
    occ = update_occurrence(Announcement.find(update_id))
    assert_not_nil occ
    assert_equal "review_required", occ.state

    dropped_delivery = CohortEmailRecipientDelivery.find_by!(occurrence_id: occ.id, recipient_user_id: dropped_learner.id)
    eligible_delivery = CohortEmailRecipientDelivery.find_by!(occurrence_id: occ.id, recipient_user_id: eligible_learner.id)
    assert_equal [ "review_required", "no_eligible_tick" ], [ dropped_delivery.state, dropped_delivery.reason_code ]
    assert_equal [ "review_required", "no_eligible_tick" ], [ eligible_delivery.state, eligible_delivery.reason_code ]

    dropped_review = CohortEmailAttentionItem.open.find_by!(occurrence_id: occ.id, recipient_delivery_id: dropped_delivery.id,
      reason_code: "reapproval_required")
    eligible_review = CohortEmailAttentionItem.open.find_by!(occurrence_id: occ.id, recipient_delivery_id: eligible_delivery.id,
      reason_code: "reapproval_required")

    # Drop one learner before cutoff; leave the control learner active and eligible.
    Enrollment.find_by!(cohort: @cohort, user: dropped_learner).update!(status: :dropped)

    at_cutoff = [ dropped_delivery.resolved_cutoff_at, eligible_delivery.resolved_cutoff_at ].max + 1.minute
    assert_equal 2, CohortEmails::MaintenancePass.new(clock: -> { at_cutoff }).call(school_id: @school.id).fetch(:expired)

    # Dropped learner: skipped, stale review closed, no missed-required cutoff alert.
    assert_equal [ "skipped", "not_eligible_for_email" ], [ dropped_delivery.reload.state, dropped_delivery.reason_code ]
    assert_equal "no_longer_applicable", dropped_review.reload.resolution_code
    assert_not_nil dropped_review.resolved_at
    assert_empty CohortEmailAttentionItem.where(occurrence_id: occ.id, recipient_delivery_id: dropped_delivery.id,
      reason_code: "required_mail_at_cutoff")

    # Eligible control: expired, stale review closed, missed-required cutoff alert opened.
    assert_equal [ "expired", "cutoff_expired" ], [ eligible_delivery.reload.state, eligible_delivery.reason_code ]
    assert_equal "no_longer_applicable", eligible_review.reload.resolution_code
    assert_not_nil eligible_review.resolved_at
    cutoff_alert = CohortEmailAttentionItem.open.where(occurrence_id: occ.id, recipient_delivery_id: eligible_delivery.id,
      reason_code: "required_mail_at_cutoff").sole
    assert_equal 1, CohortEmails::AttentionManager.new(@school, clock: -> { at_cutoff }).call
    assert_not_nil cutoff_alert.reload.at_cutoff_notified_at
  end

  test "scheduled Update readback preserves the exact instant used by email consent" do
    learner("Precision")
    instant = (AT + Rational(4, 10_000)).iso8601(6)
    travel_to(NOW) do
      preview = email_preview(@admin, scheduled_for: instant)
      as(@admin) do |headers|
        post "/api/v1/announcements", headers:, as: :json, params: {
          title: TITLE, body: BODY, audience: "cohort", cohort_id: @cohort.id, status: "draft",
          scheduled_for: instant, cohort_email: confirmation(preview)
        }
      end
      assert_response :created
      created = payload.fetch("announcement")
      assert_equal instant, created.fetch("scheduled_for")
      readback = get_update(@admin, created.fetch("id")).fetch("announcement")
      assert_equal instant, readback.fetch("scheduled_for")
      patch_update(@admin, created.fetch("id"), scheduled_for: readback.fetch("scheduled_for"))
      assert_response :ok
      assert_equal "confirmed", payload.dig("announcement", "cohort_email", "state")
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

  def learner(name, time_zone: nil)
    person("#{name}-Learner", @school, :student).tap do |user|
      user.update_columns(time_zone:) if time_zone
      Enrollment.create!(school_id: @school.id, cohort: @cohort, user:, status: :active)
    end
  end

  def admin_context(user)
    SchoolContext.from_membership(SchoolMembership.find_by!(school: @school, user:))
  end

  def as(user, school: @school)
    ClerkAuth.stub(:verify, { "sub" => user.clerk_id, "email" => user.email }) do
      yield({ "Authorization" => "Bearer test_token", "X-School-Slug" => school.slug })
    end
  end

  def email_preview(user, title: TITLE, body: BODY, category: "required_logistics", signer_role_key: "program_lead", send_time: nil, scheduled_for: AT)
    params = { title:, body:, category:, signer_role_key: }
    params[:send_time] = send_time if send_time
    params[:scheduled_for] = scheduled_for.respond_to?(:iso8601) ? scheduled_for.iso8601 : scheduled_for unless scheduled_for.nil?
    as(user) { |headers| post "/api/v1/cohorts/#{@cohort.id}/update_email/preview", headers:, as: :json, params: }
    payload
  end

  def confirmation(preview, user: @admin)
    assert_response :ok, "preview by #{user.full_name}: #{response.body}"
    { enabled: true, category: preview.dig("preview", "category"), signer_role_key: preview.dig("preview", "signer", "role_key"),
      preview_digest: preview.fetch("preview_digest"), activation_version: preview.fetch("activation_version"),
      send_time: preview.fetch("send_time") }
  end

  def schedule_update(user, title: TITLE, body: BODY, at: AT, cohort_email: nil)
    params = { title:, body:, audience: "cohort", cohort_id: @cohort.id, status: "draft", send_push: false,
      scheduled_for: at.iso8601, client_request_id: SecureRandom.uuid }
    params[:cohort_email] = cohort_email if cohort_email
    as(user) { |headers| post "/api/v1/announcements", headers:, as: :json, params: }
    payload
  end

  def patch_update(user, id, params)
    as(user) { |headers| patch "/api/v1/announcements/#{id}", headers:, as: :json, params: }
    payload
  end

  def get_update(user, id)
    as(user) { |headers| get "/api/v1/announcements/#{id}", headers: }
    payload
  end

  def patch_in_session(id, params, headers)
    session = open_session
    session.patch "/api/v1/announcements/#{id}", headers:, as: :json, params: params
    [ session.response.status, session.response.parsed_body ]
  end

  def tick(now)
    travel_to(now) { publisher.call(now:) }
  end

  def publisher = ScheduledAnnouncementPublisher.new(logger: Logger.new(nil))

  def tick_task(name, hold_lock: true, &call)
    task_name = "#{name}-#{@prefix}"
    @task_names << task_name
    ScheduledTick::Task.new(name: task_name, daily_hour: nil, hold_lock:, call: ->(now, _last, metrics) { call.call(now, metrics) })
  end

  def complete_deletion(user, request: nil)
    request ||= DataDeletionRequest.create!(user:).tap { |row| row.update!(status: :processing) }
    DataDeletionRequest.find(request.id).update!(status: :completed, resolved_by: @backup, resolved_at: Time.current,
      retention_note: "Synthetic deletion")
  end

  # Cohort email rows and stored Update confirmations that still name the person.
  def attributed_to(user)
    options = ->(key) { Announcement.where("cohort_email_options @> CAST(? AS jsonb)", { key => user.id }.to_json).ids }
    {
      confirmed: CohortEmailOccurrence.where(created_by_id: user.id).ids,
      signed: CohortEmailOccurrence.where("message_snapshot -> 'signer_inputs' @> CAST(? AS jsonb)", [ { staff_user_id: user.id } ].to_json).ids,
      resolved: CohortEmailAttentionItem.where(resolved_by_id: user.id).ids,
      paused: CohortEmailDispatchControl.where(paused_by_id: user.id).ids,
      update_actor: options.call("actor_id"),
      update_signer: options.call("signer_user_id")
    }.reject { |_, ids| ids.empty? }
  end

  def update_occurrence(update)
    CohortEmailOccurrence.find_by(school: @school, occurrence_key: "announcement:#{update.id}")
  end

  def deliveries(occurrence)
    CohortEmailRecipientDelivery.where(occurrence_id: occurrence.id).order(:recipient_user_id).to_a
  end

  # Each race starts from an enabled school with no email.
  def reset_race_fixture
    [ CohortEmailAttentionItem, CohortEmailRecipientDelivery, CohortEmailOccurrence, CohortEmailDispatchControl ]
      .each { |model| model.where(school_id: @school.id).delete_all }
    Notification.where(school_id: @school.id).delete_all
    Announcement.where(school_id: @school.id).delete_all
    @setting.reload.update!(features: { "cohort_emails" => true })
  end

  def dispatch(instant, sent, transport: accepting_transport(sent))
    CohortEmails::Dispatcher.new(transport:, clock: -> { instant }, live_clock: -> { instant }, monotonic: -> { @elapsed },
      sleeper: ->(seconds) { @elapsed += seconds }).call(school_id: @school.id)
  end

  def accepting_transport(sent)
    Object.new.tap do |stub|
      stub.define_singleton_method(:post!) do |attempt, **|
        CohortEmails::Transport.require_committed_transaction!
        sent << JSON.parse(attempt.replay_body)
        CohortEmails::Transport::Response.new(status: 200, body: JSON.generate(id: "scheduled-#{attempt.id}-#{attempt.attempt_number}"), headers: "")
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
